//! The golden files of the action cache record (testdata/acr1_*.hex, engine/key/docs/action-cache.md "Golden files"): bytes written
//! by hand, each line annotated with what it holds. Each is checked both ways: the writer gives exactly those bytes for the record
//! written here, and the reader reads them back as that record. A change to the format that changes the bytes of version 1 turns
//! these red.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ac = @import("ac_record.zig");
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

fn fill(b: u8) ac.Digest {
    return [_]u8{b} ** 32;
}

const Golden = struct { name: []const u8, text: []const u8, r: ac.Record };

const goldens = [_]Golden{
    .{ .name = "file", .text = @embedFile("testdata/acr1_file.hex"), .r = .{
        .key = fill(0xaa),
        .outputs = &.{.{ .path = "out/a.o", .what = .{ .file = .{ .mode = 0o644, .blob = .{ .size = 5, .sha256 = fill(0x11) } } } }},
        .exit_code = 0,
        .stdout = ac.Blob.empty,
        .stderr = .{ .size = 3, .sha256 = fill(0x22) },
        .duration_us = 1500,
    } },
    .{ .name = "directory", .text = @embedFile("testdata/acr1_directory.hex"), .r = .{
        .key = fill(0xbb),
        .outputs = &.{.{ .path = "out/d", .what = .{ .directory = fill(0x33) } }},
        .exit_code = 0,
        .stdout = .{ .size = 2, .sha256 = fill(0x44) },
        .stderr = ac.Blob.empty,
        .duration_us = 0,
    } },
    .{ .name = "failed", .text = @embedFile("testdata/acr1_failed.hex"), .r = .{
        .key = fill(0xcc),
        .outputs = &.{},
        .exit_code = -9,
        .stdout = ac.Blob.empty,
        .stderr = .{ .size = 300, .sha256 = fill(0x55) },
        .duration_us = 2_000_000,
    } },
    .{ .name = "mixed", .text = @embedFile("testdata/acr1_mixed.hex"), .r = .{
        .key = fill(0xdd),
        .outputs = &.{
            .{ .path = "out/bin", .what = .{ .symlink = "tool" } },
            .{ .path = "out/lib", .what = .{ .directory = fill(0x66) } },
            .{ .path = "out/tool", .what = .{ .file = .{ .mode = 0o755, .blob = ac.Blob.empty } } },
        },
        .exit_code = 0,
        .stdout = .{ .size = 128, .sha256 = fill(0x77) },
        .stderr = ac.Blob.empty,
        .duration_us = 1,
    } },
};

test "ac record: each golden file is the bytes the writer gives for its record, and reads back as that record" {
    for (goldens) |g| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = try bytesOf(a, g.text);
        t.expectEqualSlices(u8, bytes, try ac.encode(a, g.r)) catch |e| {
            std.debug.print("golden file acr1_{s}.hex\n", .{g.name});
            return e;
        };
        try t.expectEqualDeep(g.r, try ac.decode(a, bytes));
    }
}
