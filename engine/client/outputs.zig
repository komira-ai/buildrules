//! What a build gives its caller for a target a pattern names: the default outputs of the target (of its sub-target, when the pattern
//! names one) written below the project's root (place.zig), and, for `run`, its `RunInfo` command line rendered with the paths of its
//! artifacts, each artifact it names written too, so the command can run.
//!
//! An artifact is where the analysis put it: a source below its cell's directory (nothing to write, the file is in the tree), or an output
//! at its path below the project's root, which the result record of the target (or of a dependency, when the target forwards one of its
//! outputs) holds as a file, a symbolic link or a directory; an artifact below a directory output is written by writing that directory.
//! Each output of a record is written once for a request.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const labels = @import("labels");
const analysis = @import("analysis");
const eval = @import("starlark_eval");
const store = @import("store");
const ac = store.ac_record;
const test_spec = @import("test").spec;
const runner = @import("runner");
const local = @import("local.zig");
const place = @import("place.zig");

/// Where the artifacts of a target are written from.
pub const Env = struct {
    /// What the results are made in: an arena that outlives them.
    a: Allocator,
    /// What lives as long as the request: the outputs written so far.
    request: Allocator,
    store: ObjectStore,
    host: local.Host,
    resolver: *const labels.Resolver,
    /// The outputs written so far, by path.
    placed: *std.StringHashMapUnmanaged(void),
    /// The outputs of the result records of the target and of everything it depends on.
    records: []const []const ac.Output,
};

/// What a target gives.
pub const Found = struct {
    /// Each default output, at its path below the project's root.
    outputs: []const runner.Output,
    /// The command line of its `RunInfo`, when one was asked for and it has one.
    run: ?[]const []const u8,
};

pub const Result = union(enum) {
    found: Found,
    /// Why the outputs cannot be given: a sub-target the target does not have, a command line that cannot be rendered, an output the
    /// store does not hold.
    refused: []const u8,
};

/// The outputs of the target whose providers are `root`, labelled `label_text` (for the refusal of a sub-target), at the sub-target `sub`
/// of it; with `want_run`, its `RunInfo` command line too. An error of the store or of the host is theirs, unchanged.
pub fn collect(env: Env, root: *const analysis.Collection, sub: []const []const u8, label_text: []const u8, want_run: bool) anyerror!Result {
    const a = env.a;
    // The evaluation a sub-target is selected and a command line rendered in.
    var ev: *eval.interp.Eval = undefined;
    if (sub.len != 0 or want_run) ev = try test_spec.evaluator(a);
    const c = if (sub.len == 0) root else analysis.collection.subTarget(ev, root, sub, label_text) catch |e| return refusedBy(ev, e);
    const rv = test_spec.resolverOf(env.resolver);
    var out: std.ArrayList(runner.Output) = .empty;
    // Every analysis gives a `DefaultInfo` with a list of default outputs (engine/analysis's collection.zig refuses one that does not), and
    // a sub-target too; a collection that does not is refused here, not trusted.
    const info = c.get(analysis.builtin.named("DefaultInfo")) orelse return .{ .refused = "the target gives no DefaultInfo" };
    const defaults = switch (info.get("default_outputs") orelse .none) {
        .list => |l| l.items.items,
        else => return .{ .refused = "its DefaultInfo has no list of default outputs" },
    };
    for (defaults) |v| {
        const x = analysis.Artifact.fromValue(v) orelse continue;
        if (try placeArtifact(env, x, rv)) |why| return .{ .refused = why };
        try out.append(a, .{ .path = try rv.artifact(rv.ctx, a, x) });
    }
    var run: ?[]const []const u8 = null;
    if (want_run) {
        if (c.get(analysis.builtin.named("RunInfo"))) |ri| {
            const rendered = analysis.render.render(ev, ri.get("args").?, &.{}, rv) catch |e| return refusedBy(ev, e);
            // Each hidden input is one of `rendered.inputs` too (engine/analysis's render.zig lists it in both), so this writes it.
            for (rendered.inputs) |x| if (try placeArtifact(env, x.artifact, rv)) |why| return .{ .refused = why };
            run = rendered.argv;
        }
    }
    return .{ .found = .{ .outputs = out.items, .run = run } };
}

/// The refusal an evaluation's error is: its message; running out of memory is not one. The evaluator has no step or memory limit,
/// so any other error is a failure of the program, which always has a message.
fn refusedBy(ev: *eval.interp.Eval, e: anyerror) anyerror!Result {
    if (e == error.OutOfMemory) return e;
    return .{ .refused = ev.failure.message };
}

/// Writes the output the artifact `x` is, unless it is a source or was written already; null, or why it cannot be.
fn placeArtifact(env: Env, x: *const analysis.Artifact, rv: analysis.Resolver) anyerror!?[]const u8 {
    switch (try analysis.artifact.location(env.a, x)) {
        .source => return null,
        .output => {},
    }
    const path = try rv.artifact(rv.ctx, env.a, x);
    const o = holding(env.records, path) orelse return try std.fmt.allocPrint(env.a, "the output `{s}` is in no result record", .{path});
    if (env.placed.contains(o.path)) return null;
    var failure: place.Failure = .{};
    place.output(env.a, env.store, env.host, o, &failure) catch |e| switch (e) {
        error.MissingObject => return try std.fmt.allocPrint(env.a, "cannot write `{s}`: the store does not hold it", .{failure.path}),
        error.BadFolderRecord => return try std.fmt.allocPrint(env.a, "cannot write `{s}`: the store holds a directory record that is not the one its digest names", .{failure.path}),
        else => return e,
    };
    try env.placed.put(env.request, try env.request.dupe(u8, o.path), {});
    return null;
}

/// The output of `records` that is `path` or a directory `path` is below.
fn holding(records: []const []const ac.Output, path: []const u8) ?ac.Output {
    for (records) |outputs| for (outputs) |o| {
        if (std.mem.eql(u8, o.path, path)) return o;
        if (std.mem.startsWith(u8, path, o.path) and path[o.path.len] == '/') return o;
    };
    return null;
}
