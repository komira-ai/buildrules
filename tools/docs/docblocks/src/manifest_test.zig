//! manifest.zig: a fixture per code and the check that every code has one, the six manifests that must pass, the named cases of the
//! page check both ways, section names, a README that holds the summary, keys in another order, the digest, files that cannot be read, and
//! every allocation failing on every fixture.
//!
//! The fixtures are in testdata/manifest (tools/docs/docblocks/BUCK copies the directory to `manifest/` of BUILDRULES_TEST_WORK, the
//! directory the build rule hands a test; docblocks itself reads no environment variable). Each is a directory that stands for the root of
//! a repository: its `docs.toml`, its pages, any .proto file it names, and `bind.txt` when the build would give it bindings (a
//! `NAME=KIND` a line). The pages a fixture is run with are its `.md` files, as the build passes every Markdown file under the roots.
//! `refused/<code>/` has one defect and `expect.json`, the report it gives, written by hand; `accepted/<repo>/` has none.

const std = @import("std");
const manifest = @import("manifest.zig");
const schema = @import("schema.zig");
const report = @import("report.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, "manifest", sub });
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The input of a fixture directory: its `.md` files, sorted, and the lines of its `bind.txt`.
fn inputOf(a: Allocator, dir: std.fs.Dir) !manifest.Input {
    var pages: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| {
        if (e.kind != .directory and std.mem.endsWith(u8, e.path, ".md")) try pages.append(a, try a.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, pages.items, {}, lessThan);
    var binds: std.ArrayList(manifest.Bind) = .empty;
    const text = dir.readFileAlloc(a, "bind.txt", 1 << 16) catch |e| switch (e) {
        error.FileNotFound => "",
        else => return e,
    };
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=').?;
        try binds.append(a, .{ .name = line[0..eq], .kind = line[eq + 1 ..] });
    }
    // cli.txt: the program whose command reference the build writes (`--cli-reference`), one line, when the fixture's docs.toml names one.
    const cli = dir.readFileAlloc(a, "cli.txt", 1 << 16) catch |e| switch (e) {
        error.FileNotFound => null,
        else => return e,
    };
    const cli_reference: ?[]const u8 = if (cli) |x| std.mem.trimRight(u8, x, "\n") else null;
    return .{ .docs = "docs.toml", .pages = pages.items, .binds = binds.items, .cli_reference = cli_reference };
}

fn checked(r: manifest.Result) !manifest.Checked {
    return switch (r) {
        .checked => |c| c,
        .unreadable => |why| {
            std.debug.print("unreadable: {s}\n", .{why});
            return error.Unreadable;
        },
    };
}

/// The refusals of the fixture `sub` (under testdata/manifest), sorted as the report sorts them.
fn runFixture(a: Allocator, sub: []const u8) ![]report.Refusal {
    var dir = try std.fs.cwd().openDir(try work(a, sub), .{ .iterate = true });
    defer dir.close();
    const got = try checked(try manifest.run(a, dir, try inputOf(a, dir)));
    std.mem.sort(report.Refusal, got.refusals, {}, report.before);
    return got.refusals;
}

/// What is wrong with the fixture directories in `dir`: a line for each code with no directory, in the order of `Code`, then one for
/// each directory that is no code, in byte order. Empty when each code has a directory and each directory is a code.
fn fixtureGaps(a: Allocator, dir: std.fs.Dir) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (std.enums.values(schema.Code)) |code| {
        dir.access(@tagName(code), .{}) catch |e| switch (e) {
            error.FileNotFound => try out.print(a, "{s}: no fixture directory\n", .{@tagName(code)}),
            else => return e,
        };
    }
    var stray: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |entry| {
        if (std.meta.stringToEnum(schema.Code, entry.name) == null) try stray.append(a, try a.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, stray.items, {}, lessThan);
    for (stray.items) |name| try out.print(a, "{s}: a fixture directory of no code\n", .{name});
    return out.items;
}

test "manifest_every_code_has_a_fixture" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dir = try std.fs.cwd().openDir(try work(a, "refused"), .{ .iterate = true });
    defer dir.close();
    try t.expectEqualStrings("", try fixtureGaps(a, dir));
}

test "manifest_every_code_has_a_fixture names a code whose directory is gone and a directory of no code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for (std.enums.values(schema.Code)) |code| {
        if (code != .@"summary-copy") try tmp.dir.makeDir(@tagName(code));
    }
    try tmp.dir.makeDir("page-old");
    try t.expectEqualStrings("summary-copy: no fixture directory\npage-old: a fixture directory of no code\n", try fixtureGaps(a, tmp.dir));
}

test "manifest_fixtures_refuse_as_expect_json: each fixture gives its expect.json, and only its own code" {
    for (std.enums.values(schema.Code)) |code| {
        errdefer std.debug.print("fixture: {s}\n", .{@tagName(code)});
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const sub = try std.fmt.allocPrint(a, "refused/{s}", .{@tagName(code)});
        const refusals = try runFixture(a, sub);
        const got = try report.render(a, refusals);
        errdefer std.debug.print("got: {s}", .{got});
        try t.expect(refusals.len > 0);
        for (refusals) |r| try t.expectEqualStrings(@tagName(code), r.code);
        const want = try std.fs.cwd().readFileAlloc(a, try work(a, try std.fmt.allocPrint(a, "{s}/expect.json", .{sub})), 1 << 20);
        try t.expectEqualStrings(want, got);
    }
}

const repos = [_][]const u8{ "buildrules", "hostkeeper", "jobscheduler", "query-engine", "query-engine-site", "tierstore" };

test "manifests_of_all_six_repos_parse: each passes the schema and lists only pages the fixture holds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dir = try std.fs.cwd().openDir(try work(a, "accepted"), .{ .iterate = true });
    defer dir.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |e| try names.append(a, try a.dupe(u8, e.name));
    std.mem.sort([]const u8, names.items, {}, lessThan);
    try t.expectEqual(repos.len, names.items.len);
    for (repos, names.items) |repo, name| {
        errdefer std.debug.print("repo: {s}\n", .{repo});
        try t.expectEqualStrings(repo, name);
        const refusals = try runFixture(a, try std.fmt.allocPrint(a, "accepted/{s}", .{repo}));
        for (refusals) |r| std.debug.print("{s}:{d}: {s}: {s}\n", .{ r.file, r.line, r.code, r.message });
        try t.expectEqual(@as(usize, 0), refusals.len);
    }
}

/// A repository in a temporary directory: the files of `files` (path and text), checked with its `.md` files as the pages.
const Repo = struct {
    tmp: std.testing.TmpDir,

    fn init(files: []const [2][]const u8) !Repo {
        var tmp = t.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        for (files) |f| {
            if (std.fs.path.dirname(f[0])) |parent| try tmp.dir.makePath(parent);
            try tmp.dir.writeFile(.{ .sub_path = f[0], .data = f[1] });
        }
        return .{ .tmp = tmp };
    }

    fn deinit(r: *Repo) void {
        r.tmp.cleanup();
    }

    /// The refusals, a line `<file>:<line> <code>` each in report order, with lines left out when `lines` is false.
    fn check(r: *Repo, a: Allocator, binds: []const manifest.Bind, lines: bool) ![]const u8 {
        var input = try inputOf(a, r.tmp.dir);
        input.binds = binds;
        return r.checkInput(a, input, lines);
    }

    /// As `check`, with the pages and bindings of `input`; every allocation of the run is made to fail in turn first.
    fn checkInput(r: *Repo, a: Allocator, input: manifest.Input, lines: bool) ![]const u8 {
        try allocationsFail(r.tmp.dir, input);
        const got = try checked(try manifest.run(a, r.tmp.dir, input));
        std.mem.sort(report.Refusal, got.refusals, {}, report.before);
        var out: std.ArrayList(u8) = .empty;
        for (got.refusals) |x| {
            if (lines) {
                try out.print(a, "{s}:{d} {s}\n", .{ x.file, x.line, x.code });
            } else {
                try out.print(a, "{s} {s} {s}\n", .{ x.file, x.code, x.message });
            }
        }
        return out.items;
    }
};

const base_toml =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo tool that shows one thing."
    \\license = "Apache-2.0"
    \\lang = "en"
    \\home = "docs/index.md"
    \\
    \\[pages]
    \\roots = ["docs"]
    \\
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md"]
    \\
;

const index_md = "# Demo\n\nWhat the demo does.\n";

test "page_on_disk_not_listed: a page under a root that no section lists is refused, and only such a page" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try Repo.init(&.{
        .{ "docs.toml", try std.mem.replaceOwned(u8, a, base_toml, "roots = [\"docs\"]", "roots = [\"docs\"]\nexclude = [\"docs/design\", \"docs/old.md\"]") },
        .{ "docs/index.md", index_md },
        .{ "docs/extra.md", "# Extra\n" },
        .{ "docs/deep/er.md", "# Deeper\n" },
        // Excluded, outside every root, the repository's README.md, not Markdown: none is refused.
        .{ "docs/design/plan.md", "No H1: excluded pages are not checked.\n" },
        .{ "docs/old.md", "# Old\n" },
        .{ "notes/outside.md", "# Outside\n" },
        .{ "docsextra/note.md", "# Beside the root, not under it\n" },
        .{ "README.md", "# Demo\n" },
        .{ "docs/data.txt", "text" },
    });
    defer repo.deinit();
    try t.expectEqualStrings("docs/deep/er.md:1 page-unlisted\ndocs/extra.md:1 page-unlisted\n", try repo.check(a, &.{}, true));
}

test "listed_page_not_on_disk: a page a section lists that is not on disk is refused at its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try Repo.init(&.{
        .{ "docs.toml", base_toml ++ "\n[[section]]\nname = \"Guide\"\npages = [\n    \"docs/gone.md\",\n    \"docs/here.md\",\n]\n" },
        .{ "docs/index.md", index_md },
        .{ "docs/here.md", "# Here\n" },
    });
    defer repo.deinit();
    try t.expectEqualStrings("docs.toml:18 page-missing\n", try repo.check(a, &.{}, true));
}

test "section_twice_and_reserved_names: every section of a name used twice, case ignored, and each reserved name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const more =
        \\
        \\[[section]]
        \\name = "start"
        \\pages = ["docs/a.md"]
        \\
        \\[[section]]
        \\name = "Skills"
        \\pages = ["docs/b.md"]
        \\
        \\[[section]]
        \\name = "REFERENCE"
        \\pages = ["docs/c.md"]
        \\
        \\[[section]]
        \\name = "References"
        \\pages = ["docs/d.md"]
        \\
    ;
    var repo = try Repo.init(&.{
        .{ "docs.toml", base_toml ++ more },
        .{ "docs/index.md", index_md },
        .{ "docs/a.md", "# A\n" },
        .{ "docs/b.md", "# B\n" },
        .{ "docs/c.md", "# C\n" },
        .{ "docs/d.md", "# D\n" },
    });
    defer repo.deinit();
    try t.expectEqualStrings(
        \\docs.toml:12 section-twice
        \\docs.toml:16 section-twice
        \\docs.toml:20 section-reserved
        \\docs.toml:24 section-reserved
        \\
    , try repo.check(a, &.{}, true));
}

test "readme_holds_summary_whole: the README with the summary wrapped over two lines is refused; part of it is not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var whole = try Repo.init(&.{
        .{ "docs.toml", base_toml },
        .{ "docs/index.md", index_md },
        .{ "README.md", "# Demo\n\nThe tool.\nA demo tool that\nshows   one thing. And more.\n" },
    });
    defer whole.deinit();
    try t.expectEqualStrings("README.md:4 summary-copy\n", try whole.check(a, &.{}, true));
    var part = try Repo.init(&.{
        .{ "docs.toml", base_toml },
        .{ "docs/index.md", index_md },
        .{ "README.md", "# Demo\n\nA demo tool that shows one\n" },
    });
    defer part.deinit();
    try t.expectEqualStrings("", try part.check(a, &.{}, true));
}

const ordered =
    \\schema = 1
    \\name = "Demo"
    \\summary = "A demo tool that shows one thing."
    \\license = "Apache-2.0"
    \\lang = "en"
    \\home = "docs/index.md"
    \\
    \\[pages]
    \\roots = ["docs"]
    \\exclude = ["docs/nothing"]
    \\
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md", "docs/twice.md"]
    \\
    \\[[section]]
    \\name = "Guide"
    \\pages = ["docs/twice.md", "docs/gone.md"]
    \\runner = { sh = "demo-cli" }
    \\
    \\[skill]
    \\name = "demo"
    \\use_when = "Running the demo."
    \\text = "docs/skill.md"
    \\include = ["docs/nowhere.md"]
    \\
    \\[[binding]]
    \\name = "demo-config"
    \\kind = "config"
    \\
;

const reordered =
    \\[[binding]]
    \\kind = "config"
    \\name = "demo-config"
    \\
    \\[skill]
    \\include = ["docs/nowhere.md"]
    \\text = "docs/skill.md"
    \\use_when = "Running the demo."
    \\name = "demo"
    \\
    \\[[section]]
    \\runner = { sh = "demo-cli" }
    \\pages = ["docs/gone.md", "docs/twice.md"]
    \\name = "Guide"
    \\
    \\[[section]]
    \\pages = ["docs/twice.md", "docs/index.md"]
    \\name = "Start"
    \\
    \\[pages]
    \\exclude = ["docs/nothing"]
    \\roots = ["docs"]
    \\
;

const reordered_root =
    \\home = "docs/index.md"
    \\lang = "en"
    \\license = "Apache-2.0"
    \\summary = "A demo tool that shows one thing."
    \\name = "Demo"
    \\schema = 1
    \\
;

test "keys_in_another_order_same_report: the tables, the sections and the keys in each in another order give the same refusals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{
        .{ "docs/index.md", index_md },
        .{ "docs/twice.md", "# Twice\n" },
        .{ "docs/skill.md", "# Skill\n\nRunning the demo.\n" },
    };
    const binds = [_]manifest.Bind{ .{ .name = "demo-config", .kind = "config" }, .{ .name = "demo-extra", .kind = "command" } };
    const first_files = [_][2][]const u8{.{ "docs.toml", ordered }} ++ files;
    const second_files = [_][2][]const u8{.{ "docs.toml", reordered_root ++ reordered }} ++ files;
    var first = try Repo.init(&first_files);
    defer first.deinit();
    var second = try Repo.init(&second_files);
    defer second.deinit();
    const want =
        \\docs.toml binding-unused `--bind demo-extra=command` names no [[binding]] of docs.toml
        \\docs.toml exclude-unused `pages.exclude` names `docs/nothing`, which holds no page
        \\docs.toml name-bad `name` is `Demo`; a name is 1 to 64 of a-z, 0-9 and `-`, with no `-` at either end or two in a row
        \\docs.toml page-missing the section `Guide` lists `docs/gone.md`, which is not a page of the tree
        \\docs.toml page-twice `docs/twice.md` is listed more than once (sections `Guide`, `Start`); a page is in one section
        \\docs.toml page-twice `docs/twice.md` is listed more than once (sections `Guide`, `Start`); a page is in one section
        \\docs.toml runner-unbound the runner of `sh` is `demo-cli`, which no [[binding]] declares
        \\docs.toml skill-include-bad `skill.include` names `docs/nowhere.md`, which is not `cli`, `api` or a page a section lists
        \\docs/skill.md use-when-copy the page holds the `skill.use_when` of docs.toml whole; it has one home, docs.toml
        \\
    ;
    try t.expectEqualStrings(want, try sortedLines(a, try first.check(a, &binds, false)));
    try t.expectEqualStrings(want, try sortedLines(a, try second.check(a, &binds, false)));
}

/// `text`'s lines in byte order: the report sorts by line first, and the lines differ between the two orders.
fn sortedLines(a: Allocator, text: []const u8) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(a, l);
    std.mem.sort([]const u8, lines.items, {}, lessThan);
    var out: std.ArrayList(u8) = .empty;
    for (lines.items) |l| {
        try out.appendSlice(a, l);
        try out.append(a, '\n');
    }
    return out.items;
}

test "the skill and the API: include, MCP, instructions, a page listed twice in one section, a binding of another kind" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toml =
        \\schema = 1
        \\name = "demo"
        \\summary = "A demo tool that shows one thing."
        \\license = "Apache-2.0"
        \\lang = "en"
        \\home = "docs/index.md"
        \\
        \\[pages]
        \\roots = ["docs"]
        \\exclude = ["docs/old.md"]
        \\
        \\[[section]]
        \\name = "Start"
        \\pages = ["docs/index.md", "docs/index.md"]
        \\blocks = "run"
        \\runner = { sh = "demo-cli" }
        \\
        \\[[section]]
        \\name = "Run"
        \\pages = ["docs/gone.md"]
        \\blocks = "run"
        \\
        \\[skill]
        \\name = "demo"
        \\use_when = "Running the demo."
        \\text = "docs/skill.md"
        \\include = ["cli", "api", "docs/skill.md", "docs/index.md", "docs/index.md"]
        \\
        \\[[binding]]
        \\name = "demo-cli"
        \\kind = "config"
        \\
        \\[api.mcp]
        \\instructions = "docs/mcp.md"
        \\
    ;
    var repo = try Repo.init(&.{
        .{ "docs.toml", toml },
        .{ "docs/index.md", "# Demo\n\n```sh\ndemo\n```\n" },
        .{ "docs/skill.md", "# Skill\n" },
        .{ "docs/old.md", "# Old\n" },
    });
    defer repo.deinit();
    try t.expectEqualStrings(
        \\docs.toml page-twice `docs/index.md` is listed more than once (sections `Start`); a page is in one section
        \\docs.toml page-twice `docs/index.md` is listed more than once (sections `Start`); a page is in one section
        \\docs.toml page-missing the section `Run` lists `docs/gone.md`, which is not a page of the tree
        \\docs.toml skill-include-bad `skill.include` names `api`, and `[api]` has no `protos`
        \\docs.toml skill-include-bad `skill.include` names `cli`, and `[api]` has no `cli`
        \\docs.toml skill-include-bad `skill.include` names `docs/index.md` twice
        \\docs.toml skill-include-bad `skill.include` names `docs/index.md` twice
        \\docs.toml skill-include-bad `skill.include` names the skill text `docs/skill.md`, which the skill is already
        \\docs.toml binding-missing the binding `demo-cli` is of kind `config` here and is given as `--bind demo-cli=command`
        \\docs.toml mcp-needs-api `[api.mcp]` is there; an MCP server is made from `[api]` `protos` and `cli`, and docs.toml has not both
        \\docs.toml page-missing `api.mcp.instructions` names `docs/mcp.md`, which is not a page of the tree
        \\
    , try repo.check(a, &.{.{ .name = "demo-cli", .kind = "command" }}, false));
}

test "the steps run on what decodes: no home, no skill text, an include of cli and api with no [api], and of a listed page" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toml =
        \\schema = 2
        \\
        \\[pages]
        \\roots = ["docs"]
        \\
        \\[[section]]
        \\name = "Start"
        \\pages = ["docs/index.md"]
        \\
        \\[skill]
        \\name = "demo"
        \\use_when = "Running the demo."
        \\include = ["cli", "api", "docs/index.md"]
        \\
    ;
    var repo = try Repo.init(&.{ .{ "docs.toml", toml }, .{ "docs/index.md", "# Demo\n" } });
    defer repo.deinit();
    try t.expectEqualStrings(
        \\docs.toml:1 home-missing
        \\docs.toml:1 lang-bad
        \\docs.toml:1 license-bad
        \\docs.toml:1 name-bad
        \\docs.toml:1 schema-version
        \\docs.toml:1 summary-bad
        \\docs.toml:10 skill-text-missing
        \\docs.toml:13 skill-include-bad
        \\docs.toml:13 skill-include-bad
        \\
    , try repo.check(a, &.{}, true));
}

test "an API with a cli no binding declares; an excluded method a proto declares; an include of cli with [api] cli" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const api =
        \\
        \\[skill]
        \\name = "demo"
        \\use_when = "Running the demo."
        \\text = "docs/skill.md"
        \\include = ["cli"]
        \\
        \\[api]
        \\protos = ["demo.proto"]
        \\cli = "demo-cli"
        \\
        \\[api.excluded]
        \\"Demo/Run" = "Kept from agents on purpose."
        \\
    ;
    var repo = try Repo.init(&.{
        .{ "docs.toml", base_toml ++ api },
        .{ "docs/index.md", index_md },
        .{ "docs/skill.md", "# Skill\n" },
        .{ "demo.proto", "service Demo { rpc Run(A) returns (B); }\n" },
    });
    defer repo.deinit();
    var input = try inputOf(a, repo.tmp.dir);
    input.cli_reference = "demo-cli";
    try t.expectEqualStrings("docs.toml binding-missing `api.cli` names `demo-cli`, which no [[binding]] declares\n", try repo.checkInput(a, input, false));
}

test "cli_named_without_reference_fails: docs.toml names `api.cli` and the build writes no command reference of it, or of another" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const api =
        \\
        \\[[binding]]
        \\name = "demo-cli"
        \\kind = "command"
        \\
        \\[api]
        \\cli = "demo-cli"
        \\
    ;
    var repo = try Repo.init(&.{ .{ "docs.toml", base_toml ++ api }, .{ "docs/index.md", index_md } });
    defer repo.deinit();
    const line = 1 + std.mem.count(u8, base_toml ++ api, "\n") - 1;
    var input = try inputOf(a, repo.tmp.dir);
    input.binds = &.{.{ .name = "demo-cli", .kind = "command" }};
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "docs.toml:{d} cli-reference-missing\n", .{line}), try repo.checkInput(a, input, true));
    try t.expectEqualStrings("docs.toml cli-reference-missing `api.cli` names `demo-cli`, and the build writes no command reference of it " ++
        "(`--cli-reference demo-cli`; docs_site's `cli`)\n", try repo.checkInput(a, input, false));
    input.cli_reference = "other-cli";
    try t.expectEqualStrings("docs.toml cli-reference-missing `api.cli` names `demo-cli`, and the build writes the command reference of `other-cli` " ++
        "(`--cli-reference other-cli`)\n", try repo.checkInput(a, input, false));
    input.cli_reference = "demo-cli";
    try t.expectEqualStrings("", try repo.checkInput(a, input, false));
}

test "a command reference the build writes for a docs.toml with no `api.cli` is refused at line 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try Repo.init(&.{ .{ "docs.toml", base_toml }, .{ "docs/index.md", index_md } });
    defer repo.deinit();
    var input = try inputOf(a, repo.tmp.dir);
    input.cli_reference = "demo-cli";
    try t.expectEqualStrings("docs.toml cli-reference-missing the build writes the command reference of `demo-cli` (`--cli-reference demo-cli`), " ++
        "and docs.toml has no `api.cli`\n", try repo.checkInput(a, input, false));
    try t.expectEqualStrings("docs.toml:1 cli-reference-missing\n", try repo.checkInput(a, input, true));
}

test "the digest: the command reference's program is an input" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try Repo.init(&.{ .{ "docs.toml", base_toml }, .{ "docs/index.md", index_md } });
    defer repo.deinit();
    const none = try checked(try manifest.run(a, repo.tmp.dir, .{ .docs = "docs.toml", .pages = &.{"docs/index.md"}, .binds = &.{} }));
    const some = try checked(try manifest.run(a, repo.tmp.dir, .{ .docs = "docs.toml", .pages = &.{"docs/index.md"}, .binds = &.{}, .cli_reference = "x" }));
    const other = try checked(try manifest.run(a, repo.tmp.dir, .{ .docs = "docs.toml", .pages = &.{"docs/index.md"}, .binds = &.{}, .cli_reference = "y" }));
    try t.expect(!std.mem.eql(u8, &none.digest, &some.digest));
    try t.expect(!std.mem.eql(u8, &some.digest, &other.digest));
}

test "a page the run is given, or the docs.toml, that cannot be read stops the run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try Repo.init(&.{ .{ "docs.toml", base_toml }, .{ "docs/index.md", index_md } });
    defer repo.deinit();
    const docs_input: manifest.Input = .{ .docs = "missing.toml", .pages = &.{}, .binds = &.{} };
    const no_docs = try manifest.run(a, repo.tmp.dir, docs_input);
    try t.expectEqualStrings("cannot read --docs missing.toml: FileNotFound", no_docs.unreadable);
    try allocationsFail(repo.tmp.dir, docs_input);
    const page_input: manifest.Input = .{ .docs = "docs.toml", .pages = &.{ "docs/index.md", "docs/gone.md" }, .binds = &.{} };
    const no_page = try manifest.run(a, repo.tmp.dir, page_input);
    try t.expectEqualStrings("cannot read --page docs/gone.md: FileNotFound", no_page.unreadable);
    try allocationsFail(repo.tmp.dir, page_input);
}

test "pages the check of the tree passes over: one not Markdown, the MCP instructions, the skill text, one under no root; and a page the skill includes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const more =
        \\
        \\[skill]
        \\name = "demo"
        \\use_when = "Running the demo."
        \\text = "docs/skill.md"
        \\include = ["api", "docs/index.md"]
        \\
        \\[[binding]]
        \\name = "demo-cli"
        \\kind = "command"
        \\
        \\[api]
        \\protos = ["demo.proto"]
        \\cli = "demo-cli"
        \\
        \\[api.mcp]
        \\instructions = "docs/mcp.md"
        \\
    ;
    var repo = try Repo.init(&.{
        .{ "docs.toml", base_toml ++ more },
        .{ "docs/index.md", index_md },
        .{ "docs/skill.md", "# Skill\n" },
        .{ "docs/mcp.md", "# MCP\n" },
        .{ "docs/extra.md", "# Extra\n" },
        .{ "docs/data.txt", "# Data\n" },
        .{ "notes.md", "# Notes\n" },
        .{ "demo.proto", "service Demo { rpc Run(A) returns (B); }\n" },
    });
    defer repo.deinit();
    var input = try inputOf(a, repo.tmp.dir);
    input.pages = try std.mem.concat(a, []const u8, &.{ input.pages, &.{"docs/data.txt"} });
    input.binds = &.{.{ .name = "demo-cli", .kind = "command" }};
    input.cli_reference = "demo-cli";
    // Only docs/extra.md: under the root `docs`, listed by no section, and neither the skill text nor the MCP instructions.
    try t.expectEqualStrings("docs/extra.md:1 page-unlisted\n", try repo.checkInput(a, input, true));
}

test "a docs.toml with a date gives the refusal of toml.zig and nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try Repo.init(&.{ .{ "docs.toml", "schema = 1\nwhen = 2026-10-01\n" }, .{ "docs/index.md", "No H1\n" } });
    defer repo.deinit();
    try t.expectEqualStrings("docs.toml:2 toml-date\n", try repo.check(a, &.{}, true));
}

test "a docs.toml that is not TOML gives the refusals of toml.zig and nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try Repo.init(&.{ .{ "docs.toml", "schema = \n" }, .{ "docs/index.md", "No H1\n" } });
    defer repo.deinit();
    try t.expectEqualStrings("docs.toml:1 toml-syntax\n", try repo.check(a, &.{}, true));
}

test "the digest: the bindings in another order give the same digest" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try Repo.init(&.{ .{ "docs.toml", base_toml }, .{ "docs/index.md", index_md } });
    defer repo.deinit();
    const x: manifest.Bind = .{ .name = "x", .kind = "k" };
    const y: manifest.Bind = .{ .name = "y", .kind = "k" };
    const xy = try checked(try manifest.run(a, repo.tmp.dir, .{ .docs = "docs.toml", .pages = &.{"docs/index.md"}, .binds = &.{ x, y } }));
    const yx = try checked(try manifest.run(a, repo.tmp.dir, .{ .docs = "docs.toml", .pages = &.{"docs/index.md"}, .binds = &.{ y, x } }));
    try t.expectEqualSlices(u8, &xy.digest, &yx.digest);
}

test "a proto that is missing is the one refusal: the methods api.excluded names are not judged without it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const api = "\n[api]\nprotos = [\"gone.proto\"]\n\n[api.excluded]\n\"Demo/Run\" = \"Kept from agents on purpose.\"\n";
    var repo = try Repo.init(&.{ .{ "docs.toml", base_toml ++ api }, .{ "docs/index.md", index_md } });
    defer repo.deinit();
    try t.expectEqualStrings("docs.toml:16 api-proto-missing\n", try repo.check(a, &.{}, true));
}

test "the digest: the same inputs give the same digest; a page, a binding or a proto that changes changes it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const with_api = base_toml ++ "\n[api]\nprotos = [\"demo.proto\"]\n";
    var repo = try Repo.init(&.{ .{ "docs.toml", with_api }, .{ "docs/index.md", index_md }, .{ "demo.proto", "service S {}" } });
    defer repo.deinit();
    const input: manifest.Input = .{ .docs = "docs.toml", .pages = &.{"docs/index.md"}, .binds = &.{} };
    const one = try checked(try manifest.run(a, repo.tmp.dir, input));
    try t.expectEqual(@as(usize, 0), one.refusals.len);
    const again = try checked(try manifest.run(a, repo.tmp.dir, input));
    try t.expectEqualSlices(u8, &one.digest, &again.digest);
    var seen: std.ArrayList([32]u8) = .empty;
    try seen.append(a, one.digest);
    const bound: manifest.Input = .{ .docs = "docs.toml", .pages = &.{"docs/index.md"}, .binds = &.{.{ .name = "x", .kind = "y" }} };
    try seen.append(a, (try checked(try manifest.run(a, repo.tmp.dir, bound))).digest);
    try repo.tmp.dir.writeFile(.{ .sub_path = "docs/index.md", .data = index_md ++ "More.\n" });
    try seen.append(a, (try checked(try manifest.run(a, repo.tmp.dir, input))).digest);
    try repo.tmp.dir.writeFile(.{ .sub_path = "demo.proto", .data = "service T {}" });
    try seen.append(a, (try checked(try manifest.run(a, repo.tmp.dir, input))).digest);
    for (seen.items, 0..) |x, i| {
        for (seen.items[i + 1 ..]) |y| try t.expect(!std.mem.eql(u8, &x, &y));
    }
}

/// Runs `input` with its n-th allocation failing, for n = 0, 1, ... until the run succeeds: every run before returns OutOfMemory, and
/// the one that succeeds gives what a run with no failure gives (as many refusals, or the same reason the input cannot be read).
fn allocationsFail(dir: std.fs.Dir, input: manifest.Input) !void {
    var whole = std.heap.ArenaAllocator.init(t.allocator);
    defer whole.deinit();
    const want = try manifest.run(whole.allocator(), dir, input);
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (manifest.run(failing.allocator(), dir, input)) |got| {
            switch (want) {
                .checked => |c| try t.expectEqual(c.refusals.len, (try checked(got)).refusals.len),
                .unreadable => |why| try t.expectEqualStrings(why, got.unreadable),
            }
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

/// Every allocation of the fixture `sub` failing in turn (`allocationsFail`).
fn everyAllocationFails(sub: []const u8) !void {
    var whole = std.heap.ArenaAllocator.init(t.allocator);
    defer whole.deinit();
    const a = whole.allocator();
    var dir = try std.fs.cwd().openDir(try work(a, sub), .{ .iterate = true });
    defer dir.close();
    try allocationsFail(dir, try inputOf(a, dir));
}

test "every allocation that fails is returned as OutOfMemory, on every fixture" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (std.enums.values(schema.Code)) |code| {
        errdefer std.debug.print("fixture: {s}\n", .{@tagName(code)});
        try everyAllocationFails(try std.fmt.allocPrint(a, "refused/{s}", .{@tagName(code)}));
    }
    for (repos) |repo| {
        errdefer std.debug.print("repo: {s}\n", .{repo});
        try everyAllocationFails(try std.fmt.allocPrint(a, "accepted/{s}", .{repo}));
    }
}
