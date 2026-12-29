//! Output placement: an output of a result record written below the project's root, as Buck2 writes `buck-out` (docs/design/local-runner.md,
//! section 2, item 5). A file is written with the bytes of its blob and, when its mode has an execute bit, executable; a symbolic link with
//! its text; a directory by walking its folder record (`trees/<digest>`, engine/store's `tstr`): the directory, then each child at its own
//! path, a child directory in turn.
//!
//! The writing is the host's (`local.Host.place`): this file reads the store and tells the host what to write at which path. A blob or a
//! folder record the store does not hold, or a folder record that is not the one its digest names, is an error naming the path it is
//! placed at (`Failure.path`), and nothing is written for it: what was placed before it stays.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const store = @import("store");
const ac = store.ac_record;
const records = store.records;
const tstr = store.tstr;
const local = @import("local.zig");

/// The path an error of `output` was met at.
pub const Failure = struct { path: []const u8 = "" };

/// What `output` gives besides the host's and the store's errors.
pub const Error = error{
    /// The store holds no blob or folder record the output names.
    MissingObject,
    /// A folder record that is not in the form, or whose bytes are not its digest's.
    BadFolderRecord,
};

/// Whether a file of this mode runs: any of its execute bits.
fn executable(mode: tstr.Mode) bool {
    return mode & 0o111 != 0;
}

/// Places `o` through `host`, reading what it names from `s`; everything is made in `a`. An error of the store or of the host is
/// theirs, unchanged; `Error`, with `failure.path` the path it was met at.
pub fn output(a: Allocator, s: ObjectStore, host: local.Host, o: ac.Output, failure: *Failure) anyerror!void {
    switch (o.what) {
        .file => |f| try file(a, s, host, o.path, f.mode, f.blob, failure),
        .symlink => |text| try host.place(a, o.path, .{ .symlink = text }),
        .directory => |digest| try directory(a, s, host, o.path, digest, failure),
    }
}

fn file(a: Allocator, s: ObjectStore, host: local.Host, path: []const u8, mode: tstr.Mode, blob: ac.Blob, failure: *Failure) anyerror!void {
    const bytes = try records.get_blob(a, s, blob) orelse {
        failure.path = path;
        return error.MissingObject;
    };
    try host.place(a, path, .{ .file = .{ .bytes = bytes, .executable = executable(mode) } });
}

fn directory(a: Allocator, s: ObjectStore, host: local.Host, path: []const u8, digest: tstr.Digest, failure: *Failure) anyerror!void {
    failure.path = path;
    const key = tstr.keyOf(digest);
    const bytes = s.get(a, &key) catch |e| return if (e == error.NotFound) error.MissingObject else e;
    if (!std.mem.eql(u8, &tstr.digestOf(bytes), &digest)) return error.BadFolderRecord;
    const folder = tstr.parse(a, bytes) catch |e| return if (e == error.OutOfMemory) e else error.BadFolderRecord;
    try host.place(a, path, .directory);
    for (folder.children) |c| {
        const at = try std.fmt.allocPrint(a, "{s}/{s}", .{ path, c.name() });
        switch (c) {
            .file => |f| try file(a, s, host, at, f.mode, .{ .size = f.size, .sha256 = f.sha256 }, failure),
            .dir => |d| try directory(a, s, host, at, d.digest, failure),
            .symlink => |l| try host.place(a, at, .{ .symlink = l.target }),
        }
    }
}
