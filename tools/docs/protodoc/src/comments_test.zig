// SPDX-License-Identifier: Apache-2.0
//! comments.zig: which comment documents an element, how its text is cleaned, the package conventions text, a table cell, and an
//! allocation that fails.

const std = @import("std");
const comments = @import("comments.zig");
const Location = @import("descriptor.zig").Location;
const t = std.testing;

test "comments_leading_trailing_detached_crlf_pipe" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Leading is taken over trailing.
    const both: Location = .{ .leading = " Leading.\n", .trailing = " Trailing.\n" };
    try t.expectEqualStrings("Leading.", (try comments.doc(a, &both)).?);
    // Trailing when there is no leading comment, or when the leading one is only blank lines.
    const trailing: Location = .{ .trailing = " Trailing.\n" };
    try t.expectEqualStrings("Trailing.", (try comments.doc(a, &trailing)).?);
    const blank: Location = .{ .leading = " \n\r\n", .trailing = " Trailing.\n" };
    try t.expectEqualStrings("Trailing.", (try comments.doc(a, &blank)).?);
    // A detached comment is never an element's documentation.
    const detached: Location = .{ .detached = &.{" Detached.\n"} };
    try t.expect((try comments.doc(a, &detached)) == null);
    try t.expect((try comments.doc(a, &Location{})) == null);
    // CRLF: the \r of each line goes; one space goes and the rest of the indentation stays; an empty line inside stays; the empty
    // lines at the end go; a long line is not rewrapped.
    const long = "x" ** 200;
    const crlf: Location = .{ .leading = " First line.\r\n    Indented code.\r\n\r\n After a blank line, " ++ long ++ "\r\n\r\n\r\n" };
    try t.expectEqualStrings("First line.\n   Indented code.\n\nAfter a blank line, " ++ long, (try comments.doc(a, &crlf)).?);
    // In a table cell a pipe is escaped and each line break is a space; outside one, both are kept.
    const pipe: Location = .{ .leading = " a | b\n c||d\n" };
    const text = (try comments.doc(a, &pipe)).?;
    try t.expectEqualStrings("a | b\nc||d", text);
    try t.expectEqualStrings("a \\| b c\\|\\|d", try comments.tableCell(a, text));
}

test "comments: clean keeps what is not the comment marker's space" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("", try comments.clean(a, ""));
    try t.expectEqualStrings("", try comments.clean(a, "\n\n"));
    // No space after the marker: nothing is taken off. A \r inside a line is not a line end.
    try t.expectEqualStrings("tight\na\rb", try comments.clean(a, "tight\na\rb\n"));
    // A comment with no newline at its end, and empty lines at its start, which are kept.
    try t.expectEqualStrings("\nlast", try comments.clean(a, "\n last"));
    // A lone \r line counts as empty.
    try t.expectEqualStrings("one", try comments.clean(a, " one\n\r"));
    try t.expectEqualStrings("", try comments.tableCell(a, ""));
    try t.expectEqualStrings("\\|", try comments.tableCell(a, "|"));
}

test "comments: find returns the first location of a path, by the whole path" {
    const locations = [_]Location{
        .{ .path = &.{ 4, 0 }, .leading = "first" },
        .{ .path = &.{ 4, 0, 2, 0 }, .leading = "field" },
        .{ .path = &.{ 4, 0 }, .leading = "second" },
    };
    try t.expectEqualStrings("first", comments.find(&locations, &.{ 4, 0 }).?.leading);
    try t.expectEqualStrings("field", comments.find(&locations, &.{ 4, 0, 2, 0 }).?.leading);
    try t.expect(comments.find(&locations, &.{4}) == null);
    try t.expect(comments.find(&locations, &.{ 4, 0, 2 }) == null);
    try t.expect(comments.find(&.{}, &.{}) == null);
}

test "comments: the package conventions text: a leading block of syntax, then of package, then the nearest detached block" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { locations: []const Location, want: ?[]const u8 };
    const cases = [_]Case{
        // The leading comment of `syntax`, over its detached licence header.
        .{ .locations = &.{.{ .path = &comments.syntax_path, .leading = " Conventions.\n", .detached = &.{" Licence.\n"} }}, .want = "Conventions." },
        // No leading comment: the last detached block, the one nearest the statement.
        .{ .locations = &.{.{ .path = &comments.syntax_path, .detached = &.{ " Licence.\n", " Conventions.\n" } }}, .want = "Conventions." },
        // Nothing before `syntax`: the block before `package`.
        .{ .locations = &.{ .{ .path = &comments.syntax_path }, .{ .path = &comments.package_path, .leading = " Package.\n" } }, .want = "Package." },
        // A last detached block that is only blank lines is no text: on to `package`.
        .{ .locations = &.{ .{ .path = &comments.syntax_path, .detached = &.{" \n"} }, .{ .path = &comments.package_path, .detached = &.{" Package.\n"} } }, .want = "Package." },
        // A licence header alone before `syntax`, and the block before `package`: the package's block, leading or detached.
        .{ .locations = &.{ .{ .path = &comments.syntax_path, .detached = &.{" Licence.\n"} }, .{ .path = &comments.package_path, .leading = " Package.\n" } }, .want = "Package." },
        .{ .locations = &.{ .{ .path = &comments.syntax_path, .detached = &.{" Licence.\n"} }, .{ .path = &comments.package_path, .detached = &.{" Package.\n"} } }, .want = "Package." },
        // A leading block of `syntax` comes before one of `package`.
        .{ .locations = &.{ .{ .path = &comments.syntax_path, .leading = " Syntax.\n" }, .{ .path = &comments.package_path, .leading = " Package.\n" } }, .want = "Syntax." },
        // The licence header is the only block of the file: it is taken.
        .{ .locations = &.{ .{ .path = &comments.syntax_path, .detached = &.{" Licence.\n"} }, .{ .path = &comments.package_path } }, .want = "Licence." },
        // No `syntax` location at all.
        .{ .locations = &.{.{ .path = &comments.package_path, .leading = " Package.\n" }}, .want = "Package." },
        // A comment of another element is not the conventions text.
        .{ .locations = &.{.{ .path = &.{ 4, 0 }, .leading = " Message.\n" }}, .want = null },
        .{ .locations = &.{ .{ .path = &comments.syntax_path }, .{ .path = &comments.package_path } }, .want = null },
        .{ .locations = &.{}, .want = null },
    };
    for (cases) |c| {
        const got = try comments.conventions(a, c.locations);
        if (c.want) |w| try t.expectEqualStrings(w, got.?) else try t.expect(got == null);
    }
}

test "comments: an allocation that fails is returned" {
    const loc: Location = .{ .path = &comments.syntax_path, .leading = " x\n", .detached = &.{" y\n"} };
    try t.expectError(error.OutOfMemory, comments.doc(t.failing_allocator, &loc));
    try t.expectError(error.OutOfMemory, comments.clean(t.failing_allocator, " x"));
    try t.expectError(error.OutOfMemory, comments.tableCell(t.failing_allocator, "x"));
    try t.expectError(error.OutOfMemory, comments.conventions(t.failing_allocator, &.{loc}));
    // An empty leading comment takes no allocation, so the one that fails is the detached block's.
    const detached_only: Location = .{ .path = &comments.syntax_path, .detached = &.{" y\n"} };
    try t.expectError(error.OutOfMemory, comments.conventions(t.failing_allocator, &.{detached_only}));
}
