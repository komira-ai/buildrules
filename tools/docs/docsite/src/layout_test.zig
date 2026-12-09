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

/// An allocator whose `fail_at`th allocation fails and which never grows a block in place, so every growth of the output is one
/// allocation the loop below can fail.
const Flaky = struct {
    backing: std.mem.Allocator,
    fail_at: usize,
    calls: usize = 0,
    failed: bool = false,

    fn allocator(self: *Flaky) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Flaky = @ptrCast(@alignCast(ctx));
        const i = self.calls;
        self.calls += 1;
        if (i == self.fail_at) {
            self.failed = true;
            return null;
        }
        return self.backing.rawAlloc(len, alignment, ra);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Flaky = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ra);
    }
};

test "the output failing to grow at any byte of the document is returned as OutOfMemory" {
    // The output grows geometrically, so a failing growth falls on a different write as the text before it gets longer: lengthening
    // the language by one byte at a time makes every write of the document, every escape and every encoded byte in turn the one
    // that finds the buffer full.
    var pad: usize = 0;
    while (pad < 1200) : (pad += 1) {
        const lang = try t.allocator.alloc(u8, pad);
        defer t.allocator.free(lang);
        @memset(lang, 'x');
        var p = page;
        p.lang = lang;
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var flaky: Flaky = .{ .backing = arena.allocator(), .fail_at = n };
            if (layout.write(flaky.allocator(), p)) |doc| {
                try t.expect(!flaky.failed);
                try t.expect(std.mem.endsWith(u8, doc, "</main>\n</div>\n</body>\n</html>\n"));
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "a page without navigation, a section without pages and empty texts are written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var p = page;
    p.lang = "";
    p.site = "";
    p.title = "";
    p.assets = "";
    p.raw_url = "";
    p.body = "";
    p.nav = &.{};
    const none = try layout.write(arena.allocator(), p);
    try t.expect(std.mem.indexOf(u8, none, "<title></title>\n<link rel=\"stylesheet\" href=\"/assets//theme.css\">\n") != null);
    try t.expect(std.mem.indexOf(u8, none, "<a class=\"brand\" href=\"/\"></a>") != null);
    try t.expect(std.mem.indexOf(u8, none, "aria-label=\"Documentation\">\n</nav>\n<main>\n</main>\n") != null);

    p.nav = &.{.{ .name = "", .items = &.{} }};
    const empty_section = try layout.write(arena.allocator(), p);
    try t.expect(std.mem.indexOf(u8, empty_section, "<p class=\"nav-section\"></p>\n<ul>\n</ul>\n</nav>\n") != null);
}
