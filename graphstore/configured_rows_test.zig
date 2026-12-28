//! configured_table_rows: the bytes of table `configured`'s rows (configured_table.zig, docs/build-graph-tables.md "configured"). A node row
//! and a target row are written out byte by byte, with a read of each kind and an execution platform; every row decodes to what was encoded,
//! one with no execution platform and empty lists too. Bytes after the fields are ignored; a value cut at any byte, an unknown version, a
//! tombstone, an unknown read kind, an execution flag other than 0 and 1 and a count above the bytes left are refused by name, the last
//! before anything is allocated; an allocation that fails at each point of an encode or a decode is `OutOfMemory`.
const std = @import("std");
const ct = @import("configured_table.zig");
const keys = @import("keys.zig");
const t = std.testing;

const full = ct.Node{
    .configured = "c//p:t (c//cfg:l#00ff)",
    .label = "c//p:t",
    .rule = "c//d.bzl:r",
    .attributes = &.{.{ .name = "a", .canonical = "1" }},
    .sources = &.{ .{ .path = "p/a.c", .seen = .{ .file = @splat(1) } }, .{ .path = "p/gone", .seen = .{ .failed = "not_found" } } },
    .modules = &.{ .{ .path = "d.bzl", .seen = .{ .directory = @splat(2) } }, .{ .path = "x.bzl", .seen = .{ .other = @splat(3) } } },
    .config_keys = @splat(4),
    .configuration = .{ .name = "c//cfg:l", .hash = "00ff" },
    .engine = "e 1",
    .execution = .{ .name = "exec", .configuration = .{ .name = "c//cfg:e", .hash = "" } },
    .deps = &.{"c//p:u (c//cfg:l#00ff)"},
};

const full_bytes = "\x00" ++ "\x16c//p:t (c//cfg:l#00ff)" ++ "\x06c//p:t" ++ "\x0ac//d.bzl:r" ++
    "\x01" ++ "\x01a\x011" ++
    "\x02" ++ "\x05p/a.cf" ++ "\x01" ** 32 ++ "\x06p/gonex\x09not_found" ++
    "\x02" ++ "\x05d.bzld" ++ "\x02" ** 32 ++ "\x05x.bzlo" ++ "\x03" ** 32 ++
    "\x04" ** 32 ++
    "\x08c//cfg:l\x0400ff" ++
    "\x03e 1" ++
    "\x01\x04exec\x08c//cfg:e\x00" ++
    "\x01\x16c//p:u (c//cfg:l#00ff)";

const target = ct.Target{ .label = "c//p:t", .configured = "c//p:t (c//cfg:l#00ff)" };
const target_bytes = "\x00\x06c//p:t\x16c//p:t (c//cfg:l#00ff)";

/// `full_bytes` with the byte at `at` set to `b`, in `a`.
fn byteSet(a: std.mem.Allocator, at: usize, b: u8) ![]const u8 {
    const out = try a.dupe(u8, full_bytes);
    out[at] = b;
    return out;
}

fn expectNode(want: ct.Node, got: ct.Node) !void {
    try t.expectEqualStrings(want.configured, got.configured);
    try t.expectEqualStrings(want.label, got.label);
    try t.expectEqualStrings(want.rule, got.rule);
    try t.expectEqual(want.attributes.len, got.attributes.len);
    for (want.attributes, got.attributes) |x, y| {
        try t.expectEqualStrings(x.name, y.name);
        try t.expectEqualStrings(x.canonical, y.canonical);
    }
    for ([_][2][]const ct.Read{ .{ want.sources, got.sources }, .{ want.modules, got.modules } }) |pair| {
        try t.expectEqual(pair[0].len, pair[1].len);
        for (pair[0], pair[1]) |x, y| {
            try t.expectEqualStrings(x.path, y.path);
            try t.expectEqual(std.meta.activeTag(x.seen), std.meta.activeTag(y.seen));
            switch (x.seen) {
                .failed => |c| try t.expectEqualStrings(c, y.seen.failed),
                else => try t.expect(std.meta.eql(x.seen, y.seen)),
            }
        }
    }
    try t.expectEqualSlices(u8, &want.config_keys, &got.config_keys);
    try t.expectEqualStrings(want.configuration.name, got.configuration.name);
    try t.expectEqualStrings(want.configuration.hash, got.configuration.hash);
    try t.expectEqualStrings(want.engine, got.engine);
    try t.expectEqual(want.execution == null, got.execution == null);
    if (want.execution) |x| {
        try t.expectEqualStrings(x.name, got.execution.?.name);
        try t.expectEqualStrings(x.configuration.name, got.execution.?.configuration.name);
        try t.expectEqualStrings(x.configuration.hash, got.execution.?.configuration.hash);
    }
    try t.expectEqual(want.deps.len, got.deps.len);
    for (want.deps, got.deps) |x, y| try t.expectEqualStrings(x, y);
}

test "configured_table_rows: a node row and a target row are the document's bytes, and decode to what was encoded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nv = try ct.encodeNode(a, full);
    try t.expectEqualSlices(u8, full_bytes, nv);
    try expectNode(full, try ct.decodeNode(a, nv));

    const tv = try ct.encodeTarget(a, target);
    try t.expectEqualSlices(u8, target_bytes, tv);
    const td = try ct.decodeTarget(tv);
    try t.expectEqualStrings(target.label, td.label);
    try t.expectEqualStrings(target.configured, td.configured);

    // A node with no execution platform and every list empty: the flag 0, and each count 0.
    const bare = ct.Node{ .configured = "c//p:b (c//cfg:l#00ff)", .label = "c//p:b", .rule = "c//d.bzl:r", .config_keys = @splat(0), .configuration = .{ .name = "c//cfg:l", .hash = "" }, .engine = "" };
    const bv = try ct.encodeNode(a, bare);
    try t.expectEqualSlices(u8, "\x00\x16c//p:b (c//cfg:l#00ff)\x06c//p:b\x0ac//d.bzl:r\x00\x00\x00" ++ "\x00" ** 32 ++ "\x08c//cfg:l\x00\x00\x00\x00", bv);
    try expectNode(bare, try ct.decodeNode(a, bv));

    // The keys: the row's kind, then the h64 of the configured label or of the label.
    const h = keys.h64(full.configured);
    try t.expectEqualSlices(u8, &([_]u8{1} ++ h), &ct.key(ct.node_row, h));
    const hl = keys.h64(target.label);
    try t.expectEqualSlices(u8, &([_]u8{2} ++ hl), &ct.key(ct.target_row, hl));
    try t.expectEqualStrings("configured", ct.name);
    try t.expectEqual(@as(u32, 1), ct.version);
}

test "configured_table_rows: bytes after the fields are ignored; a cut value, another version, a bad kind or flag and a long count are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A field a later writer added.
    try expectNode(full, try ct.decodeNode(a, full_bytes ++ "\x03new"));
    try t.expectEqualStrings("c//p:t", (try ct.decodeTarget(target_bytes ++ "\x01")).label);

    // Every value cut short ends inside a field.
    for (0..full_bytes.len) |n| try t.expectError(error.BadRow, ct.decodeNode(a, full_bytes[0..n]));
    for (0..target_bytes.len) |n| try t.expectError(error.BadRow, ct.decodeTarget(target_bytes[0..n]));

    // Another version byte, and a tombstone, which a reader never decodes.
    try t.expectError(error.UnknownRowVersion, ct.decodeNode(a, "\x01" ++ full_bytes[1..]));
    try t.expectError(error.UnknownRowVersion, ct.decodeNode(a, "\xff"));
    try t.expectError(error.UnknownRowVersion, ct.decodeTarget("\xff"));

    // A read kind this table does not define: the `f` of the first source made `z`.
    try t.expectError(error.BadRow, ct.decodeNode(a, try byteSet(a, std.mem.indexOf(u8, full_bytes, "p/a.cf").? + 5, 'z')));
    // An execution flag of 2.
    try t.expectError(error.BadRow, ct.decodeNode(a, try byteSet(a, std.mem.indexOf(u8, full_bytes, "\x01\x04exec").?, 2)));

    // A count above what the bytes left can hold is refused before its list is allocated: an allocator that refuses every allocation
    // gives BadRow, not OutOfMemory.
    var none = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    try t.expectError(error.BadRow, ct.decodeNode(none.allocator(), try byteSet(a, std.mem.indexOf(u8, full_bytes, "\x01\x01a\x011").?, 0x7f)));
    // Two dependencies counted, one there: the count fits the bytes left, and the second is cut.
    try t.expectError(error.BadRow, ct.decodeNode(a, try byteSet(a, std.mem.lastIndexOf(u8, full_bytes, "\x01\x16").?, 2)));
}

test "configured_table_rows: an allocation that fails at each point of an encode or a decode is OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fails: usize = 0;
    // A decode allocates the attributes, the sources, the modules and the dependencies: four lists.
    for (0..4) |i| {
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = i });
        try t.expectError(error.OutOfMemory, ct.decodeNode(failing.allocator(), full_bytes));
        fails += 1;
    }
    var enough = std.testing.FailingAllocator.init(a, .{ .fail_index = 4 });
    _ = try ct.decodeNode(enough.allocator(), full_bytes);
    try t.expectEqual(@as(usize, 4), fails);
    var no = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, ct.encodeNode(no.allocator(), full));
    try t.expectError(error.OutOfMemory, ct.encodeTarget(no.allocator(), target));
}
