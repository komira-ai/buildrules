//! help.zig: the flags a help names, the banned words in any case, and the programs of the first table of a README with each row
//! that cannot be read.

const std = @import("std");
const help = @import("help.zig");
const t = std.testing;

fn flagsOf(text: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    return t.allocator.dupe(u8, try std.mem.join(a, " ", try help.flags(a, text)));
}

fn expectFlags(want: []const u8, text: []const u8) !void {
    const got = try flagsOf(text);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

test "the flags of a usage, sorted, each once" {
    try expectFlags("--bind --docs --page --report", "usage: docblocks manifest --docs FILE --report FILE [--page FILE...] [--bind NAME=KIND...]\n" ++
        "       docblocks links --docs FILE --report FILE [--page FILE...]\n");
    try expectFlags("--help --tsc --x_y-z", "docblocks: unknown flag --help\n(--tsc=FILE) --x_y-z.");
    try expectFlags("--1st", "--1st");
}

test "what is not a flag: inside a word, three dashes, a bare --, a dash after it, the end of the text" {
    try expectFlags("", "a--b x---y --- -- --- --_x --");
    try expectFlags("", "");
    try expectFlags("", "rate--limit");
}

test "flags fails cleanly on every allocation that fails" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (help.flags(failing.allocator(), "--a --b --a --c")) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "a banned word in any case and anywhere in a flag; other flags are not banned" {
    try t.expectEqualStrings("bless", help.banned("--bless").?);
    try t.expectEqualStrings("update", help.banned("--UPDATE-goldens").?);
    try t.expectEqualStrings("accept", help.banned("--accept").?);
    try t.expectEqualStrings("regenerate", help.banned("--no-reGenerate").?);
    try t.expectEqualStrings("update", help.banned("--update").?);
    try t.expectEqualStrings("bless", help.banned("--auto-blessing").?);
    try t.expect(help.banned("--report") == null);
    try t.expect(help.banned("--allow-undocumented") == null);
    try t.expect(help.banned("--bles") == null);
}

fn readmeOf(text: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = switch (try help.readmeTools(a, text)) {
        .tools => |x| try std.mem.join(a, " ", x),
        .bad => |why| try std.fmt.allocPrint(a, "bad: {s}", .{why}),
    };
    return t.allocator.dupe(u8, got);
}

fn expectReadme(want: []const u8, text: []const u8) !void {
    const got = try readmeOf(text);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

const table =
    \\# tools/docs
    \\
    \\| tool | what it does | where it lives |
    \\|---|---|---|
    \\| one | Now: a tool. | `tools/docs/one/` |
    \\| two | Now: a tool, `a|b` in it. | `tools/docs/two/` (not in a release yet) |
    \\| three | Planned. | `tools/docs/three/` (not added yet) |
    \\| four | A library. | `tools/docs/four/` (no program yet) |
    \\| five | Scripts for the browser. | `tools/docs/five/` (browser modules) |
    \\
    \\| code | what |
    \\|---|---|
    \\| x | y |
    \\
;

test "the programs of the first table: a tool not in a release is one, a planned tool, a library and browser modules are not" {
    try expectReadme("one two", table);
}

test "a row that cannot be read is bad, and so is a README with no table" {
    try expectReadme("bad: no table", "# tools/docs\n\nNo table.\n");
    try expectReadme("bad: a row of fewer than two cells: | lone", "| tool | where |\n|---|---|\n| lone\n");
    try expectReadme("bad: the row of one names the directory `tools/docs/two/`, not `tools/docs/one/`", "| tool | where |\n|---|---|\n| one | `tools/docs/two/` |\n");
    try expectReadme("bad: the row of one has ` (soon)` after its directory", "| tool | where |\n|---|---|\n| one | `tools/docs/one/` (soon) |\n");
    try expectReadme("bad: the row of one has `(not added yet)` after its directory", "| tool | where |\n|---|---|\n| one | `tools/docs/one/`(not added yet) |\n");
    try expectReadme("", "| tool | where |\n|---|---|\n");
}

test "readmeTools fails cleanly on every allocation that fails" {
    const texts = [_][]const u8{ table, "| a | b |\n|---|---|\n| x |\n", "| a | b |\n|---|---|\n| x | `y` |\n", "| a | b |\n|---|---|\n| x | `tools/docs/x/` z |\n" };
    for (texts) |text| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (help.readmeTools(failing.allocator(), text)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
