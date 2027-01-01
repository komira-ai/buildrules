//! validity_table_rows: the bytes of table `validity`'s rows (validity_table.zig, docs/build-graph-tables.md "validity"). An evaluated row, with
//! a call of each operation and of each kind of what it saw and two load edges, and a failed row are written out byte by byte; each decodes to
//! what was encoded, in the order the calls and loads were made, and a row with no call and no load too. Bytes after the fields are ignored;
//! a value cut at any byte, an unknown version, a tombstone, an operation, a kind of what was seen, an outcome and a configuration flag this
//! table does not define, and a count above the bytes left are refused by name, the counts before anything is allocated; an allocation that
//! fails at each point of an encode or a decode is `OutOfMemory`.
const std = @import("std");
const vt = @import("validity_table.zig");
const keys = @import("keys.zig");
const t = std.testing;

const evaluated = vt.Package{
    .package = "c//p",
    .build_file = "c//p/BUCK",
    .outcome = .{ .evaluated = .{
        .configuration = true,
        .calls = &.{
            .{ .op = .read, .path = "p/BUCK", .seen = .{ .digest = @splat(0x11) } },
            .{ .op = .list, .path = "p", .seen = .unknown },
            .{ .op = .stat, .path = "p/x", .seen = .{ .failed = "not_found" } },
            .{ .op = .digest, .path = "p/y", .seen = .{ .digest = @splat(0x22) } },
        },
        .loads = &.{
            .{ .loader = "c//p/BUCK", .loaded = "c//d.bzl" },
            .{ .loader = "c//d.bzl", .loaded = "c//e.bzl" },
        },
    } },
};

const evaluated_bytes = "\x00" ++ "\x04c//p" ++ "\x09c//p/BUCK" ++ "\x00" ++ "\x01" ++ "\x04" ++
    "\x01" ++ "\x06p/BUCK" ++ "\x01" ++ "\x11" ** 32 ++
    "\x02" ++ "\x01p" ++ "\x02" ++
    "\x03" ++ "\x03p/x" ++ "\x03" ++ "\x09not_found" ++
    "\x04" ++ "\x03p/y" ++ "\x01" ++ "\x22" ** 32 ++
    "\x02" ++ "\x09c//p/BUCK" ++ "\x08c//d.bzl" ++ "\x08c//d.bzl" ++ "\x08c//e.bzl";

/// Offsets of the bytes the refusals set, in `evaluated_bytes`.
const outcome_at = 1 + 5 + 10;
const configuration_at = outcome_at + 1;
const calls_count_at = configuration_at + 1;
const first_op_at = calls_count_at + 1;

const failed = vt.Package{ .package = "c//p", .build_file = "c//p/BUCK", .outcome = .{ .failed = "boom" } };
const failed_bytes = "\x00" ++ "\x04c//p" ++ "\x09c//p/BUCK" ++ "\x01" ++ "\x04boom";

/// `evaluated_bytes` with the byte at `at` set to `b`, in `a`.
fn byteSet(a: std.mem.Allocator, at: usize, b: u8) ![]const u8 {
    const out = try a.dupe(u8, evaluated_bytes);
    out[at] = b;
    return out;
}

fn expectPackage(want: vt.Package, got: vt.Package) !void {
    try t.expectEqualStrings(want.package, got.package);
    try t.expectEqualStrings(want.build_file, got.build_file);
    try t.expectEqual(std.meta.activeTag(want.outcome), std.meta.activeTag(got.outcome));
    switch (want.outcome) {
        .failed => |m| try t.expectEqualStrings(m, got.outcome.failed),
        .evaluated => |e| {
            const g = got.outcome.evaluated;
            try t.expectEqual(e.configuration, g.configuration);
            try t.expectEqual(e.calls.len, g.calls.len);
            for (e.calls, g.calls) |x, y| {
                try t.expectEqual(x.op, y.op);
                try t.expectEqualStrings(x.path, y.path);
                try t.expectEqual(std.meta.activeTag(x.seen), std.meta.activeTag(y.seen));
                switch (x.seen) {
                    .digest => |d| try t.expectEqualSlices(u8, &d, &y.seen.digest),
                    .unknown => {},
                    .failed => |c| try t.expectEqualStrings(c, y.seen.failed),
                }
            }
            try t.expectEqual(e.loads.len, g.loads.len);
            for (e.loads, g.loads) |x, y| {
                try t.expectEqualStrings(x.loader, y.loader);
                try t.expectEqualStrings(x.loaded, y.loaded);
            }
        },
    }
}

test "validity_table_rows: an evaluated row and a failed row are the document's bytes, and decode to what was encoded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ev = try vt.encodePackage(a, evaluated);
    try t.expectEqualSlices(u8, evaluated_bytes, ev);
    try expectPackage(evaluated, try vt.decodePackage(a, ev));

    const fv = try vt.encodePackage(a, failed);
    try t.expectEqualSlices(u8, failed_bytes, fv);
    try expectPackage(failed, try vt.decodePackage(a, fv));

    // No call, no load, no configuration target: the flag 0 and each count 0.
    const bare = vt.Package{ .package = "c//p", .build_file = "c//p/BUCK", .outcome = .{ .evaluated = .{ .configuration = false, .calls = &.{}, .loads = &.{} } } };
    const bv = try vt.encodePackage(a, bare);
    try t.expectEqualSlices(u8, "\x00\x04c//p\x09c//p/BUCK\x00\x00\x00\x00", bv);
    try expectPackage(bare, try vt.decodePackage(a, bv));

    // The key: the row's kind, then the h64 of the package.
    const h = keys.h64("c//p");
    try t.expectEqualSlices(u8, &([_]u8{1} ++ h), &vt.key(h));
    try t.expectEqual(@as(u8, 1), vt.package_row);
    try t.expectEqual(@as(usize, 9), vt.key_len);
    try t.expectEqualStrings("validity", vt.name);
    try t.expectEqual(@as(u32, 1), vt.version);
}

test "validity_table_rows: the calls and the loads keep the order they were given in" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = vt.Package{ .package = "c//p", .build_file = "c//p/BUCK", .outcome = .{ .evaluated = .{
        .configuration = false,
        .calls = &.{
            .{ .op = .digest, .path = "z", .seen = .unknown },
            .{ .op = .read, .path = "a", .seen = .unknown },
            .{ .op = .digest, .path = "z", .seen = .unknown },
        },
        .loads = &.{
            .{ .loader = "c//z.bzl", .loaded = "c//a.bzl" },
            .{ .loader = "c//a.bzl", .loaded = "c//a.bzl" },
        },
    } } };
    try expectPackage(p, try vt.decodePackage(a, try vt.encodePackage(a, p)));
}

test "validity_table_rows: bytes after the fields are ignored; a cut value, another version, a bad operation, kind, outcome or flag and a long count are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A field a later writer added.
    try expectPackage(evaluated, try vt.decodePackage(a, evaluated_bytes ++ "\x03new"));
    try expectPackage(failed, try vt.decodePackage(a, failed_bytes ++ "\x01"));

    // Every value cut short ends inside a field.
    for (0..evaluated_bytes.len) |n| try t.expectError(error.BadRow, vt.decodePackage(a, evaluated_bytes[0..n]));
    for (0..failed_bytes.len) |n| try t.expectError(error.BadRow, vt.decodePackage(a, failed_bytes[0..n]));

    // Another version byte, and a tombstone, which a reader never decodes.
    try t.expectError(error.UnknownRowVersion, vt.decodePackage(a, "\x01" ++ evaluated_bytes[1..]));
    try t.expectError(error.UnknownRowVersion, vt.decodePackage(a, "\xff"));

    // An operation below the first and above the last.
    try t.expectError(error.BadRow, vt.decodePackage(a, try byteSet(a, first_op_at, 0)));
    try t.expectError(error.BadRow, vt.decodePackage(a, try byteSet(a, first_op_at, 5)));
    // A kind of what was seen that is none of the three: the second call's.
    const second_seen_at = std.mem.indexOf(u8, evaluated_bytes, "\x02\x01p\x02").? + 3;
    try t.expectError(error.BadRow, vt.decodePackage(a, try byteSet(a, second_seen_at, 0)));
    try t.expectError(error.BadRow, vt.decodePackage(a, try byteSet(a, second_seen_at, 4)));
    // An outcome of 2, and a configuration flag of 2.
    try t.expectError(error.BadRow, vt.decodePackage(a, try byteSet(a, outcome_at, 2)));
    try t.expectError(error.BadRow, vt.decodePackage(a, try byteSet(a, configuration_at, 2)));

    // A count above what the bytes left can hold is refused before its list is allocated: an allocator that refuses every allocation after
    // the ones a row needs gives BadRow, not OutOfMemory.
    var none = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    try t.expectError(error.BadRow, vt.decodePackage(none.allocator(), try byteSet(a, calls_count_at, 0x7f)));
    const loads_count_at = std.mem.indexOf(u8, evaluated_bytes, "\x02\x09c//p/BUCK\x08").?;
    var second = std.testing.FailingAllocator.init(a, .{ .fail_index = 1 });
    try t.expectError(error.BadRow, vt.decodePackage(second.allocator(), try byteSet(a, loads_count_at, 0x7f)));
    // Three loads counted, two there: the count fits the bytes left, and the third is cut.
    try t.expectError(error.BadRow, vt.decodePackage(a, try byteSet(a, loads_count_at, 3)));
}

test "validity_table_rows: an allocation that fails at each point of an encode or a decode is OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A decode of an evaluated row allocates the calls and the loads: two lists.
    for (0..2) |i| {
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = i });
        try t.expectError(error.OutOfMemory, vt.decodePackage(failing.allocator(), evaluated_bytes));
    }
    var enough = std.testing.FailingAllocator.init(a, .{ .fail_index = 2 });
    try expectPackage(evaluated, try vt.decodePackage(enough.allocator(), evaluated_bytes));
    // A failed row's decode allocates nothing.
    var nothing = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    try expectPackage(failed, try vt.decodePackage(nothing.allocator(), failed_bytes));
    // An encode allocates its one buffer.
    var no = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, vt.encodePackage(no.allocator(), evaluated));
    try t.expectError(error.OutOfMemory, vt.encodePackage(no.allocator(), failed));
}
