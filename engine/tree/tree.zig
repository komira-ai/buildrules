//! The `tree` module of the build engine (engine/README.md): the read-only file tree the interpreter reads through, and `glob()` over it.
//! The engine reads a file of a repository only through a `Tree` (//ci:engine_names_check holds that rule: dir_tree.zig is the one
//! file of engine/ outside the tests that reads a repository's files from the operating system; the sandbox's kernel seam and the program
//! its tests run are the only other files that may name those parts of the standard library).
//!
//! - this file: `Tree` (read, list, stat, digest), what its calls answer (`Entry`, `Stat`, `Digest`), how a call fails (`Failure`,
//!   `Class`, `Error`), and the digests a recording keeps of a listing and of a stat (`listingDigest`, `statDigest`).
//! - dir_tree.zig: `DirTree`, a directory of this machine (the tests, the local runner and the capture of a working tree).
//! - mem_tree.zig: `MemTree`, a map of paths to files, directories and symlinks (the tests).
//! - recording.zig: `Recording`, a tree that keeps every path read, listed or stat-ed through it and the digest it saw.
//! - glob.zig: `glob()` with Buck2's patterns over the files of one package.
//! - external.zig: `ExternalTree`, the tree of an external cell of RULES.toml, read-only, answering no call until the tree it wraps is the
//!   tree the cell's `sha256` pins.
//! - loader.zig: `Loader`, the file a `load()` names, its load string resolved to a cell and read from the tree mounted for that cell.
//! - overlay.zig: `Overlay`, the repository's tree with the tree of each external cell mounted at the cell's path (`.external/<cell>`), so
//!   the build file, the listings and the sources of a package of an external cell are read as those of any other cell.
//!
//! A path of a tree is relative to its root, `/` between its parts, and empty for the root itself. A path that is absolute, has an
//! empty part, a `.` or `..` part, or a NUL byte is refused (class `path`) before any implementation sees it, so no call reads above the
//! root. No call follows a symlink: `list` and `stat` report one as a symlink, and a path that runs through one, or `read` or `digest`
//! of one, fails.
//!
//! Every result and every message is allocated from the allocator handed to the call, meant to be an arena freed as a whole.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const DirTree = @import("dir_tree.zig").DirTree;
pub const MemTree = @import("mem_tree.zig").MemTree;
pub const Recording = @import("recording.zig").Recording;
pub const glob = @import("glob.zig");
pub const ExternalTree = @import("external.zig").ExternalTree;
pub const Overlay = @import("overlay.zig").Overlay;
pub const loader = @import("loader.zig");
pub const Loader = loader.Loader;

/// The kind of a path, never following a symlink.
pub const Kind = enum(u8) {
    file = 1,
    directory = 2,
    symlink = 3,
    /// A FIFO, a socket or a device.
    other = 4,
};

/// What `stat` answers: the kind, and the size in bytes of a file (the length of the target of a symlink; 0 for anything else).
pub const Stat = struct { kind: Kind, size: u64 };

/// One entry of a directory: its name (one part, no `/`), its kind and its size as `Stat` gives them.
pub const Entry = struct { name: []const u8, kind: Kind, size: u64 };

/// A SHA-256.
pub const Digest = [Sha256.digest_length]u8;

/// The class of a failure. A caller matches on the class, never on the message.
pub const Class = enum {
    /// A path that is not a path of the tree: absolute, an empty part, a `.` or `..` part, or a NUL byte.
    path,
    /// The path, or a directory above it, does not exist.
    not_found,
    /// `list` of something that is not a directory, or a path below a file.
    not_directory,
    /// `read` or `digest` of something that is not a file.
    not_file,
    /// A path that runs through a symlink.
    symlink,
    /// The operating system refused to stat, open, read or list the path; the message names its error.
    unreadable,
    /// A name in a listing that glob() cannot match because it is not UTF-8.
    not_utf8,
    /// A glob pattern the `glob` crate Buck2 uses refuses; the message is that crate's.
    pattern,
    /// Buck2's `DoubleSlash`: a glob pattern holding `//`.
    double_slash,
    /// Buck2's `LeadingSlash`: a glob pattern starting with `/`.
    leading_slash,
    /// Buck2's `TrailingSlash`: a glob pattern ending with `/`.
    trailing_slash,
    /// Buck2's `DotDot`: a glob pattern with a `..` part.
    dot_dot,
    /// Buck2's `Dot`: a glob pattern with a `.` part.
    dot,
    /// Buck2's `ExactIncludeMustBeForwardRelativePath`: an include with no `*` that is not a forward relative path.
    exact_not_forward,
    /// glob() with `allow_empty = False` matched no file.
    empty,
    /// A call of an external cell's tree (`ExternalTree`) that is not the tree RULES.toml pins: its digest is another, or it holds a symlink,
    /// a FIFO, a socket or a device; the message is the refusal, naming both digests or the path.
    unpinned,
};

pub const Failure = struct {
    class: Class = .path,
    /// What failed: the path of the tree, or the glob pattern.
    input: []const u8 = "",
    /// The message, Buck2's text where Buck2 has one (each `Class` says which).
    message: []const u8 = "",
};

pub const Error = error{ OutOfMemory, TreeFailed };

/// Fills `failure` with the class, the input and the message (the concatenation of `parts`), and answers `error.TreeFailed`.
pub fn fail(a: Allocator, failure: *Failure, class: Class, input: []const u8, parts: []const []const u8) Error {
    const message = std.mem.concat(a, u8, parts) catch return error.OutOfMemory;
    failure.* = .{ .class = class, .input = input, .message = message };
    return error.TreeFailed;
}

/// A tree: four calls on a path of it. Each implementation answers them through `vtable`; the calls here refuse a path that is not a
/// path of the tree first.
pub const Tree = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        read: *const fn (ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8,
        list: *const fn (ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const Entry,
        stat: *const fn (ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!Stat,
        digest: *const fn (ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?Digest,
    };

    /// The bytes of the file `path`.
    pub fn read(self: Tree, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8 {
        try checkPath(a, path, failure);
        return self.vtable.read(self.ptr, a, path, failure);
    }

    /// The entries of the directory `path`, sorted by name (byte order).
    pub fn list(self: Tree, a: Allocator, path: []const u8, failure: *Failure) Error![]const Entry {
        try checkPath(a, path, failure);
        return self.vtable.list(self.ptr, a, path, failure);
    }

    /// The kind and size of `path`.
    pub fn stat(self: Tree, a: Allocator, path: []const u8, failure: *Failure) Error!Stat {
        try checkPath(a, path, failure);
        return self.vtable.stat(self.ptr, a, path, failure);
    }

    /// The SHA-256 of the file `path` when the tree knows it without reading the file, else null.
    pub fn digest(self: Tree, a: Allocator, path: []const u8, failure: *Failure) Error!?Digest {
        try checkPath(a, path, failure);
        return self.vtable.digest(self.ptr, a, path, failure);
    }
};

/// Refuses (class `path`) a path that is not a path of the tree: see the module comment.
pub fn checkPath(a: Allocator, path: []const u8, failure: *Failure) Error!void {
    if (path.len == 0) return;
    if (std.mem.indexOfScalar(u8, path, 0) != null) return fail(a, failure, .path, path, &.{ "`", path, "` holds a NUL byte" });
    if (path[0] == '/') return fail(a, failure, .path, path, &.{ "`", path, "` is absolute; a path of the tree is relative to its root" });
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0) return fail(a, failure, .path, path, &.{ "`", path, "` has an empty part" });
        if (std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) {
            return fail(a, failure, .path, path, &.{ "`", path, "` has a `", part, "` part; a path of the tree never leaves the directory it names" });
        }
    }
}

/// `dir/name`, or `name` in the root.
pub fn join(a: Allocator, dir: []const u8, name: []const u8) Allocator.Error![]const u8 {
    if (dir.len == 0) return a.dupe(u8, name);
    return std.mem.concat(a, u8, &.{ dir, "/", name });
}

/// The SHA-256 of `bytes`.
pub fn sha256(bytes: []const u8) Digest {
    var out: Digest = undefined;
    Sha256.hash(bytes, &out, .{});
    return out;
}

/// The digest a recording keeps of a listing: SHA-256 over each entry in order, as its name's length (8 bytes, little endian), its
/// name, its kind (1 byte) and its size (8 bytes, little endian). Two listings with the same names, kinds and sizes have the same digest.
pub fn listingDigest(entries: []const Entry) Digest {
    var h = Sha256.init(.{});
    for (entries) |e| {
        h.update(&std.mem.toBytes(std.mem.nativeToLittle(u64, e.name.len)));
        h.update(e.name);
        h.update(&.{@intFromEnum(e.kind)});
        h.update(&std.mem.toBytes(std.mem.nativeToLittle(u64, e.size)));
    }
    return h.finalResult();
}

/// The digest a recording keeps of a stat: SHA-256 of its kind (1 byte) and its size (8 bytes, little endian).
pub fn statDigest(s: Stat) Digest {
    var h = Sha256.init(.{});
    h.update(&.{@intFromEnum(s.kind)});
    h.update(&std.mem.toBytes(std.mem.nativeToLittle(u64, s.size)));
    return h.finalResult();
}

fn byName(_: void, x: Entry, y: Entry) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// Sorts `entries` by name, byte order: the order `list` answers in.
pub fn sortEntries(entries: []Entry) void {
    std.mem.sort(Entry, entries, {}, byName);
}

/// What an implementation answers for one path without following a symlink: its stat, or null when it does not exist.
pub const Lstat = *const fn (ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?Stat;

/// The stat of `path`, after `lstat` (an implementation's, on its `ptr`) of each directory above it: a part above it that does not
/// exist, is a symlink or is not a directory fails the call. The calls of every implementation answer through it, so they fail alike.
pub fn resolve(ptr: *anyopaque, lstat: Lstat, a: Allocator, path: []const u8, failure: *Failure) Error!Stat {
    var end: usize = 0;
    while (std.mem.indexOfScalarPos(u8, path, end, '/')) |slash| : (end = slash + 1) {
        const above = path[0..slash];
        const s = try lstat(ptr, a, above, failure) orelse return notFound(a, failure, path);
        switch (s.kind) {
            .directory => {},
            .symlink => return fail(a, failure, .symlink, path, &.{ "`", path, "` runs through the symlink `", above, "`; the tree follows no symlink" }),
            else => return fail(a, failure, .not_directory, path, &.{ "`", path, "` is below `", above, "`, which is not a directory" }),
        }
    }
    return try lstat(ptr, a, path, failure) orelse return notFound(a, failure, path);
}

fn notFound(a: Allocator, failure: *Failure, path: []const u8) Error {
    return fail(a, failure, .not_found, path, &.{ "`", path, "` does not exist in the tree" });
}

/// Fails `read` or `digest` of `path`, whose stat is `s`, unless it is a file.
pub fn requireFile(a: Allocator, failure: *Failure, path: []const u8, s: Stat) Error!void {
    if (s.kind == .file) return;
    return fail(a, failure, .not_file, path, &.{ "`", path, "` is ", describe(s.kind), ", not a file" });
}

/// Fails `list` of `path`, whose stat is `s`, unless it is a directory.
pub fn requireDirectory(a: Allocator, failure: *Failure, path: []const u8, s: Stat) Error!void {
    if (s.kind == .directory) return;
    return fail(a, failure, .not_directory, path, &.{ "`", path, "` is ", describe(s.kind), ", not a directory" });
}

/// `a file`, `a directory`, `a symlink`, or `a FIFO, socket or device`: what a message says a path of kind `k` is.
pub fn describe(k: Kind) []const u8 {
    return switch (k) {
        .file => "a file",
        .directory => "a directory",
        .symlink => "a symlink",
        .other => "a FIFO, socket or device",
    };
}
