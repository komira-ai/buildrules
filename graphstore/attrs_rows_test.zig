//! attrs_table_rows: the bytes of the `attrs` table's rows (attrs_table.zig, docs/build-graph-tables.md "attrs"). One node row and one package
//! row are written out byte by byte, each tag of a value is pinned by its bytes, integers are zigzag, and every row of every shape decodes to what
//! was encoded. Bytes after the fields are ignored; a value cut at any byte, an unknown version, an unknown tag, a flag or a bool byte other than
//! 0 and 1, a count above the bytes left, a string past the end and a value nested deeper than `max_depth` are refused by name; an allocation
//! that fails at each point of a decode is `OutOfMemory`.
const std = @import("std");
const at = @import("attrs_table.zig");
const keys = @import("keys.zig");
const t = std.testing;

const dflt: at.Value = .{ .string = "d" };
const none_value: at.Value = .none;

/// A node row with a value of every shape, kinds, an oncall and tree modifiers.
const full = at.Node{
    .label = "cell//p:t",
    .buildfile = "TARGETS",
    .deps = &.{ "cell//p:b", "cell//p:a", "cell//p:b" },
    .kinds = .{ .target = &.{"cell//p:a"}, .exec = &.{"cell//p:b"}, .toolchain = &.{} },
    .configuration_deps = &.{"cell//c:x"},
    .tests = &.{ "cell//p:test", "cell//p:other" },
    .inputs = &.{"cell//p/a.zig"},
    .oncall = "team",
    .tree_modifiers = .{ .list = &.{.{ .string = "m" }} },
    .attrs = &.{
        .{ .name = "a_none", .value = .none },
        .{ .name = "b_true", .value = .{ .bool = true } },
        .{ .name = "c_false", .value = .{ .bool = false } },
        .{ .name = "d_zero", .value = .{ .int = 0 } },
        .{ .name = "e_neg", .value = .{ .int = -1 } },
        .{ .name = "f_max", .value = .{ .int = std.math.maxInt(i64) } },
        .{ .name = "g_min", .value = .{ .int = std.math.minInt(i64) } },
        .{ .name = "h_empty", .value = .{ .string = "" } },
        .{ .name = "i_text", .value = .{ .text = "cell//p:a" } },
        .{ .name = "j_list", .value = .{ .list = &.{ .none, .{ .list = &.{.{ .int = 1 }} } } } },
        .{ .name = "k_tuple", .value = .{ .tuple = &.{ .{ .string = "x" }, .{ .int = 2 } } } },
        .{ .name = "l_dict", .value = .{ .dict = &.{
            .{ .key = .{ .string = "k" }, .value = .{ .list = &.{} } },
            .{ .key = .{ .int = 3 }, .value = .none },
        } } },
        .{ .name = "m_select", .value = .{ .select = .{
            .entries = &.{ .{ .key = "c1", .value = .{ .string = "v" } }, .{ .key = "c2", .value = .{ .list = &.{} } } },
            .default = &dflt,
        } } },
        .{ .name = "n_select_bare", .value = .{ .select = .{ .entries = &.{} } } },
        .{ .name = "o_concat", .value = .{ .concat = &.{ .{ .string = "a" }, .{ .select = .{ .entries = &.{}, .default = &dflt } } } } },
        .{ .name = "p_fail", .value = .{ .select_fail = "boom" } },
        .{ .name = "q_incompatible", .value = .{ .select_incompatible = "no" } },
        .{ .name = "z_last", .value = .{ .string = "end" } },
    },
};

const full_package = at.Package{ .cell = "cell", .path = "p/q", .names = &.{ "a", "b", "c" } };

/// A node row with no dependency, kind, test or input, no oncall, no tree modifiers and one attribute whose value is `value_bytes`.
const row_head = [_]u8{ 0, 1, 'a', 1, 'B', 0, 0, 0, 0, 0, 0, 0, 1, 1, 'x' };

fn rowWith(a: std.mem.Allocator, value_bytes: []const u8) ![]u8 {
    return std.mem.concat(a, u8, &.{ &row_head, value_bytes });
}

fn decodedValue(a: std.mem.Allocator, value_bytes: []const u8) !at.Value {
    const n = try at.decodeNode(a, try rowWith(a, value_bytes));
    try t.expectEqual(@as(usize, 1), n.attrs.len);
    try t.expectEqualStrings("x", n.attrs[0].name);
    return n.attrs[0].value;
}

fn expectValueBad(a: std.mem.Allocator, value_bytes: []const u8) !void {
    try t.expectError(error.BadRow, at.decodeNode(a, try rowWith(a, value_bytes)));
}

test "attrs_table_rows: keys are the row kind and the h64" {
    const h = keys.h64("cell//p:t");
    try t.expectEqual(@as(u8, 1), at.node_row);
    try t.expectEqual(@as(u8, 2), at.package_row);
    for ([_]u8{ at.node_row, at.package_row }) |kind| {
        var want: [at.key_len]u8 = undefined;
        want[0] = kind;
        @memcpy(want[1..], &h);
        try t.expectEqualSlices(u8, &want, &at.key(kind, h));
    }
}

test "attrs_table_rows: a node row is these bytes" {
    const n = at.Node{
        .label = "a",
        .buildfile = "B",
        .deps = &.{"d"},
        .attrs = &.{.{ .name = "x", .value = .{ .int = 1 } }},
    };
    const bytes = try at.encodeNode(t.allocator, n);
    defer t.allocator.free(bytes);
    // version; label; buildfile; deps; no kinds; no configuration deps, tests or inputs; no oncall; no tree modifiers; one attribute: its
    // name, the tag of an int and the zigzag of 1.
    const want = [_]u8{ 0, 1, 'a', 1, 'B', 1, 1, 'd', 0, 0, 0, 0, 0, 0, 1, 1, 'x', 2, 2 };
    try t.expectEqualSlices(u8, &want, bytes);

    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualDeep(n, try at.decodeNode(arena.allocator(), bytes));
}

test "attrs_table_rows: a node row with kinds, oncall and tree modifiers is these bytes" {
    const n = at.Node{
        .label = "a",
        .buildfile = "B",
        .kinds = .{ .target = &.{"t"}, .exec = &.{}, .toolchain = &.{"c"} },
        .oncall = "o",
        .tree_modifiers = .none,
    };
    const bytes = try at.encodeNode(t.allocator, n);
    defer t.allocator.free(bytes);
    const want = [_]u8{ 0, 1, 'a', 1, 'B', 0, 1, 1, 1, 't', 0, 1, 1, 'c', 0, 0, 0, 1, 1, 'o', 1, 0, 0 };
    try t.expectEqualSlices(u8, &want, bytes);
}

test "attrs_table_rows: a package row is these bytes" {
    const p = at.Package{ .cell = "c", .path = "p", .names = &.{"n"} };
    const bytes = try at.encodePackage(t.allocator, p);
    defer t.allocator.free(bytes);
    try t.expectEqualSlices(u8, &[_]u8{ 0, 1, 'c', 1, 'p', 1, 1, 'n' }, bytes);

    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualDeep(p, try at.decodePackage(arena.allocator(), bytes));
}

test "attrs_table_rows: a node row of every shape decodes to what was encoded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]at.Node{ full, .{ .label = "l", .buildfile = "BUCK" } }) |n| {
        const bytes = try at.encodeNode(t.allocator, n);
        defer t.allocator.free(bytes);
        try t.expectEqualDeep(n, try at.decodeNode(arena.allocator(), bytes));
    }
}

test "attrs_table_rows: a package row decodes to what was encoded, with and without names" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]at.Package{ full_package, .{ .cell = "c", .path = "" } }) |p| {
        const bytes = try at.encodePackage(t.allocator, p);
        defer t.allocator.free(bytes);
        try t.expectEqualDeep(p, try at.decodePackage(arena.allocator(), bytes));
    }
}

test "attrs_table_rows: each tag byte is its shape" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { []const u8, at.Value };
    const cases = [_]Case{
        .{ &.{0}, .none },
        .{ &.{ 1, 0 }, .{ .bool = false } },
        .{ &.{ 1, 1 }, .{ .bool = true } },
        .{ &.{ 2, 0 }, .{ .int = 0 } },
        .{ &.{ 2, 1 }, .{ .int = -1 } },
        .{ &.{ 2, 2 }, .{ .int = 1 } },
        .{ &.{ 2, 3 }, .{ .int = -2 } },
        .{ &.{ 2, 4 }, .{ .int = 2 } },
        .{ &.{ 3, 2, 'h', 'i' }, .{ .string = "hi" } },
        .{ &.{ 4, 1, 'x' }, .{ .text = "x" } },
        .{ &.{ 5, 2, 0, 2, 2 }, .{ .list = &.{ .none, .{ .int = 1 } } } },
        .{ &.{ 6, 1, 0 }, .{ .tuple = &.{.none} } },
        .{ &.{ 7, 1, 3, 1, 'k', 2, 4 }, .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = .{ .int = 2 } }} } },
        .{ &.{ 8, 1, 1, 'c', 0, 1, 0 }, .{ .select = .{ .entries = &.{.{ .key = "c", .value = .none }}, .default = &none_value } } },
        .{ &.{ 8, 0, 0 }, .{ .select = .{ .entries = &.{} } } },
        .{ &.{ 9, 1, 0 }, .{ .concat = &.{.none} } },
        .{ &.{ 10, 1, 'm' }, .{ .select_fail = "m" } },
        .{ &.{ 11, 1, 'n' }, .{ .select_incompatible = "n" } },
    };
    for (cases) |c| try t.expectEqualDeep(c[1], try decodedValue(a, c[0]));
}

test "attrs_table_rows: integers are zigzag, to the ends of i64" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The zigzag of the largest and the smallest i64 are the two largest u64 values, ten bytes of varint.
    const max = [_]u8{ 2, 0xfe, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01 };
    const min = [_]u8{ 2, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01 };
    try t.expectEqual(@as(i64, std.math.maxInt(i64)), (try decodedValue(a, &max)).int);
    try t.expectEqual(@as(i64, std.math.minInt(i64)), (try decodedValue(a, &min)).int);
    const values = [_]i64{ 0, 1, -1, 63, -64, 64, -65, 1 << 40, -(1 << 40), std.math.maxInt(i64), std.math.minInt(i64) };
    for (values) |v| {
        const n = at.Node{ .label = "l", .buildfile = "B", .attrs = &.{.{ .name = "x", .value = .{ .int = v } }} };
        const bytes = try at.encodeNode(t.allocator, n);
        defer t.allocator.free(bytes);
        try t.expectEqual(v, (try at.decodeNode(a, bytes)).attrs[0].value.int);
    }
    // The encoded max and min are the bytes above.
    const n = at.Node{ .label = "a", .buildfile = "B", .attrs = &.{
        .{ .name = "x", .value = .{ .int = std.math.maxInt(i64) } },
    } };
    const bytes = try at.encodeNode(t.allocator, n);
    defer t.allocator.free(bytes);
    try t.expectEqualSlices(u8, &max, bytes[row_head.len..]);
}

test "attrs_table_rows: bytes after the fields are ignored" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const node = try at.encodeNode(t.allocator, full);
    defer t.allocator.free(node);
    try t.expectEqualDeep(full, try at.decodeNode(a, try std.mem.concat(a, u8, &.{ node, &[_]u8{ 9, 9, 9 } })));
    const pkg = try at.encodePackage(t.allocator, full_package);
    defer t.allocator.free(pkg);
    try t.expectEqualDeep(full_package, try at.decodePackage(a, try std.mem.concat(a, u8, &.{ pkg, &[_]u8{ 7, 7 } })));
}

test "attrs_table_rows: a row cut at any byte is BadRow" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const node = try at.encodeNode(t.allocator, full);
    defer t.allocator.free(node);
    for (0..node.len) |n| try t.expectError(error.BadRow, at.decodeNode(a, node[0..n]));
    const pkg = try at.encodePackage(t.allocator, full_package);
    defer t.allocator.free(pkg);
    for (0..pkg.len) |n| try t.expectError(error.BadRow, at.decodePackage(a, pkg[0..n]));
}

test "attrs_table_rows: another version byte is UnknownRowVersion" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const node = try at.encodeNode(t.allocator, full);
    defer t.allocator.free(node);
    const pkg = try at.encodePackage(t.allocator, full_package);
    defer t.allocator.free(pkg);
    for ([_]u8{ 1, 0xFF }) |v| {
        node[0] = v;
        pkg[0] = v;
        try t.expectError(error.UnknownRowVersion, at.decodeNode(a, node));
        try t.expectError(error.UnknownRowVersion, at.decodePackage(a, pkg));
    }
}

test "attrs_table_rows: an unknown tag is BadRow" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectValueBad(a, &.{12});
    try expectValueBad(a, &.{255});
    try expectValueBad(a, &.{ 5, 1, 12 });
}

test "attrs_table_rows: a bool or a flag byte other than 0 and 1 is BadRow" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectValueBad(a, &.{ 1, 2 });
    // The select's default flag.
    try expectValueBad(a, &.{ 8, 0, 2, 0 });
    // The flags of the row: kinds (index 6), oncall (10), tree modifiers (11).
    for ([_]usize{ 6, 10, 11 }) |i| {
        var row = row_head;
        row[i] = 2;
        try t.expectError(error.BadRow, at.decodeNode(a, try std.mem.concat(a, u8, &.{ &row, &[_]u8{0} })));
    }
}

test "attrs_table_rows: a count above the bytes left, a string past the end and an endless varint are BadRow" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectValueBad(a, &.{ 5, 0x7f });
    try expectValueBad(a, &.{ 6, 0x7f });
    try expectValueBad(a, &.{ 7, 0x7f });
    try expectValueBad(a, &.{ 8, 0x7f });
    try expectValueBad(a, &.{ 9, 0x7f });
    try expectValueBad(a, &.{ 3, 0x7f, 'a' });
    try expectValueBad(a, &.{ 2, 0x80 });
    // The counts of the row: dependencies (index 5) and attributes (12).
    for ([_]usize{ 5, 12 }) |i| {
        var row = row_head;
        row[i] = 0x7f;
        try t.expectError(error.BadRow, at.decodeNode(a, &row));
    }
    try t.expectError(error.BadRow, at.decodeNode(a, &[_]u8{ 0, 5, 'a' }));
    try t.expectError(error.BadRow, at.decodeNode(a, &([_]u8{0} ++ [_]u8{0xff} ** 11)));
    try t.expectError(error.BadRow, at.decodePackage(a, &[_]u8{ 0, 1, 'c', 1, 'p', 0x7f }));
}

/// `lists` lists, each holding the next, and `leaf` inside the last.
fn nested(a: std.mem.Allocator, lists: usize, leaf: []const u8) ![]u8 {
    const out = try a.alloc(u8, 2 * lists + leaf.len);
    for (0..lists) |i| {
        out[2 * i] = 5;
        out[2 * i + 1] = 1;
    }
    @memcpy(out[2 * lists ..], leaf);
    return out;
}

fn listDepth(v: at.Value) usize {
    var n: usize = 0;
    var cur = v;
    while (cur == .list and cur.list.len == 1) : (cur = cur.list[0]) n += 1;
    return n;
}

test "attrs_table_rows: a value nests max_depth deep and no deeper" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A value at depth `max_depth` is refused: a leaf inside max_depth - 1 lists is the deepest that decodes.
    const ok = try decodedValue(a, try nested(a, at.max_depth - 1, &.{0}));
    try t.expectEqual(@as(usize, at.max_depth - 1), listDepth(ok));
    try expectValueBad(a, try nested(a, at.max_depth, &.{0}));
    // An empty list is a value too: it is the one at the depth.
    _ = try decodedValue(a, try nested(a, at.max_depth - 1, &.{ 5, 0 }));
    try expectValueBad(a, try nested(a, at.max_depth, &.{ 5, 0 }));
    // The tree modifiers are a value of their own, from depth 0.
    var row: std.ArrayList(u8) = .empty;
    try row.appendSlice(a, row_head[0..11]);
    try row.append(a, 1);
    try row.appendSlice(a, try nested(a, at.max_depth, &.{0}));
    try row.append(a, 0);
    try t.expectError(error.BadRow, at.decodeNode(a, row.items));
}

/// Decodes `bytes` with an allocator that fails at its `i`-th allocation, for each `i` until the decode succeeds; every failure is
/// `OutOfMemory`. Returns the number of allocations a decode makes.
fn sweep(comptime decode: anytype, bytes: []const u8, want: anytype) !usize {
    for (0..1000) |i| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var fa = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        const got = decode(fa.allocator(), bytes) catch |e| {
            if (e != error.OutOfMemory) return e;
            continue;
        };
        try t.expectEqualDeep(want, got);
        return i;
    }
    return error.NeverSucceeded;
}

test "attrs_table_rows: an allocation that fails at any point of a decode is OutOfMemory" {
    const node = try at.encodeNode(t.allocator, full);
    defer t.allocator.free(node);
    try t.expect(try sweep(at.decodeNode, node, full) == 16);
    const pkg = try at.encodePackage(t.allocator, full_package);
    defer t.allocator.free(pkg);
    try t.expect(try sweep(at.decodePackage, pkg, full_package) >= 1);
}

test "attrs_table_rows: an allocation that fails when a row is encoded is OutOfMemory" {
    var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, at.encodeNode(fa.allocator(), full));
    var fb = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, at.encodePackage(fb.allocator(), full_package));
}
