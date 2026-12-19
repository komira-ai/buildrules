//! The validity set of a target key: what the key was made from that a tree holds, so that a later build can tell whether the key still
//! holds at another tree (docs/target-key.md, "Validity").
//!
//! - `package`: every call the evaluation of the target's package made of the repository's tree (engine/rule's `Package.validity`): the
//!   build file, the package files, each `.bzl` file read, each listing of `glob()` and each source stat-ed. While these see what they saw,
//!   the package gives the same node, and so the same attributes.
//! - `reads`: each path the key read itself (gather.zig): each source file of the target, each `.bzl` module its package loaded, and below
//!   a source directory each entry, with what it saw (`Seen`).
//!
//! `validAt(t)` makes each call again at the tree `t` and says whether each sees what it saw. Two trees at different places of a machine
//! that hold the same files give the same answer: no path of a validity set is absolute, every one is relative to the repository's root.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const rule = @import("rule");

pub const Digest = tree.Digest;

/// What a read of one path saw: by the kind of what is at the path, its digest; or the class of the failure.
pub const Seen = union(enum) {
    /// A file: the SHA-256 of its bytes (the tree's `digest` where it knows it, else of the bytes `read` gives: the two are the same).
    file: Digest,
    /// A directory: `tree.listingDigest` of its entries (names, kinds and sizes), so an entry added, removed or changed changes it.
    directory: Digest,
    /// A symlink or another kind: `tree.statDigest` of its stat.
    other: Digest,
    /// The read failed with this class.
    failed: tree.Class,

    pub fn eql(x: Seen, y: Seen) bool {
        return std.meta.eql(x, y);
    }
};

/// One path the key read: relative to the repository's root, `/` between its parts.
pub const Read = struct { path: []const u8, seen: Seen };

pub const Validity = struct {
    package: []const tree.Recording.Record,
    reads: []const Read,
};

/// What a read of `path` in `t` sees (`Seen`): its stat, then a file's digest or a directory's listing.
pub fn see(a: Allocator, t: tree.Tree, path: []const u8) Allocator.Error!Seen {
    return (try look(a, t, path)).seen;
}

/// A read: what it saw, and the entries of the directory it read (none for anything else).
pub const Look = struct { seen: Seen, entries: []const tree.Entry = &.{} };

/// `see`, with the entries of a directory.
pub fn look(a: Allocator, t: tree.Tree, path: []const u8) Allocator.Error!Look {
    var tf: tree.Failure = .{};
    return lookOr(a, t, path, &tf) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TreeFailed => .{ .seen = .{ .failed = tf.class } },
    };
}

fn lookOr(a: Allocator, t: tree.Tree, path: []const u8, tf: *tree.Failure) tree.Error!Look {
    const st = try t.stat(a, path, tf);
    switch (st.kind) {
        .file => return .{ .seen = .{ .file = try t.digest(a, path, tf) orelse tree.sha256(try t.read(a, path, tf)) } },
        .directory => {
            const entries = try t.list(a, path, tf);
            return .{ .seen = .{ .directory = tree.listingDigest(entries) }, .entries = entries };
        },
        else => return .{ .seen = .{ .other = tree.statDigest(st) } },
    }
}

/// Whether the key whose validity set is `v` holds at the tree `t`: the package's calls see what they saw (engine/rule's `holds`), and
/// each read of the key sees what it saw.
pub fn validAt(a: Allocator, v: Validity, t: tree.Tree) Allocator.Error!bool {
    if (!try rule.holds(a, v.package, t)) return false;
    for (v.reads) |r| {
        if (!(try see(a, t, r.path)).eql(r.seen)) return false;
    }
    return true;
}
