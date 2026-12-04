//! c_program_writes_table_read_back_by_zig_api: a C program (testdata/capi_writes_table.c), compiled against graphstore.h and linked with
//! the built libgraphstore.so, writes a table of four rows into an empty directory store (an out-of-order and a duplicate put refused by
//! their codes on the way) and commits the first manifest of space `main` at trunk 7, listing the table as the base of `deps`. The layer
//! digest it prints is the one `table.TableWriter` gives the same rows, and the manifest digest the one `manifest.encode` gives the manifest
//! that lists that layer; the Zig reader (`GraphReader` at the head) finds the head at trunk 7 naming that manifest and reads every row back
//! by scan and by point read. Calls on a finished or committed builder are refused as closed handles. Red if the library writes another
//! table or manifest than the Zig writer, misses the head, or a function called through the header answers other than the library does.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const rd = @import("reader.zig");
const CK = @import("capi_c_kit.zig");
const t = std.testing;

const rows = [_]T.Entry{
    .{ .key = "lib/a", .value = "\x00alpha" },
    .{ .key = "lib/b", .value = "\x00beta" },
    .{ .key = "lib/b/c", .value = "\x00gamma" },
    .{ .key = "tools/x", .value = "\x00delta" },
};

test "c_program_writes_table_read_back_by_zig_api: the C program's table and manifest are the Zig writer's, and read back" {
    var store_dir = t.tmpDir(.{});
    defer store_dir.cleanup();
    const store_path = try store_dir.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(store_path);
    var work = t.tmpDir(.{});
    defer work.cleanup();
    const work_path = try work.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(work_path);

    const table_bytes = try K.buildFrom(&rows, .{});
    defer t.allocator.free(table_bytes);
    const layer = os.tagOf(table_bytes);
    const key = try std.fmt.allocPrint(t.allocator, "cas/l/{x}", .{layer[0..]});
    defer t.allocator.free(key);
    const ref = mf.TableRef{
        .name = "deps",
        .level = 1,
        .key = key,
        .sha256 = layer,
        .size = table_bytes.len,
        .first_key = "lib/a",
        .last_key = "tools/x",
        .kind = .base,
    };
    const manifest_bytes = try mf.encode(t.allocator, &.{ .trunk = 7, .tables = &.{ref}, .schema = &.{.{ .table = "deps", .version = 1 }} });
    defer t.allocator.free(manifest_bytes);
    const manifest = os.tagOf(manifest_bytes);

    const want = try std.fmt.allocPrint(t.allocator,
        \\out of order 60 KeyOrder
        \\duplicate 61 DuplicateKey
        \\layer {x}
        \\put after finish 10
        \\manifest {x}
        \\commit after commit 10
        \\close store 0
        \\
    , .{ layer[0..], manifest[0..] });
    defer t.allocator.free(want);
    const r = try CK.buildAndRun(work.dir, work_path, @embedFile("testdata/capi_writes_table.c"), &.{store_path});
    defer t.allocator.free(r.stdout);
    defer t.allocator.free(r.stderr);
    try CK.expectOutput(r, want);

    var ds = os.DirStore.init(t.allocator, store_dir.dir);
    const st = ds.store();
    try t.expectEqual(hd.Head{ .trunk = 7, .manifest = manifest }, (try hd.read(t.allocator, st, "main")).head);
    var reader = try rd.GraphReader.open(t.allocator, st, "main", .head);
    defer reader.deinit();
    try t.expectEqual(@as(?mf.Digest, null), reader.manifest().parent_manifest);
    var scan = try reader.scan("deps", "", null);
    defer scan.deinit();
    for (rows) |row| {
        const e = (try scan.next()) orelse return error.TestMissingRow;
        try t.expectEqualStrings(row.key, e.key);
        try t.expectEqualSlices(u8, row.value, e.value);
    }
    try t.expectEqual(@as(?T.Entry, null), try scan.next());
    for (rows) |row| try t.expectEqualSlices(u8, row.value, (try reader.get("deps", row.key)).?);
    try t.expectEqual(@as(?[]const u8, null), try reader.get("deps", "lib"));
}
