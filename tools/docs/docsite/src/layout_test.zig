//! layout.zig: the document of a page equals the one written by hand (testdata/layout/README.md), every text escaped and every URL
//! encoded, the colours of the diagrams are in site.css, and every allocation failing.

const std = @import("std");
const assets = @import("assets");
const diagram = @import("diagram.zig");
const layout = @import("layout.zig");
const t = std.testing;

const page: layout.Page = .{
    .lang = "en",
    .site = "Demo & co",
    .title = "The <b> \"tool\"",
    .url = "/docs/b/",
    .raw_url = "/docs/b.md",
    .assets = "0123456789abcdef",
    .nav = &.{
        .{ .name = "Start", .items = &.{ .{ .title = "Home", .url = "/" }, .{ .title = "B", .url = "/docs/b/" } } },
        .{ .name = "Q&A", .items = &.{.{ .title = "A page", .url = "/docs/a page?/" }} },
    },
    .body = "<h1 id=\"b\">B</h1>\n",
};

test "layout_equals_hand_written_page" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(@embedFile("testdata/layout/page.html"), try layout.write(arena.allocator(), page));
}

test "the policy allows only 'self'" {
    // Every directive's only source is 'self': nothing inline, nothing from another site.
    var directives = std.mem.splitSequence(u8, layout.csp, "; ");
    var n: usize = 0;
    while (directives.next()) |d| : (n += 1) try t.expect(std.mem.endsWith(u8, d, " 'self'") and std.mem.count(u8, d, " ") == 1);
    try t.expectEqual(@as(usize, 3), n);
    try t.expect(std.mem.startsWith(u8, layout.csp, "default-src 'self'"));
}

test "text escapes &, <, > and \", and nothing else" {
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    try layout.text(&out.writer, "a&b<c>d\"e'f/\n");
    try t.expectEqualStrings("a&amp;b&lt;c&gt;d&quot;e'f/\n", out.written());
}

test "the colours of every diagram class are in site.css" {
    // diagram.zig's `theme` is held to a contrast of 4.5:1; site.css must draw the diagrams with those colours.
    const css = assets.files[0];
    try t.expectEqualStrings("site.css", css.name);
    for (diagram.theme) |p| {
        for ([_]diagram.Rgb{ p.fg, p.bg }) |c| {
            var buf: [7]u8 = undefined;
            const hex = try std.fmt.bufPrint(&buf, "#{x:0>6}", .{c});
            if (std.mem.indexOf(u8, css.bytes, hex) == null) {
                std.debug.print("{s} ({s}) is not in site.css\n", .{ hex, p.what });
                return error.ColourMissing;
            }
        }
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (layout.write(failing.allocator(), page)) |_| {
            try t.expect(!failing.has_induced_failure);
            break;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}
