//! schema.zig: the rule of each value, a full docs.toml decoded to its Manifest, every key of the wrong type, unknown or missing, every
//! rule refused through decode, and every allocation failing.

const std = @import("std");
const docs = @import("toml.zig");
const schema = @import("schema.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn expectAll(comptime ok: fn ([]const u8) bool, good: []const []const u8, bad: []const []const u8) !void {
    for (good) |s| {
        errdefer std.debug.print("refused: {s}\n", .{s});
        try t.expect(ok(s));
    }
    for (bad) |s| {
        errdefer std.debug.print("accepted: {s}\n", .{s});
        try t.expect(!ok(s));
    }
}

test "nameOk" {
    try expectAll(schema.nameOk, &.{ "a", "tierstore", "a-b-1", "a" ** 64 }, &.{ "", "-a", "a-", "a--b", "A", "a_b", "a" ** 65 });
}

test "summaryOk and oneLine" {
    try expectAll(schema.summaryOk, &.{ "A tool.", "Ünïcode counts characters." ++ "x" ** 173 ++ "." }, &.{
        "",
        "A tool",
        " A tool.",
        "A tool. ",
        "A\ntool.",
        "A\rtool.",
        "x" ** 200 ++ ".",
    });
    try t.expect(schema.oneLine("12345678", 8, 160));
    try t.expect(!schema.oneLine("1234567", 8, 160));
    try t.expect(!schema.oneLine("\tpadded\t", 1, 160));
}

test "domainOk" {
    try expectAll(schema.domainOk, &.{ "docs.example.org", "a-b.io", "x1.y2" }, &.{
        "localhost",
        "Docs.example.org",
        "-a.org",
        "a-.org",
        "a..org",
        ".org",
        "a_b.org",
        "a" ** 64 ++ ".org",
        ("a" ** 63 ++ ".") ** 4 ++ "org",
        "a.org:80",
        "a.org/x",
    });
}

test "repoOk" {
    try expectAll(schema.repoOk, &.{ "https://github.com/example/demo", "https://git.example.org/o_1/n.x-y" }, &.{
        "http://github.com/a/b",
        "https://github.com/a",
        "https://github.com",
        "https://github.com/a/b/c",
        "https://github.com/a/b/",
        "https://github.com//b",
        "https://github.com/a/b.git",
        "https://localhost/a/b",
        "https://github.com/a/b c",
    });
}

test "licenseOk" {
    try expectAll(schema.licenseOk, &.{ "MIT", "Apache-2.0", "MIT OR Apache-2.0", "MIT AND BSD-3-Clause", "GPL-2.0-or-later WITH Classpath-exception-2.0", "LGPL-2.1+" }, &.{
        "",
        "MIT OR",
        "MIT XOR BSD",
        "MIT  OR BSD",
        "(MIT)",
    });
}

test "langOk" {
    try expectAll(schema.langOk, &.{ "en", "eng", "en-GB" }, &.{ "", "e", "engl", "EN", "en-gb", "en-Gb", "en-G", "en-GBR", "en_GB", "e1" });
}

test "pathOk" {
    try expectAll(schema.pathOk, &.{ "docs/a.md", "a", ".github/x.md" }, &.{ "", "/a", "a/", "a//b", "./a", "a/../b", "a\\b", ".." });
}

const Decoded = struct { m: schema.Manifest, found: []const u8 };

/// `src` read and decoded: its Manifest and its refusals, a line `<line> <code> <message>` each in the order found.
fn decode(a: Allocator, src: []const u8) !Decoded {
    const root = switch (try docs.read(a, "docs.toml", src, .{})) {
        .doc => |d| d,
        .refused => return error.Refused,
    };
    var f: schema.Found = .{ .arena = a };
    const m = try schema.decode(&f, "docs.toml", root);
    var out: std.ArrayList(u8) = .empty;
    for (f.list.items) |r| {
        try t.expectEqualStrings("docs.toml", r.file);
        try out.print(a, "{d} {s} {s}\n", .{ r.line, r.code, r.message });
    }
    return .{ .m = m, .found = out.items };
}

const full =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo tool."
    \\domain = "docs.example.org"
    \\repo = "https://github.com/example/demo"
    \\license = "MIT OR Apache-2.0"
    \\lang = "en-GB"
    \\home = "docs/index.md"
    \\
    \\[pages]
    \\roots = ["docs"]
    \\exclude = ["docs/design"]
    \\
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md", "docs/install.md"]
    \\note = "Read these first."
    \\
    \\[[section]]
    \\name = "Examples"
    \\pages = ["docs/examples/a.md"]
    \\blocks = "run"
    \\runner = { toml = "demo-config", sh = "demo-cli" }
    \\
    \\[[section]]
    \\name = "Project"
    \\pages = ["docs/ci.md"]
    \\blocks = "text"
    \\
    \\[skill]
    \\name = "demo"
    \\use_when = "Configuring or running demo."
    \\text = "docs/skill.md"
    \\include = ["docs/install.md", "cli", "api"]
    \\compatibility = "Needs a Linux host."
    \\mcp = true
    \\
    \\[[binding]]
    \\name = "demo-config"
    \\kind = "config"
    \\
    \\[[binding]]
    \\name = "demo-cli"
    \\kind = "command"
    \\
    \\[code]
    \\timeout_secs = 60
    \\runner = { py = "demo-py" }
    \\skip = { mojo = "No Mojo toolchain on the docs runner." }
    \\
    \\[examples]
    \\roots = ["examples"]
    \\
    \\[api]
    \\protos = ["proto/demo.proto"]
    \\cli = "demo-cli"
    \\
    \\[api.mcp]
    \\server_name = "demo"
    \\instructions = "docs/mcp.md"
    \\
    \\[api.excluded]
    \\"Demo/Internal" = "An internal method, not for agents."
    \\
;

test "a docs.toml with every key decodes to its Manifest, with no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try decode(arena.allocator(), full);
    try t.expectEqualStrings("", got.found);
    const m = got.m;
    try t.expectEqualStrings("A demo tool.", m.summary.?.text);
    try t.expectEqual(@as(u32, 3), m.summary.?.line);
    try t.expectEqualStrings("demo", m.name.?.text);
    try t.expectEqualStrings("https://github.com/example/demo", m.repo.?.text);
    try t.expectEqualStrings("MIT OR Apache-2.0", m.license.?.text);
    try t.expectEqualStrings("docs/index.md", m.home.?.text);
    try t.expectEqual(@as(u32, 8), m.home.?.line);
    try t.expectEqual(@as(usize, 1), m.roots.len);
    try t.expectEqual(@as(u32, 11), m.roots[0].line);
    try t.expectEqualStrings("docs/design", m.exclude[0].text);
    try t.expectEqual(@as(usize, 3), m.sections.len);
    try t.expectEqualStrings("Start", m.sections[0].name.text);
    try t.expectEqual(@as(u32, 15), m.sections[0].name.line);
    try t.expectEqual(@as(usize, 2), m.sections[0].pages.len);
    try t.expectEqual(@as(u32, 16), m.sections[0].pages[1].line);
    try t.expect(!m.sections[0].run);
    try t.expect(m.sections[1].run);
    try t.expect(!m.sections[2].run);
    try t.expectEqual(@as(usize, 3), m.runners.len);
    for (m.runners, [_][]const u8{ "toml", "s" ++ "h", "py" }, [_][]const u8{ "demo-config", "demo-cli", "demo-py" }) |r, k, v| {
        try t.expectEqualStrings(k, r.key);
        try t.expectEqualStrings(v, r.value.text);
    }
    try t.expectEqual(@as(u32, 23), m.runners[0].value.line);
    try t.expectEqual(@as(usize, 2), m.sections[1].runners.len);
    try t.expectEqual(@as(usize, 0), m.sections[0].runners.len);
    try t.expectEqualStrings("py", m.code_runners[0].key);
    try t.expectEqualStrings("mojo", m.skips[0].key);
    try t.expectEqualStrings("No Mojo toolchain on the docs runner.", m.skips[0].value.text);
    try t.expectEqual(@as(?u32, 60), m.timeout_secs);
    const skill = m.skill.?;
    try t.expectEqual(@as(u32, 30), skill.line);
    try t.expectEqualStrings("Configuring or running demo.", skill.use_when.?.text);
    try t.expectEqualStrings("demo", skill.name.?.text);
    try t.expectEqualStrings("Needs a Linux host.", skill.compatibility.?.text);
    try t.expectEqualStrings("docs/skill.md", skill.text.?.text);
    try t.expectEqual(@as(usize, 3), skill.include.len);
    try t.expectEqual(@as(?u32, 36), skill.mcp);
    try t.expectEqual(@as(usize, 2), m.bindings.len);
    try t.expectEqualStrings("demo-cli", m.bindings[1].name.text);
    try t.expectEqualStrings("command", m.bindings[1].kind.text);
    const api = m.api.?;
    try t.expectEqualStrings("proto/demo.proto", api.protos[0].text);
    try t.expectEqualStrings("demo-cli", api.cli.?.text);
    try t.expectEqualStrings("docs/mcp.md", api.mcp.?.instructions.?.text);
    try t.expectEqualStrings("demo", api.mcp.?.server_name.?.text);
    try t.expectEqual(@as(u32, 59), api.mcp.?.server_name.?.line);
    try t.expectEqual(@as(u32, 58), api.mcp.?.line);
    try t.expectEqualStrings("Demo/Internal", api.excluded[0].key);
    try t.expectEqual(@as(u32, 63), api.excluded[0].value.line);
    try t.expectEqual(@as(usize, 1), m.examples.len);
    try t.expectEqualStrings("examples", m.examples[0].text);
    try t.expectEqual(@as(u32, 52), m.examples[0].line);
}

test "[api.mcp] without server_name has none, and keeps its instructions" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try decode(arena.allocator(), "[api.mcp]\ninstructions = \"docs/mcp.md\"\n");
    const mcp = got.m.api.?.mcp.?;
    try t.expect(mcp.server_name == null);
    try t.expectEqualStrings("docs/mcp.md", mcp.instructions.?.text);
    const bare = try decode(arena.allocator(), "[api.mcp]\n");
    try t.expect(bare.m.api.?.mcp.?.server_name == null);
    try t.expect(bare.m.api.?.mcp.?.instructions == null);
}

const wrong_root =
    \\schema = "1"
    \\name = 7
    \\summary = true
    \\domain = 1
    \\repo = 1
    \\license = 1
    \\lang = 1
    \\home = 1
    \\extra = 1
    \\pages = 1
    \\section = 1
    \\skill = 1
    \\binding = 1
    \\code = 1
    \\examples = 1
    \\api = 1
    \\
;

test "every key of the root of the wrong type, and a key the root does not have, is `type` at its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try decode(arena.allocator(), wrong_root);
    try t.expectEqualStrings(
        \\1 type `schema` must be an integer
        \\2 type `name` must be a string
        \\3 type `summary` must be a string
        \\4 type `domain` must be a string
        \\5 type `repo` must be a string
        \\6 type `license` must be a string
        \\7 type `lang` must be a string
        \\8 type `home` must be a string
        \\9 type `extra` is not a key of docs.toml
        \\10 type `pages` must be a table
        \\11 type `section` must be an array of tables
        \\12 type `skill` must be a table
        \\13 type `binding` must be an array of tables
        \\14 type `code` must be a table
        \\15 type `examples` must be a table
        \\16 type `api` must be a table
        \\
    , got.found);
}

const wrong_inner =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo."
    \\license = "MIT"
    \\lang = "en"
    \\home = "docs/index.md"
    \\section = [1, { name = "S", pages = "x", blocks = 1, runner = 1, note = 1, optional = 1, other = 1 }, { pages = ["docs/a.md"] }, { name = 1 }, { name = "" }]
    \\binding = [{ name = 1, kind = 1, x = 1 }, {}, { name = "b" }]
    \\
    \\[pages]
    \\roots = "docs"
    \\exclude = [1]
    \\other = 1
    \\
    \\[skill]
    \\name = 1
    \\use_when = 1
    \\text = 1
    \\include = 1
    \\compatibility = 1
    \\mcp = 1
    \\other = 1
    \\
    \\[code]
    \\timeout_secs = "60"
    \\runner = { sh = 1 }
    \\skip = 1
    \\other = 1
    \\
    \\[examples]
    \\roots = [1]
    \\other = 1
    \\
    \\[api]
    \\protos = 1
    \\cli = 1
    \\mcp = 1
    \\excluded = { "A/B" = 1 }
    \\other = 1
    \\
;

test "every key of every table of the wrong type, unknown, or missing where the table needs it, is `type` at its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try decode(arena.allocator(), wrong_inner);
    try t.expectEqualStrings(
        \\7 type `section` must be an array of tables
        \\7 type `section.pages` must be an array of strings
        \\7 type `section.blocks` must be a string
        \\7 type `section.runner` must be a table
        \\7 type `section.note` must be a string
        \\7 type `section.optional` must be true or false
        \\7 type `section.other` is not a key of docs.toml
        \\7 section-empty the section `S` lists no page
        \\7 type `section.name` is missing
        \\7 type `section.name` must be a string
        \\7 type `section.name` must be one line of 1 to 80 characters
        \\8 type `binding.name` must be a string
        \\8 type `binding.kind` must be a string
        \\8 type `binding.x` is not a key of docs.toml
        \\8 type `binding.name` is missing
        \\8 type `binding.kind` is missing
        \\8 type `binding.kind` is missing
        \\11 type `pages.roots` must be an array of strings
        \\12 type `pages.exclude` must be an array of strings
        \\13 type `pages.other` is not a key of docs.toml
        \\16 type `skill.name` must be a string
        \\17 type `skill.use_when` must be a string
        \\18 type `skill.text` must be a string
        \\19 type `skill.include` must be an array of strings
        \\20 type `skill.compatibility` must be a string
        \\21 type `skill.mcp` must be true or false
        \\22 type `skill.other` is not a key of docs.toml
        \\25 type `code.timeout_secs` must be an integer from 1 to 3600
        \\26 type `code.runner.sh` must be a string
        \\27 type `code.skip` must be a table
        \\28 type `code.other` is not a key of docs.toml
        \\31 type `examples.roots` must be an array of strings
        \\32 type `examples.other` is not a key of docs.toml
        \\35 type `api.protos` must be an array of strings
        \\36 type `api.cli` must be a string
        \\37 type `api.mcp` must be a table
        \\38 type `api.excluded.A/B` must be a string
        \\39 type `api.other` is not a key of docs.toml
        \\
    , got.found);
}

const missing =
    \\[pages]
    \\exclude = []
    \\
    \\[code]
    \\timeout_secs = 0
    \\
    \\[[section]]
    \\name = "S"
    \\pages = ["docs/a.md"]
    \\blocks = "always"
    \\
    \\[api.mcp]
    \\server_name = "Demo"
    \\instructions = 1
    \\other = 1
    \\
    \\[skill]
    \\mcp = false
    \\
;

test "keys the root and its tables need and lack, and values out of their range" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try decode(a, missing);
    try t.expectEqualStrings(
        \\1 root-missing `[pages]` has no `roots`
        \\5 type `code.timeout_secs` must be an integer from 1 to 3600
        \\10 type `section.blocks` must be `run` or `text`
        \\13 type `api.mcp.server_name` must be a name: 1 to 64 of a-z, 0-9 and `-`
        \\14 type `api.mcp.instructions` must be a string
        \\15 type `api.mcp.other` is not a key of docs.toml
        \\17 skill-name-bad `[skill]` has no `name`
        \\17 skill-use-when-bad `[skill]` has no `use_when`
        \\17 skill-text-missing `[skill]` has no `text`
        \\1 schema-version docs.toml has no `schema`; this docblocks reads schema 1
        \\1 name-bad docs.toml has no `name`
        \\1 summary-bad docs.toml has no `summary`
        \\1 license-bad docs.toml has no `license`
        \\1 lang-bad docs.toml has no `lang`
        \\1 home-missing docs.toml has no `home`
        \\
    , got.found);
    try t.expect(got.m.skill.?.mcp == null);
    // A server_name the schema refuses is not kept; one that is absent is null too.
    try t.expect(got.m.api.?.mcp.?.server_name == null);
    const empty = try decode(a, "");
    try t.expectEqualStrings(
        \\1 schema-version docs.toml has no `schema`; this docblocks reads schema 1
        \\1 name-bad docs.toml has no `name`
        \\1 summary-bad docs.toml has no `summary`
        \\1 license-bad docs.toml has no `license`
        \\1 lang-bad docs.toml has no `lang`
        \\1 home-missing docs.toml has no `home`
        \\1 root-missing docs.toml has no `[pages]` and so no root
        \\
    , empty.found);
}

const rules =
    \\schema = 2
    \\name = "-demo"
    \\summary = "No full stop"
    \\domain = "https://docs.example.org"
    \\repo = "https://github.com/example/demo.git"
    \\license = "MIT OR"
    \\lang = "english"
    \\home = "../index.md"
    \\
    \\[pages]
    \\roots = ["docs/"]
    \\exclude = ["./x"]
    \\
    \\[[section]]
    \\name = "Reference"
    \\pages = ["/docs/a.md"]
    \\note = "Two\nlines"
    \\
    \\[[section]]
    \\name = "reference"
    \\pages = ["docs/b.md"]
    \\
    \\[skill]
    \\name = "Demo"
    \\use_when = ""
    \\text = "docs\\skill.md"
    \\compatibility = ""
    \\
    \\[code]
    \\skip = { sh = "short" }
    \\
    \\[examples]
    \\roots = ["ex/../x"]
    \\
    \\[api]
    \\protos = ["a//b.proto"]
    \\excluded = { "A/B" = " padded reason here " }
    \\
    \\[api.mcp]
    \\instructions = "docs/"
    \\server_name = 1
    \\
;

test "the rule of every value, refused through decode with its code and message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try decode(arena.allocator(), rules);
    const path = ", which is not a relative path of the tree (no leading `/`, no `\\`, no empty, `.` or `..` part)";
    try t.expectEqualStrings(
        "1 schema-version `schema` is 2; this docblocks reads schema 1\n" ++
            "2 name-bad `name` is `-demo`; a name is 1 to 64 of a-z, 0-9 and `-`, with no `-` at either end or two in a row\n" ++
            "3 summary-bad `summary` is not one sentence on one line: 1 to 200 characters, ending in `.`\n" ++
            "4 domain-bad `domain` is `https://docs.example.org`; a domain is a lower-case host name such as `docs.example.org`, with no " ++
            "scheme, port or path\n" ++
            "5 repo-bad `repo` is `https://github.com/example/demo.git`; a repository is `https://<host>/<owner>/<name>`, with no trailing " ++
            "`/` or `.git`\n" ++
            "6 license-bad `license` is `MIT OR`; a license is SPDX ids joined by `AND`, `OR` or `WITH`, such as `Apache-2.0` or " ++
            "`MIT OR Apache-2.0`\n" ++
            "7 lang-bad `lang` is `english`; a language is a tag such as `en` or `en-GB`\n" ++
            "8 home-missing `home` names `../index.md`" ++ path ++ "\n" ++
            "11 root-missing `pages.roots` names `docs/`" ++ path ++ "\n" ++
            "12 exclude-unused `pages.exclude` names `./x`" ++ path ++ "\n" ++
            "16 page-missing `section.pages` names `/docs/a.md`" ++ path ++ "\n" ++
            "17 note-bad `section.note` is not one line of 1 to 160 characters\n" ++
            "15 section-empty the section `Reference` lists no page\n" ++
            "24 skill-name-bad `skill.name` is `Demo`; a skill name is 1 to 64 of a-z, 0-9 and `-`, with no `-` at either end or two in a " ++
            "row\n" ++
            "25 skill-use-when-bad `skill.use_when` is not one line of 1 to 1024 characters\n" ++
            "26 skill-text-missing `skill.text` names `docs\\skill.md`" ++ path ++ "\n" ++
            "27 skill-compat-bad `skill.compatibility` is not one line of 1 to 500 characters\n" ++
            "30 skip-reason-bad the reason of `code.skip` `sh` is not one line of 8 to 160 characters\n" ++
            "33 type `examples.roots` names `ex/../x`" ++ path ++ "\n" ++
            "36 api-proto-missing `api.protos` names `a//b.proto`" ++ path ++ "\n" ++
            "37 skip-reason-bad the reason of `api.excluded` `A/B` is not one line of 8 to 160 characters\n" ++
            "40 page-missing `api.mcp.instructions` names `docs/`" ++ path ++ "\n" ++
            "41 type `api.mcp.server_name` must be a string\n" ++
            "15 section-reserved the section name `Reference` is reserved: the docs tools write the sections `Reference` and `Skills` " ++
            "themselves\n" ++
            "15 section-twice the section name `Reference` is used by more than one [[section]] (case ignored)\n" ++
            "20 section-reserved the section name `reference` is reserved: the docs tools write the sections `Reference` and `Skills` " ++
            "themselves\n" ++
            "20 section-twice the section name `reference` is used by more than one [[section]] (case ignored)\n",
        got.found,
    );
}

const optional_sections =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo."
    \\license = "MIT"
    \\lang = "en"
    \\home = "docs/index.md"
    \\[pages]
    \\roots = ["docs"]
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md"]
    \\note = "Read these first."
    \\[[section]]
    \\name = "Optional"
    \\pages = ["docs/a.md"]
    \\optional = true
    \\[[section]]
    \\name = "Later"
    \\pages = ["docs/b.md"]
    \\optional = false
    \\[[section]]
    \\name = "optional"
    \\pages = ["docs/c.md"]
    \\
;

test "a section's note and optional are kept; the name Optional is an optional section's alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try decode(arena.allocator(), optional_sections);
    // The section named `optional` that is not optional is refused; the optional one of the same name (case ignored) is refused only as
    // a name two sections have.
    try t.expectEqualStrings(
        "14 section-twice the section name `Optional` is used by more than one [[section]] (case ignored)\n" ++
            "22 section-reserved the section name `optional` is the one llms.txt merges every `optional = true` section under: set " ++
            "`optional = true` on this section, or name it otherwise\n" ++
            "22 section-twice the section name `optional` is used by more than one [[section]] (case ignored)\n",
        got.found,
    );
    const sections = got.m.sections;
    try t.expectEqual(@as(usize, 4), sections.len);
    try t.expectEqualStrings("Read these first.", sections[0].note.?.text);
    try t.expectEqual(@as(u32, 12), sections[0].note.?.line);
    try t.expect(!sections[0].optional);
    try t.expect(sections[1].optional);
    try t.expect(sections[1].note == null);
    try t.expect(!sections[2].optional);
    try t.expect(!sections[3].optional);
}

const run_keys =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo."
    \\license = "MIT"
    \\lang = "en"
    \\home = "docs/index.md"
    \\[pages]
    \\roots = ["docs"]
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md"]
    \\runner = { sql = "demo-sql", text = "demo-sql" }
    \\[code]
    \\runner = { output = "x", toml = "demo-config" }
    \\skip = { yaml = "No YAML runner is pinned yet.", diagram = "Drawn, not run.", message = "A message, not run.", json = "short" }
    \\
;

test "the runners and skips of a language: a section's and [code]'s apart, the skips with a good reason, none of a language that is not run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try decode(arena.allocator(), run_keys);
    const why = " must be of a language that runs: `text`, `message` and `diagram` are only shown and `output` is an output fence\n";
    try t.expectEqualStrings(
        "12 type `section.runner.text`" ++ why ++
            "14 type `code.runner.output`" ++ why ++
            "15 type `code.skip.diagram`" ++ why ++
            "15 type `code.skip.message`" ++ why ++
            "15 skip-reason-bad the reason of `code.skip` `json` is not one line of 8 to 160 characters\n",
        got.found,
    );
    const m = got.m;
    try t.expectEqual(@as(usize, 1), m.sections[0].runners.len);
    try t.expectEqualStrings("sql", m.sections[0].runners[0].key);
    try t.expectEqual(@as(usize, 1), m.code_runners.len);
    try t.expectEqualStrings("toml", m.code_runners[0].key);
    try t.expectEqualStrings("demo-config", m.code_runners[0].value.text);
    try t.expectEqual(@as(usize, 2), m.runners.len);
    try t.expectEqual(@as(usize, 1), m.skips.len);
    try t.expectEqualStrings("yaml", m.skips[0].key);
    try t.expectEqualStrings("No YAML runner is pinned yet.", m.skips[0].value.text);
    try t.expectEqual(@as(u32, 15), m.skips[0].value.line);
}

test "every allocation that fails is returned as OutOfMemory" {
    // `code_runner`: the runners of [code] where no section has added any, so that adding them allocates.
    const code_runner = "[code]\nrunner = { py = \"demo-py\" }\n";
    for ([_][]const u8{ full, wrong_root, wrong_inner, missing, rules, code_runner, optional_sections, run_keys }) |src| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (decode(failing.allocator(), src)) |_| {
                break;
            } else |e| {
                try t.expectEqual(error.OutOfMemory, e);
            }
        }
    }
}
