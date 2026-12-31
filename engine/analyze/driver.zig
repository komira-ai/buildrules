//! `analyze`: the analysis of one configured target, as the job that builds it runs it. It runs the implementation of the target's rule
//! only: the providers of each dependency are read from `DepProviders` (the job binds it to the store, a test to a table), never made by
//! running the dependency's rule.
//!
//! In order:
//!
//! 1. The stored providers of each dependency of the target (engine/config's `Node.deps`, each once) are read from `DepProviders`,
//!    before any of its code runs. A dependency with none fails the analysis, naming it (`Kind.missing_dep`). The analysis then reads
//!    these and nothing else: a label that is not a dependency of the target has no providers (`Read`).
//! 2. A forward node (a target its rule's incoming transition moved to another configuration) runs no implementation: its providers
//!    are those of the target it stands for, as Buck2's forward node has them.
//! 3. Otherwise the implementation runs in the session that evaluated the target's package (engine/analysis's `run`) with a `ctx.actions`
//!    that has the target's execution groups (engine/config's `Node.groups`, engine/actions's `Groups`), engine/actions's methods,
//!    engine/tset's `tset`, engine/dynamic's `dynamic_output` and `dynamic_output_new`, and engine/anon's `anon_target` and `anon_targets`
//!    (each anon target it asks for, from its implementation or from a dynamic step, analysed in the same run, once for each key, its
//!    records after the target's own), under the limits of `Inputs.limits` (limits.zig), which hold for that run alone: the session's own
//!    limits and counters are as they were once it returns.
//!
//! The result (`Result`): the providers the implementation returned, frozen; the record of each action it registered, in order, then
//! those of each anon target it analysed (`Result.anon` says which are whose); each
//! dynamic step it registered, which the job runs once what the step reads is built (engine/dynamic's `step`); and the validity set
//! (validity.zig). Its bytes (`Result.bytes`) are the same for every analysis of one target over the same inputs.
//!
//! A failure (`Failure`) has its kind and a message that names the target, its rule and the implementation's file and line (its `def`),
//! and, for an error of the code, the file and line of the code that failed:
//!
//! | kind | message |
//! |---|---|
//! | `missing_dep` | ``<target>: the stored providers of its dependency `<dependency>` are missing`` |
//! | `starlark` | ``<target>: rule `<rule>`, implementation `<name>` at <file>:<line>, failed at <file>:<line>: <error>`` (no `at <file>:<line>` when the error has no place) |
//! | `step_limit` | ``<target>: rule `<rule>`, implementation `<name>` at <file>:<line>, was stopped at the step cap --analysis-max-steps (<n>)`` |
//! | `memory_limit` | ``<target>: rule `<rule>`, implementation `<name>` at <file>:<line>, was stopped at the memory cap --analysis-max-bytes (<n> bytes)`` |
//!
//! An implementation that is not a function made by `def` or `lambda` (a builtin) is written ``rule `<rule>` of <file>``, the file
//! of its rule.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const config = @import("config");
const rule = @import("rule");
const analysis = @import("analysis");
const actions = @import("actions");
const tset = @import("tset");
const dynamic = @import("dynamic");
const anon = @import("anon");
const limits = @import("limits.zig");
const validity = @import("validity.zig");
const Limits = limits.Limits;
const Session = eval.module.Session;

/// The providers of a dependency as a store keeps them.
pub const Stored = struct {
    collection: *const analysis.Collection,
    /// The digest of the record they were read from (a toolchain's is in the validity set).
    digest: [32]u8,
};

/// Where an analysis reads the providers of its dependencies.
pub const DepProviders = struct {
    ctx: *anyopaque,
    /// The stored providers of the target `l` (its execution configuration too, for a toolchain), or null when there are none.
    get: *const fn (ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?Stored,
};

/// What one analysis reads.
pub const Inputs = struct {
    /// The target, configured with its dependencies and its execution platform by engine/config, from the package its session
    /// evaluated.
    node: *const config.configured.Node,
    deps: DepProviders,
    /// Where artifacts are, for the records of its actions.
    actions: actions.Options,
    limits: Limits = .{},
    /// What evaluates the queries of the target (its `attrs.query` values and query macros), engine/analysis's `Inputs.queries`; null:
    /// a target that holds one is refused.
    queries: ?analysis.context.Queries = null,
};

pub const Result = struct {
    label: labels.ConfiguredLabel,
    /// The name of its execution platform, or null when it needs none.
    execution: ?[]const u8,
    providers: *const analysis.Collection,
    actions: []const actions.record.Record,
    pending: []const *dynamic.Pending,
    /// Each anon target the analysis analysed, in the order its analysis ended: the records of each follow the target's own in
    /// `actions`, in this order (engine/anon's `Registry.finishHook`).
    anon: []const *anon.Entry = &.{},
    validity: validity.Validity,

    /// The result as bytes, a line for each part: `target`, `execution`, `providers` (their repr), `action` (each record's canonical
    /// bytes, engine/actions's record.zig, in hexadecimal), `dynamic` (each step: its number, its function's file and name, the paths it
    /// reads, the steps it waits for, the paths it binds, what its function captures), and the validity set: `file` (the call, its path,
    /// what it saw), `module`, `toolchain` (the label and its digest in hexadecimal) and `config`. The same analysis gives the same bytes.
    pub fn bytes(r: *const Result, a: Allocator) (actions.record.EncodeError || Writer.Error)![]const u8 {
        var out: Writer.Allocating = .init(a);
        try r.write(a, &out.writer);
        return out.written();
    }

    /// Writes the bytes of the result (`bytes`) to `w`, allocating the texts it writes from `a`.
    pub fn write(r: *const Result, a: Allocator, w: *Writer) (actions.record.EncodeError || Writer.Error)!void {
        try w.print("target {s}\nexecution {s}\nproviders ", .{ try r.label.text(a), r.execution orelse "-" });
        try eval.value.writeRepr(w, r.providers.toValue(), 0);
        for (r.actions) |x| {
            try w.writeAll("\naction ");
            for (try actions.record.encode(a, x)) |b| try w.print("{x:0>2}", .{b});
        }
        for (r.pending) |p| try writePending(a, w, p);
        for (r.validity.files) |f| {
            try w.print("\nfile {s} {s} ", .{ @tagName(f.op), f.path });
            switch (f.seen) {
                .digest => |d| try w.writeAll(&std.fmt.bytesToHex(d, .lower)),
                .unknown => try w.writeAll("unknown"),
                .failed => |c| try w.print("failed {s}", .{@tagName(c)}),
            }
        }
        for (r.validity.modules) |m| try w.print("\nmodule {s}", .{m});
        for (r.validity.toolchains) |x| try w.print("\ntoolchain {s} {s}", .{ x.label, &std.fmt.bytesToHex(x.digest, .lower) });
        for (r.validity.config_keys) |k| try w.print("\nconfig {s}", .{k});
        try w.writeByte('\n');
    }
};

fn writePending(a: Allocator, w: *Writer, p: *const dynamic.Pending) (Allocator.Error || Writer.Error)!void {
    try w.print("\ndynamic {d} {s} {s} reads", .{ p.index, p.module(), p.name() });
    for (p.inputs) |x| try w.print(" {s}", .{try pathOf(a, x)});
    try w.writeAll(" waits");
    for (p.waits) |x| try w.print(" {d}", .{x.index});
    try w.writeAll(" binds");
    for (p.outputs) |x| try w.print(" {s}", .{try pathOf(a, x)});
    try w.writeAll(" captures");
    for (p.captures) |c| try w.print(" {s}", .{c.name});
}

/// The path of `x`: `cell//path` for a source, its path below the project's root for an output.
fn pathOf(a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| s.text(a),
        .output => |p| p,
    };
}

pub const Kind = enum { missing_dep, starlark, step_limit, memory_limit };

/// Why an analysis failed: its kind, its message (the file comment), and the error as the interpreter renders it, with the source line
/// when it has a place (empty for `missing_dep`).
pub const Failure = struct {
    kind: Kind = .starlark,
    message: []const u8 = "",
    rendered: []const u8 = "",
};

pub const Error = error{ OutOfMemory, AnalysisFailed };

/// The stored providers of a target's dependencies, read once each (step 1 of the file comment): what its analysis reads.
pub const Read = struct {
    deps: []const Dep,

    pub const Dep = struct { label: labels.ConfiguredLabel, stored: Stored };

    /// The providers of `l`, a dependency of the target, as engine/analysis reads them; null for a label that is not one.
    pub fn providers(r: *Read) analysis.DepProviders {
        return .{ .ctx = r, .get = get };
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const r: *Read = @ptrCast(@alignCast(ctx));
        return (r.find(l) orelse return null).collection;
    }

    fn find(r: *const Read, l: labels.ConfiguredLabel) ?Stored {
        for (r.deps) |d| if (same(d.label, l)) return d.stored;
        return null;
    }
};

fn same(x: labels.ConfiguredLabel, y: labels.ConfiguredLabel) bool {
    return x.label.eql(y.label) and sameConfiguration(x.cfg, y.cfg) and sameExec(x.exec, y.exec);
}

fn sameExec(x: ?labels.Configuration, y: ?labels.Configuration) bool {
    if (x == null or y == null) return x == null and y == null;
    return sameConfiguration(x.?, y.?);
}

fn sameConfiguration(x: labels.Configuration, y: labels.Configuration) bool {
    return std.mem.eql(u8, x.name, y.name) and std.mem.eql(u8, x.hash orelse "", y.hash orelse "");
}

/// The kinds of host values a store keeps besides engine/analysis's own: a `DynamicValue`, and the sets of engine/tset.
const storable_kinds = dynamic.storable_kinds ++ tset.storable_kinds.*;

/// Analyses `in.node` (the file comment). Everything the result holds is allocated from `a`, or lives in the target's package's session.
/// On `error.AnalysisFailed`, `failure` says why.
pub fn analyze(a: Allocator, in: Inputs, failure: *Failure) Error!Result {
    const n = in.node;
    const target = try n.label.text(a);
    var read: Read = .{ .deps = try fetch(a, in, target, failure) };
    var toolchains: std.ArrayList(validity.Toolchain) = .empty;
    for (read.deps) |d| if (d.label.exec != null) try toolchains.append(a, .{ .label = try d.label.text(a), .digest = d.stored.digest });
    const host = n.node.rule.host;
    const from = host.config_reads.items.len;
    const execution = if (n.execution) |x| x.name else null;
    if (n.forward) |f| return .{
        .label = n.label,
        .execution = execution,
        .providers = read.find(f.label).?.collection,
        .actions = &.{},
        .pending = &.{},
        .validity = try validity.of(a, host, from, toolchains.items),
    };
    const o = try a.create(analysis.Outputs);
    o.* = try analysis.Outputs.init(a, n.label);
    var options = in.actions;
    options.groups = try groupsOf(a, n);
    const x = try actions.Actions.make(a, o, options);
    const cache = try a.create(anon.Cache);
    cache.* = .{ .options = in.actions, .storable_kinds = tset.storable_kinds };
    const exec: labels.Configuration = if (n.execution) |e| e.configuration.name() else .{ .name = "<unspecified>" };
    const r = try dynamic.Registry.make(a, x, .{
        .storable_kinds = tset.storable_kinds,
        .step_actions = try anon.registry.stepActions(a, cache, exec),
    });
    const ar = try anon.Registry.make(a, cache, try tset.actions(a, target, x.value()), exec);
    const session = host.session;
    const saved = enter(session, in.limits);
    defer leave(session, saved);
    var af: analysis.Failure = .{};
    const c = analysis.run(a, .{
        .node = n,
        .deps = read.providers(),
        .actions = ar.value(),
        .outputs = o,
        .finish = try ar.finishHook(a, r.finishHook(), x),
        .promises = ar.promisesHook(),
        .context = &r.context,
        .storable_kinds = &storable_kinds,
        .queries = in.queries,
    }, &af) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.AnalysisFailed => return failed(a, session, in, target, af, failure),
    };
    return .{
        .label = n.label,
        .execution = execution,
        .providers = c,
        .actions = x.records,
        .pending = r.pending,
        .anon = cache.analysed.items,
        .validity = try validity.of(a, host, from, toolchains.items),
    };
}

/// The execution groups of the configured target `n` for its `ctx.actions` (engine/actions's `Groups`): null when its rule declares no
/// named group.
fn groupsOf(a: Allocator, n: *const config.configured.Node) Allocator.Error!?actions.Groups {
    if (n.groups.len == 0) return null;
    const named = try a.alloc(actions.Groups.Named, n.groups.len);
    for (n.groups, named) |g, *o| o.* = .{ .id = g.id, .platform = g.execution != null };
    return .{ .default = n.node.rule.default_exec_group, .named = named };
}

/// The stored providers of each dependency of `in.node`, or the failure naming the first that has none.
fn fetch(a: Allocator, in: Inputs, target: []const u8, failure: *Failure) Error![]const Read.Dep {
    const out = try a.alloc(Read.Dep, in.node.deps.len);
    for (in.node.deps, out) |d, *o| {
        const stored = try in.deps.get(in.deps.ctx, d.label) orelse {
            const message = try std.fmt.allocPrint(a, "{s}: the stored providers of its dependency `{s}` are missing", .{ target, try d.label.text(a) });
            failure.* = .{ .kind = .missing_dep, .message = message };
            return error.AnalysisFailed;
        };
        o.* = .{ .label = d.label, .stored = stored };
    }
    return out;
}

/// What `enter` changed of a session, to put back.
const Saved = struct {
    steps: u64,
    ev_limits: eval.interp.Limits,
    options_limits: eval.interp.Limits,
    cap: ?usize,
    refused: ?usize,
};

/// Sets the step and memory limits of `s` to `l` for one analysis, its steps counted from 0 and its bytes from what `s` holds now.
fn enter(s: *Session, l: Limits) Saved {
    const saved: Saved = .{ .steps = s.ev.steps, .ev_limits = s.ev.limits, .options_limits = s.options.limits, .cap = s.budget.cap, .refused = s.budget.refused };
    const set: eval.interp.Limits = .{ .max_steps = l.max_steps, .max_bytes = l.max_bytes, .max_depth = s.ev.limits.max_depth };
    s.ev.steps = 0;
    s.ev.limits = set;
    // The session renders a limit's error from its options (engine/analysis's `failed`).
    s.options.limits = set;
    s.budget.cap = s.budget.held +| l.max_bytes;
    s.budget.refused = null;
    return saved;
}

fn leave(s: *Session, saved: Saved) void {
    s.ev.steps = saved.steps;
    s.ev.limits = saved.ev_limits;
    s.options.limits = saved.options_limits;
    s.budget.cap = saved.cap;
    s.budget.refused = saved.refused;
}

/// Sets `failure` to the failure `af` of the analysis of `in.node` in `s`, and gives `error.AnalysisFailed`.
fn failed(a: Allocator, s: *Session, in: Inputs, target: []const u8, af: analysis.Failure, failure: *Failure) Error {
    const r = in.node.node.rule;
    const kind: Kind = if (s.ev.steps > in.limits.max_steps) .step_limit else if (s.budget.refused != null) .memory_limit else .starlark;
    const message = failureMessage(a, target, r, kind, in.limits, s.failure(), af.message) catch |e| return e;
    failure.* = .{ .kind = kind, .message = message, .rendered = af.rendered };
    return error.AnalysisFailed;
}

/// The message of a failure (the file comment's table), one allocation for each of its parts.
fn failureMessage(a: Allocator, target: []const u8, r: *const rule.Rule, kind: Kind, l: Limits, f: eval.interp.Failure, message: []const u8) Allocator.Error![]const u8 {
    const impl = switch (r.impl) {
        .function => |x| try std.fmt.allocPrint(a, ", implementation `{s}` at {s}:{d},", .{ x.name, x.module.path, defLine(x) }),
        else => try std.fmt.allocPrint(a, " of {s}", .{r.path}),
    };
    const why = switch (kind) {
        .step_limit => try std.fmt.allocPrint(a, " was stopped at the step cap {s} ({d})", .{ Limits.steps_flag, l.max_steps }),
        .memory_limit => try std.fmt.allocPrint(a, " was stopped at the memory cap {s} ({d} bytes)", .{ Limits.bytes_flag, l.max_bytes }),
        else => try std.fmt.allocPrint(a, " failed{s}: {s}", .{ if (f.span) |span| try std.fmt.allocPrint(a, " at {s}:{d}", .{ f.module.?.path, lineOf(f.module.?.src, span.begin) }) else "", message }),
    };
    return std.fmt.allocPrint(a, "{s}: rule `{s}`{s}{s}", .{ target, r.name.?, impl, why });
}

/// The line of the `def` (or `lambda`) that made `f`: where its module's resolution placed its scope, which every function has.
fn defLine(f: *const eval.value.Function) u32 {
    var line: u32 = 0;
    var it = f.module.resolution.scopes.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.* == f.code.scope) line = lineOf(f.module.src, e.key_ptr.*);
    }
    return line;
}

/// The line, from 1, of the byte `at` of `src`.
fn lineOf(src: []const u8, at: usize) u32 {
    return @intCast(std.mem.count(u8, src[0..at], "\n") + 1);
}
