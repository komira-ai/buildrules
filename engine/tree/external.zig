//! `ExternalTree`: the tree of an external cell of RULES.toml (`[external_cells]`), mounted read-only. It answers every call by the tree
//! it wraps (the directory the archive of the pinned commit unpacks to, or a tree in memory in the tests), but only once that tree is the
//! tree RULES.toml pins. Before its first answer it lists every file of the wrapped tree, takes the SHA-256 of each (the wrapped tree's
//! `digest` when it knows it, else the SHA-256 of the bytes it reads) and hands them to `rules_toml.verifyTree`. A tree that is not the
//! pinned one fails every call with class `unpinned` and the message of rules_toml, which names both digests; so does a tree holding a
//! symlink, a FIFO, a socket or a device, which no digest of a tree covers.
//!
//! The check runs once: its answer is kept and every later call answers by it. A check that failed otherwise (a call of the wrapped tree
//! failed, or memory ran out) is not kept, and runs again at the next call. The calls of the check go to the wrapped tree: a `Recording`
//! around an `ExternalTree` records what its caller read, not the check.
//!
//! Read-only: `Tree` has four calls, all of which read (`read`, `list`, `stat`, `digest`), and this type adds no other call, so a write
//! through either does not compile (external_test.zig holds both lists of members).

const std = @import("std");
const rules_toml = @import("rules_toml");
const module = @import("tree.zig");
const Allocator = std.mem.Allocator;
const Error = module.Error;
const Failure = module.Failure;

pub const ExternalTree = struct {
    inner: module.Tree,
    rules: *const rules_toml.Rules,
    /// The cell's entry in `rules`.
    cell: *const rules_toml.ExternalCell,
    /// Where the kept answer of the check lives: meant to be an arena that outlives the calls.
    a: Allocator,
    state: State = .unchecked,

    const State = union(enum) {
        unchecked,
        /// The tree is the pinned one: its digest.
        pinned: module.Digest,
        /// The tree is refused: the path at fault (empty for the whole tree) and the message, both allocated from `a`.
        refused: struct { input: []const u8, message: []const u8 },
    };

    /// The tree of the external cell `cell` of `rules`, answered by `inner` once it is the pinned tree. `a` holds the kept answer.
    pub fn init(a: Allocator, inner: module.Tree, rules: *const rules_toml.Rules, cell: *const rules_toml.ExternalCell) ExternalTree {
        return .{ .inner = inner, .rules = rules, .cell = cell, .a = a };
    }

    pub fn tree(self: *ExternalTree) module.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: module.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    /// The digest of the tree once it is the pinned one (the check of the module comment, run at the first call only); else the call
    /// fails. The check's lists, reads and messages are allocated from `a`.
    pub fn verify(self: *ExternalTree, a: Allocator, failure: *Failure) Error!module.Digest {
        switch (self.state) {
            .pinned => |d| return d,
            .refused => |r| return module.fail(a, failure, .unpinned, r.input, &.{r.message}),
            .unchecked => {},
        }
        var files: std.ArrayList(rules_toml.TreeFile) = .empty;
        try self.walk(a, "", &files, failure);
        var refusal: rules_toml.Refusal = .{};
        const d = rules_toml.verifyTree(a, self.rules, self.cell, files.items, &refusal) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidRules => return self.refuse(a, failure, "", refusal.message),
        };
        self.state = .{ .pinned = d };
        return d;
    }

    /// Keeps the refusal of the tree (`input`, `message`), and fails the call with it.
    fn refuse(self: *ExternalTree, a: Allocator, failure: *Failure, input: []const u8, message: []const u8) Error {
        const kept_input = self.a.dupe(u8, input) catch return error.OutOfMemory;
        const kept_message = self.a.dupe(u8, message) catch return error.OutOfMemory;
        self.state = .{ .refused = .{ .input = kept_input, .message = kept_message } };
        return module.fail(a, failure, .unpinned, kept_input, &.{kept_message});
    }

    /// Adds every file below the directory `dir` of the wrapped tree, with its digest, to `files`.
    fn walk(self: *ExternalTree, a: Allocator, dir: []const u8, files: *std.ArrayList(rules_toml.TreeFile), failure: *Failure) Error!void {
        for (try self.inner.list(a, dir, failure)) |e| {
            const path = try module.join(a, dir, e.name);
            switch (e.kind) {
                .directory => try self.walk(a, path, files, failure),
                .file => try files.append(a, .{ .path = path, .sha256 = try self.fileDigest(a, path, failure) }),
                .symlink, .other => {
                    const line = try std.fmt.allocPrint(a, "{d}", .{self.cell.line});
                    return self.refuse(a, failure, path, try std.mem.concat(a, u8, &.{
                        self.rules.file, ":", line, ": external_cells.", self.cell.name, ": the tree of the external cell `", self.cell.name, "` holds `", path,
                        "`, ", module.describe(e.kind), ", which no digest of a tree covers: the tree is refused",
                    }));
                },
            }
        }
    }

    fn fileDigest(self: *ExternalTree, a: Allocator, path: []const u8, failure: *Failure) Error!module.Digest {
        if (try self.inner.digest(a, path, failure)) |known| return known;
        return module.sha256(try self.inner.read(a, path, failure));
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8 {
        const self: *ExternalTree = @ptrCast(@alignCast(ptr));
        _ = try self.verify(a, failure);
        return self.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const module.Entry {
        const self: *ExternalTree = @ptrCast(@alignCast(ptr));
        _ = try self.verify(a, failure);
        return self.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!module.Stat {
        const self: *ExternalTree = @ptrCast(@alignCast(ptr));
        _ = try self.verify(a, failure);
        return self.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?module.Digest {
        const self: *ExternalTree = @ptrCast(@alignCast(ptr));
        _ = try self.verify(a, failure);
        return self.inner.digest(a, path, failure);
    }
};
