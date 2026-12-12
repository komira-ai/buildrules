//! site.zig: the pages of docs.toml and their order, the URL, raw URL and file of each, two pages at one URL, a page at the URL of a
//! file dist writes, the summary, domain, note and optional of a section, pages excluded, a docs.toml with no domain or an excluded home
//! page, a docs.toml that is not TOML or that its schema refuses, the skill of `[skill]` and none without it, whether docs.toml declares
//! the MCP server (mcpOn), the flags file of the MCP server (mcpFlags: its lines and their order, its refusals, a value with a newline),
//! and every allocation failing.

const std = @import("std");
const site = @import("site.zig");
const t = std.testing;

const head = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\ndomain = \"docs.example.org\"\nlicense = \"Apache-2.0\"\nlang = \"en-GB\"\n";

fn load(arena: *std.heap.ArenaAllocator, src: []const u8) !site.Loaded {
    return site.load(arena.allocator(), "docs.toml", src);
}

test "the pages are the home page, then each section's in the order of docs.toml, each once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try load(&arena, head ++
        \\home = "docs/start.md"
        \\[pages]
        \\roots = ["docs"]
        \\[examples]
        \\roots = ["examples", "more/ex"]
        \\[[section]]
        \\name = "Use"
        \\pages = ["docs/z.md", "docs/start.md", "docs/a/index.md"]
        \\[[section]]
        \\name = "Also"
        \\pages = ["docs/b/README.md", "docs/a.b.md"]
        \\
    )).site;
    try t.expectEqualStrings("demo", got.name);
    try t.expectEqualStrings("A demo.", got.summary);
    try t.expectEqualStrings("docs.example.org", got.domain);
    try t.expectEqualStrings("en-GB", got.lang);
    try t.expectEqualStrings("docs.example.org", got.domain);
    const want = [_][2][]const u8{
        .{ "docs/start.md", "/" },
        .{ "docs/z.md", "/docs/z/" },
        .{ "docs/a/index.md", "/docs/a/" },
        .{ "docs/b/README.md", "/docs/b/" },
        .{ "docs/a.b.md", "/docs/a.b/" },
    };
    try t.expectEqual(want.len, got.links.pages.len);
    for (want, got.links.pages) |w, p| {
        try t.expectEqualStrings(w[0], p.path);
        try t.expectEqualStrings(w[1], p.url);
    }
    try t.expectEqual(@as(usize, 2), got.sections.len);
    try t.expectEqualStrings("Use", got.sections[0].name);
    try t.expectEqualSlices(usize, &.{ 1, 0, 2 }, got.sections[0].pages);
    try t.expectEqualStrings("Also", got.sections[1].name);
    try t.expectEqualSlices(usize, &.{ 3, 4 }, got.sections[1].pages);
    try t.expectEqual(@as(usize, 2), got.links.examples.len);
    try t.expectEqualStrings("examples", got.links.examples[0]);
    try t.expectEqualStrings("more/ex", got.links.examples[1]);
}

test "two pages at one URL are refused, page-url-twice, each pair once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try load(&arena, head ++
        \\home = "docs/start.md"
        \\[pages]
        \\roots = ["docs", "index.md"]
        \\[[section]]
        \\name = "Use"
        \\pages = ["docs/x.md", "docs/x/index.md", "index.md", "docs/x/README.md"]
        \\
    )).refused;
    try t.expectEqual(@as(usize, 4), got.len);
    try t.expectEqualStrings("page-url-twice: docs/x.md and docs/x/index.md are both at /docs/x/", got[0]);
    try t.expectEqualStrings("page-url-twice: docs/start.md and index.md are both at /", got[1]);
    try t.expectEqualStrings("page-url-twice: docs/x.md and docs/x/README.md are both at /docs/x/", got[2]);
    try t.expectEqualStrings("page-url-twice: docs/x/index.md and docs/x/README.md are both at /docs/x/", got[3]);
}

test "a page at /404.html/, /robots.txt/ or /sitemap.xml/ is refused, page-url-reserved; a page beside or under one is not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try load(&arena, head ++
        \\home = "docs/start.md"
        \\[pages]
        \\roots = ["docs", "404.html.md", "robots.txt", "sitemap.xml"]
        \\[[section]]
        \\name = "Use"
        \\pages = ["404.html.md", "robots.txt/index.md", "sitemap.xml/README.md", "docs/sitemap.xml.md", "sitemap.xml/x.md", "docs/robots.md"]
        \\
    )).refused;
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings("page-url-reserved: 404.html.md would be at /404.html/, where dist writes the file 404.html", got[0]);
    try t.expectEqualStrings("page-url-reserved: robots.txt/index.md would be at /robots.txt/, where dist writes the file robots.txt", got[1]);
    try t.expectEqualStrings("page-url-reserved: sitemap.xml/README.md would be at /sitemap.xml/, where dist writes the file sitemap.xml", got[2]);
}

test "a docs.toml that is not TOML, or that its schema refuses, is unusable: the first fault" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("docs.toml:2: not TOML: expected `=` after a key", (try load(&arena, "schema = 1\nname\n")).unusable);
    try t.expectEqualStrings("docs.toml:1: home-missing: docs.toml has no `home` (docblocks manifest names every refusal)", (try load(&arena, head ++
        \\[pages]
        \\roots = ["docs"]
        \\[[section]]
        \\name = "Use"
        \\pages = ["docs/a.md"]
        \\
    )).unusable);
}

test "a docs.toml with no section and no example loads a site of the home page alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try load(&arena, head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n")).site;
    try t.expectEqual(@as(usize, 1), got.links.pages.len);
    try t.expectEqualStrings("d/h.md", got.links.pages[0].path);
    try t.expectEqualStrings("/", got.links.pages[0].url);
    try t.expectEqual(@as(usize, 0), got.sections.len);
    try t.expectEqual(@as(usize, 0), got.links.examples.len);
}

test "a section listing only the home page, and a page listed by two sections, are one page each" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try load(&arena, head ++
        \\home = "d/h.md"
        \\[pages]
        \\roots = ["d"]
        \\[[section]]
        \\name = "S"
        \\pages = ["d/h.md"]
        \\[[section]]
        \\name = "T"
        \\pages = ["d/x.md"]
        \\[[section]]
        \\name = "U"
        \\pages = ["d/x.md", "d/h.md"]
        \\
    )).site;
    try t.expectEqual(@as(usize, 2), got.links.pages.len);
    try t.expectEqualSlices(usize, &.{0}, got.sections[0].pages);
    try t.expectEqualSlices(usize, &.{1}, got.sections[1].pages);
    try t.expectEqualSlices(usize, &.{ 1, 0 }, got.sections[2].pages);
}

test "a section keeps its note and optional; an excluded page is in no section, and a section of excluded pages is left out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try load(&arena, head ++
        \\home = "d/h.md"
        \\[pages]
        \\roots = ["d"]
        \\exclude = ["d/design", "d/old.md"]
        \\[[section]]
        \\name = "S"
        \\pages = ["d/h.md", "d/design/a.md", "d/x.md", "d/old.md"]
        \\note = "Read these first."
        \\[[section]]
        \\name = "Gone"
        \\pages = ["d/design/b.md"]
        \\[[section]]
        \\name = "Optional"
        \\pages = ["d/design.md", "d/old.md.txt"]
        \\optional = true
        \\
    )).site;
    // d/design.md and d/old.md.txt are not under an exclude: an exclude is a path or a directory, not a prefix of a name.
    try t.expectEqual(@as(usize, 4), got.links.pages.len);
    for ([_][]const u8{ "d/h.md", "d/x.md", "d/design.md", "d/old.md.txt" }, got.links.pages) |w, p| try t.expectEqualStrings(w, p.path);
    try t.expectEqual(@as(usize, 2), got.sections.len);
    try t.expectEqualStrings("S", got.sections[0].name);
    try t.expectEqualSlices(usize, &.{ 0, 1 }, got.sections[0].pages);
    try t.expectEqualStrings("Read these first.", got.sections[0].note.?);
    try t.expect(!got.sections[0].optional);
    try t.expectEqualStrings("Optional", got.sections[1].name);
    try t.expectEqualSlices(usize, &.{ 2, 3 }, got.sections[1].pages);
    try t.expect(got.sections[1].note == null);
    try t.expect(got.sections[1].optional);
}

test "a docs.toml with no domain, and one whose home page is excluded, are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const no_domain = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\nlicense = \"MIT\"\nlang = \"en\"\n";
    const got = (try load(&arena, no_domain ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\nexclude = [\"d\"]\n")).refused;
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("domain-missing: docs.toml has no `domain`: the raw twins, llms.txt, llms-full.txt, sitemap.xml and robots.txt name the site by it", got[0]);
    try t.expectEqualStrings("home-excluded: d/h.md is the home page and `pages.exclude` names `d`: the site would have no page at /", got[1]);
}

test "mcpOn: [api.mcp] is on; no [api], [api] without mcp, and skill.mcp alone are mcp-off; an unusable docs.toml is unusable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n";
    try t.expect(try site.mcpOn(a, "docs.toml", base ++ "[api.mcp]\nserver_name = \"demo\"\n") == .on);
    try t.expect(try site.mcpOn(a, "docs.toml", base ++ "[api]\ncli = \"demo\"\n[api.mcp]\n") == .on);
    const off = "mcp-off: site/docs.toml has no `[api.mcp]`: the site declares no MCP server";
    try t.expectEqualStrings(off, (try site.mcpOn(a, "site/docs.toml", base)).off);
    try t.expectEqualStrings(off, (try site.mcpOn(a, "site/docs.toml", base ++ "[api]\ncli = \"demo\"\n")).off);
    try t.expectEqualStrings(off, (try site.mcpOn(a, "site/docs.toml", base ++
        "[skill]\nname = \"demo\"\nuse_when = \"Use it.\"\ntext = \"d/h.md\"\nmcp = true\n")).off);
    try t.expectEqualStrings("docs.toml:2: not TOML: expected `=` after a key", (try site.mcpOn(a, "docs.toml", "schema = 1\nname\n")).unusable);
    try t.expectEqualStrings("docs.toml:1: home-missing: docs.toml has no `home` (docblocks manifest names every refusal)", (try site.mcpOn(a, "docs.toml", head ++
        "[pages]\nroots = [\"d\"]\n[api.mcp]\n")).unusable);
}

test "the skill is the name and use_when of [skill]; a docs.toml without [skill] has none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const base = head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n";
    const k = (try load(&arena, base ++ "[skill]\nname = \"demo-skill\"\nuse_when = \"Use it when the demo is asked for.\"\ntext = \"d/s.md\"\n")).site.skill.?;
    try t.expectEqualStrings("demo-skill", k.name);
    try t.expectEqualStrings("Use it when the demo is asked for.", k.use_when);
    try t.expect((try load(&arena, base)).site.skill == null);
}

const mcp_base = head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n";
const mcp_api = "[api]\nprotos = [\"p/a.proto\"]\ncli = \"demo-cli\"\n";

test "mcpFlags: the flags of protodoc catalog, one a line in the order descriptors, server, instructions, exclude, the excluded sorted by bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = mcp_base ++ mcp_api ++ "[api.mcp]\nserver_name = \"srv\"\ninstructions = \"d/mcp.md\"\n" ++
        "[api.excluded]\n\"Z/Last\" = \"Left out, the last.\"\n\"A/First\" = \"Left out, the first.\"\n\"M/Mid\" = \"Left out, in the middle.\"\n\"A/First2\" = \"Left out, after the first.\"\n";
    try t.expectEqualStrings(
        "--descriptors=bin/set.pb\n--server=srv\n--instructions=site/d/mcp.md\n--exclude=A/First\n--exclude=A/First2\n--exclude=M/Mid\n--exclude=Z/Last\n",
        (try site.mcpFlags(a, "site/docs.toml", src, "bin/set.pb")).flags,
    );
}

test "mcpFlags: no server_name is the name of the site, no instructions is no line, nothing excluded is no line; the descriptors are as given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = mcp_base ++ mcp_api ++ "[api.mcp]\n";
    try t.expectEqualStrings("--descriptors=set.pb\n--server=demo\n", (try site.mcpFlags(a, "docs.toml", src, "set.pb")).flags);
    try t.expectEqualStrings("--descriptors=/abs/../set.pb\n--server=demo\n", (try site.mcpFlags(a, "a/b/docs.toml", src, "/abs/../set.pb")).flags);
}

test "mcpFlags: the instructions path is from the directory of docs.toml, and the path alone when docs.toml has no directory part" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = mcp_base ++ mcp_api ++ "[api.mcp]\ninstructions = \"d/mcp.md\"\n";
    try t.expectEqualStrings("--descriptors=s\n--server=demo\n--instructions=d/mcp.md\n", (try site.mcpFlags(a, "docs.toml", src, "s")).flags);
    try t.expectEqualStrings("--descriptors=s\n--server=demo\n--instructions=x/y/d/mcp.md\n", (try site.mcpFlags(a, "x/y/docs.toml", src, "s")).flags);
    try t.expectEqualStrings("--descriptors=s\n--server=demo\n--instructions=/d/mcp.md\n", (try site.mcpFlags(a, "/docs.toml", src, "s")).flags);
}

test "mcpFlags: no [api.mcp] is mcp-off, whether there is no [api] or an [api] without it, and it is refused before the other refusals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const off = "mcp-off: site/docs.toml has no `[api.mcp]`: the site declares no MCP server";
    try t.expectEqualStrings(off, (try site.mcpFlags(a, "site/docs.toml", mcp_base, "set.pb")).refused);
    try t.expectEqualStrings(off, (try site.mcpFlags(a, "site/docs.toml", mcp_base ++ mcp_api, "set.pb")).refused);
    try t.expectEqualStrings(off, (try site.mcpFlags(a, "site/docs.toml", mcp_base ++ "[api]\ncli = \"demo-cli\"\n", null)).refused);
}

test "mcpFlags: [api.mcp] without both protos and cli is mcp-needs-api, before mcp-descriptors-missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = "mcp-needs-api: site/docs.toml: an MCP server is made from `[api]` `protos` and `cli`, and docs.toml has not both";
    inline for ([_][]const u8{
        "[api.mcp]\n",
        "[api]\ncli = \"demo-cli\"\n[api.mcp]\n",
        "[api]\nprotos = []\ncli = \"demo-cli\"\n[api.mcp]\n",
        "[api]\nprotos = [\"p/a.proto\"]\n[api.mcp]\n",
    }) |tail| {
        try t.expectEqualStrings(want, (try site.mcpFlags(a, "site/docs.toml", mcp_base ++ tail, "set.pb")).refused);
        try t.expectEqualStrings(want, (try site.mcpFlags(a, "site/docs.toml", mcp_base ++ tail, null)).refused);
    }
}

test "mcpFlags: [api.mcp] and no descriptors is mcp-descriptors-missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "mcp-descriptors-missing: site/docs.toml declares `[api.mcp]` and the build gives no --descriptors (the FileDescriptorSet of `[api] protos`)",
        (try site.mcpFlags(a, "site/docs.toml", mcp_base ++ mcp_api ++ "[api.mcp]\n", null)).refused,
    );
}

test "mcpFlags: a docs.toml that is not TOML or fails its schema is unusable, as for mcpOn" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("docs.toml:2: not TOML: expected `=` after a key", (try site.mcpFlags(a, "docs.toml", "schema = 1\nname\n", "set.pb")).unusable);
    try t.expectEqualStrings("docs.toml:1: home-missing: docs.toml has no `home` (docblocks manifest names every refusal)", (try site.mcpFlags(a, "docs.toml", head ++
        "[pages]\nroots = [\"d\"]\n" ++ mcp_api ++ "[api.mcp]\n", "set.pb")).unusable);
}

test "mcpFlags: a descriptors path, an instructions path or an excluded method that holds a newline is unusable, nothing is written as a line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const mcp = mcp_base ++ mcp_api ++ "[api.mcp]\n";
    try t.expectEqualStrings("--descriptors holds a newline: the flags file holds one flag on each line", (try site.mcpFlags(a, "docs.toml", mcp, "a\nb")).unusable);
    try t.expectEqualStrings("--instructions holds a newline: the flags file holds one flag on each line", (try site.mcpFlags(a, "docs.toml", mcp ++
        "instructions = \"d/a\\nb.md\"\n", "set.pb")).unusable);
    try t.expectEqualStrings("--exclude holds a newline: the flags file holds one flag on each line", (try site.mcpFlags(a, "docs.toml", mcp ++
        "[api.excluded]\n\"A/B\\nC\" = \"Left out, a name with a newline.\"\n", "set.pb")).unusable);
}

test "urlOf, rawUrlOf and fileOf" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("/", try site.urlOf(a, "docs/h.md", "docs/h.md"));
    try t.expectEqualStrings("/docs/x/", try site.urlOf(a, "docs/h.md", "docs/x.md"));
    try t.expectEqualStrings("/docs/", try site.urlOf(a, "docs/h.md", "docs/index.md"));
    try t.expectEqualStrings("/", try site.urlOf(a, "docs/h.md", "README.md"));
    try t.expectEqualStrings("/x.txt/", try site.urlOf(a, "docs/h.md", "x.txt"));
    try t.expectEqualStrings("/index.md", try site.rawUrlOf(a, "/"));
    try t.expectEqualStrings("/docs/x.md", try site.rawUrlOf(a, "/docs/x/"));
    try t.expectEqualStrings("index.html", try site.fileOf(a, "/"));
    try t.expectEqualStrings("docs/x/index.html", try site.fileOf(a, "/docs/x/"));
}

test "every allocation that fails is returned as OutOfMemory" {
    for ([_][]const u8{
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n[examples]\nroots = [\"e\"]\n[[section]]\nname = \"S\"\npages = [\"d/h.md\", \"d/x.md\"]\n",
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n[[section]]\nname = \"S\"\npages = [\"d/x.md\", \"d/x/index.md\"]\n",
        head ++ "[pages]\nroots = [\"d\"]\n",
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n",
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n[[section]]\nname = \"S\"\npages = [\"d/h.md\"]\n[[section]]\nname = \"T\"\npages = [\"d/x.md\", \"d/x/index.md\", \"d/x/README.md\", \"h.md\"]\n",
        head ++ "home = \"index.md\"\n[pages]\nroots = [\"d\"]\n[[section]]\nname = \"S\"\npages = [\"d/index.md\", \"d/README.md\"]\n",
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\", \"robots.txt.md\"]\n[[section]]\nname = \"S\"\npages = [\"robots.txt.md\"]\n",
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\nexclude = [\"d/e\"]\n[[section]]\nname = \"S\"\npages = [\"d/e/a.md\"]\nnote = \"N.\"\n" ++
            "[[section]]\nname = \"T\"\npages = [\"d/e/b.md\", \"d/x.md\"]\noptional = true\n",
        "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\nlicense = \"MIT\"\nlang = \"en\"\nhome = \"d/h.md\"\n[pages]\nroots = [\"d\"]\nexclude = [\"d/h.md\"]\n",
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\nexclude = [\"d/h.md\"]\n",
        "name\n",
    }) |src| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (site.load(failing.allocator(), "docs.toml", src)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
    for ([_][]const u8{
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n[api.mcp]\n",
        head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n",
        head ++ "[pages]\nroots = [\"d\"]\n",
        "name\n",
    }) |src| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (site.mcpOn(failing.allocator(), "docs.toml", src)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
    for ([_]struct { src: []const u8, docs: []const u8, set: ?[]const u8 }{
        .{ .src = mcp_base ++ mcp_api ++ "[api.mcp]\nserver_name = \"srv\"\ninstructions = \"d/mcp.md\"\n[api.excluded]\n\"Z/B\" = \"Left out, the last.\"\n\"A/B\" = \"Left out, the first.\"\n", .docs = "s/docs.toml", .set = "set.pb" },
        .{ .src = mcp_base ++ mcp_api ++ "[api.mcp]\ninstructions = \"d/mcp.md\"\n", .docs = "docs.toml", .set = "set.pb" },
        .{ .src = mcp_base ++ mcp_api ++ "[api.mcp]\n", .docs = "docs.toml", .set = null },
        .{ .src = mcp_base ++ "[api.mcp]\n", .docs = "docs.toml", .set = "set.pb" },
        .{ .src = mcp_base ++ mcp_api, .docs = "docs.toml", .set = "set.pb" },
        .{ .src = mcp_base, .docs = "docs.toml", .set = "set.pb" },
        .{ .src = mcp_base ++ mcp_api ++ "[api.mcp]\n", .docs = "docs.toml", .set = "a\nb" },
        .{ .src = head ++ "[pages]\nroots = [\"d\"]\n", .docs = "docs.toml", .set = "set.pb" },
        .{ .src = "name\n", .docs = "docs.toml", .set = "set.pb" },
    }) |c| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (site.mcpFlags(failing.allocator(), c.docs, c.src, c.set)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, site.urlOf(failing.allocator(), "h.md", "x.md"));
    try t.expectError(error.OutOfMemory, site.urlOf(failing.allocator(), "h.md", "x/index.md"));
    try t.expectError(error.OutOfMemory, site.rawUrlOf(failing.allocator(), "/x/"));
    try t.expectError(error.OutOfMemory, site.fileOf(failing.allocator(), "/x/"));
}
