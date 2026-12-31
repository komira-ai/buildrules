//! `ctx.actions` (Buck2's `AnalysisActions`, written `<ctx.actions>`) and the actions one analysis registers through it (Buck2's
//! `AnalysisRegistry` and `ActionsRegistry`: app/buck2_build_api/src/analysis/registry.rs and actions/registry.rs, at the commit
//! analysis.zig names).
//!
//! A caller makes one `Actions` for an analysis, over the outputs the analysis declares (analysis/outputs.zig), and gives the analysis
//! its value (`value`, as `Inputs.actions`), its outputs (`Inputs.outputs`) and its hook (`finishHook`, as `Inputs.finish`). Its methods
//! are `declare_output` (outputs.zig), `digest_config` (digest_config.zig), `artifact_tag` (a new artifact tag, analysis/tag.zig, numbered from 0 in the analysis or the
//! dynamic step that makes it), and the actions of write.zig, copy.zig, download.zig, run.zig and npm.zig.
//!
//! **An action's output** (`output`, Buck2's `get_or_declare_output`) is given as a string, which declares a new output of that name
//! (with the type the action makes, and `has_content_based_path` as given, true when not), or as the `Artifact` or the `OutputArtifact`
//! of an output the analysis declared. The refusals of one, in Buck2's words and order:
//!
//! | case | message |
//! |---|---|
//! | a source artifact, or an output of another analysis | artifact.zig's (`outputCheck`) |
//! | a file where the action makes a directory, or the reverse | ``Expected <File \| Directory>, but `<short path>` is already declared as <Directory \| File>`` |
//! | `has_content_based_path` given and not the output's | ``Artifact `<short path>` was declared with `has_content_based_path = <bool>`, but is now being used with `has_content_based_path = <bool>` `` |
//!
//! **Execution groups** (engine/analysis/docs/execution-groups.md). `run`, `write` and `write_json` take an `exec_group` (`execGroup`):
//! None and `DefaultExecGroup` are the default group. Every other action is in the default group. An action is refused, in Buck2's words
//! and order, when it runs in:
//!
//! | case | message |
//! |---|---|
//! | the default group, which the rule does not declare (`run`, `write` and `write_json` alone: `defaultDeclared`) | ``The action runs in the default execution group, which the rule does not declare. Pass `exec_group`, or add `DefaultExecGroup` to `exec_groups` `` |
//! | a named group the rule does not declare | ``Execution group `<group>` is not declared by this rule. Declared groups: [`<group>`, ...]``, then ``. The declared `<group>` is a different group with the same name: each `exec_group()` call creates its own group`` when one has its name |
//! | a named group with no execution platform | ``Action with category `<category>`[ and identifier `<identifier>`] runs in execution group `<group>`, which has no compatible execution platform. Run `buck2 audit execution-platform-resolution` on the target to see why each platform was skipped`` |
//!
//! The groups of the rule are `Options.groups`, which the caller sets from the configured target. When it is set (the rule declares a
//! named group), each record holds the group of its action (`Record.exec_group`): `DefaultExecGroup` or the group's name.
//!
//! **Registering** an action binds each of its outputs to it (artifact.zig, `bindOutput`), numbered from 0 in the order the actions were
//! registered: an output bound to an earlier action is refused there with Buck2's words. That is how two actions that produce one output
//! are refused.
//!
//! **Once the analysis is done** (the hook, after every declared output was bound), each action in turn becomes its record
//! (record.zig): its inputs and outputs by their paths, a write's content and a run's command rendered (the content as it is then, so
//! an argument added to a `cmd_args` after the call is in it, as in Buck2, which renders it when the action runs; a run's inputs
//! collected from its command then, run.zig), and the record's name checked against those before it (record.zig, `Names`). The first
//! refusal fails the analysis. `records` then holds every record, in order.
//!
//! **Methods of a later module.** A module after this one adds methods to `ctx.actions` through `Actions.extension` (engine/dynamic:
//! `dynamic_output`, `dynamic_output_new`): each is called with `ctx.actions` as its receiver, and finds its own state at
//! `extension.ctx`. An output a dynamic step produces is read as one: its input names the step (record.zig, `Base.dynamic`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const attrs = @import("attrs");
const record = @import("record.zig");
const json = @import("json.zig");
const write = @import("write.zig");
const copy = @import("copy.zig");
const download = @import("download.zig");
const run = @import("run.zig");
const digest_config = @import("digest_config.zig");
const npm = @import("npm.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = analysis.Artifact;
const OutputArtifact = analysis.OutputArtifact;
const out_path = analysis.out_path;

/// What the actions of an analysis need to know of where they run.
pub const Options = struct {
    /// Where artifacts and cells are, relative to the project's root: the paths a write's content and a JSON file hold.
    resolver: analysis.Resolver,
    /// The absolute path of the project's root, below which `absolute = True` writes each path.
    project_root: []const u8,
    /// The execution groups of the target's rule; null when it declares no named group.
    groups: ?Groups = null,
};

/// The execution groups of the rule of the target analysed, as its configured target has them.
pub const Groups = struct {
    /// Whether the rule declares the default group.
    default: bool,
    /// Each named group it declares, in its order.
    named: []const Named,

    pub const Named = struct {
        id: attrs.types.ExecGroupId,
        /// Whether an execution platform holds for the group.
        platform: bool,
    };
};

/// The `ctx.actions` of one analysis and the actions registered through it.
pub const Actions = struct {
    shown: []const u8 = "<ctx.actions>",
    outputs: *analysis.Outputs,
    options: Options,
    pending: std.ArrayList(Pending) = .empty,
    /// One record for each action, in the order they were registered: set once the analysis is done (`finishHook`).
    records: []const record.Record = &.{},
    /// The methods a later module adds (see the file comment), or null.
    extension: ?Extension = null,
    /// The number of artifact tags made through it (`artifact_tag`).
    tags: u32 = 0,

    /// The actions of the analysis that declares into `outputs`, made in `a`.
    pub fn make(a: Allocator, outputs: *analysis.Outputs, options: Options) Allocator.Error!*Actions {
        const x = try a.create(Actions);
        x.* = .{ .outputs = outputs, .options = options };
        return x;
    }

    /// `ctx.actions`.
    pub fn value(x: *Actions) Value {
        return .{ .host = .{ .kind = &kind, .ptr = x } };
    }

    /// What the analysis calls once it is done (`Inputs.finish`).
    pub fn finishHook(x: *Actions) analysis.Finish {
        return .{ .ctx = x, .call = finish };
    }

    fn of(v: Value) *Actions {
        return @ptrCast(@alignCast(@constCast(v.host.ptr)));
    }
};

/// What a later module adds to `ctx.actions`: its methods, none of this module's names (`dir(ctx.actions)` lists them with this module's own), and
/// their state.
pub const Extension = struct {
    ctx: *anyopaque,
    methods: []const eval.value.Builtin,
};

/// One action as it was registered: what its record is made from once the analysis is done.
pub const Pending = struct {
    category: []const u8,
    identifier: ?[]const u8,
    /// The artifacts it reads, each once (a run's are collected once the analysis is done: run.zig).
    inputs: []const *const Artifact = &.{},
    outputs: []const Produced,
    work: Work,
    /// The execution group it runs in.
    group: attrs.types.GroupRef = .default,
};

/// An output of an action, and its type as Buck2's `BuildArtifact` has it: the type of its declaration.
pub const Produced = struct {
    artifact: *const Artifact,
    type: record.OutputType,
};

/// What an action does, before its content is rendered.
pub const Work = union(enum) {
    write: struct { content: Value, is_executable: bool, absolute: bool, macro_files: ?[]const *const Artifact },
    write_json: struct { content: Value, pretty: bool, absolute: bool },
    write_macros_to_file: []const []const u8,
    copy: record.Copy,
    symlinked_dir: record.Dir,
    download_file: record.Download,
    cas_artifact: record.CasArtifact,
    run: *const run.Pending,
    npm_unpack: record.NpmUnpack,
    npm_tree: record.NpmTree,
    npm_scripts: record.NpmScripts,
};

/// Registers the action `p`: refused when it runs in a named group the rule does not declare, or in one with no execution platform (the
/// file comment); binds each of its outputs to it (refused when one is bound to another action).
pub fn register(ev: *Eval, x: *Actions, p: Pending) Error!void {
    if (p.group == .named) try inGroup(ev, x, p, p.group.named);
    const number: u32 = @intCast(x.pending.items.len);
    for (p.outputs) |o| _ = try analysis.artifact.bindOutput(ev, o.artifact.toValue(), number);
    try x.pending.append(ev.arena, p);
}

/// The output `v` of an action that makes a `ty` (Buck2's `get_or_declare_output`; see the file comment): a string declared, or the
/// output an artifact or an output artifact is, checked. `content_based` is the action's `has_content_based_path`, null when not given.
pub fn output(ev: *Eval, x: *Actions, v: Value, ty: record.OutputType, content_based: ?bool) Error!*const Artifact {
    if (v == .string) {
        const declared = Artifact.fromValue(try x.outputs.declare(ev, null, v.string, ty == .directory, content_based orelse true)).?;
        declared.output().?.file = ty == .file;
        return declared;
    }
    const a = if (OutputArtifact.fromValue(v)) |o| o.artifact else Artifact.fromValue(v).?;
    try analysis.artifact.outputCheck(ev, a);
    const o = a.output().?;
    const was = typeOf(o);
    if ((ty == .file and was == .directory) or (ty == .directory and was == .file)) {
        return ev.fail("Expected {}, but `{}` is already declared as {}", &.{ .{ .s = typeName(ty) }, .{ .s = a.short }, .{ .s = typeName(was) } });
    }
    if (content_based) |c| if (c != o.content_based) {
        return ev.fail("Artifact `{}` was declared with `has_content_based_path = {}`, but is now being used with `has_content_based_path = {}`", &.{ .{ .s = a.short }, .{ .s = boolText(o.content_based) }, .{ .s = boolText(c) } });
    };
    return a;
}

/// The type an output was declared with.
pub fn typeOf(o: *const analysis.artifact.Output) record.OutputType {
    if (o.dir) return .directory;
    if (o.file) return .file;
    return .file_or_directory;
}

/// Buck2's name of an output type (its `Debug`).
fn typeName(t: record.OutputType) []const u8 {
    return switch (t) {
        .file_or_directory => "FileOrDirectory",
        .file => "File",
        .directory => "Directory",
    };
}

fn boolText(b: bool) []const u8 {
    return if (b) "true" else "false";
}

/// The value of `has_content_based_path` or `executable_bit_override` (its type checked): null for None or not given.
pub fn optBool(v: ?Value) ?bool {
    const x = v orelse return null;
    return if (x == .bool) x.bool else null;
}

/// The value of a `bool` parameter (its type checked): false when not given.
pub fn flag(v: ?Value) bool {
    return if (v) |x| x.bool else false;
}

/// The `exec_group` argument of an action, which `method` registers (Buck2's `action_execution_group`): None and `DefaultExecGroup` are
/// the default group; a group no global names is refused as the group's own value is. Another value is refused as any parameter the
/// engine has no use for (`unsupported`).
pub fn execGroup(ev: *Eval, method: []const u8, v: ?Value) Error!attrs.types.GroupRef {
    const x = v orelse return .default;
    if (x == .none) return .default;
    return (try attrs.exec_group.ref(ev, x)) orelse ev.fail("ctx.actions.{}: `exec_group` is not supported by the engine yet", &.{.{ .s = method }});
}

/// Refuses an action of `run`, `write` or `write_json` in the default group `group` is when the rule does not declare it (the file
/// comment).
pub fn defaultDeclared(ev: *Eval, x: *const Actions, group: attrs.types.GroupRef) Error!void {
    const groups = x.options.groups orelse return;
    if (group == .default and !groups.default) return ev.fail("The action runs in the default execution group, which the rule does not declare. Pass `exec_group`, or add `DefaultExecGroup` to `exec_groups`", &.{});
}

/// Refuses the action `p` in the named group `id` when the rule does not declare it, or it has no execution platform (the file comment).
fn inGroup(ev: *Eval, x: *const Actions, p: Pending, id: attrs.types.ExecGroupId) Error!void {
    const named: []const Groups.Named = if (x.options.groups) |g| g.named else &.{};
    for (named) |n| if (n.id.eql(id)) {
        if (n.platform) return;
        const and_identifier = if (p.identifier) |i| try std.mem.concat(ev.arena, u8, &.{ " and identifier `", i, "`" }) else "";
        return ev.fail("Action with category `{}`{} runs in execution group `{}`, which has no compatible execution platform. Run `buck2 audit execution-platform-resolution` on the target to see why each platform was skipped", &.{ .{ .s = p.category }, .{ .s = and_identifier }, .{ .s = id.name } });
    };
    const names = try ev.arena.alloc([]const u8, named.len);
    for (named, names) |n, *o| o.* = try std.mem.concat(ev.arena, u8, &.{ "`", n.id.name, "`" });
    const same = for (named) |n| {
        if (std.mem.eql(u8, n.id.name, id.name)) break try std.mem.concat(ev.arena, u8, &.{ ". The declared `", id.name, "` is a different group with the same name: each `exec_group()` call creates its own group" });
    } else "";
    return ev.fail("Execution group `{}` is not declared by this rule. Declared groups: [{}]{}", &.{ .{ .s = id.name }, .{ .s = try std.mem.join(ev.arena, ", ", names) }, .{ .s = same } });
}

/// Refuses a parameter the engine has no use for yet, given a value other than its default (None or False; for `exec_group`, None).
pub fn unsupported(ev: *Eval, method: []const u8, name: []const u8, v: ?Value) Error!void {
    const x = v orelse return;
    if (x == .none or (x == .bool and !x.bool and !std.mem.eql(u8, name, "exec_group"))) return;
    return ev.fail("ctx.actions.{}: `{}` is not supported by the engine yet", &.{ .{ .s = method }, .{ .s = name } });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Once the analysis is done.

fn finish(ctx: *anyopaque, ev: *Eval) Error!void {
    const x: *Actions = @ptrCast(@alignCast(ctx));
    const records = try ev.arena.alloc(record.Record, x.pending.items.len);
    var names: record.Names = .{};
    for (x.pending.items, records) |p, *r| {
        r.* = try recordOf(ev, x, p);
        if (try names.add(ev.arena, r.*)) |message| return ev.fail("{}", &.{.{ .s = message }});
    }
    x.records = records;
}

/// The record of the action `p`, its content rendered.
fn recordOf(ev: *Eval, x: *Actions, p: Pending) Error!record.Record {
    const a = ev.arena;
    const read = try a.alloc(record.Input, p.inputs.len);
    for (p.inputs, read) |in, *r| r.* = try inputOf(a, try analysis.artifact.expanded(ev, in));
    var inputs: []const record.Input = read;
    const outputs = try a.alloc(record.Output, p.outputs.len);
    for (p.outputs, outputs) |o, *r| {
        const out = o.artifact.output().?;
        r.* = .{ .path = try analysis.artifact.outputPath(a, out.owner, out.path), .type = o.type, .content_based = out.content_based };
    }
    const opt = x.options;
    const payload: record.Payload = switch (p.work) {
        .write => |w| .{ .write = .{
            .content = try std.mem.join(a, "\n", try analysis.render.argv(ev, w.content, opt.resolver, if (w.absolute) opt.project_root else null)),
            .is_executable = w.is_executable,
            .absolute = w.absolute,
            .macro_files = if (w.macro_files) |files| try paths(a, files) else null,
        } },
        .write_json => |w| .{ .write_json = .{
            .content = try json.write(ev, w.content, opt.resolver, .{ .pretty = w.pretty, .root = if (w.absolute) opt.project_root else null }),
            .pretty = w.pretty,
            .absolute = w.absolute,
        } },
        .write_macros_to_file => |contents| .{ .write_macros_to_file = .{ .contents = contents } },
        .copy => |c| .{ .copy = c },
        .symlinked_dir => |d| .{ .symlinked_dir = d },
        .download_file => |d| .{ .download_file = d },
        .cas_artifact => |c| .{ .cas_artifact = c },
        .npm_unpack => |u| .{ .npm_unpack = u },
        .npm_tree => |t| .{ .npm_tree = t },
        .npm_scripts => |n| .{ .npm_scripts = n },
        .run => |r| blk: {
            const done = try run.payload(ev, r, p.category, p.outputs, opt.resolver);
            inputs = done.inputs;
            break :blk .{ .run = done.payload };
        },
    };
    const group = if (opt.groups != null) p.group.text() else null;
    return .{ .category = p.category, .identifier = p.identifier, .inputs = inputs, .outputs = outputs, .payload = payload, .exec_group = group };
}

/// The input of the artifact `x`: a source by its cell and path, an output by its owner, its action and its path; with the edge to
/// the directory output it is, or is below. A promise artifact is the artifact it resolved to, which it has once the analysis that made
/// it is done (analysis's artifact.zig).
pub fn inputOf(a: Allocator, x: *const Artifact) Allocator.Error!record.Input {
    const in = analysis.artifact.resolvedOf(x).?;
    switch (try analysis.artifact.location(a, in)) {
        .source => |s| return .{ .base = .{ .source = .{ .cell = s.cell, .path = s.path } } },
        .output => |p| {
            const o = in.output().?;
            const tree = if (o.dir) try analysis.artifact.outputPath(a, o.owner, o.path) else null;
            // Produced by a dynamic step: bound to it in the analysis that declared it, or one of the step's own outputs.
            if (o.dynamic) |step| return .{ .base = .{ .dynamic = .{ .owner = o.owner.text, .step = step, .action = null, .path = p } }, .tree = tree };
            if (o.owner.dynamic) |step| return .{ .base = .{ .dynamic = .{ .owner = o.owner.text, .step = step, .action = o.action.?, .path = p } }, .tree = tree };
            return .{ .base = .{ .output = .{ .owner = o.owner.text, .action = o.action.?, .path = p } }, .tree = tree };
        },
    }
}

/// The paths below the project's root of the outputs `files`.
fn paths(a: Allocator, files: []const *const Artifact) Allocator.Error![]const []const u8 {
    const out = try a.alloc([]const u8, files.len);
    for (files, out) |f, *p| {
        const o = f.output().?;
        p.* = try analysis.artifact.outputPath(a, o.owner, o.path);
    }
    return out;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The value.

const kind: eval.value.HostKind = .{ .name = "AnalysisActions", .repr = writeActions, .attr = attr, .attr_names = attrNames };

fn writeActions(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const x: *const Actions = @ptrCast(@alignCast(ptr));
    return w.writeAll(x.shown);
}

const methods = [_]eval.value.Builtin{
    .{ .name = "artifact_tag", .call = artifactTag },
    .{ .name = "cas_artifact", .call = download.casArtifact },
    .{ .name = "copied_dir", .call = copy.copiedDir },
    .{ .name = "copy_dir", .call = copy.copyDir },
    .{ .name = "copy_file", .call = copy.copyFile },
    .{ .name = "declare_output", .call = declareOutput },
    .{ .name = "digest_config", .call = digestConfig },
    .{ .name = "download_file", .call = download.downloadFile },
    .{ .name = "npm_scripts", .call = npm.npmScripts },
    .{ .name = "npm_tree", .call = npm.npmTree },
    .{ .name = "npm_unpack", .call = npm.npmUnpack },
    .{ .name = "run", .call = run.run },
    .{ .name = "symlink_file", .call = copy.symlinkFile },
    .{ .name = "symlinked_dir", .call = copy.symlinkedDir },
    .{ .name = "write", .call = write.write },
    .{ .name = "write_json", .call = write.writeJson },
};

const method_names = blk: {
    var names: [methods.len][]const u8 = undefined;
    for (methods, &names) |m, *n| n.* = m.name;
    break :blk names;
};

fn attr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const x: *const Actions = @ptrCast(@alignCast(ptr));
    const more: []const eval.value.Builtin = if (x.extension) |e| e.methods else &.{};
    for ([_][]const eval.value.Builtin{ &methods, more }) |ms| for (ms) |*m| {
        if (!std.mem.eql(u8, m.name, name)) continue;
        const b = try ev.arena.create(eval.value.Bound);
        b.* = .{ .receiver = .{ .host = .{ .kind = &kind, .ptr = ptr } }, .method = m };
        return .{ .bound = b };
    };
    return null;
}

fn attrNames(ev: *Eval, ptr: *const anyopaque) Error![]const []const u8 {
    const x: *const Actions = @ptrCast(@alignCast(ptr));
    const e = x.extension orelse return &method_names;
    const names = try ev.arena.alloc([]const u8, method_names.len + e.methods.len);
    @memcpy(names[0..method_names.len], &method_names);
    for (e.methods, names[method_names.len..]) |m, *n| n.* = m.name;
    return names;
}

/// The `Actions` a method was called on.
pub fn self(v: ?Value) *Actions {
    return Actions.of(v.?);
}

fn declareOutput(ev: *Eval, this: ?Value, args: Args) Error!Value {
    return analysis.outputs.declareOutput(ev, self(this).outputs, args);
}

/// `ctx.actions.digest_config()`: the digest configuration of the engine's store (digest_config.zig).
fn digestConfig(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "digest_config", 0, 0);
    return digest_config.make(ev);
}

/// `ctx.actions.artifact_tag()`: a new tag, its owner the analysis's (and its dynamic step's, when it is one).
fn artifactTag(ev: *Eval, this: ?Value, args: Args) Error!Value {
    try args.count(ev, "artifact_tag", 0, 0);
    const x = self(this);
    const owner = if (x.outputs.under.len == 0) x.outputs.owner.text else try std.mem.concat(ev.arena, u8, &.{ x.outputs.owner.text, "/", x.outputs.under });
    defer x.tags += 1;
    return analysis.tag.make(ev.arena, owner, x.tags);
}
