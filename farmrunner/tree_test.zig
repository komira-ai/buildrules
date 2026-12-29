//! The input tree encoder through the C ABI's `Api`: over a small tree whose folder records the test writes.
const std = @import("std");
const buck2_graph = @import("buck2_graph");
const capi = @import("capi.zig");
const kit = @import("testkit.zig");
const store = @import("store");
const t = std.testing;
const tstr = store.tstr;

fn expect(code: capi.Code, got: i32) !void {
    if (@intFromEnum(code) != got) std.debug.print("the last error is {s}\n", .{capi.lastError()});
    try t.expectEqual(@intFromEnum(code), got);
}

const Encoded = struct { list: []const u8, digest: [32]u8 };

/// A tree handle over a captured repository: the tree's root is a run's.
const Fixture = struct {
    w: kit.World,
    api: capi.Api,
    root: [32]u8,

    fn init(f: *Fixture) !void {
        try f.w.init();
        errdefer f.w.deinit();
        f.api = .{ .gpa = t.allocator };
        const client = @import("client");
        const tree = @import("tree");
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var repo = try f.w.repo.dir.openDir(".", .{ .iterate = true });
        defer repo.close();
        var files = tree.DirTree.init(repo);
        var objects = buck2_graph.graph.DirStore.init(t.allocator, f.w.store.dir);
        var refusal: client.capture.Refusal = .{};
        f.root = (try client.capture.capture(arena.allocator(), t.allocator, objects.store(), &files, .{}, &refusal)).root;
    }

    fn deinit(f: *Fixture) void {
        f.api.deinit();
        f.w.deinit();
    }

    fn open(f: *Fixture) !u64 {
        var h: u64 = 0;
        try expect(.ok, f.api.treeOpen(capi.abi_version, f.w.store_path.ptr, f.w.store_path.len, &f.root, &h));
        return h;
    }

    fn encode(f: *Fixture, h: u64) !Encoded {
        var p: ?[*]const u8 = null;
        var n: usize = 0;
        var e: Encoded = undefined;
        try expect(.ok, f.api.treeEncode(h, &p, &n, &e.digest));
        e.list = p.?[0..n];
        return e;
    }

    fn message(f: *Fixture, h: u64) ![]const u8 {
        var p: ?[*]const u8 = null;
        var n: usize = 0;
        try expect(.ok, f.api.message(h, &p, &n));
        return if (n == 0) "" else p.?[0..n];
    }
};

fn add(f: *Fixture, h: u64, path: []const u8) !void {
    try expect(.ok, f.api.treeAddPath(h, path.ptr, path.len));
}

test "farmrunner tree: the list is engine/store's of the same paths and files, whatever the order they are added in" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const sha: [32]u8 = @splat(0xab);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var objects = buck2_graph.graph.DirStore.init(t.allocator, f.w.store.dir);
    var refusal: store.input_tree.Refusal = .{};
    const want = try store.inputTree(arena.allocator(), objects.store(), f.root, &.{ "RULES.toml", "p" }, &.{.{ .path = "out/o.txt", .sha256 = sha, .size = 3, .mode = 0o755 }}, &refusal);

    const h = try f.open();
    defer _ = f.api.close(h);
    try add(&f, h, "RULES.toml");
    try expect(.ok, f.api.treeAddFile(h, "out/o.txt", 9, &sha, 3, 0o755));
    try add(&f, h, "p");
    const got = try f.encode(h);
    try t.expectEqualSlices(u8, want.bytes, got.list);
    try t.expectEqualSlices(u8, &want.digest, &got.digest);

    const other = try f.open();
    defer _ = f.api.close(other);
    try add(&f, other, "p");
    try add(&f, other, "RULES.toml");
    try expect(.ok, f.api.treeAddFile(other, "out/o.txt", 9, &sha, 3, 0o755));
    try t.expectEqualSlices(u8, want.bytes, (try f.encode(other)).list);
    try t.expectEqualStrings("", try f.message(other));
}

test "farmrunner tree: what a list cannot hold is a code, and the message names it" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const sha: [32]u8 = @splat(0xab);
    var p: ?[*]const u8 = null;
    var n: usize = 0;
    var d: [32]u8 = undefined;
    const long = "n" ** 256;
    const cases = [_]struct { ?[]const u8, ?[]const u8, capi.Code, []const u8 }{
        .{ "p/none", null, .path_missing, "PathMissing p/none" },
        .{ "p/a.txt/x", null, .path_missing, "PathThroughFile p/a.txt/x" },
        .{ null, "a/../b", .bad_file, "ExtraBadPath a/../b" },
        .{ "p", "p/a.txt", .bad_file, "ExtraCollidesWithTree p/a.txt" },
        .{ null, long, .too_large, "NameTooLong " ++ long },
    };
    for (cases) |c| {
        const h = try f.open();
        defer _ = f.api.close(h);
        if (c[0]) |path| try add(&f, h, path);
        if (c[1]) |path| try expect(.ok, f.api.treeAddFile(h, path.ptr, path.len, &sha, 3, 0o644));
        try expect(c[2], f.api.treeEncode(h, &p, &n, &d));
        try t.expectEqualStrings(c[3], try f.message(h));
    }

    // A root the store lacks.
    var h: u64 = 0;
    const none: [32]u8 = @splat(1);
    try expect(.ok, f.api.treeOpen(capi.abi_version, f.w.store_path.ptr, f.w.store_path.len, &none, &h));
    try add(&f, h, "p");
    try expect(.bad_record, f.api.treeEncode(h, &p, &n, &d));
    try t.expectEqualStrings("RecordMissing " ++ comptime tstr.keyOf(@splat(1)), try f.message(h));
    try expect(.ok, f.api.close(h));
}

test "farmrunner tree: a store that is no directory, a read that fails, a bad argument and a closed handle are codes" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const sha: [32]u8 = @splat(0xab);
    var h: u64 = 0;
    var p: ?[*]const u8 = null;
    var n: usize = 0;
    var d: [32]u8 = undefined;
    try expect(.other, f.api.treeOpen(capi.abi_version, "no/such/directory", 17, &f.root, &h));
    try t.expectEqualStrings("FileNotFound", std.mem.span(capi.lastError()));
    try expect(.bad_argument, f.api.treeOpen(capi.abi_version, ".", 1, null, &h));
    try expect(.bad_argument, f.api.treeOpen(capi.abi_version, ".", 1, &f.root, null));
    try expect(.bad_argument, f.api.treeOpen(capi.abi_version, null, 1, &f.root, &h));
    h = try f.open();
    try expect(.bad_argument, f.api.treeAddPath(h, null, 1));
    try expect(.bad_argument, f.api.treeAddFile(h, null, 1, &sha, 3, 0o644));
    try expect(.bad_argument, f.api.treeAddFile(h, "x", 1, null, 3, 0o644));
    try expect(.bad_argument, f.api.treeAddFile(h, "x", 1, &sha, 3, 0o10000));
    try expect(.bad_argument, f.api.treeEncode(h, null, &n, &d));
    try expect(.bad_argument, f.api.treeEncode(h, &p, null, &d));
    try expect(.bad_argument, f.api.treeEncode(h, &p, &n, null));
    // A run is asked of a tree's handle.
    try expect(.invalid_handle, f.api.runBegin(h));

    try add(&f, h, "p");
    // A directory where the root record was: the read fails, and not because nothing is there.
    const key = tstr.keyOf(f.root);
    try f.w.store.dir.deleteFile(&key);
    try f.w.store.dir.makePath(&key);
    try expect(.other, f.api.treeEncode(h, &p, &n, &d));
    try t.expectEqualStrings("", try f.message(h));

    try expect(.ok, f.api.close(h));
    try expect(.invalid_handle, f.api.treeAddPath(h, "p", 1));
    try expect(.invalid_handle, f.api.treeAddFile(h, "x", 1, &sha, 3, 0o644));
    try expect(.invalid_handle, f.api.treeEncode(h, &p, &n, &d));
}

fn wholeList(gpa: std.mem.Allocator, f: *Fixture) !void {
    var api: capi.Api = .{ .gpa = gpa };
    defer api.deinit();
    const sha: [32]u8 = @splat(0xab);
    var h: u64 = 0;
    var p: ?[*]const u8 = null;
    var n: usize = 0;
    var d: [32]u8 = undefined;
    const oom = @intFromEnum(capi.Code.out_of_memory);
    if (api.treeOpen(capi.abi_version, f.w.store_path.ptr, f.w.store_path.len, &f.root, &h) == oom) return error.OutOfMemory;
    defer _ = api.close(h);
    // Longer than what the arena has left, so the message that names it asks for memory of its own.
    const long = "p/" ++ "x" ** (1 << 20);
    for ([_]i32{ api.treeAddPath(h, "p", 1), api.treeAddFile(h, "o", 1, &sha, 3, 0o644), api.treeAddPath(h, long, long.len) }) |c| if (c == oom) return error.OutOfMemory;
    if (api.treeEncode(h, &p, &n, &d) == oom) return error.OutOfMemory;
}

test "farmrunner tree: an allocation that fails in any call is out of memory, and nothing leaks" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try t.checkAllAllocationFailures(t.allocator, wholeList, .{&f});
}

test "farmrunner tree: the exported functions answer as the Api they wrap" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const sha: [32]u8 = @splat(0xab);
    var h: u64 = 0;
    var p: ?[*]const u8 = null;
    var n: usize = 0;
    var d: [32]u8 = undefined;
    try expect(.ok, capi.fr_tree_open(capi.abi_version, f.w.store_path.ptr, f.w.store_path.len, &f.root, &h));
    try expect(.ok, capi.fr_tree_add_path(h, "p", 1));
    try expect(.ok, capi.fr_tree_add_file(h, "o", 1, &sha, 3, 0o644));
    try expect(.ok, capi.fr_tree_encode(h, &p, &n, &d));
    try t.expect(n > 0);
    try expect(.ok, capi.fr_message(h, &p, &n));
    try t.expectEqual(@as(usize, 0), n);
    try expect(.ok, capi.fr_close(h));

    var c: [4]u64 = undefined;
    try expect(.ok, capi.fr_run_open(capi.abi_version, &h));
    try expect(.ok, capi.fr_run_set(h, 5, "ann", 3));
    try expect(.bad_option, capi.fr_run_begin(h));
    try t.expectEqualStrings("BadOption", std.mem.span(capi.fr_last_error()));
    try expect(.wrong_state, capi.fr_run_tree(h, &d));
    try expect(.wrong_state, capi.fr_run_build(h, "//p:", 4));
    try expect(.wrong_state, capi.fr_run_summary(h, &c[0], &c[1], &c[2], &c[3]));
    try expect(.ok, capi.fr_close(h));
}
