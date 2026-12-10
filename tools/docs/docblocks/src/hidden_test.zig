// SPDX-License-Identifier: Apache-2.0
//! hidden.zig: each form of a mojo-hidden comment, the fence it goes to, and each refusal with its line and whole message.

const std = @import("std");
const fence = @import("fence.zig");
const hidden = @import("hidden.zig");
const t = std.testing;

fn attach(a: std.mem.Allocator, text: []const u8) !hidden.Attached {
    const found = try fence.findAll(a, text);
    return hidden.attach(a, "p.md", found.fences, found.comments);
}

const Want = struct { line: usize, text: []const u8 };

fn expectLines(want: []const Want, got: []const fence.Line) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqual(w.line, g.number);
        try t.expectEqualStrings(w.text, g.text);
    }
}

const Refused = struct { line: u32, code: []const u8, message: []const u8 };

fn expectRefused(want: []const Refused, got: hidden.Attached) !void {
    try t.expectEqual(want.len, got.refusals.len);
    for (want, got.refusals) |w, g| {
        try t.expectEqualStrings("p.md", g.file);
        try t.expectEqual(w.line, g.line);
        try t.expectEqualStrings(w.code, g.code);
        try t.expectEqualStrings(w.message, g.message);
    }
}

test "the forms: one line before, lines after with code on the closing line, an empty one, a tab after the marker" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try attach(a, "# P\n\n<!-- mojo-hidden  from std.testing import assert_equal  -->\n```mojo\nvar x = 1\n```\n" ++
        "<!-- mojo-hidden\n    assert_equal(x, 1)\n\nprint(x) -->\n\n<!-- mojo-hidden-->\n```mojo module\n```\n<!-- mojo-hidden\ty -->\n");
    try expectRefused(&.{}, got);
    try expectLines(&.{.{ .line = 3, .text = "from std.testing import assert_equal" }}, got.lines[0].before);
    // The lines of a comment of more lines are whole; the closing line's code is what stands before `-->`, as it stands.
    try expectLines(&.{ .{ .line = 8, .text = "    assert_equal(x, 1)" }, .{ .line = 9, .text = "" }, .{ .line = 10, .text = "print(x) " } }, got.lines[0].after);
    // An empty comment goes to its block and gives it no line.
    try expectLines(&.{}, got.lines[1].before);
    try expectLines(&.{.{ .line = 15, .text = "y" }}, got.lines[1].after);
    // Spaces and a tab before the closing `-->` are no line.
    const blank = try attach(a, "```mojo\na\n```\n<!-- mojo-hidden\nb\n \t-->\n");
    try expectRefused(&.{}, blank);
    try expectLines(&.{.{ .line = 5, .text = "b" }}, blank.lines[0].after);
}

test "a comment in a list item: its lines without the item's indentation, as the block's are" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try attach(arena.allocator(), "- item\n\n  <!-- mojo-hidden\n      x = 1\n  -->\n  ```mojo\n  print(x)\n  ```\n");
    try expectRefused(&.{}, got);
    try expectLines(&.{.{ .line = 4, .text = "    x = 1" }}, got.lines[0].before);
}

test "only a fence whose first word is mojo takes hidden lines; another comment is no hidden-lines comment" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try attach(arena.allocator(), "<!-- a note -->\n```mojo no_run\nx\n```\n<!-- another\nnote -->\n```text\ny\n```\n\n<!-- -->\n<!-- x\n<!--\n-->\n");
    try expectRefused(&.{}, got);
    try t.expectEqual(@as(usize, 2), got.lines.len);
    try expectLines(&.{}, got.lines[0].before);
    try expectLines(&.{}, got.lines[1].before);
    try t.expect(hidden.isMojo("mojo module group=g") and hidden.isMojo("mojo") and !hidden.isMojo("mojox") and !hidden.isMojo("text mojo"));
}

test "hidden-marker: a misspelt marker, and a marker inside another comment" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try attach(arena.allocator(), "<!-- mojo_hidden x -->\n```mojo\na\n```\n\n<!-- Mojo-hidden\ny\n-->\n\n<!-- mojo-hiddenx -->\n\n" ++
        "<!-- a note\n  <!-- mojo-hidden z\n<!-- not a marker\n-->\n");
    const exactly = "the hidden-lines marker is exactly `<!-- mojo-hidden`";
    try expectRefused(&.{
        .{ .line = 1, .code = "hidden-marker", .message = "`<!-- mojo_hidden`: " ++ exactly },
        .{ .line = 6, .code = "hidden-marker", .message = "`<!-- Mojo-hidden`: " ++ exactly },
        .{ .line = 10, .code = "hidden-marker", .message = "`<!-- mojo-hiddenx`: " ++ exactly },
        .{ .line = 13, .code = "hidden-marker", .message = "a `<!-- mojo` comment inside the HTML comment opened on line 12 is part of it" ++
            " and runs nowhere; close that comment with `-->` first" },
    }, got);
}

test "hidden-layout: text after -->, text after the marker on the first of more lines, a comment never closed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const after = "text after `-->` on a mojo-hidden line";
    const got = try attach(a, "<!-- mojo-hidden x --> y\n```mojo\na\n```\n<!-- mojo-hidden b\nc\n--> d\n");
    try expectRefused(&.{
        .{ .line = 1, .code = "hidden-layout", .message = after },
        .{ .line = 5, .code = "hidden-layout", .message = "a mojo-hidden comment of more than one line holds nothing after `<!-- mojo-hidden` on its first line" },
        .{ .line = 7, .code = "hidden-layout", .message = after },
    }, got);
    // The lines still go to their block: the refusal is what stops the page.
    try expectLines(&.{.{ .line = 1, .text = "x" }}, got.lines[0].before);
    try expectLines(&.{.{ .line = 6, .text = "c" }}, got.lines[0].after);
    const never = try attach(a, "```mojo\na\n```\n<!-- mojo-hidden\nb\n");
    try expectRefused(&.{.{ .line = 4, .code = "hidden-layout", .message = "a mojo-hidden comment is never closed with `-->`" }}, never);
    try expectLines(&.{}, never.lines[0].after);
    // A comment in a list item ends with the item, without `-->`.
    const item = try attach(a, "- ```mojo\n  a\n  ```\n  <!-- mojo-hidden\n  b\n\nnext\n");
    try expectRefused(&.{.{ .line = 4, .code = "hidden-layout", .message = "a mojo-hidden comment is never closed with `-->`" }}, item);
}

test "hidden-orphan: next to a block of another language, next to nothing, and between two Mojo blocks" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const nowhere = "a mojo-hidden comment must end on the line just before a ```mojo fence or start on the line just after its closing fence;" ++
        " this one runs nowhere";
    const got = try attach(arena.allocator(), "<!-- mojo-hidden x -->\n```sh\na\n```\n\n<!-- mojo-hidden y -->\n\n```mojo\nb\n```\n" ++
        "<!-- mojo-hidden z -->\n```mojo\nc\n```\n");
    try expectRefused(&.{
        .{ .line = 1, .code = "hidden-orphan", .message = nowhere },
        .{ .line = 6, .code = "hidden-orphan", .message = nowhere },
        .{ .line = 11, .code = "hidden-orphan", .message = "a mojo-hidden comment both follows one block and precedes another; put a blank line on one side" },
    }, got);
}

test "a Mojo fence never closed takes the comment before it, and none after" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try attach(arena.allocator(), "<!-- mojo-hidden x -->\n```mojo\na\n<!-- mojo-hidden y -->\n");
    try expectRefused(&.{}, got);
    try expectLines(&.{.{ .line = 1, .text = "x" }}, got.lines[0].before);
    try expectLines(&.{}, got.lines[0].after);
}

test "every allocation failing is OutOfMemory, with every refusal and form" {
    const text = "<!-- mojo_hidden x -->\n<!-- mojo-hidden x --> y\n```mojo\na\n```\n<!-- mojo-hidden b\nc\n--> d\n```mojo\ne\n```\n\n" ++
        "<!-- note\n<!-- mojo z\n-->\n\n<!-- mojo-hidden w -->\n\n<!-- mojo-hidden\nv\n";
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const found = try fence.findAll(arena.allocator(), text);
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (hidden.attach(failing.allocator(), "p.md", found.fences, found.comments)) |got| {
            try t.expectEqual(@as(usize, 8), got.refusals.len);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}
