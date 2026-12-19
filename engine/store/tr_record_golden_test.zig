//! The golden files of the target result record (testdata/trr1_*.hex, docs/store-layout.md "Golden files"): bytes written by hand, each
//! line annotated with what it holds. Each is checked both ways: the writer gives exactly those bytes for the record written here, and the
//! reader reads them back as that record. A change to the format that changes the bytes of version 1 turns these red.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tr = @import("tr_record.zig");
const t = std.testing;

/// The bytes a golden file's text holds: its hex pairs, each line's text after a `#` left out.
fn bytesOf(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const data = line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len];
        var pairs = std.mem.tokenizeAny(u8, data, " \t\r");
        while (pairs.next()) |p| try out.append(a, try std.fmt.parseInt(u8, p, 16));
    }
    return out.items;
}

fn fill(b: u8) tr.Digest {
    return [_]u8{b} ** 32;
}

const Golden = struct { name: []const u8, text: []const u8, r: tr.Record };

const goldens = [_]Golden{
    .{ .name = "file", .text = @embedFile("testdata/trr1_file.hex"), .r = .{
        .key = fill(0xaa),
        .providers = .{ .size = 10, .sha256 = fill(0x10) },
        .outputs = &.{.{ .path = "lib.a", .what = .{ .file = .{ .mode = 0o644, .blob = .{ .size = 5, .sha256 = fill(0x11) } } } }},
        .actions = &.{fill(0x21)},
        .tests = &.{},
        .validity = .{ .package = &.{}, .reads = &.{} },
        .engine = "0.1.0",
    } },
    .{ .name = "directory", .text = @embedFile("testdata/trr1_directory.hex"), .r = .{
        .key = fill(0xbb),
        .providers = .{ .size = 200, .sha256 = fill(0x12) },
        .outputs = &.{
            .{ .path = "bin", .what = .{ .symlink = "tool" } },
            .{ .path = "gen", .what = .{ .directory = fill(0x33) } },
            .{ .path = "tool", .what = .{ .file = .{ .mode = 0o755, .blob = tr.Blob.empty } } },
        },
        .actions = &.{ fill(0x22), fill(0x23) },
        .tests = &.{fill(0x31)},
        .validity = .{ .package = &.{.{ .op = .read, .path = "BUCK", .seen = .{ .digest = fill(0x41) } }}, .reads = &.{} },
        .engine = "1.2.3",
    } },
    .{ .name = "validity", .text = @embedFile("testdata/trr1_validity.hex"), .r = .{
        .key = fill(0xcc),
        .providers = .{ .size = 1, .sha256 = fill(0x13) },
        .outputs = &.{},
        .actions = &.{},
        .tests = &.{ fill(0x32), fill(0x34) },
        .validity = .{
            .package = &.{
                .{ .op = .list, .path = "src", .seen = .{ .digest = fill(0x42) } },
                .{ .op = .digest, .path = "src/a.c", .seen = .unknown },
                .{ .op = .stat, .path = "src/gone.h", .seen = .{ .failed = .not_found } },
            },
            .reads = &.{
                .{ .path = "src/a.c", .seen = .{ .file = fill(0x51) } },
                .{ .path = "src", .seen = .{ .directory = fill(0x52) } },
                .{ .path = "link", .seen = .{ .other = fill(0x53) } },
                .{ .path = "missing.h", .seen = .{ .failed = .not_found } },
            },
        },
        .engine = "",
    } },
};

test "tr record: each golden file is the bytes the writer gives for its record, and reads back as that record" {
    for (goldens) |g| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = try bytesOf(a, g.text);
        t.expectEqualSlices(u8, bytes, try tr.encode(a, g.r)) catch |e| {
            std.debug.print("golden file trr1_{s}.hex\n", .{g.name});
            return e;
        };
        try t.expectEqualDeep(g.r, try tr.decode(a, bytes));
    }
}
