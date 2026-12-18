//! The golden files of the action key (testdata/akey1_*.hex, docs/action-cache.md "Golden files"): bytes written by hand, each line
//! annotated with what it holds. Each is the bytes `encode` gives for the action written here, and the key is their SHA-256, written
//! here in hexadecimal. A change to the key that changes the bytes of version 1 turns these red.

const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("actions").record;
const action_key = @import("action_key.zig");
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

fn fill(b: u8) action_key.Digest {
    return [_]u8{b} ** 32;
}

const Golden = struct { name: []const u8, text: []const u8, r: record.Record, res: action_key.Resolution, key: []const u8 };

/// The record's inputs are the tool, then the source; the key lays them out by path.
const run: record.Record = .{
    .category = "cc",
    .identifier = "a.c",
    .inputs = &.{
        .{ .base = .{ .source = .{ .cell = "root", .path = "pkg/cc.sh" } } },
        .{ .base = .{ .source = .{ .cell = "root", .path = "pkg/a.c" } } },
    },
    .outputs = &.{.{ .path = "out/a.o", .type = .file, .content_based = false }},
    .payload = .{ .run = .{ .arguments = &.{ "cc.sh", "-c", "pkg/a.c" }, .env = &.{.{ .key = "LANG", .value = "C" }} } },
};
const run_res: action_key.Resolution = .{
    .inputs = &.{
        .{ .path = "pkg/cc.sh", .kind = .file, .mode = 0o755, .digest = fill(0x22) },
        .{ .path = "pkg/a.c", .kind = .file, .mode = 0o644, .digest = fill(0x11) },
    },
    .tools = &.{fill(0x33)},
    .platform = &.{.{ .key = "OSFamily", .value = "linux" }},
};

const download: record.Record = .{
    .category = "download_file",
    .identifier = "x.tgz",
    .inputs = &.{},
    .outputs = &.{.{ .path = "out/x.tgz", .type = .file, .content_based = true }},
    .payload = .{ .download_file = .{ .url = "https://example.com/x.tgz", .pins = &.{.{ .kind = .sha256, .digest = &([_]u8{0x44} ** 32) }}, .size = 1234 } },
};

const goldens = [_]Golden{
    .{ .name = "run", .text = @embedFile("testdata/akey1_run.hex"), .r = run, .res = run_res, .key = "f2026c8f6dabdb332d09637d8805198436a528793c4ee6948ebac809217ce558" },
    .{ .name = "download", .text = @embedFile("testdata/akey1_download.hex"), .r = download, .res = .{ .inputs = &.{} }, .key = "d483b596945abe26a6375a711eb98dec1e4578261dafefcd39ba6acbed7abcac" },
};

test "action key: each golden file is the bytes encode gives for its action, and the key is their SHA-256" {
    for (goldens) |g| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var refusal: action_key.Refusal = .{};
        t.expectEqualSlices(u8, try bytesOf(a, g.text), try action_key.encode(a, g.r, g.res, &refusal)) catch |e| {
            std.debug.print("golden file akey1_{s}.hex\n", .{g.name});
            return e;
        };
        const k = try action_key.of(a, g.r, g.res, &refusal);
        try t.expectEqualStrings(g.key, &std.fmt.bytesToHex(k.digest, .lower));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "ac/{s}", .{g.key}), &k.path());
    }
}
