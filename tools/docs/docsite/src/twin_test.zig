//! twin.zig: the raw twin of a page, each link to a page or an example file made absolute and every other byte kept, and the
//! percent-encoding of a URL; every allocation failing.

const std = @import("std");
const links = @import("links.zig");
const twin = @import("twin.zig");
const t = std.testing;

const site: links.Site = .{
    .pages = &.{
        .{ .path = "docs/index.md", .url = "/" },
        .{ .path = "docs/a.md", .url = "/docs/a/" },
        .{ .path = "docs/g/index.md", .url = "/docs/g/" },
        .{ .path = "docs/sp ace.md", .url = "/docs/sp ace/" },
    },
    .examples = &.{"examples"},
};

const page =
    \\# A
    \\
    \\See [home](index.md), [g](g/index.md#part), [self](#a), [itself](), [escaped](index%2Emd) and [ext](https://example.com/x),
    \\<https://example.com/y>, www.example.com, [file](../examples/x.toml#L2), ![img](../examples/i.png "The picture"),
    \\[space](<sp ace.md>) and [out](../../x.md).
    \\
    \\[ref]: g/index.md
    \\
    \\Code is not read: `[code](index.md)`.
    \\
    \\```sh ignore (shows a link the site does not hold)
    \\echo "[in a block](index.md)"
    \\```
    \\
;

test "raw_twin_links_absolute" {
    // Each link to a page is the URL of its raw twin and each link to an example file the URL of its copy, from https://<domain>, the
    // anchor as the page writes it; an anchor of the page, an external link, a bare link, a link the site cannot hold and code stay.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(
        \\# A
        \\
        \\See [home](https://docs.example.org/index.md), [g](https://docs.example.org/docs/g.md#part), [self](#a), [itself](), [escaped](https://docs.example.org/index.md) and [ext](https://example.com/x),
        \\<https://example.com/y>, www.example.com, [file](https://docs.example.org/examples/examples/x.toml#L2), ![img](https://docs.example.org/examples/examples/i.png "The picture"),
        \\[space](<https://docs.example.org/docs/sp%20ace.md>) and [out](../../x.md).
        \\
        \\[ref]: https://docs.example.org/docs/g.md
        \\
        \\Code is not read: `[code](index.md)`.
        \\
        \\```sh ignore (shows a link the site does not hold)
        \\echo "[in a block](index.md)"
        \\```
        \\
    , try twin.write(arena.allocator(), "docs/a.md", page, site, "docs.example.org"));
}

test "a link of a query alone is the page itself, the URL of its own raw twin; an empty destination is no link and stays" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(
        "# G\n\n[me](https://d.org/docs/g.md), [up](https://d.org/docs/a.md) and [none]()\n",
        try twin.write(arena.allocator(), "docs/g/index.md", "# G\n\n[me](?x=1), [up](../a.md) and [none]()\n", site, "d.org"),
    );
}

test "raw_twin_keeps_ignore_reason" {
    // A page with no link to rewrite is its twin byte for byte: the fence line keeps `ignore (reason)`, a diagram block stays text, and
    // a page without a line ending at its end gets none.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ignored =
        \\# Two directories as one S3 bucket
        \\
        \\```toml ignore (an excerpt of the linked file; the whole file is tested)
        \\[hot_store]
        \\kind   = "dir"
        \\```
        \\
        \\```diagram
        \\alt: A box.
        \\node a 0 0 "A" "a"
        \\```
    ;
    try t.expectEqualStrings(ignored, try twin.write(arena.allocator(), "docs/a.md", ignored, site, "docs.example.org"));
    try t.expectEqualStrings("", try twin.write(arena.allocator(), "docs/a.md", "", site, "docs.example.org"));
}

test "a URL keeps letters, digits and -._~/!$&'*+,;=:@ and writes every other byte as %XX" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("https://d.org/", try twin.url(a, "d.org", "/"));
    try t.expectEqualStrings("https://d.org/aZ09-._~/!$&'*+,;=:@", try twin.url(a, "d.org", "/aZ09-._~/!$&'*+,;=:@"));
    try t.expectEqualStrings("https://d.org/a%20b/%28x%29%25%C3%A9%3C%3E%5C%23%3F%22%0A", try twin.url(a, "d.org", "/a b/(x)%\xc3\xa9<>\\#?\"\n"));
}

test "every allocation that fails is returned as OutOfMemory" {
    for ([_][]const u8{ page, "# A\n" }) |p| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (twin.write(failing.allocator(), "docs/a.md", p, site, "docs.example.org")) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, twin.url(failing.allocator(), "d.org", "/x"));
}
