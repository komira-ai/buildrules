//! links.zig: where each kind of destination goes, every refusal with its reason, and every allocation failing.

const std = @import("std");
const links = @import("links.zig");
const t = std.testing;

const site: links.Site = .{
    .pages = &.{
        .{ .path = "docs/index.md", .url = "/" },
        .{ .path = "docs/a.md", .url = "/docs/a/" },
        .{ .path = "docs/sub/b.md", .url = "/docs/sub/b/" },
        .{ .path = "docs/my page.md", .url = "/docs/my page/" },
    },
    .examples = &.{ "examples", "more/ex" },
};

fn expectKeep(page: []const u8, dest: []const u8) !void {
    try t.expectEqual(links.Target.keep, try links.resolve(t.allocator, site, page, dest));
}

fn expectPage(page: []const u8, dest: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, (try links.resolve(arena.allocator(), site, page, dest)).page);
}

fn expectExample(page: []const u8, dest: []const u8, path: []const u8, url: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try links.resolve(arena.allocator(), site, page, dest);
    try t.expectEqualStrings(path, got.example.path);
    try t.expectEqualStrings(url, got.example.url);
}

fn expectEscape(page: []const u8, dest: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try links.resolve(arena.allocator(), site, page, dest);
    try t.expectEqualStrings(why, got.escape);
}

test "an anchor of the page and an external link are kept as written" {
    try expectKeep("docs/a.md", "#install");
    try expectKeep("docs/a.md", "#");
    try expectKeep("docs/a.md", "https://example.com/x.md");
    try expectKeep("docs/a.md", "HTTPS://example.com/");
    try expectKeep("docs/a.md", "http://example.com/");
    try expectKeep("docs/a.md", "mailto:docs");
}

test "a link to a page is its URL with the link's anchor" {
    try expectPage("docs/a.md", "sub/b.md", "/docs/sub/b/");
    try expectPage("docs/sub/b.md", "../a.md#why", "/docs/a/#why");
    try expectPage("docs/sub/b.md", "../index.md", "/");
    try expectPage("docs/a.md", "./sub//./b.md", "/docs/sub/b/");
    try expectPage("docs/a.md", "sub/b.md/", "/docs/sub/b/");
    // The query is dropped, the anchor kept.
    try expectPage("docs/a.md", "a.md?x=1#y", "/docs/a/#y");
    // An empty path is the page itself.
    try expectPage("docs/a.md", "", "/docs/a/");
    try expectPage("docs/a.md", "?x=1", "/docs/a/");
    // A percent escape is decoded; a `%` that does not start one is itself.
    try expectPage("docs/a.md", "my%20page.md", "/docs/my page/");
    try expectPage("docs/a.md", "%61.md", "/docs/a/");
    try expectEscape("docs/a.md", "a%zz.md", "names `docs/a%zz.md`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "a%2", "names `docs/a%2`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "a%6g.md", "names `docs/a%6g.md`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "a%", "names `docs/a%`, which is not a page of the site nor under an example root of docs.toml");
}

test "a file under an example root is /examples/ and its path from the tree's root; the root is not" {
    // A file under an example root, or the root itself, is /examples/<its path from the tree's root>, with the link's anchor.
    try expectExample("docs/a.md", "../examples/site.toml", "examples/site.toml", "/examples/examples/site.toml");
    try expectExample("docs/sub/b.md", "../../examples/deep/x.rs#L3-L9", "examples/deep/x.rs", "/examples/examples/deep/x.rs#L3-L9");
    try expectExample("docs/a.md", "../more/ex/y.txt", "more/ex/y.txt", "/examples/more/ex/y.txt");
    // The root itself is a directory, which dist does not hold.
    try expectEscape("docs/a.md", "../examples", "names `examples`, which is not a page of the site nor under an example root of docs.toml");
    // A name that only starts like a root is not under it.
    try expectEscape("docs/a.md", "../examples2/x", "names `examples2/x`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "../more/exa", "names `more/exa`, which is not a page of the site nor under an example root of docs.toml");
}

test "every way a link leaves dist is refused, with its reason" {
    try expectEscape("docs/a.md", "../../x.md", "climbs above the tree of docs.toml");
    try expectEscape("docs/a.md", "/docs/a.md", "starts with `/`; a link of a page is relative to the page");
    try expectEscape("docs/a.md", "//example.com/x", "starts with `/`; a link of a page is relative to the page");
    try expectEscape("docs/a.md", "javascript:alert(1)", "has the scheme `javascript:`; a link of a page is https:, mailto: or relative to the page");
    try expectEscape("docs/a.md", "ftp://example.com/", "has the scheme `ftp:`; a link of a page is https:, mailto: or relative to the page");
    try expectEscape("docs/a.md", "a+b.c-d:x", "has the scheme `a+b.c-d:`; a link of a page is https:, mailto: or relative to the page");
    try expectEscape("docs/a.md", "../README.md", "names `README.md`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "logo.png", "names `docs/logo.png`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "..", "names ``, which is not a page of the site nor under an example root of docs.toml");
}

test "what is not a scheme: a colon first, after a digit first, or after a character a scheme does not hold" {
    try expectEscape("docs/a.md", ":x", "names `docs/:x`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "1a:x", "names `docs/1a:x`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "a_b:x", "names `docs/a_b:x`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "sub/b:x", "names `docs/sub/b:x`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "noscheme", "names `docs/noscheme`, which is not a page of the site nor under an example root of docs.toml");
}

test "a page at the root of the tree resolves from the root" {
    const top: links.Site = .{ .pages = &.{ .{ .path = "index.md", .url = "/" }, .{ .path = "x.md", .url = "/x/" } }, .examples = &.{} };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("/x/", (try links.resolve(arena.allocator(), top, "index.md", "x.md")).page);
    try t.expectEqualStrings("climbs above the tree of docs.toml", (try links.resolve(arena.allocator(), top, "index.md", "../x.md")).escape);
}

test "every allocation that fails is returned as OutOfMemory" {
    for ([_][]const u8{ "sub/b.md#x", "../examples/a", "javascript:x", "a1:x", "nowhere", "my%20page.md", "a%zz", "%zz", "../../x", "..", "./a.md?q#y" }) |dest| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (links.resolve(failing.allocator(), site, "docs/a.md", dest)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "a scheme may hold digits and + - . after its first letter" {
    try expectEscape("docs/a.md", "a1:x", "has the scheme `a1:`; a link of a page is https:, mailto: or relative to the page");
    try expectEscape("docs/a.md", "x-1.2+3:y", "has the scheme `x-1.2+3:`; a link of a page is https:, mailto: or relative to the page");
    try expectEscape("docs/a.md", "a-b:y", "has the scheme `a-b:`; a link of a page is https:, mailto: or relative to the page");
    try expectEscape("docs/a.md", "a.b:y", "has the scheme `a.b:`; a link of a page is https:, mailto: or relative to the page");
}

test "percent escapes: a bad first digit, a bad second digit, upper case digits, and one that ends the path (decoded)" {
    try expectEscape("docs/a.md", "%zz", "names `docs/%zz`, which is not a page of the site nor under an example root of docs.toml");
    try expectEscape("docs/a.md", "%z1", "names `docs/%z1`, which is not a page of the site nor under an example root of docs.toml");
    try expectPage("docs/a.md", "sub/b%2E%6D%64", "/docs/sub/b/");
    try expectPage("docs/a.md", "sub%2Fb.md", "/docs/sub/b/");
    try expectEscape("docs/a.md", "a%20", "names `docs/a `, which is not a page of the site nor under an example root of docs.toml");
}

test "a query after the anchor's # belongs to the anchor" {
    try expectPage("docs/a.md", "a.md#y?z", "/docs/a/#y?z");
    try expectPage("docs/a.md", "a.md?q?r#y", "/docs/a/#y");
    try expectExample("docs/a.md", "../examples/x?q#y", "examples/x", "/examples/examples/x#y");
}
