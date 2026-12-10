//! sitemap.zig: sitemap.xml lists each page's full URL once and holds no date, robots.txt names the sitemap and llms.txt, a URL is
//! percent-encoded, and every allocation failing.

const std = @import("std");
const sitemap = @import("sitemap.zig");
const Flaky = @import("flaky_test.zig").Flaky;
const t = std.testing;

/// The sitemap of `urls` at docs.example.org, allocated in `arena`.
fn map(arena: *std.heap.ArenaAllocator, list: []const []const u8) ![]u8 {
    return sitemap.sitemap(arena.allocator(), "docs.example.org", list);
}

const urls = [_][]const u8{ "/", "/docs/quickstart/", "/docs/guide/", "/docs/a page?/" };

test "sitemap_lists_each_page_once" {
    // The whole file, written by hand: each URL at the domain, once, in the order given; a space and a `?` percent-encoded.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try map(&arena, &urls);
    try t.expectEqualStrings(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
        \\<url><loc>https://docs.example.org/</loc></url>
        \\<url><loc>https://docs.example.org/docs/quickstart/</loc></url>
        \\<url><loc>https://docs.example.org/docs/guide/</loc></url>
        \\<url><loc>https://docs.example.org/docs/a%20page%3F/</loc></url>
        \\</urlset>
        \\
    , got);
    try t.expectEqual(urls.len, std.mem.count(u8, got, "<loc>"));
}

test "sitemap_has_no_date" {
    // No <lastmod>, and no digit but those of the XML version, the encoding's name and the protocol's version: the file is the same on
    // every day it is built.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // The URLs with no percent escape, whose hex digits are digits too.
    const got = try map(&arena, urls[0..3]);
    try t.expect(std.mem.indexOf(u8, got, "lastmod") == null);
    const rest = try std.mem.replaceOwned(u8, arena.allocator(), got, "sitemap/0.9", "");
    const utf = try std.mem.replaceOwned(u8, arena.allocator(), rest, "UTF-8", "");
    const bare = try std.mem.replaceOwned(u8, arena.allocator(), utf, "version=\"1.0\"", "");
    for (bare) |c| try t.expect(!std.ascii.isDigit(c));
}

test "a site of no page is an empty urlset" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try map(&arena, &.{});
    try t.expectEqualStrings("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n</urlset>\n", got);
}

test "robots_names_sitemap" {
    // Every crawler allowed everything; the sitemap and llms.txt named by their full URLs at the domain.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try sitemap.robots(arena.allocator(), "docs.example.org");
    try t.expectEqualStrings(
        \\User-agent: *
        \\Allow: /
        \\Sitemap: https://docs.example.org/sitemap.xml
        \\# llms.txt: https://docs.example.org/llms.txt
        \\
    , got);
}

test "every allocation that fails is returned as OutOfMemory" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (sitemap.sitemap(failing.allocator(), "docs.example.org", &urls)) |_| {
            try t.expect(!failing.has_induced_failure);
            break;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, sitemap.robots(failing.allocator(), "docs.example.org"));
}

test "the sitemap failing to grow at any byte of it is returned as OutOfMemory" {
    // The output grows geometrically, so a failing growth falls on a different write as the domain gets longer: a domain of each length
    // from 1 to 400 makes every write of the file in turn the one that finds the buffer full.
    for (1..401) |len| {
        const domain = try t.allocator.alloc(u8, len);
        defer t.allocator.free(domain);
        @memset(domain, 'd');
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var flaky: Flaky = .{ .backing = arena.allocator(), .fail_at = n };
            if (sitemap.sitemap(flaky.allocator(), domain, &urls)) |got| {
                try t.expect(!flaky.failed);
                try t.expect(std.mem.endsWith(u8, got, "</loc></url>\n</urlset>\n"));
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}
