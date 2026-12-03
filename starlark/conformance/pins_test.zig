//! The pins (data/PINS.tsv): every vendored file is the upstream file it names, byte for byte, and nothing in the data directory is unpinned.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const tables = @import("tables.zig");
const text = @import("text.zig");

/// The files under `dir`, as paths relative to it.
fn filesUnder(a: std.mem.Allocator, path: []const u8) ![]const []const u8 {
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    defer dir.close();
    var walker = try dir.walk(a);
    defer walker.deinit();
    var out: std.ArrayList([]const u8) = .empty;
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        try out.append(a, try a.dupe(u8, e.path));
    }
    return out.items;
}

fn realPins(a: std.mem.Allocator) ![]tables.Pin {
    var d = text.Diag{};
    return tables.pins(a, try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "data/PINS.tsv"), 1 << 20), &d);
}

fn pinOf(ps: []const tables.Pin, file: []const u8) !tables.Pin {
    for (ps) |p| {
        if (std.mem.eql(u8, p.file, file)) return p;
    }
    return error.TestUnexpectedResult;
}

test "pins: every file of the data directory is pinned, and each pinned file has the size and sha256 of its row" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ps = try realPins(a);
    const data = try kit.staged(a, "data");
    const files = try filesUnder(a, data);
    try t.expectEqual(@as(?[]const u8, null), tables.unpinned(ps, files));
    var checked: usize = 0;
    var not_copied: usize = 0;
    for (ps) |p| {
        if (std.mem.eql(u8, p.file, "-")) {
            not_copied += 1;
            continue;
        }
        var d = text.Diag{};
        const bytes = try std.fs.cwd().readFileAlloc(a, try std.fmt.allocPrint(a, "{s}/{s}", .{ data, p.file }), 1 << 20);
        tables.check(p, bytes, &d) catch {
            std.debug.print("{s}\n", .{d.message()});
            return error.TestUnexpectedResult;
        };
        checked += 1;
    }
    // Every row but those pinned and not copied (go.rs, and the corpus files excluded_syntax.tsv names) is a file checked, and the data
    // directory holds those files and the three tables.
    try t.expectEqual(ps.len - not_copied, checked);
    try t.expectEqual(checked + 3, files.len);
    try t.expectEqualStrings("facebook/starlark-rust:starlark/src/tests/go.rs", (try pinOf(ps, "-")).upstream);
}

test "pins: a file one byte different from its row fails the check, naming both digests; a file one byte longer, naming both sizes" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ps = try realPins(a);
    const p = try pinOf(ps, "eval_go/assign.star");
    const bytes = try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "data/eval_go/assign.star"), 1 << 20);
    const changed = try a.dupe(u8, bytes);
    changed[changed.len / 2] ^= 1;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(changed, &digest, .{});
    var d = text.Diag{};
    try t.expectError(error.Data, tables.check(p, changed, &d));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "eval_go/assign.star has sha256 {s}, and PINS.tsv:{d} pins {s}: it is not the upstream file", .{ &std.fmt.bytesToHex(digest, .lower), p.line, p.sha256 }), d.message());
    const longer = try std.mem.concat(a, u8, &.{ bytes, "\n" });
    try t.expectError(error.Data, tables.check(p, longer, &d));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "eval_go/assign.star is 7443 bytes, and PINS.tsv:{d} pins 7442: it is not the upstream file", .{p.line}), d.message());
}

test "pins: a file of the data directory that is in no row is found; the three tables are ours and need none" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const ps = try realPins(arena.allocator());
    const files = [_][]const u8{ "PINS.tsv", "exclusions.tsv", "tolerated.tsv", "eval_go/assign.star", "eval_go/new.star", "eval_go/other.star" };
    try t.expectEqualStrings("eval_go/new.star", tables.unpinned(ps, &files).?);
}

test "pins: the runner refuses a script whose bytes are not its pin's, before it runs anything (exit 2)" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "x.star", .text = "x = 1\n" }}, kit.no_rules, kit.no_rules, "");
    try c.put("data/eval_go/x.star", "x = 2\n");
    var s = kit.Scripted{};
    const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{}));
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expectEqualStrings("", r.out);
    var got: [32]u8 = undefined;
    var want: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("x = 2\n", &got, .{});
    std.crypto.hash.sha2.Sha256.hash("x = 1\n", &want, .{});
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "starlark_conformance: eval_go/x.star has sha256 {s}, and PINS.tsv:2 pins {s}: it is not the upstream file\n", .{
        &std.fmt.bytesToHex(got, .lower),
        &std.fmt.bytesToHex(want, .lower),
    }), r.err);
    try t.expectEqual(@as(usize, 0), s.runs.items.len);
}

test "pins: a malformed row of PINS.tsv is refused, naming its line" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "x.star", .text = "x = 1\n" }}, kit.no_rules, kit.no_rules, "");
    const hex64 = "0" ** 64;
    const hex40 = "0" ** 40;
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "a\tb\tc\n", "PINS.tsv:1: 3 fields, want 5, separated by tabs" },
        .{ "a\t\tc\td\te\n", "PINS.tsv:1: an empty field" },
        .{ "a\tu\t" ++ "0" ** 39 ++ "\t" ++ hex64 ++ "\t1\n", "PINS.tsv:1: the commit " ++ "0" ** 39 ++ " is not 40 lowercase hex digits" },
        .{ "a\tu\t" ++ "A" ** 40 ++ "\t" ++ hex64 ++ "\t1\n", "PINS.tsv:1: the commit " ++ "A" ** 40 ++ " is not 40 lowercase hex digits" },
        .{ "a\tu\t" ++ hex40 ++ "\t" ++ "g" ** 64 ++ "\t1\n", "PINS.tsv:1: the sha256 " ++ "g" ** 64 ++ " is not 64 lowercase hex digits" },
        .{ "a\tu\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t-1\n", "PINS.tsv:1: the size -1 is not a number of bytes" },
        .{ "a\tu\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t1\n#\na\tv\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t2\n", "PINS.tsv:3: a is pinned on line 1 already" },
    };
    for (cases) |k| {
        try c.put("data/PINS.tsv", k[0]);
        var s = kit.Scripted{};
        const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{}));
        try t.expectEqual(@as(u8, 2), r.status);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "starlark_conformance: {s}\n", .{k[1]}), r.err);
    }
    // Two rows of files pinned but not copied (`-`) are not the same file twice; a pin of a file outside eval_go/ is not a script.
    try c.put("data/PINS.tsv", "-\tu\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t1\n-\tv\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t1\nLICENSE\tw\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t1\n");
    var s = kit.Scripted{};
    const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{}));
    try t.expectEqualStrings("scripts 0/0 chunks 0/0\n", r.out);
    try t.expectEqual(@as(u8, 0), r.status);
}
