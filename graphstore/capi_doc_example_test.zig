//! ownership_doc_example_runs: the C example of docs/capi.md (its ```c block), compiled against graphstore.h and the built libgraphstore.so
//! with every warning an error, runs over a directory store whose table `deps` of space `main` holds `a`, `b` and `c`, exits 0 and prints
//! exactly the ```text block the document shows after it. Red if the document's example stops compiling against the header, or the library
//! answers other than the document says (a view not held until the next call, a parent closed under its child, a closed handle followed).
const std = @import("std");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const G = @import("graph_testkit.zig");
const CK = @import("capi_c_kit.zig");
const t = std.testing;

const doc = @embedFile("docs/capi.md");

/// The text of the first block of `text` opened by `open` (such as "```c\n"), with its last newline.
fn block(text: []const u8, open: []const u8) ![]const u8 {
    const start = (std.mem.indexOf(u8, text, open) orelse return error.NoBlock) + open.len;
    const len = std.mem.indexOf(u8, text[start..], "```\n") orelse return error.NoBlock;
    return text[start..][0..len];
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

    var work = t.tmpDir(.{});
    defer work.cleanup();
    const work_path = try work.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(work_path);
    const r = try CK.buildAndRun(work.dir, work_path, try block(doc, "```c\n"), &.{store_path});
    defer t.allocator.free(r.stdout);
    defer t.allocator.free(r.stderr);
    try CK.expectOutput(r, try block(doc, "```text\n"));
}

test "ownership_doc_example_runs: the block reader finds a block and says when there is none" {
    try t.expectEqualStrings("x\n", try block("a\n```c\nx\n```\n", "```c\n"));
    try t.expectError(error.NoBlock, block("a\n```text\nx\n```\n", "```c\n"));
    try t.expectError(error.NoBlock, block("```c\nx\n", "```c\n"));
}
