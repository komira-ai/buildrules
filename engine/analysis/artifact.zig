//! Artifacts as Buck2 has them (app/buck2_build_api/src/interpreter/rule_defs/artifact: methods.rs, starlark_artifact.rs,
//! starlark_declared_artifact.rs and starlark_output_artifact.rs, and app/buck2_artifact/src/artifact/artifact_type.rs, at the commit
//! analysis.zig names): a file or directory an action reads or writes.
//!
//! An `Artifact` is one of:
//!
//! - a source artifact: a file or directory of a package, the value of an `attrs.source` attribute;
//! - a declared output: what `ctx.actions.declare_output(name)` gives (outputs.zig), a file or, with `dir = True`, a directory, which
//!   an action must produce. It is bound once the action that produces it is registered (`bindOutput`), and every output an analysis
//!   declared must be bound when its implementation returns (outputs.zig, `Outputs.finish`); a directory output carries the digest of
//!   its tree once it was produced (`Output.tree`, which the executor sets);
//! - a projected artifact: `a.project(path)`, the file or directory at `path` below the artifact `a`.
//!
//! `a.as_output()` gives an `OutputArtifact`: the declared output `a`, marked as what an action writes. It is taken only where an
//! action takes its outputs (`bindOutput`); where an action reads an artifact (`input`) it is refused.
//!
//! | attribute | value |
//! |---|---|
//! | `basename` | the last part of the path: of the projection when there is one, else of the declared name or the source's path |
//! | `extension` | of the basename, what follows its last `.` (not its first byte), with the `.`; `""` when there is none |
//! | `is_source` | whether it is a source artifact |
//! | `owner` | the `Label` of the target whose action produces it; None for a source artifact, an output not yet bound and an output of an anon target (engine/anon) |
//! | `short_path` | the path below the package or the owner's output directory: the source's path or the declared name, then the projection, without the parts hidden (a declared prefix, and the path an artifact had when it was projected with `hide_prefix = True`) |
//! | `as_output()` | the `OutputArtifact` of a declared output (an `Artifact` only) |
//! | `project(path, hide_prefix = False)` | the artifact at `path` below it (an `Artifact` only) |
//! | `as_input()` | the `Artifact` it was made from (an `OutputArtifact` only) |
//! | `with_associated_artifacts(artifacts)`, `without_associated_artifacts()` | the artifact carrying other artifacts, or none (below; an `Artifact` only) |
//!
//! Written as Buck2 writes them: `<source artifact pkg/a.c>` (the path below the cell); during its analysis a declared output as
//! `<build artifact out.txt declared at root//pkg/defs.bzl:3:11-40>`, its short path and where it was declared, with
//! ` bound to root//pkg:t (cfg)` once it is bound; once its analysis is done, as `<build artifact dir/out.txt bound to root//pkg:t
//! (cfg)>`, the declared path with its prefix; an `OutputArtifact` as `<output artifact for out.txt>`. Two artifacts are equal, and one
//! key, when they are the same file (one source path, or one output of one target) projected to the same path with the same parts
//! hidden; an `OutputArtifact` is equal only to another of the same output. A source artifact, and a declared output once its analysis
//! is done, are written to JSON as that text.
//!
//! The refusals, in Buck2's words:
//!
//! | case | message |
//! |---|---|
//! | `as_output()` of a source artifact | ``attempted to use source artifact <repr> as the output of an action. Source artifacts may not be outputs.`` |
//! | `as_output()` of an output another analysis declared | ``attempted to use artifact <repr> as the output of an action, but it was already used by another action in <owner>`` |
//! | an output read before it is bound | ``Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?`` then ``\n  Artifact: (<owner>)/<path>`` |
//! | an `OutputArtifact` read as an input | ``Cannot add an unfrozen output artifact to a command line. Output artifacts must be declared and bound to an action before they can be used in command lines (internal error)`` |
//! | one output bound to two actions | ``Attempted to bind an artifact which was already bound`` then ``\n  Artifact: `(<owner>)/<path>`, action: (target: `<owner>`, id: `<n>`)`` |
//! | a path with no last part (`basename`, `extension`) | ``Artifact has no file name: `<short path>` `` |
//!
//! **Dynamic steps.** An output may be bound to a dynamic step of its analysis in place of an action (`bindDynamic`; engine/dynamic:
//! `ctx.actions.dynamic_output` and `dynamic_output_new`, Buck2's binding of an output to a `DynamicLambdaResultsKey`): it is then bound,
//! as an output bound to an action is, and the step's own analysis binds it to one of its actions once the step runs. That analysis
//! declares its outputs under an `Owner` whose `dynamic` is the step's number (outputs.zig, `Outputs.initStep`). Binding an output bound
//! to a step to an action, to another step, or one bound to an action to a step, is refused as Buck2 refuses a second binding, the
//! step written `dynamic <n>` where an action's number is.
//!
//! An artifact may carry associated artifacts (Buck2's `AssociatedArtifacts`): the artifacts the action that produces it was given,
//! which the module of actions attaches (`withAssociated`) to what `ctx.actions.write(..., with_inputs = True)`, `copy_file` and
//! `copied_dir` return. A command line that reads the artifact reads them too (cmd_args.zig, `walk`), and a projection keeps them. They
//! are part of its identity, as Buck2's `ArtifactFingerprint` has them: an artifact that carries others equals, and hashes as, only one
//! that carries the same artifacts in the same order. Two methods change them:
//!
//! | method | gives |
//! |---|---|
//! | `with_associated_artifacts(artifacts)` | the artifact carrying what it carried, then each artifact of the list `artifacts`, each once; each is taken alone, without what it carries, and must be bound (an output not yet bound is refused as a command line refuses it); a list of other values is refused (``Type of parameter `artifacts` doesn't match, expected `list[Artifact]`, actual ...``); a promise artifact refuses it: ``Promise artifacts do not support associated artifacts`` |
//! | `without_associated_artifacts()` | the artifact carrying none |
//!
//! **Promise artifacts** (Buck2's `StarlarkPromiseArtifact` and `PromiseArtifact`, app/buck2_build_api/src/interpreter/rule_defs/
//! artifact/starlark_promise_artifact.rs and artifact_groups/promise.rs): an artifact an anon target will give (engine/anon,
//! `anon_target(...).artifact(name)`), whose base is a `Promise` until the analysis of that anon target fulfils it (`fulfil`). That
//! analysis runs inside the one that asked for it, once its implementation returned. It is an `Artifact` to every type that takes one,
//! a value of its own kind whose type is `Artifact` too (`promise_kind`; Buck2's `StarlarkPromiseArtifact` names `StarlarkArtifactView` as its type). An action may read it before it is fulfilled: its records are made once
//! the analysis is done, when it is (`expanded`, `location`). Two promise artifacts are equal when they promise one artifact (Buck2's
//! `PromiseArtifactId`, `Promise.id`): the same mapping of the same anon target. What one gives:
//!
//! | attribute | before it is fulfilled | once fulfilled |
//! |---|---|---|
//! | `short_path` | the path `ctx.actions.assert_short_path` promised, or refused | the artifact's |
//! | `basename`, `extension` | of that promised path, or refused | of the artifact |
//! | `is_source` | False | False |
//! | `owner` | refused | the artifact's |
//!
//! Written `<promise artifact declared at <where> with short_path `<path>` resolved to <artifact>>`, each of the last two parts when it
//! holds. The refusals, in Buck2's words:
//!
//! | case | message |
//! |---|---|
//! | `short_path`, `basename` or `extension` with no path promised | ``\`short_path\` was called on promise artifact (<repr>), but no short path was promised. To access the short path on an unresolved promise artifact, \`short_path\` arg needs to be passed into \`artifact_promise()\` `` |
//! | `basename` or `extension` of a promised path with no last part | ``The promise artifact (<repr>) short_path has no file name`` |
//! | `owner` before it is fulfilled | ``cannot access owner on unresolved promise artifact (<repr>)`` |
//! | `as_output()`, or one given as an action's output | ``attempted to use promise artifact <repr> as the output of an action, but only declared artifacts can be used as an output`` |
//! | `project(...)` | ``promise artifact (<repr>) cannot be projected`` |
//! | a command line rendered while it is not fulfilled | ``tried to expand unresolved promise artifact `<repr>` to command line args, this should only happen after starlark objects are frozen and promises are resolved`` |
//!
//! The analysis that made promise artifacts, and an anon target given one, check the artifact each promise was fulfilled with against
//! what they asserted (`check`), refusing, in Buck2's order:
//!
//! 1. for the analysis that made it only, an artifact that is not an output: ``Artifact promise resolved to a source artifact, this
//!    isn't allowed: an artifact promise must resolve to a build artifact``;
//! 2. an output whose `has_content_based_path` is not what was asserted: ``Artifact promise resolved to artifact that uses content
//!    based paths. Call `actions.assert_has_content_based_path` on the promised artifact to assert that.`` or ``Artifact promise
//!    resolved to artifact that does not use content based paths. Remove the `actions.assert_has_content_based_path` on the promised
//!    artifact.``, each then ``\n  Promise ID: <id>\n  Artifact: <artifact>``;
//! 3. a short path other than the one asserted: ``assert_short_path() was called with `short_path = <path>`, but it did not match the
//!    artifact's actual short path: `<short path>` ``.
//!
//! A promise keeps the artifact without its associated artifacts (Buck2's `get_bound_artifact`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const labels = @import("labels");
const label = @import("label.zig");
const rule = @import("rule");
const out_path = @import("out_path.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// The digest of a directory output's tree: the SHA-256 the store names its folder record by.
pub const Digest = [32]u8;

/// The analysis that declares outputs: its target and whether it is done.
pub const Owner = struct {
    /// The configured target, without a sub-target.
    label: labels.ConfiguredLabel,
    /// Its text (`root//pkg:t (cfg)`, and ` (exec)` for a toolchain), Buck2's `BaseDeferredKey` display.
    text: []const u8,
    /// Its implementation returned and every output it declared is bound: its artifacts are those of a finished analysis (Buck2's
    /// frozen `StarlarkArtifact`).
    done: bool = false,
    /// Null for the analysis of the target; the number of the dynamic step whose analysis this is (engine/dynamic), whose actions are
    /// numbered from 0 among the step's.
    dynamic: ?u32 = null,
    /// The analysis of an anon target (engine/anon): the 16 hexadecimal digits of its digest, which name its output directory in place of
    /// a configuration's hash (`outputPath`); null for a configured target's.
    anon: ?[]const u8 = null,
};

/// The path below the project's root of the output `path` (its declared name) of `owner` (out_path.zig, `output`): for an anon
/// target's, with the digits of its digest in place of its configuration's hash (docs/output-paths.md).
pub fn outputPath(a: Allocator, owner: *const Owner, path: []const u8) Allocator.Error![]const u8 {
    const digits = owner.anon orelse return out_path.output(a, owner.label, path);
    return out_path.output(a, .{ .label = owner.label.label, .cfg = .{ .name = "anon", .hash = digits } }, path);
}

/// A file or directory of a package.
pub const Source = struct {
    package: labels.CellPath,
    /// Below the package; empty for the package's own directory.
    path: []const u8,
};

/// An output an analysis declared.
pub const Output = struct {
    owner: *const Owner,
    /// The declared name with its prefix: the path below the owner's output directory (out_path.zig, `output`).
    path: []const u8,
    /// The parts of `path` its `short_path` leaves out: its prefix.
    hidden: usize,
    /// Declared with `dir = True`, or by an action that makes a directory.
    dir: bool,
    /// Declared by an action that writes a file (`ctx.actions.write("name", ...)`): Buck2's `OutputType::File`. Neither this nor `dir`:
    /// a file or a directory (`declare_output`, `copy_file`).
    file: bool = false,
    /// What `has_content_based_path` said (Buck2's default, True, when not given); the path does not depend on it.
    content_based: bool,
    /// Where `declare_output` was called (out_path.zig, `callSite`).
    declared_at: []const u8,
    /// The action that produces it, once bound: its index among the actions of the owner's analysis.
    action: ?u32 = null,
    /// The dynamic step of the owner's target that produces it, once bound to one (`bindDynamic`): the step's number.
    dynamic: ?u32 = null,
    /// A directory output's tree, once the action that produces it ran; the executor sets it.
    tree: ?Digest = null,

    /// Whether an action or a dynamic step produces it.
    pub fn bound(o: *const Output) bool {
        return o.action != null or o.dynamic != null;
    }
};

/// What an artifact is a path below.
pub const Base = union(enum) {
    source: *const Source,
    output: *Output,
    /// A promise artifact (see the file comment): what one value of it promises.
    promise: *const Promised,
};

/// An artifact an anon target will give, which the analysis that asked for it resolves (Buck2's `PromiseArtifact`): one for each
/// `anon_target` call and mapping, shared by every value made from it.
pub const Promise = struct {
    /// Buck2's `PromiseArtifactId`: the anon target and the mapping's index, `<anon target>#<n>`. Two promises with one id promise one
    /// artifact.
    id: []const u8,
    /// The artifact, once resolved: an output, without associated artifacts.
    resolved: ?*const Artifact = null,
};

/// One value of a promise artifact: the promise, where the value was made, and what it asserts.
pub const Promised = struct {
    promise: *Promise,
    /// Where it was made (out_path.zig, `callSite`); null for the value an anon target is given for one (Buck2 gives it no place).
    declared_at: ?[]const u8,
    /// The short path `ctx.actions.assert_short_path` promised, or null.
    short_path: ?[]const u8 = null,
    /// Whether `ctx.actions.assert_has_content_based_path` asserted the artifact has a content-based path.
    content_based: bool = false,
};

/// An artifact: its base, projected to a path below it.
pub const Artifact = struct {
    base: Base,
    /// Below the base; empty when the artifact is not projected.
    projected: []const u8,
    /// The parts of the base's path and the projection that `short_path` leaves out.
    hidden: usize,
    /// The base's path (below the package, or the declared name) and the projection, without the hidden parts.
    short: []const u8,
    /// The source's path below its cell, or the declared name, and the projection.
    full: []const u8,
    /// Its identity as a dict key: two artifacts with one key are equal.
    key: []const u8,
    /// What a command line that reads it reads too, each once.
    associated: []const *const Artifact = &.{},
    /// What tells it from every other artifact as a dict key and in `==` when it carries associated artifacts: its `key` and the key of
    /// each of them, in order (Buck2's `ArtifactFingerprint`); empty when it carries none, when its `key` is that.
    ident: []const u8 = "",

    pub fn toValue(x: *const Artifact) Value {
        return .{ .host = .{ .kind = if (x.base == .promise) &promise_kind else &kind, .ptr = x } };
    }

    /// The artifact `v` is, a promise artifact too, or null.
    pub fn fromValue(v: Value) ?*const Artifact {
        if (v != .host or (v.host.kind != &kind and v.host.kind != &promise_kind)) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// The declared output it is below, or null for a source artifact and a promise artifact.
    pub fn output(x: *const Artifact) ?*Output {
        return switch (x.base) {
            .source, .promise => null,
            .output => |o| o,
        };
    }
};

/// The promise artifact value `x` is (see the file comment), made in `a`.
pub fn promiseValue(a: Allocator, x: Promised) Allocator.Error!Value {
    const y = try a.create(Promised);
    y.* = x;
    return (try make(a, .{ .promise = y }, "", 0)).toValue();
}

/// The artifact `x` stands for: `x`, or the artifact a resolved promise artifact resolved to.
pub fn resolvedOf(x: *const Artifact) ?*const Artifact {
    return switch (x.base) {
        .promise => |p| p.promise.resolved,
        else => x,
    };
}

/// The artifact a command line writes for `x` (`resolvedOf`); a promise artifact not resolved yet is refused with Buck2's words.
pub fn expanded(ev: *Eval, x: *const Artifact) Error!*const Artifact {
    return resolvedOf(x) orelse ev.fail("tried to expand unresolved promise artifact `{}` to command line args, this should only happen after starlark objects are frozen and promises are resolved", &.{.{ .v = x.toValue() }});
}

/// The result of `as_output()`: the declared output an action writes.
pub const OutputArtifact = struct {
    artifact: *const Artifact,
    key: []const u8,

    pub fn toValue(x: *const OutputArtifact) Value {
        return .{ .host = .{ .kind = &output_kind, .ptr = x } };
    }

    /// The output artifact `v` is, or null.
    pub fn fromValue(v: Value) ?*const OutputArtifact {
        if (v != .host or v.host.kind != &output_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

/// The source artifact of the file or directory `s` of an `attrs.source` value.
pub fn source(a: Allocator, s: attrs.node_value.SourceFile) Allocator.Error!Value {
    const src = try a.create(Source);
    src.* = .{ .package = s.package, .path = s.path };
    return (try make(a, .{ .source = src }, "", 0)).toValue();
}

/// The artifact of the declared output `o`, not projected.
pub fn declared(a: Allocator, o: *Output) Allocator.Error!Value {
    return (try make(a, .{ .output = o }, "", o.hidden)).toValue();
}

/// The artifact `x` carrying `associated` (each once) in place of its own associated artifacts.
pub fn withAssociated(a: Allocator, x: *const Artifact, associated: []const *const Artifact) Allocator.Error!*const Artifact {
    const y = try a.create(Artifact);
    y.* = x.*;
    y.associated = associated;
    y.ident = "";
    if (associated.len != 0) {
        var n = x.key.len;
        for (associated) |z| n += 1 + z.key.len;
        const all = try a.alloc(u8, n);
        var at = x.key.len;
        @memcpy(all[0..at], x.key);
        for (associated) |z| {
            all[at] = 1;
            @memcpy(all[at + 1 ..][0..z.key.len], z.key);
            at += 1 + z.key.len;
        }
        y.ident = all;
    }
    return y;
}

/// What an artifact is as a dict key and in `==`: `ident` when it carries associated artifacts, else `key`.
fn identity(x: *const Artifact) []const u8 {
    return if (x.ident.len == 0) x.key else x.ident;
}

/// The artifact at `projected` below `base`, with `hidden` parts hidden.
fn make(a: Allocator, base: Base, projected: []const u8, hidden: usize) Allocator.Error!*const Artifact {
    // The base's path below the package or the output directory, its path below the cell (a source's) or the declared name, and what
    // tells it from every other base.
    var base_path: []const u8 = undefined;
    var below_cell: []const u8 = undefined;
    var id: []const u8 = undefined;
    switch (base) {
        .source => |s| {
            base_path = s.path;
            below_cell = try out_path.join(a, s.package.path, s.path);
            id = try std.mem.concat(a, u8, &.{ "s", s.package.cell, "//", s.package.path, "\x00", s.path });
        },
        .output => |o| {
            base_path = o.path;
            below_cell = o.path;
            id = try std.mem.concat(a, u8, &.{ "o", o.owner.text, "\x00", o.path });
        },
        // Never projected (`project` refuses one): its paths are the promised short path, its identity the promise's.
        .promise => |p| {
            base_path = p.short_path orelse "";
            below_cell = base_path;
            id = try std.mem.concat(a, u8, &.{ "p", p.promise.id });
        },
    }
    const x = try a.create(Artifact);
    x.* = .{
        .base = base,
        .projected = projected,
        .hidden = hidden,
        .short = out_path.dropParts(try out_path.join(a, base_path, projected), hidden),
        .full = try out_path.join(a, below_cell, projected),
        .key = try std.fmt.allocPrint(a, "A{s}\x00{s}\x00{d}", .{ id, projected, hidden }),
    };
    return x;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The values.

pub const kind: eval.value.HostKind = .{
    .name = "Artifact",
    .repr = writeArtifact,
    .attr = artifactAttr,
    .attr_names = artifactAttrNames,
    .equals = artifactEquals,
    .key = artifactKey,
    .json = artifactJson,
};

/// The kind of a promise artifact: an `Artifact` with a `Promised` base (see the file comment). `type(x)` is `Artifact`, as Buck2 has it.
pub const promise_kind: eval.value.HostKind = .{
    .name = "Artifact",
    .repr = writeArtifact,
    .attr = artifactAttr,
    .attr_names = artifactAttrNames,
    .equals = artifactEquals,
    .key = artifactKey,
    .json = artifactJson,
};

pub const output_kind: eval.value.HostKind = .{
    .name = "OutputArtifact",
    .repr = writeOutput,
    .attr = outputAttr,
    .attr_names = outputAttrNames,
    .equals = outputEquals,
    .key = outputKey,
};

fn artifactOf(ptr: *const anyopaque) *const Artifact {
    return @ptrCast(@alignCast(ptr));
}

fn outputOf(ptr: *const anyopaque) *const OutputArtifact {
    return @ptrCast(@alignCast(ptr));
}

/// Buck2's display of an artifact (see the file comment).
fn writeArtifact(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const x = artifactOf(ptr);
    const o = switch (x.base) {
        .source => return w.print("<source artifact {s}>", .{x.full}),
        .output => |o| o,
        .promise => |p| {
            try w.writeAll("<promise artifact");
            if (p.declared_at) |at| try w.print(" declared at {s}", .{at});
            if (p.short_path) |s| try w.print(" with short_path `{s}`", .{s});
            if (p.promise.resolved) |r| {
                try w.writeAll(" resolved to ");
                try writeArtifact(r, w, depth);
            }
            return w.writeAll(">");
        },
    };
    // A finished analysis bound every output it declared (outputs.zig, `finish`).
    if (o.owner.done) return w.print("<build artifact {s} bound to {s}>", .{ x.full, o.owner.text });
    try w.print("<build artifact {s} declared at {s}", .{ x.short, o.declared_at });
    if (o.bound()) try w.print(" bound to {s}", .{o.owner.text});
    return w.writeAll(">");
}

fn writeOutput(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.print("<output artifact for {s}>", .{outputOf(ptr).artifact.short});
}

fn artifactKey(ptr: *const anyopaque) []const u8 {
    return identity(artifactOf(ptr));
}

fn outputKey(ptr: *const anyopaque) []const u8 {
    return outputOf(ptr).key;
}

/// The key of `v` when it is an artifact or an output artifact.
fn keyOf(v: Value) ?[]const u8 {
    if (Artifact.fromValue(v)) |x| return x.key;
    if (OutputArtifact.fromValue(v)) |x| return x.key;
    return null;
}

// The keys of the two kinds start with different letters (`A`, `O`): an artifact is never equal to an output artifact.

fn artifactEquals(_: *Eval, ptr: *const anyopaque, other: Value) Error!bool {
    const y = Artifact.fromValue(other) orelse return false;
    return std.mem.eql(u8, identity(artifactOf(ptr)), identity(y));
}

fn outputEquals(_: *Eval, ptr: *const anyopaque, other: Value) Error!bool {
    return std.mem.eql(u8, outputOf(ptr).key, keyOf(other) orelse return false);
}

fn artifactJson(ev: *Eval, ptr: *const anyopaque) Error!Value {
    const x = artifactOf(ptr);
    // Buck2's `StarlarkPromiseArtifact` is `NoSerialize`.
    if (x.base == .promise) return ev.fail("Operation `serde::serialize` not supported on type `Artifact`", &.{});
    if (x.output()) |o| {
        if (!o.owner.done) return ev.fail("Operation `serde::serialize` not supported on type `Artifact`", &.{});
    }
    return .{ .string = try eval.value.toRepr(ev, x.toValue()) };
}

const b_as_output: eval.value.Builtin = .{ .name = "as_output", .call = asOutput };
const b_project: eval.value.Builtin = .{ .name = "project", .call = project };
const b_as_input: eval.value.Builtin = .{ .name = "as_input", .call = asInput };
const b_with_associated: eval.value.Builtin = .{ .name = "with_associated_artifacts", .call = withAssociatedArtifacts };
const b_without_associated: eval.value.Builtin = .{ .name = "without_associated_artifacts", .call = withoutAssociatedArtifacts };

fn artifactAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const x = artifactOf(ptr);
    if (std.mem.eql(u8, name, "as_output")) return try bound(ev, x.toValue(), &b_as_output);
    if (std.mem.eql(u8, name, "project")) return try bound(ev, x.toValue(), &b_project);
    if (std.mem.eql(u8, name, "with_associated_artifacts")) return try bound(ev, x.toValue(), &b_with_associated);
    if (std.mem.eql(u8, name, "without_associated_artifacts")) return try bound(ev, x.toValue(), &b_without_associated);
    return common(ev, x, name);
}

fn artifactAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "as_output", "basename", "extension", "is_source", "owner", "project", "short_path", "with_associated_artifacts", "without_associated_artifacts" };
}

fn outputAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const x = outputOf(ptr);
    if (std.mem.eql(u8, name, "as_input")) return try bound(ev, x.toValue(), &b_as_input);
    return common(ev, x.artifact, name);
}

fn outputAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "as_input", "basename", "extension", "is_source", "owner", "short_path" };
}

/// The attributes an artifact and an output artifact share, of the artifact `x`.
fn common(ev: *Eval, x: *const Artifact, name: []const u8) Error!?Value {
    if (x.base == .promise) return promiseAttr(ev, x, x.base.promise, name);
    if (std.mem.eql(u8, name, "basename")) return .{ .string = try basename(ev, x) };
    if (std.mem.eql(u8, name, "extension")) {
        const ext = out_path.extension(try basename(ev, x)) orelse return .{ .string = "" };
        return .{ .string = try std.mem.concat(ev.arena, u8, &.{ ".", ext }) };
    }
    if (std.mem.eql(u8, name, "is_source")) return .{ .bool = x.base == .source };
    if (std.mem.eql(u8, name, "short_path")) return .{ .string = x.short };
    if (!std.mem.eql(u8, name, "owner")) return null;
    const o = x.output() orelse return .none;
    // Buck2 gives no owner to an anon target's artifact (`BaseDeferredKey::AnonTarget`).
    if (!o.bound() or o.owner.anon != null) return .none;
    return try label.make(ev.arena, .providers, o.owner.label);
}

/// The attribute `name` of the promise artifact `x` (see the file comment): the resolved artifact's once resolved; before, of the short
/// path it promised.
fn promiseAttr(ev: *Eval, x: *const Artifact, p: *const Promised, name: []const u8) Error!?Value {
    if (std.mem.eql(u8, name, "is_source")) return .{ .bool = false };
    const known = for ([_][]const u8{ "basename", "extension", "short_path", "owner" }) |n| {
        if (std.mem.eql(u8, n, name)) break true;
    } else false;
    if (!known) return null;
    if (p.promise.resolved) |r| return common(ev, r, name);
    if (std.mem.eql(u8, name, "owner")) return ev.fail("cannot access owner on unresolved promise artifact ({})", &.{.{ .v = x.toValue() }});
    const short = p.short_path orelse {
        return ev.fail("`short_path` was called on promise artifact ({}), but no short path was promised. To access the short path on an unresolved promise artifact, `short_path` arg needs to be passed into `artifact_promise()`", &.{.{ .v = x.toValue() }});
    };
    if (std.mem.eql(u8, name, "short_path")) return .{ .string = short };
    const file = out_path.fileName(short) orelse return ev.fail("The promise artifact ({}) short_path has no file name", &.{.{ .v = x.toValue() }});
    if (std.mem.eql(u8, name, "basename")) return .{ .string = file };
    const ext = out_path.extension(file) orelse return .{ .string = "" };
    return .{ .string = try std.mem.concat(ev.arena, u8, &.{ ".", ext }) };
}

/// The last part of the projection, or else of the base's path (Buck2's `ArtifactPath::with_filename`).
fn basename(ev: *Eval, x: *const Artifact) Error![]const u8 {
    const p = if (x.projected.len != 0) x.projected else switch (x.base) {
        .source => |s| s.path,
        // Not projected, an output's `full` is its declared name and a promise artifact's its promised short path (`make`).
        else => x.full,
    };
    return out_path.fileName(p) orelse ev.fail("Artifact has no file name: `{}`", &.{.{ .s = x.short }});
}

fn bound(ev: *Eval, receiver: Value, method: *const eval.value.Builtin) Error!Value {
    const b = try ev.arena.create(eval.value.Bound);
    b.* = .{ .receiver = receiver, .method = method };
    return .{ .bound = b };
}

fn asOutput(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "as_output", 0, 0);
    const x = Artifact.fromValue(self.?).?;
    try outputCheck(ev, x);
    return (try outputArtifact(ev.arena, x)).toValue();
}

/// The `OutputArtifact` of the declared output `x` (`as_output()`, which checks `x` first), made in `a`.
pub fn outputArtifact(a: Allocator, x: *const Artifact) Allocator.Error!*const OutputArtifact {
    const out = try a.create(OutputArtifact);
    out.* = .{ .artifact = x, .key = try std.mem.concat(a, u8, &.{ "O", x.key[1..] }) };
    return out;
}

/// Refuses `x` as the output of an action: a promise artifact, a source artifact, or an output of an analysis that is done (a
/// dependency's: the analysis that runs is the only one not done).
pub fn outputCheck(ev: *Eval, x: *const Artifact) Error!void {
    if (x.base == .promise) {
        return ev.fail("attempted to use promise artifact {} as the output of an action, but only declared artifacts can be used as an output", &.{.{ .v = x.toValue() }});
    }
    const o = x.output() orelse return ev.fail("attempted to use source artifact {} as the output of an action. Source artifacts may not be outputs.", &.{.{ .v = x.toValue() }});
    if (o.owner.done) {
        return ev.fail("attempted to use artifact {} as the output of an action, but it was already used by another action in {}", &.{ .{ .v = x.toValue() }, .{ .s = o.owner.text } });
    }
}

fn project(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const params = [_]eval.args.Param{
        .{ .name = "path", .required = true, .positional_only = true },
        .{ .name = "hide_prefix", .named_only = true },
    };
    var given: [params.len]?Value = undefined;
    try eval.args.bind(ev, "project", args, &params, &given);
    const p = given[0].?;
    if (p != .string) return eval.args.wrongType(ev, "project", "path", p, "str");
    const hide = given[1] orelse Value{ .bool = false };
    if (hide != .bool) return eval.args.wrongType(ev, "project", "hide_prefix", hide, "bool");
    try out_path.check(ev, p.string);
    const x = Artifact.fromValue(self.?).?;
    if (x.base == .promise) return ev.fail("promise artifact ({}) cannot be projected", &.{.{ .v = x.toValue() }});
    if (p.string.len == 0) return x.toValue();
    // Buck2's `project`: with `hide_prefix`, the parts of the artifact's short path are hidden too.
    const hidden = x.hidden + if (hide.bool) out_path.parts(x.short) else 0;
    const y = try make(ev.arena, x.base, try out_path.join(ev.arena, x.projected, p.string), hidden);
    return (try withAssociated(ev.arena, y, x.associated)).toValue();
}

/// `a.with_associated_artifacts(artifacts)` (Buck2's `StarlarkArtifactLike::with_associated_artifacts`): the artifact `a` carrying what it
/// carried and each artifact of the list `artifacts`, each once, in that order. Each is taken as the artifact alone, without what it
/// carries (Buck2's `get_artifact_group`), and must be bound. A promise artifact takes none.
fn withAssociatedArtifacts(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var given: [1]?Value = undefined;
    try eval.args.bind(ev, "with_associated_artifacts", args, &.{.{ .name = "artifacts", .required = true }}, &given);
    const v = given[0].?;
    const wrong = "list[Artifact]";
    if (v != .list) return rule.spec.paramType(ev, "artifacts", wrong, v);
    for (v.list.items.items) |e| {
        if (Artifact.fromValue(e) == null) return rule.spec.paramType(ev, "artifacts", wrong, v);
    }
    const x = Artifact.fromValue(self.?).?;
    if (x.base == .promise) return ev.fail("Promise artifacts do not support associated artifacts", &.{});
    var all: std.ArrayList(*const Artifact) = .empty;
    try all.appendSlice(ev.arena, x.associated);
    for (v.list.items.items) |e| {
        const y = (try input(ev, e)).?;
        const alone = if (y.associated.len == 0) y else try withAssociated(ev.arena, y, &.{});
        const seen = for (all.items) |z| {
            if (std.mem.eql(u8, z.key, alone.key)) break true;
        } else false;
        if (!seen) try all.append(ev.arena, alone);
    }
    return (try withAssociated(ev.arena, x, all.items)).toValue();
}

/// `a.without_associated_artifacts()`: the artifact `a` carrying none.
fn withoutAssociatedArtifacts(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "without_associated_artifacts", 0, 0);
    const x = Artifact.fromValue(self.?).?;
    if (x.associated.len == 0) return x.toValue();
    return (try withAssociated(ev.arena, x, &.{})).toValue();
}

fn asInput(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "as_input", 0, 0);
    return OutputArtifact.fromValue(self.?).?.artifact.toValue();
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What the actions of an analysis read and write.

/// The artifact an action reads, when `v` is one: a source artifact, or a declared output that is bound. A declared output not bound
/// yet, and an `OutputArtifact`, are refused with Buck2's words; null when `v` is no artifact.
pub fn input(ev: *Eval, v: Value) Error!?*const Artifact {
    if (OutputArtifact.fromValue(v) != null) {
        return ev.fail("Cannot add an unfrozen output artifact to a command line. Output artifacts must be declared and bound to an action before they can be used in command lines (internal error)", &.{});
    }
    const x = Artifact.fromValue(v) orelse return null;
    const o = x.output() orelse return x;
    if (!o.bound()) {
        return ev.fail("Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: ({})/{}", &.{ .{ .s = o.owner.text }, .{ .s = o.path } });
    }
    return x;
}

/// Binds the output `v` (an `OutputArtifact`, or the `Artifact` of a declared output) of the analysis that runs to its action number
/// `action`, and gives its artifact; null when `v` is neither. A source artifact, an output of a finished analysis and an output
/// already bound to another action or to a dynamic step are refused with Buck2's words; binding one again to the same action is no
/// change (Buck2: the projections of one output in one command line).
pub fn bindOutput(ev: *Eval, v: Value, action: u32) Error!?*const Artifact {
    const x = if (OutputArtifact.fromValue(v)) |o| o.artifact else Artifact.fromValue(v) orelse return null;
    try outputCheck(ev, x);
    const o = x.output().?;
    if (o.dynamic != null or (o.action != null and o.action.? != action)) return alreadyBound(ev, o);
    o.action = action;
    return x;
}

/// Binds the output `x` of the analysis that runs to its target's dynamic step number `step` (engine/dynamic), and gives it. Refused as
/// `bindOutput` refuses: a source artifact, an output of a finished analysis, an output bound to an action or to another step; binding
/// it again to the same step is no change.
pub fn bindDynamic(ev: *Eval, x: *const Artifact, step: u32) Error!*const Artifact {
    try outputCheck(ev, x);
    const o = x.output().?;
    if (o.action != null or (o.dynamic != null and o.dynamic.? != step)) return alreadyBound(ev, o);
    o.dynamic = step;
    return x;
}

/// Buck2's refusal of a second binding of the output `o`, which names what it is bound to: an action by its number, a dynamic step as
/// `dynamic <n>`.
fn alreadyBound(ev: *Eval, o: *const Output) Error {
    const id = if (o.action) |n| try std.fmt.allocPrint(ev.arena, "{d}", .{n}) else try std.fmt.allocPrint(ev.arena, "dynamic {d}", .{o.dynamic.?});
    return ev.fail("Attempted to bind an artifact which was already bound\n  Artifact: `({})/{}`, action: (target: `{}`, id: `{}`)", &.{ .{ .s = o.owner.text }, .{ .s = o.path }, .{ .s = o.owner.text }, .{ .s = id } });
}

/// Where the artifact `x` is: a source artifact's path below its cell (`cell//path`), or the path of an output below the project's
/// root (out_path.zig, `output`), which names the owner and the declared name only.
pub const Location = union(enum) {
    source: labels.CellPath,
    output: []const u8,
};

/// The location of `x`; of a promise artifact, the location of the artifact it resolved to, which it has: an action's record is made
/// once the analysis that made the promise resolved it.
pub fn location(a: Allocator, x: *const Artifact) Allocator.Error!Location {
    return switch (x.base) {
        .source => |s| .{ .source = .{ .cell = s.package.cell, .path = x.full } },
        .output => |o| .{ .output = try outputPath(a, o.owner, x.full) },
        .promise => |p| location(a, p.promise.resolved.?),
    };
}

/// Fulfils the promise `p` with the artifact `to` (Buck2's `get_fulfilled_promise_artifacts`, in the analysis of the anon target that
/// promised it): `p` keeps `to` without its associated artifacts. `to` is checked where the promise is read (`check`).
pub fn fulfil(a: Allocator, p: *Promise, to: *const Artifact) Allocator.Error!void {
    p.resolved = if (to.associated.len == 0) to else try withAssociated(a, to, &.{});
}

/// Checks the artifact the promise `p` was fulfilled with against what an analysis asserted of it (Buck2's `PromiseArtifact::resolve`
/// and the resolution of a promise artifact given to an anon target): `short_path` the short path asserted, `content_based` whether a
/// content-based path was. Refused, in Buck2's order (see the file comment), when `maker` and it is no output (the analysis that made
/// the promise artifact; an anon target given one does not ask), when whether its path is content-based is not what was asserted, and
/// when its short path is not `short_path`.
pub fn check(ev: *Eval, p: *const Promise, short_path: ?[]const u8, content_based: bool, maker: bool) Error!void {
    const to = p.resolved.?;
    const uses = if (to.output()) |o| o.content_based else false;
    if (maker and to.base != .output) {
        return ev.fail("Artifact promise resolved to a source artifact, this isn't allowed: an artifact promise must resolve to a build artifact", &.{});
    }
    if (uses and !content_based) {
        return ev.fail("Artifact promise resolved to artifact that uses content based paths. Call `actions.assert_has_content_based_path` on the promised artifact to assert that.\n  Promise ID: {}\n  Artifact: {}", &.{ .{ .s = p.id }, .{ .v = to.toValue() } });
    }
    if (!uses and content_based) {
        return ev.fail("Artifact promise resolved to artifact that does not use content based paths. Remove the `actions.assert_has_content_based_path` on the promised artifact.\n  Promise ID: {}\n  Artifact: {}", &.{ .{ .s = p.id }, .{ .v = to.toValue() } });
    }
    if (short_path) |want| if (!std.mem.eql(u8, want, to.short)) {
        return ev.fail("assert_short_path() was called with `short_path = {}`, but it did not match the artifact's actual short path: `{}`", &.{ .{ .s = want }, .{ .s = to.short } });
    };
}
