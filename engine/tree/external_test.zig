//! `ExternalTree` over trees written here: a fixture of the prelude pinned in a RULES.toml written here, the same fixture with one byte of
//! one file edited, with a file added or removed, with a symlink, and behind a tree whose calls fail; the check running once; the members of
//! `Tree` and `ExternalTree`, none of which writes; and every allocation failing in turn. loader_test.zig shares the fixture.
//!
//! The digests in hex were computed with coreutils, apart from this code: `find . -type f | sed 's|^\./||' | LC_ALL=C sort | xargs
//! sha256sum | sha256sum` in a directory holding the fixture's files.

const std = @import("std");
const module = @import("tree.zig");
const rules_toml = @import("rules_toml");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The digest of the fixture prelude, and of the fixture with `pass` edited to `pasS` in rules.bzl (one byte).
pub const fixture_digest = "8aac53efda42e21a6c4c1c4dfb01b617673afd585bbc74677d330b8529b0bb0d";
pub const edited_digest = "57a015481059b9d2c69328a75985cda3e7c929b98eb718c6bc3c160eba964e77";

/// The RULES.toml of the tests: two cells, the prelude pinned to the fixture (its table at line 5, its `sha256` at line 8), another
/// external cell, and an alias of the prelude.
pub const rules_src =
    \\[cells]
    \\root = "."
    \\lib = "lib"
    \\
    \\[external_cells.prelude]
    \\git = "https://github.com/facebook/buck2.git"
    \\commit = "6507dd157a6f81a810c48583edf1758dd0c337c5"
    \\sha256 = "8aac53efda42e21a6c4c1c4dfb01b617673afd585bbc74677d330b8529b0bb0d"
    \\subdir = "prelude"
    \\
    \\[external_cells.other]
    \\git = "https://github.com/example/other.git"
    \\commit = "0123456789abcdef0123456789abcdef01234567"
    \\sha256 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    \\
    \\[cell_aliases]
    \\config = "prelude"
    \\
;

/// The refusal of the edited fixture, as rules_toml words it.
pub const edited_refusal = "RULES.toml:8: external_cells.prelude.sha256: the tree of the external cell `prelude` (https://github.com/facebook/buck2.git at " ++
    "6507dd157a6f81a810c48583edf1758dd0c337c5, directory `prelude`) has the SHA-256 " ++ edited_digest ++ ", not the pinned " ++ fixture_digest ++
    ": a tree that is not the pinned one is refused";

pub fn loadRules(a: Allocator) !rules_toml.Rules {
    var refusal: rules_toml.Refusal = .{};
    return rules_toml.load(a, "RULES.toml", rules_src, &refusal);
}

/// The external cell `name` of `rules`.
pub fn cellOf(rules: *const rules_toml.Rules, name: []const u8) !*const rules_toml.ExternalCell {
    for (rules.external_cells) |*c| {
        if (std.mem.eql(u8, c.name, name)) return c;
    }
    return error.NoSuchCell;
}

/// The fixture prelude: three files, one in a directory. `edited` changes one byte of rules.bzl.
pub fn prelude(a: Allocator, edited: bool) !module.MemTree {
    var m = try module.MemTree.init(a);
    try m.addFile("rules.bzl", if (edited) "def f():\n    pasS\n" else "def f():\n    pass\n");
    try m.addFile("cxx/cxx.bzl", "x = 1\n");
    try m.addFile("cxx.bzl", "y = 2\n");
    return m;
}

const ops = [_]kit.Op{ .read, .list, .stat, .digest };

/// A tree that answers by `inner`, except that `digest` answers null when `unknown` (as a directory of the machine does), and the call
/// `op` of `path` fails `left` times (class `unreadable`).
const Faulty = struct {
    inner: module.Tree,
    unknown: bool = false,
    op: ?kit.Op = null,
    path: []const u8 = "",
    left: usize = 0,

    fn tree(self: *Faulty) module.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: module.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn hit(self: *Faulty, a: Allocator, op: kit.Op, path: []const u8, failure: *module.Failure) module.Error!void {
        const fails = if (self.op) |o| o == op and self.left > 0 and std.mem.eql(u8, self.path, path) else false;
        if (!fails) return;
        self.left -= 1;
        return module.fail(a, failure, .unreadable, path, &.{ "cannot read `", path, "`: InputOutput" });
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *module.Failure) module.Error![]const u8 {
        const self: *Faulty = @ptrCast(@alignCast(ptr));
        try self.hit(a, .read, path, failure);
        return self.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *module.Failure) module.Error![]const module.Entry {
        const self: *Faulty = @ptrCast(@alignCast(ptr));
        try self.hit(a, .list, path, failure);
        return self.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *module.Failure) module.Error!module.Stat {
        const self: *Faulty = @ptrCast(@alignCast(ptr));
        try self.hit(a, .stat, path, failure);
        return self.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *module.Failure) module.Error!?module.Digest {
        const self: *Faulty = @ptrCast(@alignCast(ptr));
        try self.hit(a, .digest, path, failure);
        const known = try self.inner.digest(a, path, failure);
        return if (self.unknown) null else known;
    }
};

test "external cell: the pinned fixture tree answers every call, and its digest is the sha256sum manifest's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try loadRules(a);
    var mem = try prelude(a, false);
    var ext = module.ExternalTree.init(a, mem.tree(), &rules, try cellOf(&rules, "prelude"));
    const tr = ext.tree();
    try t.expectEqualStrings("read ok def f():\n    pass\n", try kit.call(a, tr, .read, "rules.bzl"));
    try t.expectEqualStrings("list ok cxx directory 0, cxx.bzl file 6, rules.bzl file 18", try kit.call(a, tr, .list, ""));
    try t.expectEqualStrings("stat ok file 6", try kit.call(a, tr, .stat, "cxx/cxx.bzl"));
    try t.expectEqualStrings("digest ok " ++ "f469842763db3981070764f968bbc779cb0779f326e386b99bbe3431f8f30c49", try kit.call(a, tr, .digest, "cxx.bzl"));
    var f: module.Failure = .{};
    try t.expectEqualStrings(fixture_digest, &std.fmt.bytesToHex(try ext.verify(a, &f), .lower));
    // A call of the wrapped tree that fails, fails the same way through the mount.
    try t.expectEqualStrings("read failed not_found: `nope.bzl` does not exist in the tree", try kit.call(a, tr, .read, "nope.bzl"));
}

test "external cell: one byte edited in one file of the fixture tree is refused at every call, naming both digests" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try loadRules(a);
    var mem = try prelude(a, true);
    var ext = module.ExternalTree.init(a, mem.tree(), &rules, try cellOf(&rules, "prelude"));
    for ([_][]const u8{ "rules.bzl", "cxx.bzl", "" }) |path| {
        for (ops) |op| {
            try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ @tagName(op), " failed unpinned: ", edited_refusal }), try kit.call(a, ext.tree(), op, path));
        }
    }
    var f: module.Failure = .{};
    try t.expectError(error.TreeFailed, ext.verify(a, &f));
    try t.expectEqual(module.Class.unpinned, f.class);
    try t.expectEqualStrings("", f.input);
}

test "external cell: a file added to or removed from the fixture tree is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try loadRules(a);
    var added = try prelude(a, false);
    try added.addFile("cxx/new.bzl", "");
    var removed = try module.MemTree.init(a);
    try removed.addFile("rules.bzl", "def f():\n    pass\n");
    try removed.addFile("cxx.bzl", "y = 2\n");
    // An empty directory is not part of the digest: the fixture with one more empty directory is the pinned tree.
    var empty_dir = try prelude(a, false);
    try empty_dir.addDir("cxx/empty");
    for ([_]*module.MemTree{ &added, &removed }) |m| {
        var ext = module.ExternalTree.init(a, m.tree(), &rules, try cellOf(&rules, "prelude"));
        var f: module.Failure = .{};
        try t.expectError(error.TreeFailed, ext.verify(a, &f));
        try t.expectEqual(module.Class.unpinned, f.class);
        try t.expect(std.mem.indexOf(u8, f.message, ", not the pinned " ++ fixture_digest ++ ":") != null);
    }
    var with_dir = module.ExternalTree.init(a, empty_dir.tree(), &rules, try cellOf(&rules, "prelude"));
    var with_dir_failure: module.Failure = .{};
    try t.expectEqualStrings(fixture_digest, &std.fmt.bytesToHex(try with_dir.verify(a, &with_dir_failure), .lower));
}

test "external cell: a symlink in the tree is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try loadRules(a);
    var mem = try prelude(a, false);
    try mem.addSymlink("cxx/link.bzl", "../rules.bzl");
    var ext = module.ExternalTree.init(a, mem.tree(), &rules, try cellOf(&rules, "prelude"));
    const want = "RULES.toml:5: external_cells.prelude: the tree of the external cell `prelude` holds `cxx/link.bzl`, a symlink, which no digest of " ++
        "a tree covers: the tree is refused";
    try t.expectEqualStrings("read failed unpinned: " ++ want, try kit.call(a, ext.tree(), .read, "rules.bzl"));
    var f: module.Failure = .{};
    try t.expectError(error.TreeFailed, ext.verify(a, &f));
    try t.expectEqualStrings("cxx/link.bzl", f.input);
    try t.expectEqualStrings(want, f.message);
}

test "external cell: the check runs once, at the first call, and a refusal is kept; the check's calls are not the caller's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try loadRules(a);
    for ([_]bool{ false, true }) |edited| {
        var mem = try prelude(a, edited);
        var inner = module.Recording.init(a, mem.tree());
        var ext = module.ExternalTree.init(a, inner.tree(), &rules, try cellOf(&rules, "prelude"));
        var outer = module.Recording.init(a, ext.tree());
        _ = try kit.call(a, outer.tree(), .read, "rules.bzl");
        // The check: each directory listed, each file's digest taken (the memory tree knows them), in the order of the walk.
        const check = [_]struct { module.Recording.Op, []const u8 }{ .{ .list, "" }, .{ .list, "cxx" }, .{ .digest, "cxx/cxx.bzl" }, .{ .digest, "cxx.bzl" }, .{ .digest, "rules.bzl" } };
        for (check, inner.records.items[0..check.len]) |want, got| {
            try t.expectEqual(want[0], got.op);
            try t.expectEqualStrings(want[1], got.path);
        }
        const after_first = inner.records.items.len;
        try t.expectEqual(@as(usize, check.len) + @intFromBool(!edited), after_first);
        _ = try kit.call(a, outer.tree(), .read, "rules.bzl");
        _ = try kit.call(a, outer.tree(), .stat, "cxx.bzl");
        // No second check: a pinned tree answers the two calls by the wrapped tree, a refused one answers them by the kept refusal.
        try t.expectEqual(after_first + if (edited) @as(usize, 0) else 2, inner.records.items.len);
        // The caller's recording holds its three calls, not the check's.
        try t.expectEqual(@as(usize, 3), outer.records.items.len);
    }
}

test "external cell: a file whose digest the wrapped tree does not know is read and hashed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try loadRules(a);
    for ([_]bool{ false, true }) |edited| {
        var mem = try prelude(a, edited);
        var faulty: Faulty = .{ .inner = mem.tree(), .unknown = true };
        var ext = module.ExternalTree.init(a, faulty.tree(), &rules, try cellOf(&rules, "prelude"));
        const want = if (edited) "read failed unpinned: " ++ edited_refusal else "read ok x = 1\n";
        try t.expectEqualStrings(want, try kit.call(a, ext.tree(), .read, "cxx/cxx.bzl"));
    }
}

test "external cell: a call of the wrapped tree that fails during the check fails the call, and the check runs again at the next" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try loadRules(a);
    const faults = [_]struct { kit.Op, []const u8, bool }{
        .{ .list, "", false },
        .{ .list, "cxx", false },
        .{ .digest, "cxx.bzl", false },
        .{ .read, "rules.bzl", true },
    };
    for (faults) |fault| {
        var mem = try prelude(a, false);
        var faulty: Faulty = .{ .inner = mem.tree(), .unknown = fault[2], .op = fault[0], .path = fault[1], .left = 1 };
        var ext = module.ExternalTree.init(a, faulty.tree(), &rules, try cellOf(&rules, "prelude"));
        const want = try std.mem.concat(a, u8, &.{ "stat failed unreadable: cannot read `", fault[1], "`: InputOutput" });
        try t.expectEqualStrings(want, try kit.call(a, ext.tree(), .stat, "rules.bzl"));
        try t.expectEqualStrings("stat ok file 18", try kit.call(a, ext.tree(), .stat, "rules.bzl"));
    }
}

/// Whether the public members of `T` are `want`, in order.
fn expectMembers(comptime T: type, comptime want: []const []const u8) !void {
    const decls = comptime std.meta.declarations(T);
    try t.expectEqual(want.len, decls.len);
    inline for (decls, 0..) |d, i| try t.expectEqualStrings(want[i], d.name);
}

test "external cell: read-only: Tree and ExternalTree have no member that writes, so a write through either does not compile" {
    // A write through the interface would be a call such as `tr.write(a, path, bytes, &failure)`: Zig refuses it at compile time ("no
    // field or member function named 'write'") unless `Tree` or its `VTable` grows such a member. These lists are all their members: a
    // change that adds one fails here first.
    try expectMembers(module.Tree, &.{ "VTable", "read", "list", "stat", "digest" });
    const calls = comptime std.meta.fieldNames(module.Tree.VTable);
    try t.expectEqual(@as(usize, 4), calls.len);
    inline for (.{ "read", "list", "stat", "digest" }, 0..) |want, i| try t.expectEqualStrings(want, calls[i]);
    // ExternalTree adds a constructor, the tree it answers as, and the check: nothing that reaches the wrapped tree but through those.
    try expectMembers(module.ExternalTree, &.{ "init", "tree", "verify" });
}

const Run = enum { pinned, edited, symlink };

fn everyCall(run: Run, a: Allocator) anyerror!void {
    const rules = try loadRules(a);
    var mem = try prelude(a, run == .edited);
    if (run == .symlink) try mem.addSymlink("link.bzl", "rules.bzl");
    var faulty: Faulty = .{ .inner = mem.tree(), .unknown = run == .pinned };
    var ext = module.ExternalTree.init(a, faulty.tree(), &rules, try cellOf(&rules, "prelude"));
    const got = try kit.call(a, ext.tree(), .read, "rules.bzl");
    const again = try kit.call(a, ext.tree(), .read, "rules.bzl");
    try t.expectEqualStrings(got, again);
    try t.expectEqualStrings(switch (run) {
        .pinned => "read ok def f():\n    pass\n",
        .edited => "read failed unpinned: " ++ edited_refusal,
        .symlink => "read failed unpinned: RULES.toml:5: external_cells.prelude: the tree of the external cell `prelude` holds `link.bzl`, a symlink, " ++
            "which no digest of a tree covers: the tree is refused",
    }, got);
}

test "external cell: each allocation failing in turn gives error.OutOfMemory, and then the same answers as with no failure" {
    for ([_]Run{ .pinned, .edited, .symlink }) |run| try kit.everyAllocationFails(run, everyCall);
}
