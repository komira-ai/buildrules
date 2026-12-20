//! The inputs of a target's actions, as the target job hands them to the executor (executor.zig): the order its actions run in, and what
//! each input of an action is.
//!
//! **Order.** An action that reads an output of another action of the same target runs after it (`plan`): the actions run in the order
//! they were registered, each moved after the actions it reads from. An output of a dynamic step (an input of kind `dynamic`) is an output
//! of the action of the step that writes it, once the step ran and the job added the step's actions to the target's; until then an action
//! that reads it, or reads from such an action, is deferred. Running the steps is the job's (target_job.zig). A dependency's output bound
//! to one of its dynamic steps is in that dependency's result, and defers nothing.
//!
//! **Inputs.** Each input of an action's record becomes one executor input at its path below the project's root (`resolve`):
//!
//! | input | what it is |
//! |---|---|
//! | a source | the file or the directory at its cell's path in the tree, its bytes stored as blobs and a directory's folder records stored too, so the executor finds each object it checks for |
//! | an output of this target | what the action that wrote it gave (its outputs, from the store's record or the run) |
//! | an output of a dependency | the output of that name in the dependency's result record |
//! | a path below a directory output | the entry at that path below the directory, read from its folder records |
//!
//! A source file is given the mode 0644 and a source directory 0755: the tree answers a file's kind and size, not its mode bits. A link
//! of the tree, or anything that is not a file or a directory, cannot be read through it and is refused, as is an input that is none of
//! the rows above. Each refusal fills `Refusal.message` with the input's path and why.
//!
//! **Content.** A dynamic step reads the bytes of the files it reads (`content`): a source file's from the tree, an output's from the store,
//! found as `resolve` finds it. An output whose action has not run, or a step's output no action of the target writes yet, has no content
//! yet (null), nor has a file whose bytes the store does not hold. A directory or a link is refused: a step reads a file's bytes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const tree = @import("tree");
const labels = @import("labels");
const record = @import("actions").record;
const store = @import("store");
const ac = store.ac_record;
const tstr = store.tstr;
const records = store.records;
const executor = @import("executor.zig");

/// Why an input could not be made: the message names the input's path.
pub const Refusal = struct { message: []const u8 = "" };

/// The order the actions run in and the ones deferred.
pub const Plan = struct {
    /// The indexes of the actions that run, each after every action it reads from.
    order: []const u32,
    /// The indexes of the actions that wait for a dynamic step, in their order.
    deferred: []const u32,
};

/// Whether `outs` (the outputs of each dependency's result record) holds an output at `path`.
fn inDeps(deps: []const []const ac.Output, path: []const u8) bool {
    for (deps) |outs| if (find(outs, path) != null) return true;
    return false;
}

/// The action of `rs` that writes the output at `path`, or null when none does.
fn producer(rs: []const record.Record, path: []const u8) ?u32 {
    for (rs, 0..) |r, i| for (r.outputs) |o| {
        if (std.mem.eql(u8, o.path, path)) return @intCast(i);
    };
    return null;
}

/// The path an output input is written under by its action: the directory output it is below (`Input.tree`), else its own. Null for
/// a source.
fn writtenAt(in: record.Input) ?[]const u8 {
    return switch (in.base) {
        .output => |o| in.tree orelse o.path,
        .dynamic => |o| in.tree orelse o.path,
        .source => null,
    };
}

/// Whether `in` is an output of a dynamic step that no action of `rs` writes and no dependency's result holds: a step that has not run.
fn unmade(rs: []const record.Record, deps: []const []const ac.Output, in: record.Input) bool {
    if (in.base != .dynamic) return false;
    const at = writtenAt(in).?;
    return producer(rs, at) == null and !inDeps(deps, at);
}

const Mark = enum { unseen, visiting, placed, deferred };

/// The order of the actions `rs` (the file comment), `deps` the outputs of each dependency's result record. Two actions that read from
/// each other cannot both run first: `error.Cycle`, with the message naming the output of the first action found on the cycle.
pub fn plan(a: Allocator, rs: []const record.Record, deps: []const []const ac.Output, refusal: *Refusal) (Allocator.Error || error{Cycle})!Plan {
    const marks = try a.alloc(Mark, rs.len);
    @memset(marks, .unseen);
    var order: std.ArrayList(u32) = .empty;
    const g: Graph = .{ .rs = rs, .deps = deps, .marks = marks };
    for (0..rs.len) |i| _ = try visit(a, g, @intCast(i), &order, refusal);
    var deferred: std.ArrayList(u32) = .empty;
    for (marks, 0..) |m, i| if (m == .deferred) try deferred.append(a, @intCast(i));
    return .{ .order = order.items, .deferred = deferred.items };
}

/// What `plan` walks: the actions, the dependencies' outputs, and the mark of each action.
const Graph = struct {
    rs: []const record.Record,
    deps: []const []const ac.Output,
    marks: []Mark,
};

/// Places the action `i` after the actions it reads from: whether it runs (false when it is deferred).
fn visit(a: Allocator, g: Graph, i: u32, order: *std.ArrayList(u32), refusal: *Refusal) (Allocator.Error || error{Cycle})!bool {
    const rs = g.rs;
    const marks = g.marks;
    switch (marks[i]) {
        .placed => return true,
        .deferred => return false,
        .visiting => {
            refusal.message = try std.fmt.allocPrint(a, "the actions writing `{s}` and what it reads read from each other", .{rs[i].outputs[0].path});
            return error.Cycle;
        },
        .unseen => {},
    }
    marks[i] = .visiting;
    var runs = true;
    for (rs[i].inputs) |in| {
        if (unmade(rs, g.deps, in)) runs = false;
        const at = writtenAt(in) orelse continue;
        const p = producer(rs, at) orelse continue;
        if (!try visit(a, g, p, order, refusal)) runs = false;
    }
    marks[i] = if (runs) .placed else .deferred;
    if (runs) try order.append(a, i);
    return runs;
}

/// Where `resolve` finds what an action reads.
pub const Sources = struct {
    tree: tree.Tree,
    resolver: *const labels.Resolver,
    store: ObjectStore,
    /// The actions of the target: its analysis's, then those of each dynamic step that ran.
    actions: []const record.Record,
    /// What each action of `actions` gave, by its index: null for an action that has not run.
    done: []const ?[]const ac.Output,
    /// The outputs of each dependency's result record.
    deps: []const []const ac.Output,
};

pub const Error = error{InputRefused};

/// The executor inputs of `r`, one for each input of its record, in its order (the file comment). Made in `a`; on `error.InputRefused`,
/// `refusal` says which and why. An error of the store or of the tree's allocations is given unchanged.
pub fn resolve(a: Allocator, src: Sources, r: record.Record, refusal: *Refusal) anyerror![]const executor.Input {
    const out = try a.alloc(executor.Input, r.inputs.len);
    for (r.inputs, out) |in, *o| o.* = try one(a, src, in, refusal);
    return out;
}

/// The executor input `in` is (the file comment).
fn one(a: Allocator, src: Sources, in: record.Input, refusal: *Refusal) anyerror!executor.Input {
    return switch (in.base) {
        .source => |s| try source(a, src, .{ .cell = s.cell, .path = s.path }, refusal),
        .output => |x| try output(a, src, x.path, in.tree, refusal),
        // plan() deferred every action that reads an output of a step that has not run.
        .dynamic => |x| if (unmade(src.actions, src.deps, in))
            return refuse(a, refusal, "`{s}` is the output of a dynamic step, which has not run", .{x.path})
        else
            try output(a, src, x.path, in.tree, refusal),
    };
}

/// The bytes of the file `in` names, for a dynamic step that reads it (the file comment): null while it has none yet. Made in `a`; on
/// `error.InputRefused`, `refusal` says which and why. An error of the store is given unchanged.
pub fn content(a: Allocator, src: Sources, in: record.Input, refusal: *Refusal) anyerror!?[]const u8 {
    if (writtenAt(in)) |at| if (producer(src.actions, at)) |p| {
        if (src.done[p] == null) return null;
    };
    if (unmade(src.actions, src.deps, in)) return null;
    const x = try one(a, src, in, refusal);
    return switch (x.what) {
        .file => |b| try records.get_blob(a, src.store, b),
        .directory => return refuse(a, refusal, "`{s}` is a directory, and a dynamic step reads the bytes of a file", .{x.path}),
        .symlink => return refuse(a, refusal, "`{s}` is a link, and a dynamic step reads the bytes of a file", .{x.path}),
    };
}

/// The kind of an entry the job does not read, as its refusal names it: a link, or a FIFO, a socket or a device.
fn kindName(k: tree.Kind) []const u8 {
    return if (k == .symlink) "symlink" else "special file";
}

fn refuse(a: Allocator, refusal: *Refusal, comptime fmt: []const u8, args: anytype) (Allocator.Error || Error) {
    refusal.message = try std.fmt.allocPrint(a, fmt, args);
    return error.InputRefused;
}

/// The output at `path` of this target or of a dependency, below the directory output `tree_of` when that is another path. An input
/// names the directory output it is, or is below (record.Input's `tree`): a `tree_of` equal to `path` is that directory itself.
fn output(a: Allocator, src: Sources, path: []const u8, tree_of: ?[]const u8, refusal: *Refusal) anyerror!executor.Input {
    const below = if (tree_of) |b| (if (std.mem.eql(u8, b, path)) null else b) else null;
    const at = below orelse path;
    const found: ?ac.Output = if (producer(src.actions, at)) |p| find(src.done[p].?, at) else for (src.deps) |outs| {
        if (find(outs, at)) |o| break o;
    } else null;
    const o = found orelse return refuse(a, refusal, "`{s}` is an output of neither this target nor its dependencies' results", .{at});
    if (below == null) return inputOf(path, o);
    const d = switch (o.what) {
        .directory => |d| d,
        else => return refuse(a, refusal, "`{s}` is read below `{s}`, which is not a directory", .{ path, at }),
    };
    if (!std.mem.startsWith(u8, path, at) or path.len <= at.len + 1 or path[at.len] != '/')
        return refuse(a, refusal, "`{s}` is not below the directory `{s}`", .{ path, at });
    return entry(a, src.store, d, path, path[at.len + 1 ..], refusal);
}

fn find(outs: []const ac.Output, path: []const u8) ?ac.Output {
    for (outs) |o| if (std.mem.eql(u8, o.path, path)) return o;
    return null;
}

/// The input an output `o` is at `path`.
fn inputOf(path: []const u8, o: ac.Output) executor.Input {
    return switch (o.what) {
        .file => |f| .{ .path = path, .mode = f.mode, .what = .{ .file = f.blob } },
        .directory => |d| .{ .path = path, .mode = tstr.dir_mode, .what = .{ .directory = d } },
        .symlink => |s| .{ .path = path, .mode = 0o777, .what = .{ .symlink = s } },
    };
}

/// The entry at `rest` below the directory whose root's folder record is `root`, read from the store, as the input at `path`.
fn entry(a: Allocator, s: ObjectStore, root: tstr.Digest, path: []const u8, rest: []const u8, refusal: *Refusal) anyerror!executor.Input {
    var at = root;
    var mode: tstr.Mode = tstr.dir_mode;
    var names = std.mem.splitScalar(u8, rest, '/');
    while (names.next()) |name| {
        const key = tstr.keyOf(at);
        const bytes = s.get(a, &key) catch |e| {
            if (e == error.NotFound) return refuse(a, refusal, "`{s}`: the store lacks the folder record above it", .{path});
            return e;
        };
        const rec = tstr.parse(a, bytes) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return refuse(a, refusal, "`{s}`: the folder record above it is not one ({s})", .{ path, @errorName(e) }),
        };
        const c = rec.child(name) orelse return refuse(a, refusal, "`{s}` is not in its directory", .{path});
        switch (c) {
            .dir => |d| {
                at = d.digest;
                mode = tstr.dir_mode;
            },
            .file => |f| {
                if (names.peek() != null) return refuse(a, refusal, "`{s}` is below a file", .{path});
                return .{ .path = path, .mode = f.mode, .what = .{ .file = .{ .size = f.size, .sha256 = f.sha256 } } };
            },
            .symlink => |l| {
                if (names.peek() != null) return refuse(a, refusal, "`{s}` is below a link", .{path});
                return .{ .path = path, .mode = 0o777, .what = .{ .symlink = l.target } };
            },
        }
    }
    return .{ .path = path, .mode = mode, .what = .{ .directory = at } };
}

/// The source `cp`: read from the tree at its path below the project's root, its objects stored.
fn source(a: Allocator, src: Sources, cp: labels.CellPath, refusal: *Refusal) anyerror!executor.Input {
    var lf: labels.Failure = .{};
    const path = src.resolver.projectPath(a, cp, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return refuse(a, refusal, "`{s}//{s}`: {s}", .{ cp.cell, cp.path, lf.message }),
    };
    var tf: tree.Failure = .{};
    const st = src.tree.stat(a, path, &tf) catch |e| return treeError(a, e, path, tf, refusal);
    return switch (st.kind) {
        .file => .{ .path = path, .mode = 0o644, .what = .{ .file = try storeFile(a, src, path, refusal) } },
        .directory => .{ .path = path, .mode = tstr.dir_mode, .what = .{ .directory = try storeDir(a, src, path, refusal) } },
        .symlink, .other => refuse(a, refusal, "`{s}` is a {s}, which the job does not read through its tree", .{ path, kindName(st.kind) }),
    };
}

fn treeError(a: Allocator, e: tree.Error, path: []const u8, tf: tree.Failure, refusal: *Refusal) (Allocator.Error || Error) {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return refuse(a, refusal, "`{s}`: {s}", .{ path, tf.message });
}

/// Stores the bytes of the file at `path` as a blob.
fn storeFile(a: Allocator, src: Sources, path: []const u8, refusal: *Refusal) anyerror!executor.Blob {
    var tf: tree.Failure = .{};
    const bytes = src.tree.read(a, path, &tf) catch |e| return treeError(a, e, path, tf, refusal);
    return records.put_blob(src.store, bytes);
}

/// Stores the directory at `path`: the blob of each file below it and the folder record of each directory, its own last; gives the digest
/// of its own record.
fn storeDir(a: Allocator, src: Sources, path: []const u8, refusal: *Refusal) anyerror!tstr.Digest {
    var tf: tree.Failure = .{};
    const entries = try a.dupe(tree.Entry, src.tree.list(a, path, &tf) catch |e| return treeError(a, e, path, tf, refusal));
    std.mem.sort(tree.Entry, entries, {}, struct {
        fn less(_: void, x: tree.Entry, y: tree.Entry) bool {
            return std.mem.order(u8, x.name, y.name) == .lt;
        }
    }.less);
    const children = try a.alloc(tstr.Child, entries.len);
    for (entries, children) |e, *c| {
        const at = if (path.len == 0) e.name else try std.mem.concat(a, u8, &.{ path, "/", e.name });
        c.* = switch (e.kind) {
            .file => blk: {
                const b = try storeFile(a, src, at, refusal);
                break :blk .{ .file = .{ .name = e.name, .mode = 0o644, .size = b.size, .sha256 = b.sha256 } };
            },
            .directory => .{ .dir = .{ .name = e.name, .digest = try storeDir(a, src, at, refusal) } },
            .symlink, .other => return refuse(a, refusal, "`{s}` is a {s}, which the job does not read through its tree", .{ at, kindName(e.kind) }),
        };
    }
    var fault: tstr.Fault = .{};
    const bytes = tstr.encode(a, .{ .mode = tstr.dir_mode, .children = children }, &fault) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnsupportedName, error.NotUtf8, error.Unsorted => return refuse(a, refusal, "`{s}/{s}` cannot be stored: a name a folder record does not hold", .{ path, children[fault.at].name() }),
    };
    const digest = tstr.digestOf(bytes);
    const key = tstr.keyOf(digest);
    src.store.put_create_only(&key, bytes) catch |e| if (e != error.Exists) return e;
    return digest;
}
