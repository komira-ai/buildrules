//! The raw twins, llms.txt and llms-full.txt dist.zig writes: writer_matches_hand_written_sample (the tierstore site of the docs design,
//! testdata/llms/README.md, with its skill), llms_skills_section_lists_skill_md, excluded_page_in_neither_file,
//! llms_full_holds_example_file_after_page, the twin of every page of the
//! fixture site, a section's note, the optional sections merged, a home page no section lists, the example files llms-full.txt holds and
//! leaves out, llms-lint finding nothing in what is written, and every allocation failing.

const std = @import("std");
const dist = @import("dist.zig");
const fixture = @import("fixture_test.zig");
const lint = @import("llms_lint.zig");
const site = @import("site.zig");
const tgz = @import("skill_tgz_test.zig");
const t = std.testing;

/// The bundle of the tierstore skill as `skillbundle assemble` writes it, written by hand for these tests: llms.txt names the skill by
/// docs.toml's `[skill]`, and dist copies the bundle as it is.
const tierstore_skill = [_]tgz.File{
    .{ .path = "SKILL.md", .bytes = "---\nname: tierstore\ndescription: \"Configure, run and check tierstore, an S3 server in front of a hot " ++
        "and a cold tier. Use when the user mentions tierstore, a hot and cold S3 cache, or needs a tierstore.toml.\"\nlicense: Apache-2.0\n---\n\n" ++
        "# tierstore\n\nWrite a [tierstore.toml](examples/tierstore.toml) as [the guide](references/configure.md) says.\n" },
    .{ .path = "examples/tierstore.toml", .bytes = @embedFile("testdata/llms/tierstore/examples/directory-as-bucket/tierstore.toml") },
    .{ .path = "references/configure.md", .bytes = @embedFile("testdata/llms/tierstore/docs/configure.md") },
};

/// A scratch directory: a tree of `files` under `tree/`, its site written under `out/`, and the tierstore skill's bundle under `bundle/`,
/// which a render is given when docs.toml has `[skill]`.
const Run = struct {
    tmp: t.TmpDir,
    arena: std.heap.ArenaAllocator,
    tree: std.fs.Dir,
    out: std.fs.Dir,
    bundle: std.fs.Dir,

    fn init(files: []const fixture.File) !Run {
        var tmp = t.tmpDir(.{});
        errdefer tmp.cleanup();
        var tree = try tmp.dir.makeOpenPath("tree", .{});
        errdefer tree.close();
        for (files) |f| {
            if (std.fs.path.dirname(f.path)) |d| try tree.makePath(d);
            try tree.writeFile(.{ .sub_path = f.path, .data = f.bytes });
        }
        var bundle = try tmp.dir.makeOpenPath("bundle", .{});
        errdefer bundle.close();
        var arena: std.heap.ArenaAllocator = .init(t.allocator);
        errdefer arena.deinit();
        try bundle.makePath("tierstore/examples");
        try bundle.makePath("tierstore/references");
        for (tierstore_skill) |f| try bundle.writeFile(.{ .sub_path = try std.mem.concat(arena.allocator(), u8, &.{ "tierstore/", f.path }), .data = f.bytes });
        try bundle.writeFile(.{ .sub_path = "tierstore.tar.gz", .data = try tgz.of(arena.allocator(), "tierstore", &tierstore_skill) });
        return .{ .tmp = tmp, .arena = arena, .tree = tree, .out = try tmp.dir.makeOpenPath("out", .{ .iterate = true }), .bundle = bundle };
    }

    fn deinit(r: *Run) void {
        r.bundle.close();
        r.out.close();
        r.tree.close();
        r.arena.deinit();
        r.tmp.cleanup();
    }

    /// The bundle to render the site `s` with: the tierstore skill's when `s` has a skill.
    fn bundleOf(r: *Run, s: site.Site) ?std.fs.Dir {
        return if (s.skill != null) r.bundle else null;
    }

    /// Renders the tree into `out/`; it must be written.
    fn render(r: *Run) !void {
        const a = r.arena.allocator();
        const src = try r.tree.readFileAlloc(a, "docs.toml", 1 << 20);
        const s = (try site.load(a, "docs.toml", src)).site;
        try t.expectEqual(dist.Outcome.written, try dist.write(a, s, r.tree, r.bundleOf(s), r.out, "out"));
    }

    fn read(r: *Run, path: []const u8) ![]u8 {
        return r.out.readFileAlloc(r.arena.allocator(), path, 1 << 20);
    }

    /// llms-lint over `out/`: no refusal.
    fn lintClean(r: *Run) !void {
        const got = try lint.lint(r.arena.allocator(), r.out);
        for (got.refusals) |f| std.debug.print("{s}\n", .{try lint.format(r.arena.allocator(), f)});
        try t.expectEqual(@as(usize, 0), got.refusals.len);
    }
};

fn sample(comptime path: []const u8) fixture.File {
    return .{ .path = path, .bytes = @embedFile("testdata/llms/tierstore/" ++ path) };
}

/// The tierstore tree of testdata/llms/.
const tierstore = [_]fixture.File{
    sample("docs.toml"),
    sample("README.md"),
    sample("skills/tierstore/skill.md"),
    sample("docs/index.md"),
    sample("docs/overview.md"),
    sample("docs/install.md"),
    sample("docs/configure.md"),
    sample("docs/configuration.md"),
    sample("docs/keys.md"),
    sample("docs/limits.md"),
    sample("docs/operations.md"),
    sample("docs/metrics.md"),
    sample("docs/clients.md"),
    sample("docs/troubleshooting.md"),
    sample("docs/update-hook.md"),
    sample("docs/tree-manifest.md"),
    sample("docs/examples/directory-as-bucket.md"),
    sample("docs/examples/cache-hot-cold.md"),
    sample("docs/examples/cache-in-front-of-s3.md"),
    sample("examples/directory-as-bucket/tierstore.toml"),
};

fn expectContains(haystack: []const u8, part: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, part) == null) {
        std.debug.print("missing: {s}\n", .{part});
        return error.Missing;
    }
}

test "writer_matches_hand_written_sample" {
    var r = try Run.init(&tierstore);
    defer r.deinit();
    try r.render();
    try t.expectEqualStrings(@embedFile("testdata/llms/tierstore.llms.txt"), try r.read("llms.txt"));
    try r.lintClean();
}

test "llms_skills_section_lists_skill_md" {
    // The skill of docs.toml is the one line of `## Skills`, after the sections and before `## Optional`: its name, the URL of the
    // SKILL.md dist holds (the bundle's, byte for byte) and its use_when whole; llms-full.txt holds no skill, and llms-lint finds the URL.
    var r = try Run.init(&tierstore);
    defer r.deinit();
    try r.render();
    const llms = try r.read("llms.txt");
    try expectContains(llms, "\n\n## Skills\n\n- [tierstore](https://tierstore.dev/skills/tierstore/SKILL.md): Configure, run and check tierstore, " ++
        "an S3 server in front of a hot and a cold tier. Use when the user mentions tierstore, a hot and cold S3 cache, or needs a " ++
        "tierstore.toml.\n\n## Optional\n");
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, llms, "/skills/"));
    try t.expectEqualStrings(tierstore_skill[0].bytes, try r.read("skills/tierstore/SKILL.md"));
    try t.expect(std.mem.indexOf(u8, try r.read("llms-full.txt"), "/skills/") == null);
    try r.lintClean();
}

test "llms_full_holds_example_file_after_page" {
    // The page's raw twin whole after its URL, then the file it links to in a fence under its path, then the next page.
    var r = try Run.init(&tierstore);
    defer r.deinit();
    try r.render();
    const a = r.arena.allocator();
    const full = try r.read("llms-full.txt");
    const page = try r.read("docs/examples/directory-as-bucket.md");
    try expectContains(full, try std.mem.concat(a, u8, &.{
        "\n<!-- https://tierstore.dev/docs/examples/directory-as-bucket.md -->\n",
        page,
        "\n<!-- file: examples/directory-as-bucket/tierstore.toml -->\n```toml\n",
        @embedFile("testdata/llms/tierstore/examples/directory-as-bucket/tierstore.toml"),
        "```\n\n---\n\n<!-- https://tierstore.dev/docs/examples/cache-hot-cold.md -->\n",
    }));
    try t.expect(std.mem.startsWith(u8, full, "# tierstore: the docs in one file\n\n> tierstore is an open source S3 server in front of a small, " ++
        "fast store and a large, cheap one.\n\n<!-- https://tierstore.dev/index.md -->\n# tierstore\n"));
    // The twin made the link absolute and kept the fence's reason.
    try expectContains(page, "Save [tierstore.toml](https://tierstore.dev/examples/examples/directory-as-bucket/tierstore.toml) as");
    try expectContains(page, "```toml ignore (an excerpt of the linked file; the whole file is tested)\n");
    // Each page once, in the order of llms.txt; the Optional page last.
    try t.expectEqual(@as(usize, 16), std.mem.count(u8, full, "\n<!-- https://tierstore.dev/"));
    try t.expect(std.mem.endsWith(u8, full, "<!-- https://tierstore.dev/docs/tree-manifest.md -->\n" ++ @embedFile("testdata/llms/tierstore/docs/tree-manifest.md")));
}

test "the raw twin of every page of the fixture site is at its raw URL, its links absolute and its fences kept" {
    var r = try Run.init(&fixture.files);
    defer r.deinit();
    try r.render();
    for ([_][]const u8{
        "index.md",                "docs/quickstart.md",      "docs/install.md",          "docs/guide.md",
        "docs/guide/links.md",     "docs/guide/examples.md",  "docs/guide/blocks.md",     "docs/guide/diagrams.md",
        "docs/reference/flags.md", "docs/reference/codes.md", "docs/reference/output.md", "docs/faq.md",
    }) |twin| _ = try r.read(twin);
    try t.expectEqualStrings(
        \\# Quickstart
        \\
        \\## First page
        \\
        \\Write `docs/index.md`, then build the site. The configuration of the example is [site.toml](https://docs.example.org/examples/examples/site.toml).
        \\
        \\```toml ignore (shows a file the build does not read)
        \\name = "demo"
        \\```
        \\
    , try r.read("docs/quickstart.md"));
    try expectContains(try r.read("index.md"), "Start with the [quickstart](https://docs.example.org/docs/quickstart.md#first-page), or " ++
        "[install](https://docs.example.org/docs/install.md) the tool first.");
    try expectContains(try r.read("docs/guide/diagrams.md"), "```diagram\n");
    try r.lintClean();
}

const head = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\ndomain = \"d.org\"\nlicense = \"MIT\"\nlang = \"en\"\n";

test "excluded_page_in_neither_file" {
    // A page `[pages] exclude` names, itself or by its directory, is not on the site: no HTML, no twin, no line, no part of llms-full.txt,
    // even when a section lists it; a section of excluded pages alone is left out.
    var r = try Run.init(&.{
        .{ .path = "docs.toml", .bytes = head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\nexclude = [\"d/design\", \"d/old.md\"]\n" ++
            "[[section]]\nname = \"S\"\npages = [\"d/h.md\", \"d/old.md\", \"d/x.md\"]\n[[section]]\nname = \"Design\"\npages = [\"d/design/a.md\"]\n" },
        .{ .path = "d/h.md", .bytes = "# H\n\nThe home page.\n" },
        .{ .path = "d/x.md", .bytes = "# X\n\nA page.\n" },
        .{ .path = "d/old.md", .bytes = "# Old\n\nAn old page.\n" },
        .{ .path = "d/design/a.md", .bytes = "# Design A\n\nA design.\n" },
    });
    defer r.deinit();
    try r.render();
    try t.expectEqualStrings(
        \\# demo
        \\
        \\> A demo.
        \\
        \\Base URL: https://d.org/
        \\
        \\## S
        \\
        \\- [H](https://d.org/index.md): The home page.
        \\- [X](https://d.org/d/x.md): A page.
        \\
    , try r.read("llms.txt"));
    try t.expectEqualStrings("# demo: the docs in one file\n\n> A demo.\n\n<!-- https://d.org/index.md -->\n# H\n\nThe home page.\n\n---\n\n" ++
        "<!-- https://d.org/d/x.md -->\n# X\n\nA page.\n", try r.read("llms-full.txt"));
    for ([_][]const u8{ "d/old.md", "d/old/index.html", "d/design/a.md", "d/design/a/index.html" }) |gone| {
        try t.expectError(error.FileNotFound, r.out.access(gone, .{}));
    }
    try t.expect(std.mem.indexOf(u8, try r.read("index.html"), "Design") == null);
    try r.lintClean();
}

test "a section's note is each of its pages' note; the optional sections merge; a page's examples are held once, text only" {
    var r = try Run.init(&.{
        .{ .path = "docs.toml", .bytes = head ++ "home = \"d/h.md\"\n[pages]\nroots = [\"d\"]\n[examples]\nroots = [\"e\"]\n" ++
            "[[section]]\nname = \"Optional\"\npages = [\"d/o1.md\"]\noptional = true\n" ++
            "[[section]]\nname = \"S\"\npages = [\"d/h.md\", \"d/x.md\"]\nnote = \"Read  these first.\"\n" ++
            "[[section]]\nname = \"More\"\npages = [\"d/o2.md\"]\noptional = true\n" },
        .{ .path = "d/h.md", .bytes = "# H\n\nNot this.\n" },
        .{ .path = "d/x.md", .bytes = "# X\n\nSee [a](../e/a.toml), [it again](../e/a.toml#L1), [the logo](../e/logo.png) and [b](../e/b.txt).\n" },
        .{ .path = "d/o1.md", .bytes = "# O1\n\nFirst optional.\n" },
        .{ .path = "d/o2.md", .bytes = "# O2\n\n" },
        .{ .path = "e/a.toml", .bytes = "a = 1\n" },
        .{ .path = "e/b.txt", .bytes = "b" },
        .{ .path = "e/logo.png", .bytes = "\x89PNG\r\n\x1a\n\x00" },
    });
    defer r.deinit();
    try r.render();
    try t.expectEqualStrings(
        \\# demo
        \\
        \\> A demo.
        \\
        \\Base URL: https://d.org/
        \\
        \\## S
        \\
        \\- [H](https://d.org/index.md): Read these first.
        \\- [X](https://d.org/d/x.md): Read these first.
        \\
        \\## Optional
        \\
        \\- [O1](https://d.org/d/o1.md): First optional.
        \\- [O2](https://d.org/d/o2.md)
        \\
    , try r.read("llms.txt"));
    try expectContains(try r.read("llms-full.txt"), "<!-- https://d.org/d/x.md -->\n# X\n\nSee [a](https://d.org/examples/e/a.toml), " ++
        "[it again](https://d.org/examples/e/a.toml#L1), [the logo](https://d.org/examples/e/logo.png) and [b](https://d.org/examples/e/b.txt).\n" ++
        "\n<!-- file: e/a.toml -->\n```toml\na = 1\n```\n\n<!-- file: e/b.txt -->\n```txt\nb\n```\n\n---\n\n<!-- https://d.org/d/o1.md -->\n");
    try r.lintClean();
}

test "a home page no section lists is the first page of the first section that is not optional, or of a section Docs" {
    for ([_][2][]const u8{
        .{
            "[[section]]\nname = \"Optional\"\npages = [\"d/o.md\"]\noptional = true\n[[section]]\nname = \"S\"\npages = [\"d/x.md\"]\n",
            "## S\n\n- [Read me](https://d.org/index.md): The readme.\n- [X](https://d.org/d/x.md): A page.\n\n## Optional\n\n- [O](https://d.org/d/o.md): Optional.\n",
        },
        .{
            "[[section]]\nname = \"Optional\"\npages = [\"d/o.md\"]\noptional = true\n",
            "## Docs\n\n- [Read me](https://d.org/index.md): The readme.\n\n## Optional\n\n- [O](https://d.org/d/o.md): Optional.\n",
        },
        .{ "", "## Docs\n\n- [Read me](https://d.org/index.md): The readme.\n" },
    }) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r = try Run.init(&.{
            .{ .path = "docs.toml", .bytes = try std.mem.concat(arena.allocator(), u8, &.{ head, "home = \"README.md\"\n[pages]\nroots = [\"d\"]\n", c[0] }) },
            .{ .path = "README.md", .bytes = "# Read me\n\nThe readme.\n" },
            .{ .path = "d/x.md", .bytes = "# X\n\nA page.\n" },
            .{ .path = "d/o.md", .bytes = "# O\n\nOptional.\n" },
        });
        defer r.deinit();
        try r.render();
        try t.expectEqualStrings(try std.mem.concat(r.arena.allocator(), u8, &.{ "# demo\n\n> A demo.\n\nBase URL: https://d.org/\n\n", c[1] }), try r.read("llms.txt"));
        try r.lintClean();
    }
}

test "every allocation that fails on the way to the twins and the llms files is returned as OutOfMemory" {
    // A home page no section lists (the first page of a section, and of a section Docs), a section's note, an optional section, and a
    // page linking a text file twice and a file that is not text.
    for ([_][]const u8{
        "[[section]]\nname = \"S\"\npages = [\"d/x.md\"]\nnote = \"N.\"\n[[section]]\nname = \"Optional\"\npages = [\"d/o.md\"]\noptional = true\n",
        "[[section]]\nname = \"Optional\"\npages = [\"d/x.md\", \"README.md\"]\noptional = true\n",
        "",
    }) |sections| {
        var r = try Run.init(&.{
            .{ .path = "README.md", .bytes = "# Read me\n\nThe readme.\n" },
            .{ .path = "d/x.md", .bytes = "# X\n\nSee [a](../e/a.toml), [again](../e/a.toml) and [b](../e/b.bin).\n" },
            .{ .path = "d/o.md", .bytes = "# O\n" },
            .{ .path = "e/a.toml", .bytes = "a = 1\n" },
            .{ .path = "e/b.bin", .bytes = "\x00" },
        });
        defer r.deinit();
        const src = try std.mem.concat(r.arena.allocator(), u8, &.{ head, "home = \"README.md\"\n[pages]\nroots = [\"d\"]\n[examples]\nroots = [\"e\"]\n", sections });
        const s = (try site.load(r.arena.allocator(), "docs.toml", src)).site;
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (dist.write(failing.allocator(), s, r.tree, r.bundleOf(s), r.out, "out")) |got| {
                try t.expect(!failing.has_induced_failure);
                try t.expectEqual(dist.Outcome.written, got);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}
