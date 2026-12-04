//! ownership_doc_example_runs: the C examples of docs/capi.md (its ```c blocks), compiled against graphstore.h and the built
//! libgraphstore.so with every warning an error, each exit 0 and print exactly the ```text block the document shows after them: the reading
//! example over a directory store whose table `deps` of space `main` holds `a`, `b` and `c`; the writing example over an empty directory
//! store. Red if the document's examples stop compiling against the header, or the library answers other than the document says (a view not
//! held until the next call, a parent closed under its child, a closed handle followed, a refused put or a stale commit taken).
const std = @import("std");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const G = @import("graph_testkit.zig");
const CK = @import("capi_c_kit.zig");
const t = std.testing;

const doc = @embedFile("docs/capi.md");

/// The text of block `n` (from 0) of `text` opened by `open` (such as "```c\n"), with its last newline.
fn block(text: []const u8, open: []const u8, n: usize) ![]const u8 {
    var from: usize = 0;
    var i: usize = 0;
    while (true) : (i += 1) {
        const start = (std.mem.indexOfPos(u8, text, from, open) orelse return error.NoBlock) + open.len;
        const len = std.mem.indexOf(u8, text[start..], "```\n") orelse return error.NoBlock;
        if (i == n) return text[start..][0..len];
        from = start + len;
    }
}

/// Runs C block `n` of the document over the store at `store_path` and expects it to print text block `n`.
fn runBlock(n: usize, store_path: []const u8) !void {
    var work = t.tmpDir(.{});
    defer work.cleanup();
    const work_path = try work.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(work_path);
    const r = try CK.buildAndRun(work.dir, work_path, try block(doc, "```c\n", n), &.{store_path});
    defer t.allocator.free(r.stdout);
    defer t.allocator.free(r.stderr);
    try CK.expectOutput(r, try block(doc, "```text\n", n));
}

test "ownership_doc_example_runs: the document's C example prints what the document says" {
    var store_dir = t.tmpDir(.{});
    defer store_dir.cleanup();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ds = os.DirStore.init(t.allocator, store_dir.dir);
    const st = ds.store();
    const deps = try G.putTable(arena.allocator(), st, "deps", .base, 1, &.{
        .{ .key = "a", .value = "\x00alpha" },
        .{ .key = "b", .value = "\x00beta" },
        .{ .key = "c", .value = "\x00gamma" },
    });
    const d = try mf.put(t.allocator, st, "main", &.{ .trunk = 1, .tables = &.{deps}, .schema = &.{.{ .table = "deps", .version = 1 }} });
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 1, .manifest = d });
    const store_path = try store_dir.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(store_path);
    try runBlock(0, store_path);
}

test "ownership_doc_example_runs: the document's writing example prints what the document says" {
    var store_dir = t.tmpDir(.{});
    defer store_dir.cleanup();
    const store_path = try store_dir.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(store_path);
    try runBlock(1, store_path);
}

test "ownership_doc_example_runs: the block reader finds a block and says when there is none" {
    const two = "a\n```c\nx\n```\nb\n```text\ny\n```\n```c\nz\n```\n";
    try t.expectEqualStrings("x\n", try block(two, "```c\n", 0));
    try t.expectEqualStrings("z\n", try block(two, "```c\n", 1));
    try t.expectEqualStrings("y\n", try block(two, "```text\n", 0));
    try t.expectError(error.NoBlock, block(two, "```c\n", 2));
    try t.expectError(error.NoBlock, block("a\n```text\nx\n```\n", "```c\n", 0));
    try t.expectError(error.NoBlock, block("```c\nx\n", "```c\n", 0));
}
