//! malformed_tables_refused: tables whose CRCs all match but whose structure is wrong (what a faulty writer could make) are refused by name,
//! never read as other data: `error.ShortFile` for fewer bytes than a footer, `error.BadHandle` for a footer or index handle that does not decode
//! or points outside the data area, `error.BadBlock` for a block whose restart array, entry lengths, shared prefixes or index entries are wrong.
//! Each case is the one wrong thing in an otherwise good table.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

/// Builds tables block by block. Every block written through it has a matching CRC.
const Builder = struct {
    r: K.Raw = .{},
    cb: std.ArrayList(u8) = .empty,
    eb: std.ArrayList(u8) = .empty,

    fn deinit(b: *Builder) void {
        b.r.deinit();
        b.cb.deinit(t.allocator);
        b.eb.deinit(t.allocator);
    }

    /// A block of `entries` (encoded) with `restarts`.
    fn block(b: *Builder, entries: []const u8, restarts: []const u32) !T.Handle {
        return b.r.block(try K.contents(&b.cb, entries, restarts), 0);
    }

    /// An index of one whole entry per (key, handle) and a footer pointing at it; returns the table's bytes.
    fn finish(b: *Builder, index_keys: []const []const u8, handles: []const T.Handle) ![]const u8 {
        b.eb.clearRetainingCapacity();
        var restarts: [8]u32 = undefined;
        for (index_keys, handles, 0..) |k, h, i| {
            restarts[i] = @intCast(b.eb.items.len);
            var hb: [2 * T.max_varint]u8 = undefined;
            try K.entry(&b.eb, 0, k, K.handleValue(&hb, h));
        }
        const ix = try b.block(b.eb.items, restarts[0..index_keys.len]);
        try b.r.footer(ix);
        return b.r.bytes.items;
    }
};

/// A table of one data block made of `entries` and `restarts`, indexed under the key "zzz".
fn oneBlock(b: *Builder, entries: []const u8, restarts: []const u32) ![]const u8 {
    const d = try b.block(entries, restarts);
    return b.finish(&.{"zzz"}, &.{d});
}

fn get(bytes: []const u8, key: []const u8) !?[]const u8 {
    const src = T.MemorySource{ .bytes = bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    return tbl.get(key);
}

test "malformed_tables_refused: a source shorter than a footer" {
    try t.expectError(error.ShortFile, K.readAll(""));
    try t.expectError(error.ShortFile, K.readAll("KGTBL001" ** 5));
}

test "malformed_tables_refused: a footer handle that does not decode (either varint) or points past the data area" {
    var b = Builder{};
    defer b.deinit();
    try b.r.footerBytes(&([_]u8{0xff} ** 40));
    try t.expectError(error.BadHandle, K.readAll(b.r.bytes.items));

    var c = Builder{};
    defer c.deinit();
    try c.r.footerBytes(&([_]u8{0x00} ++ [_]u8{0xff} ** 39));
    try t.expectError(error.BadHandle, K.readAll(c.r.bytes.items));

    var d = Builder{};
    defer d.deinit();
    _ = try d.block("", &.{0});
    try d.r.footer(.{ .offset = 0, .size = 1000 });
    try t.expectError(error.BadHandle, K.readAll(d.r.bytes.items));
}

test "malformed_tables_refused: a block too short for its restart count, with no restart, or with more restarts than it holds" {
    inline for (.{ "ab", "\x00\x00\x00\x00", "\x00\x00\x00\x00\x05\x00\x00\x00" }) |contents| {
        var b = Builder{};
        defer b.deinit();
        const d = try b.r.block(contents, 0);
        try t.expectError(error.BadBlock, K.readAll(try b.finish(&.{"zzz"}, &.{d})));
        // The same contents as the index block: the open fails.
        var c = Builder{};
        defer c.deinit();
        const ix = try c.r.block(contents, 0);
        try c.r.footer(ix);
        try t.expectError(error.BadBlock, K.readAll(c.r.bytes.items));
    }
}

test "malformed_tables_refused: an entry whose varint ends early, or whose lengths run past the entries" {
    var b = Builder{};
    defer b.deinit();
    try t.expectError(error.BadBlock, K.readAll(try oneBlock(&b, "\x80", &.{0})));
    var c = Builder{};
    defer c.deinit();
    try t.expectError(error.BadBlock, K.readAll(try oneBlock(&c, "\x00\x05\x00ab", &.{0})));
}

test "malformed_tables_refused: a shared prefix longer than the key before it" {
    var b = Builder{};
    defer b.deinit();
    var e: std.ArrayList(u8) = .empty;
    defer e.deinit(t.allocator);
    try K.entry(&e, 0, "a", "\x00");
    try K.entry(&e, 3, "b", "\x00");
    try t.expectError(error.BadBlock, K.readAll(try oneBlock(&b, e.items, &.{0})));
    // A restart entry (where a seek starts) that shares a prefix: refused by the scan after the seek.
    var c = Builder{};
    defer c.deinit();
    e.clearRetainingCapacity();
    try K.entry(&e, 1, "a", "\x00");
    try t.expectError(error.BadBlock, get(try oneBlock(&c, e.items, &.{0}), "a"));
}

test "malformed_tables_refused: a restart that the binary search reads shares a prefix, or points past the entries" {
    var e: std.ArrayList(u8) = .empty;
    defer e.deinit(t.allocator);
    try K.entry(&e, 0, "a", "\x00");
    const r1: u32 = @intCast(e.items.len);
    try K.entry(&e, 1, "b", "\x00");
    const r2: u32 = @intCast(e.items.len);
    try K.entry(&e, 0, "c", "\x00");
    var b = Builder{};
    defer b.deinit();
    try t.expectError(error.BadBlock, get(try oneBlock(&b, e.items, &.{ 0, r1, r2 }), "c"));

    var c = Builder{};
    defer c.deinit();
    try t.expectError(error.BadBlock, get(try oneBlock(&c, e.items, &.{ 0, 200 }), "b"));
}

test "malformed_tables_refused: a bad entry after the one a seek is looking for" {
    var e: std.ArrayList(u8) = .empty;
    defer e.deinit(t.allocator);
    try K.entry(&e, 0, "a", "\x00");
    try e.append(t.allocator, 0x80);
    var b = Builder{};
    defer b.deinit();
    try t.expectError(error.BadBlock, get(try oneBlock(&b, e.items, &.{0}), "b"));
}

test "malformed_tables_refused: an index entry that shares a prefix, that is not a restart of its own, or whose handle is bad" {
    var e: std.ArrayList(u8) = .empty;
    defer e.deinit(t.allocator);
    try K.entry(&e, 0, "a", "\x00");
    var hb: [2 * T.max_varint]u8 = undefined;
    // Shares a prefix: refused by a scan (fresh iterator) and by a get (binary search).
    {
        var b = Builder{};
        defer b.deinit();
        const d = try b.block(e.items, &.{0});
        b.eb.clearRetainingCapacity();
        try K.entry(&b.eb, 1, "zz", K.handleValue(&hb, d));
        try b.r.footer(try b.block(b.eb.items, &.{0}));
        try t.expectError(error.BadBlock, K.readAll(b.r.bytes.items));
        try t.expectError(error.BadBlock, get(b.r.bytes.items, "a"));
    }
    // Two entries under one restart.
    {
        var b = Builder{};
        defer b.deinit();
        const d = try b.block(e.items, &.{0});
        b.eb.clearRetainingCapacity();
        try K.entry(&b.eb, 0, "m", K.handleValue(&hb, d));
        try K.entry(&b.eb, 0, "z", K.handleValue(&hb, d));
        try b.r.footer(try b.block(b.eb.items, &.{0}));
        try t.expectError(error.BadBlock, K.readAll(b.r.bytes.items));
    }
    // A handle whose varint ends early.
    {
        var b = Builder{};
        defer b.deinit();
        b.eb.clearRetainingCapacity();
        try K.entry(&b.eb, 0, "z", "\x80");
        try b.r.footer(try b.block(b.eb.items, &.{0}));
        try t.expectError(error.BadHandle, K.readAll(b.r.bytes.items));
    }
    // A handle past the data area.
    {
        var b = Builder{};
        defer b.deinit();
        try t.expectError(error.BadHandle, K.readAll(try b.finish(&.{"z"}, &.{.{ .offset = 1000, .size = 4 }})));
    }
}

test "malformed_tables_refused: an index entry whose varint ends early, or whose lengths run past the entries" {
    inline for (.{ "\x80", "\x00\x05\x00ab" }) |bad| {
        var b = Builder{};
        defer b.deinit();
        try b.r.footer(try b.block(bad, &.{0}));
        try t.expectError(error.BadBlock, K.readAll(b.r.bytes.items));
        try t.expectError(error.BadBlock, get(b.r.bytes.items, "a"));
    }
}

test "malformed_tables_refused: a get whose block holds no key at or after its index key reads on, and a bad next block fails it" {
    var e: std.ArrayList(u8) = .empty;
    defer e.deinit(t.allocator);
    try K.entry(&e, 0, "a", "\x00");
    var b = Builder{};
    defer b.deinit();
    const d0 = try b.block(e.items, &.{0});
    // The second block's CRC does not match.
    const d1 = try b.block(e.items, &.{0});
    b.r.bytes.items[@intCast(d1.offset)] ^= 0xff;
    const bytes = try b.finish(&.{ "z", "zz" }, &.{ d0, d1 });
    try t.expectError(error.BlockCrc, get(bytes, "b"));
}
