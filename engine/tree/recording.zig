//! `Recording`: a tree that answers each call by the tree it wraps and keeps a record of it: the call, the path, and the digest it saw,
//! or the class of the failure. The records are the file part of a stored node's validity set: the node holds at another tree when each
//! call, made again there, sees the same digest or fails the same way.
//!
//! The digest a record keeps, per call:
//! - `read`: the SHA-256 of the bytes read;
//! - `list`: `tree.listingDigest` of the entries (their names, kinds and sizes), so a file added to or removed from the directory, or a
//!   kind or size changed, changes it;
//! - `stat`: `tree.statDigest` of the stat;
//! - `digest`: the digest the wrapped tree answered, or `unknown` when it answered null.
//!
//! A path the tree refuses (class `path`) never reaches the wrapped tree and is not recorded: it reads nothing. A call that ran out of
//! memory is not recorded either.

const std = @import("std");
const module = @import("tree.zig");
const Allocator = std.mem.Allocator;
const Error = module.Error;
const Failure = module.Failure;

pub const Recording = struct {
    inner: module.Tree,
    /// Where the records and their paths live: meant to be an arena that outlives the calls.
    a: Allocator,
    /// One record per call, in the order of the calls.
    records: std.ArrayList(Record) = .empty,

    pub const Op = enum { read, list, stat, digest };

    /// What a call saw.
    pub const Seen = union(enum) {
        digest: module.Digest,
        /// `digest` of a file whose digest the wrapped tree does not know.
        unknown,
        /// The call failed with this class.
        failed: module.Class,
    };

    pub const Record = struct { op: Op, path: []const u8, seen: Seen };

    pub fn init(a: Allocator, inner: module.Tree) Recording {
        return .{ .inner = inner, .a = a };
    }

    pub fn tree(self: *Recording) module.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: module.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn keep(self: *Recording, op: Op, path: []const u8, seen: Seen) Allocator.Error!void {
        try self.records.append(self.a, .{ .op = op, .path = try self.a.dupe(u8, path), .seen = seen });
    }

    /// Records the failure of a call, unless it ran out of memory, and answers its error.
    fn failed(self: *Recording, op: Op, path: []const u8, failure: *const Failure, e: Error) Error {
        if (e == error.TreeFailed) self.keep(op, path, .{ .failed = failure.class }) catch |oom| return oom;
        return e;
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8 {
        const self: *Recording = @ptrCast(@alignCast(ptr));
        const bytes = self.inner.read(a, path, failure) catch |e| return self.failed(.read, path, failure, e);
        try self.keep(.read, path, .{ .digest = module.sha256(bytes) });
        return bytes;
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const module.Entry {
        const self: *Recording = @ptrCast(@alignCast(ptr));
        const entries = self.inner.list(a, path, failure) catch |e| return self.failed(.list, path, failure, e);
        try self.keep(.list, path, .{ .digest = module.listingDigest(entries) });
        return entries;
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!module.Stat {
        const self: *Recording = @ptrCast(@alignCast(ptr));
        const s = self.inner.stat(a, path, failure) catch |e| return self.failed(.stat, path, failure, e);
        try self.keep(.stat, path, .{ .digest = module.statDigest(s) });
        return s;
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?module.Digest {
        const self: *Recording = @ptrCast(@alignCast(ptr));
        const d = self.inner.digest(a, path, failure) catch |e| return self.failed(.digest, path, failure, e);
        try self.keep(.digest, path, if (d) |known| .{ .digest = known } else .unknown);
        return d;
    }
};
