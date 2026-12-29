//! What a target's job reads, as the paths of its input tree (engine/store's `inputTree`): the paths of the repository's tree it reads,
//! and the files it is given that are not in the tree, the outputs of its dependencies (`extras`).
//!
//! The paths (`of`), each once and sorted:
//!
//! - `RULES.toml`, which the job reads first;
//! - each file the evaluation of a package read (the validity set's calls of kind `read` that saw a file): its RULES file, its package
//!   files, and each `.bzl` file it loaded. The packages are those of the set: target_job.zig's `Reads` holds every one the job evaluates;
//! - each source and each `.bzl` module the target's key read (the validity set's reads that saw a file, a directory or a link): the files
//!   its attributes name, a glob's results among them, and the sources its actions read, a directory whole, a link as the link it is.
//!
//! A read that failed (a file that is not there) brings in nothing: the input tree does not have it either, so the job sees the same. A
//! directory a glob listed is not brought in whole: the files the glob matched are, as sources, so the glob gives the same files in the
//! input tree. A call of another kind (a `stat` alone) brings in nothing.
//!
//! The extras: each file output of each dependency's result record, at its path; each file below a directory output, at its path below
//! the directory, read from the directory's folder records in the store. A link, or an empty directory, cannot be a file of the list: it is
//! refused (`error.ExtraRefused`), naming its path, rather than left out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const key = @import("key");
const store = @import("store");
const ac = store.ac_record;
const tstr = store.tstr;
const input_tree = store.input_tree;

/// What `of` refused: the path, and why.
pub const Refusal = struct { message: []const u8 = "" };

pub const Paths = struct {
    /// Sorted, each once.
    paths: []const []const u8,
    /// Sorted by path.
    extras: []const input_tree.Extra,
};

pub const Error = error{ExtraRefused};

/// The paths and the extras of the job of a target whose key has the validity set `v`, its dependencies' result records having the
/// outputs `deps` (the file comment). Made in `a`; folder records are read from `s`, and an error of the store is given unchanged.
pub fn of(a: Allocator, s: ObjectStore, v: key.Validity, deps: []const []const ac.Output, refusal: *Refusal) anyerror!Paths {
    // At most one path per call and per read, besides RULES.toml: the list is made once at that size.
    var paths: std.ArrayList([]const u8) = try .initCapacity(a, 1 + v.package.len + v.reads.len);
    paths.appendAssumeCapacity("RULES.toml");
    for (v.package) |c| if (c.op == .read and c.seen == .digest) paths.appendAssumeCapacity(c.path);
    for (v.reads) |r| switch (r.seen) {
        .file, .directory, .other => paths.appendAssumeCapacity(r.path),
        .failed => {},
    };
    std.mem.sort([]const u8, paths.items, {}, less);
    var n: usize = 0;
    for (paths.items) |p| {
        if (n != 0 and std.mem.eql(u8, paths.items[n - 1], p)) continue;
        paths.items[n] = p;
        n += 1;
    }

    var extras: std.ArrayList(input_tree.Extra) = .empty;
    for (deps) |outs| for (outs) |o| switch (o.what) {
        .file => |f| try extras.append(a, .{ .path = o.path, .sha256 = f.blob.sha256, .size = f.blob.size, .mode = f.mode }),
        .directory => |d| try below(a, s, d, o.path, &extras, refusal),
        .symlink => return refuse(a, refusal, "`{s}`, an output of a dependency, is a link, which an input tree's extra file cannot be", .{o.path}),
    };
    std.mem.sort(input_tree.Extra, extras.items, {}, struct {
        fn f(_: void, x: input_tree.Extra, y: input_tree.Extra) bool {
            return less({}, x.path, y.path);
        }
    }.f);
    return .{ .paths = paths.items[0..n], .extras = extras.items };
}

fn less(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

fn refuse(a: Allocator, refusal: *Refusal, comptime fmt: []const u8, args: anytype) (Allocator.Error || Error) {
    refusal.message = try std.fmt.allocPrint(a, fmt, args);
    return error.ExtraRefused;
}

/// Appends to `out` each file below the directory at `path` whose root's folder record is `d`.
fn below(a: Allocator, s: ObjectStore, d: tstr.Digest, path: []const u8, out: *std.ArrayList(input_tree.Extra), refusal: *Refusal) anyerror!void {
    const k = tstr.keyOf(d);
    const bytes = s.get(a, &k) catch |e| {
        if (e == error.NotFound) return refuse(a, refusal, "`{s}`: the store lacks its folder record", .{path});
        return e;
    };
    const rec = tstr.parse(a, bytes) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(a, refusal, "`{s}`: its folder record is not one ({s})", .{ path, @errorName(e) }),
    };
    if (rec.children.len == 0) return refuse(a, refusal, "`{s}`, an output of a dependency, is an empty directory, which an input tree's extra files cannot make", .{path});
    for (rec.children) |c| {
        const at = try std.mem.concat(a, u8, &.{ path, "/", c.name() });
        switch (c) {
            .file => |f| try out.append(a, .{ .path = at, .sha256 = f.sha256, .size = f.size, .mode = f.mode }),
            .dir => |x| try below(a, s, x.digest, at, out, refusal),
            .symlink => return refuse(a, refusal, "`{s}`, an output of a dependency, is a link, which an input tree's extra file cannot be", .{at}),
        }
    }
}
