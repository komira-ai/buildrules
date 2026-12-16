//! The action record (record.zig): its bytes, written and read back, each form `decode` refuses, and the names of one analysis's
//! actions (`Names`).

const std = @import("std");
const kit = @import("kit_test.zig");
const record = @import("record.zig");
const t = std.testing;
const Record = record.Record;

/// One record of each kind, with every optional field set and not.
const records = [_]Record{
    .{ .category = "write", .identifier = "a.txt", .inputs = &.{}, .outputs = &.{.{ .path = "out/a.txt", .type = .file, .content_based = true }}, .payload = .{ .write = .{ .content = "x\ny" } } },
    .{ .category = "write", .identifier = "b.sh", .inputs = &.{}, .outputs = &.{.{ .path = "out/b.sh", .type = .file_or_directory, .content_based = false }}, .payload = .{ .write = .{ .content = "", .is_executable = true, .absolute = true, .macro_files = &.{ "out/m/0.macro", "out/m/1.macro" } } } },
    .{ .category = "write", .identifier = null, .inputs = &.{}, .outputs = &.{.{ .path = "o", .type = .file, .content_based = true }}, .payload = .{ .write = .{ .content = "c", .macro_files = &.{} } } },
    .{ .category = "write_json", .identifier = "j.json", .inputs = &.{}, .outputs = &.{.{ .path = "out/j.json", .type = .file, .content_based = true }}, .payload = .{ .write_json = .{ .content = "{\n  \"a\": 1\n}\n", .pretty = true, .absolute = true } } },
    .{ .category = "write_macros_to_file", .identifier = "b.sh", .inputs = &.{}, .outputs = &.{ .{ .path = "out/m/0.macro", .type = .file, .content_based = true }, .{ .path = "out/m/1.macro", .type = .file, .content_based = true } }, .payload = .{ .write_macros_to_file = .{ .contents = &.{ "p", "" } } } },
    .{ .category = "copy", .identifier = "c", .inputs = &.{.{ .base = .{ .source = .{ .cell = "root", .path = "src/a.c" } } }}, .outputs = &.{.{ .path = "out/c", .type = .file_or_directory, .content_based = true }}, .payload = .{ .copy = .{ .mode = .copy, .executable = false } } },
    .{ .category = "copy", .identifier = "l", .inputs = &.{.{ .base = .{ .output = .{ .owner = "root//:d (cfg)", .action = 300, .path = "out/d/x" } }, .tree = "out/d" }}, .outputs = &.{.{ .path = "out/l", .type = .directory, .content_based = true }}, .payload = .{ .copy = .{ .mode = .symlink } } },
    .{ .category = "symlinked_dir", .identifier = "d", .inputs = &.{ .{ .base = .{ .source = .{ .cell = "other", .path = "f" } } }, .{ .base = .{ .output = .{ .owner = "root//:e (cfg)", .action = 0, .path = "out/e" } } } }, .outputs = &.{.{ .path = "out/d", .type = .directory, .content_based = true }}, .payload = .{ .symlinked_dir = .{ .mode = .copy, .executable = true, .entries = &.{ .{ .path = "a", .input = 1 }, .{ .path = "b/c", .input = 0 }, .{ .path = "z", .input = 1 } } } } },
    .{ .category = "symlinked_dir", .identifier = "e", .inputs = &.{}, .outputs = &.{.{ .path = "out/e", .type = .directory, .content_based = false }}, .payload = .{ .symlinked_dir = .{ .mode = .symlink, .entries = &.{} } } },
};

test "record: every kind written and read back is the record it was, and written again is the same bytes (defect: a field lost or reordered on the way)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (records) |r| {
        const bytes = try record.encode(a, r);
        const back = try record.decode(a, bytes);
        try t.expectEqualStrings(try kit.describe(a, r), try kit.describe(a, back));
        try t.expectEqual(r.kind(), back.kind());
        try t.expectEqualSlices(u8, bytes, try record.encode(a, back));
    }
}

test "record: the bytes of a copy are exactly the documented layout (defect: an encoding that drifts from the format a key hashes)" {
    const bytes = try record.encode(t.allocator, records[6]);
    defer t.allocator.free(bytes);
    const want = "TACT\x01\x04" ++ "\x04copy" ++ "\x01\x01l" ++ "\x01" ++ "\x02\x0eroot//:d (cfg)\xac\x02\x07out/d/x" ++ "\x01\x05out/d" ++
        "\x01" ++ "\x05out/l\x02\x01" ++ "\x02\x00";
    try t.expectEqualSlices(u8, want, bytes);
}

test "record: a record whose counts do not agree with its kind is not written (defect: encode emits bytes decode would refuse)" {
    const out: []const record.Output = &.{.{ .path = "o", .type = .file, .content_based = true }};
    const src: []const record.Input = &.{.{ .base = .{ .source = .{ .cell = "root", .path = "a" } } }};
    const bad = [_]Record{
        // A write that reads an input.
        .{ .category = "write", .identifier = "o", .inputs = src, .outputs = out, .payload = .{ .write = .{ .content = "" } } },
        // A write with two outputs.
        .{ .category = "write", .identifier = "o", .inputs = &.{}, .outputs = &.{ out[0], out[0] }, .payload = .{ .write_json = .{ .content = "" } } },
        // A copy of nothing.
        .{ .category = "copy", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .copy = .{ .mode = .copy } } },
        // Macros: one content, no output.
        .{ .category = "write_macros_to_file", .identifier = "o", .inputs = &.{}, .outputs = &.{}, .payload = .{ .write_macros_to_file = .{ .contents = &.{""} } } },
        // An entry whose input is past the inputs.
        .{ .category = "symlinked_dir", .identifier = "o", .inputs = src, .outputs = out, .payload = .{ .symlinked_dir = .{ .mode = .copy, .entries = &.{.{ .path = "a", .input = 1 }} } } },
    };
    for (bad) |r| try t.expectError(error.Inconsistent, record.encode(t.allocator, r));
}

/// The bytes of `records[0]`, a write, for the refusals below to break.
const good = "TACT\x01\x01\x05write\x01\x05a.txt\x00\x01\x09out/a.txt\x01\x01\x03x\ny\x00\x00\x00";

fn expectDecodeError(want: record.DecodeError, bytes: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectError(want, record.decode(arena.allocator(), bytes));
}

test "record: decode refuses each form that is not a record's one encoding, and reads the good one (defect: two encodings of one record, or garbage read as a record)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    _ = try record.decode(arena.allocator(), good);
    try expectDecodeError(error.BadMagic, "TACX\x01");
    try expectDecodeError(error.Truncated, "TAC");
    try expectDecodeError(error.UnsupportedVersion, "TACT\x02\x01");
    try expectDecodeError(error.UnknownValue, "TACT\x01\x06");
    try expectDecodeError(error.UnknownValue, "TACT\x01\x00");
    try expectDecodeError(error.TrailingBytes, good ++ "\x00");
    // Each strict prefix of each record's bytes ends inside a field.
    for (records) |r| {
        const bytes = try record.encode(arena.allocator(), r);
        for (0..bytes.len) |n| try expectDecodeError(error.Truncated, bytes[0..n]);
    }
    // The category's length written in two bytes.
    try expectDecodeError(error.NonMinimalVarint, "TACT\x01\x01\x85\x00write");
    // A varint of eleven bytes, and one of ten whose last byte sets a bit past 64.
    try expectDecodeError(error.VarintOverflow, "TACT\x01\x01\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01");
    try expectDecodeError(error.VarintOverflow, "TACT\x01\x01\x80\x80\x80\x80\x80\x80\x80\x80\x80\x02");
    // An identifier's option byte of 2; an input's base of 3; an output's type of 3; a mode of 0.
    try expectDecodeError(error.BadFlag, "TACT\x01\x01\x05write\x02");
    try expectDecodeError(error.UnknownValue, "TACT\x01\x04\x04copy\x00\x01\x03");
    try expectDecodeError(error.UnknownValue, "TACT\x01\x01\x05write\x00\x00\x01\x01o\x03");
    try expectDecodeError(error.UnknownValue, "TACT\x01\x04\x04copy\x00\x00\x01\x01o\x00\x01\x00");
    // A bool of 2: the output's `content_based`.
    try expectDecodeError(error.BadFlag, "TACT\x01\x01\x05write\x00\x00\x01\x01o\x01\x02");
    // An action index past 32 bits.
    try expectDecodeError(error.VarintOverflow, "TACT\x01\x04\x04copy\x00\x01\x02\x01o\x80\x80\x80\x80\x10");
    // A count larger than the bytes left: refused before anything is allocated for it.
    try expectDecodeError(error.Truncated, "TACT\x01\x01\x05write\x00\xff\xff\xff\xff\x0f");
    // A well-formed copy with no input.
    try expectDecodeError(error.Inconsistent, "TACT\x01\x04\x04copy\x00\x00\x01\x01o\x00\x01\x01\x00");
}

fn names(a: std.mem.Allocator, rs: []const Record) !?[]const u8 {
    var n: record.Names = .{};
    for (rs) |r| if (try n.add(a, r)) |m| return m;
    return null;
}

fn named(category: []const u8, identifier: ?[]const u8) Record {
    return .{ .category = category, .identifier = identifier, .inputs = &.{}, .outputs = &.{}, .payload = .{ .write_macros_to_file = .{ .contents = &.{} } } };
}

test "record: the names of one analysis's actions are unique by category and identifier, as Buck2 checks them in order (defect: two actions under one name)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // One identifier in two categories, and an identifier after an action of its category without one: both pass in Buck2.
    try t.expectEqual(null, try names(a, &.{ named("copy", "x"), named("write", "x"), named("run", null), named("run", "y") }));
    try t.expectEqualStrings("Action category `copy` contains duplicate identifier `x`; category-identifier pairs must be unique within a rule", (try names(a, &.{ named("copy", "x"), named("write", "y"), named("copy", "x") })).?);
    const none_after = "Analysis produced multiple actions with category `run` and at least one of them had no identifier. Add an identifier to these actions to disambiguate them";
    try t.expectEqualStrings(none_after, (try names(a, &.{ named("run", "y"), named("run", null) })).?);
    try t.expectEqualStrings(none_after, (try names(a, &.{ named("run", null), named("run", null) })).?);
}

test "record: writing, reading and naming records run out of memory cleanly" {
    try kit.sweep({}, struct {
        fn run(_: void, a: std.mem.Allocator) !void {
            for (records) |r| _ = try record.decode(a, try record.encode(a, r));
            _ = try names(a, &.{ named("copy", "x"), named("copy", "x") });
            _ = try names(a, &.{ named("run", null), named("run", null) });
        }
    }.run);
}
