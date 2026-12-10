// SPDX-License-Identifier: Apache-2.0
//! The tests of bound.zig, and of `docblocks run` (cli.zig) with the runners and skips of docs.toml: runner-unbound, the row of a
//! language as the file comment of bound.zig orders them, the --bind flag, toml and json checked by docblocks itself, a skip's reason in
//! the report, a language with no runner and no skip refused, and every allocation failing. A spawn starts nothing: it keeps the spec
//! it was given and answers `ran`, exit 0. bound_os_test.zig runs bound runners with the kernel.

const std = @import("std");
const bound = @import("bound.zig");
const cli = @import("cli.zig");
const run = @import("run.zig");
const sandbox = @import("sandbox.zig");
const schema = @import("schema.zig");
const t = std.testing;

const Host = struct {
    cwd: []const u8 = "/nowhere",
    alloc: std.mem.Allocator,
    /// The argv and directory of each spawn, in order.
    spawned: std.ArrayList([]const []const u8) = .empty,

    fn spawn(ctx: ?*anyopaque, alloc: std.mem.Allocator, spec: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
        const h: *Host = @ptrCast(@alignCast(ctx.?));
        try h.spawned.append(h.alloc, try alloc.dupe([]const u8, spec.argv));
        return .{ .class = .ran, .exit = 0 };
    }

    fn of(h: *Host) cli.Host {
        return .{ .cwd = h.cwd, .spawner = .{ .ctx = h, .spawn = spawn } };
    }
};

// The line of each runner of this docs.toml is the test's: `section-sql` on line 15, `demo-sql` (of sql and sh) on line 31.
const docs =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo."
    \\license = "MIT"
    \\lang = "en"
    \\home = "docs/index.md"
    \\
    \\[pages]
    \\roots = ["docs"]
    \\
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md"]
    \\blocks = "run"
    \\runner = { sql = "section-sql" }
    \\
    \\[[section]]
    \\name = "More"
    \\pages = ["docs/more.md", "docs/unknown.md"]
    \\
    \\[[binding]]
    \\name = "section-sql"
    \\kind = "command"
    \\
    \\[[binding]]
    \\name = "demo-sql"
    \\kind = "command"
    \\
    \\[code]
    \\timeout_secs = 5
    \\runner = { sql = "demo-sql", sh = "demo-sql" }
    \\skip = { yaml = "No YAML runner is pinned yet." }
    \\
;

const index_page = "# Index\n\n```sql\nselect 1;\n```\n\n```toml\na = 1\n```\n\n```toml\na = 1\na = 2\n```\n\n```json\n{\"a\": 1,}\n```\n\n" ++
    "```yaml\na: 1\n```\n";

const more_page = "# More\n\n```sql\nselect 2;\n```\n\n```sh\necho hi\n```\n";

/// A tree: docs.toml (`docs`), docs/index.md, docs/more.md, docs/unknown.md (a ```cobol block) and docs/conf.md (a ```toml block, in no
/// section), and skip.toml: docs.toml with a skip of cobol.
fn tree(tmp: *std.testing.TmpDir) !void {
    try tmp.dir.makePath("docs");
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = docs });
    try tmp.dir.writeFile(.{ .sub_path = "skip.toml", .data = docs[0 .. docs.len - 3] ++ ", cobol = \"No COBOL here, on purpose.\" }\n" });
    try tmp.dir.writeFile(.{ .sub_path = "docs/index.md", .data = index_page });
    try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = more_page });
    try tmp.dir.writeFile(.{ .sub_path = "docs/unknown.md", .data = "# Unknown\n\n```cobol\nDISPLAY 'HI'.\n```\n" });
    try tmp.dir.writeFile(.{ .sub_path = "docs/conf.md", .data = "# Conf\n\n```toml\na = \n```\n" });
}

const Ran = struct { got: cli.Outcome, report: []const u8, host: *Host, cwd: []const u8 };

/// `docblocks run --docs <docs> --page <page> --work w --report r.json <more>` in a fresh tree.
fn runOn(arena: *std.heap.ArenaAllocator, tmp: *std.testing.TmpDir, docs_file: []const u8, page: []const u8, more: []const []const u8) !Ran {
    const a = arena.allocator();
    try tree(tmp);
    const host = try a.create(Host);
    host.* = .{ .alloc = a, .cwd = try tmp.dir.realpathAlloc(a, ".") };
    const argv = try std.mem.concat(a, []const u8, &.{ &.{ "docblocks", "run", "--docs", docs_file, "--page", page, "--work", "w", "--report", "r.json" }, more });
    const got = try cli.run(a, tmp.dir, argv, host.of());
    const report = tmp.dir.readFileAlloc(a, "r.json", 1 << 20) catch "";
    return .{ .got = got, .report = report, .host = host, .cwd = host.cwd };
}

const all_bound: []const []const u8 = &.{ "--bind", "section-sql=tools/ssql", "demo-sql=/abs/dsql" };

fn expectArgv(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "the report of a page whose sql block runs through its section's bound runner, two toml and a json block are checked, a yaml block is skipped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try runOn(&arena, &tmp, "docs.toml", "docs/index.md", all_bound);
    try t.expectEqualStrings("{\"page\":\"docs/index.md\",\"counts\":{\"blocks\":5,\"failed\":2,\"ran\":1,\"hang\":0,\"output-too-big\":0,\"signal\":0," ++
        "\"oom\":0,\"refused\":0,\"ignored\":0,\"written\":0,\"shown\":0,\"checked\":3,\"skipped\":1,\"refusals\":0},\"rows\":[" ++
        "{\"line\":3,\"lang\":\"sql\",\"class\":\"ran\",\"exit\":0}," ++
        "{\"line\":7,\"lang\":\"toml\",\"class\":\"checked\"}," ++
        "{\"line\":11,\"lang\":\"toml\",\"class\":\"checked\",\"diff\":\"toml syntax error at docs/index.md:13, column 1: a key is defined twice\\n\"}," ++
        "{\"line\":16,\"lang\":\"json\",\"class\":\"checked\",\"diff\":\"json syntax error at docs/index.md:17, column 9: not JSON here\\n\"}," ++
        "{\"line\":20,\"lang\":\"yaml\",\"class\":\"skipped\",\"reason\":\"No YAML runner is pinned yet.\"}],\"refusals\":[]}\n", r.report);
    try t.expectEqual(@as(u8, 1), r.got.code);
    // The section's runner, not the one of [code]; a relative program is taken from the working directory.
    const a = arena.allocator();
    try t.expectEqual(@as(usize, 1), r.host.spawned.items.len);
    try expectArgv(&.{
        try std.fs.path.join(a, &.{ r.cwd, "tools/ssql" }),
        try std.fs.path.join(a, &.{ r.cwd, "w/text/3.sql" }),
        try std.fs.path.join(a, &.{ r.cwd, "w/dirs/b3" }),
    }, r.host.spawned.items[0]);
}

test "toml_block_syntax_error_refused: the row fails with the page line and column of the fault, and the run exits 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try runOn(&arena, &tmp, "docs.toml", "docs/conf.md", all_bound);
    try t.expectEqual(@as(u8, 1), r.got.code);
    try t.expectEqualStrings("docs/conf.md:3: toml syntax error at docs/conf.md:4, column 5: expected a value\n", r.got.stdout);
    try t.expectEqual(@as(usize, 0), r.host.spawned.items.len);
}

test "json_block_syntax_error_refused: the row fails with the page line and column of the fault, and nothing runs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try runOn(&arena, &tmp, "docs.toml", "docs/index.md", all_bound);
    try t.expect(std.mem.indexOf(u8, r.got.stdout, "docs/index.md:16: json syntax error at docs/index.md:17, column 9: not JSON here\n") != null);
    try t.expectEqual(@as(usize, 1), r.host.spawned.items.len); // the sql block's alone
}

test "skip_reason_shown_in_report: each block of a skipped language is the row skipped, with the reason of docs.toml" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try runOn(&arena, &tmp, "skip.toml", "docs/unknown.md", all_bound);
    try t.expectEqual(@as(u8, 0), r.got.code);
    try t.expect(std.mem.indexOf(u8, r.report, "{\"line\":3,\"lang\":\"cobol\",\"class\":\"skipped\",\"reason\":\"No COBOL here, on purpose.\"}") != null);
    try t.expectEqual(@as(usize, 0), r.host.spawned.items.len);
}

test "unknown_language_without_runner_or_skip_refused: a block of a language with no runner and no skip is fence-unknown-lang" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try runOn(&arena, &tmp, "docs.toml", "docs/unknown.md", all_bound);
    try t.expectEqual(@as(u8, 1), r.got.code);
    try t.expectEqualStrings("docs/unknown.md:3:fence-unknown-lang: `cobol` is not a language of the runner table\n", r.got.stdout);
    try t.expectEqual(@as(usize, 0), r.host.spawned.items.len);
}

test "a runner of docs.toml replaces the runner of a flag, and a flag's runner replaces docblocks' own check" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // docs/more.md is in a section with no runner: [code]'s demo-sql runs its sql block, and its sh block, over --sh.
    const more = try runOn(&arena, &tmp, "docs.toml", "docs/more.md", &.{ "--sh", "/opt/interp", "--bind", "section-sql=s", "demo-sql=/abs/dsql" });
    try t.expectEqual(@as(u8, 0), more.got.code);
    try expectArgv(&.{ "/abs/dsql", try std.fs.path.join(a, &.{ more.cwd, "w/text/3.sql" }), try std.fs.path.join(a, &.{ more.cwd, "w/dirs/b3" }) }, more.host.spawned.items[0]);
    try expectArgv(&.{ "/abs/dsql", try std.fs.path.join(a, &.{ more.cwd, "w/text/7.sh" }), try std.fs.path.join(a, &.{ more.cwd, "w/dirs/b7" }) }, more.host.spawned.items[1]);
    var tmp2 = t.tmpDir(.{});
    defer tmp2.cleanup();
    const conf = try runOn(&arena, &tmp2, "docs.toml", "docs/conf.md", &.{ "--runner", "toml=/abs/tc", "--bind", "section-sql=s", "demo-sql=d" });
    try t.expectEqual(@as(u8, 0), conf.got.code);
    try expectArgv(&.{ "/abs/tc", try std.fs.path.join(a, &.{ conf.cwd, "w/text/3.toml" }) }, conf.host.spawned.items[0]);
}

test "runner-unbound: a runner of docs.toml whose binding is not given is refused at its line, and nothing runs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try runOn(&arena, &tmp, "docs.toml", "docs/more.md", &.{ "--bind", "section-sql=s" });
    try t.expectEqual(@as(u8, 1), r.got.code);
    try t.expectEqual(@as(usize, 0), r.host.spawned.items.len);
    const line = "docs.toml:31:runner-unbound: the runner of `{s}` is `demo-sql`, which the build does not bind: it binds a runner as `--bind demo-sql=PROGRAM`\n";
    const a = arena.allocator();
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ try std.fmt.allocPrint(a, line, .{"s" ++ "h"}), try std.fmt.allocPrint(a, line, .{"sql"}) }), r.got.stdout);
    try t.expect(std.mem.indexOf(u8, r.report, "\"rows\":[]") != null);
    var tmp2 = t.tmpDir(.{});
    defer tmp2.cleanup();
    const none = try runOn(&arena, &tmp2, "docs.toml", "docs/more.md", &.{});
    try t.expect(std.mem.startsWith(u8, none.got.stdout, "docs.toml:15:runner-unbound: the runner of `sql` is `section-sql`, "));
}

test "run: --bind is NAME=PROGRAM, each name once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "--bind", "x" }, "docblocks: --bind x is not NAME=PROGRAM\n" },
        .{ &.{"--bind=x="}, "docblocks: --bind x= is not NAME=PROGRAM\n" },
        .{ &.{ "--bind", "a=1", "b=2", "--bind=a=3" }, "docblocks: --bind a given twice\n" },
    };
    for (cases) |c| {
        const r = try runOn(&arena, &tmp, "docs.toml", "docs/more.md", c[0]);
        try t.expectEqual(@as(u8, 2), r.got.code);
        try t.expect(std.mem.startsWith(u8, r.got.stdout, c[1]));
    }
}

fn pair(key: []const u8, value: []const u8) schema.Pair {
    return .{ .key = key, .value = .{ .text = value, .line = 1 } };
}

test "table: a skip, then the runner of the first section that lists the page, then [code]'s, then the flags', then docblocks' own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = [_]schema.Text{.{ .text = "docs/a.md", .line = 1 }};
    const m: schema.Manifest = .{
        .sections = &.{
            .{ .name = .{ .text = "Other", .line = 1 }, .pages = &.{.{ .text = "docs/b.md", .line = 1 }}, .runners = &.{pair("go", "other")} },
            .{ .name = .{ .text = "First", .line = 1 }, .pages = &p, .runners = &.{ pair("sql", "s"), pair("yaml", "s") } },
            .{ .name = .{ .text = "Second", .line = 1 }, .pages = &p, .runners = &.{pair("rb", "s")} },
        },
        .code_runners = &.{ pair("sql", "c"), pair("json", "c"), pair("go", "c") },
        .skips = &.{pair("yaml", "Not run here, for a reason.")},
    };
    const binds = [_]bound.Bind{ .{ .name = "c", .program = "/c" }, .{ .name = "other", .program = "/o" }, .{ .name = "s", .program = "/s" } };
    const flags = [_]run.Runner{ .{ .lang = "text" }, .{ .lang = "go", .run = &.{"/flag-go"} }, .{ .lang = "toml", .run = &.{"/flag-toml"} } };
    const got = try bound.table(a, m, "docs/a.md", &binds, &flags);
    const want = [_]struct { []const u8, []const u8 }{
        .{ "yaml", "skip" }, .{ "sql", "/s" }, .{ "json", "/c" }, .{ "go", "/c" }, .{ "text", "shown" }, .{ "toml", "/flag-toml" },
    };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, r| {
        try t.expectEqualStrings(w[0], r.lang);
        if (r.skip) |why| {
            try t.expectEqualStrings("skip", w[1]);
            try t.expectEqualStrings("Not run here, for a reason.", why);
        } else if (r.run) |argv| {
            try t.expectEqualStrings(w[1], argv[0]);
            try t.expectEqual(argv.len, 1);
            // A row of docs.toml names its binding; a flag's names none.
            try t.expectEqual(w[1][1] != 'f', r.binding != null);
        } else {
            try t.expectEqualStrings("shown", w[1]);
        }
    }
    // A page that no section lists takes [code]'s runners, and json and toml are docblocks' own checks when nothing else runs them.
    const plain = try bound.table(a, .{ .code_runners = &.{pair("sql", "c")} }, "docs/z.md", &binds, &.{});
    try t.expectEqual(@as(usize, 3), plain.len);
    try t.expectEqualStrings("/c", plain[0].run.?[0]);
    try t.expectEqualStrings("json", plain[1].lang);
    try t.expect(plain[1].syntax != null and plain[2].syntax != null);
}

test "unbound: every runner whose binding is not given, of every section and of [code], at its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: schema.Found = .{ .arena = arena.allocator() };
    const m: schema.Manifest = .{ .runners = &.{ .{ .key = "sql", .value = .{ .text = "a", .line = 4 } }, .{ .key = "go", .value = .{ .text = "b", .line = 9 } } } };
    try bound.unbound(&f, "docs.toml", m, &.{.{ .name = "a", .program = "/a" }});
    try t.expectEqual(@as(usize, 1), f.list.items.len);
    try t.expectEqual(@as(u32, 9), f.list.items[0].line);
    try t.expectEqualStrings("runner-unbound", f.list.items[0].code);
}

/// `docblocks run` of `page` with `more`, with the n-th allocation failing for n = 0, 1, ...: each failure is OutOfMemory, and the
/// run that does not fail exits `code`. One test for each, as cli_test.zig's sweeps are (a counter of the coverage build is one byte).
fn sweep(docs_file: []const u8, page: []const u8, more: []const []const u8, code: u8) !void {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(&tmp);
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const work = try std.fmt.allocPrint(a, "w{d}", .{n});
        const argv = try std.mem.concat(a, []const u8, &.{ &.{ "docblocks", "run", "--docs", docs_file, "--page", page, "--work", work, "--report", "r.json" }, more });
        var host: Host = .{ .alloc = a, .cwd = try tmp.dir.realpathAlloc(a, ".") };
        var failing = t.FailingAllocator.init(a, .{ .fail_index = n });
        if (cli.run(failing.allocator(), tmp.dir, argv, host.of())) |got| {
            try t.expectEqual(code, got.code);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "every allocation failing is OutOfMemory: a page with a bound runner, checked blocks and a skipped one" {
    try sweep("docs.toml", "docs/index.md", all_bound, 1);
}

test "every allocation failing is OutOfMemory: runners that are not bound" {
    try sweep("docs.toml", "docs/more.md", &.{}, 1);
}

test "every allocation failing is OutOfMemory: a bound runner over --sh" {
    try sweep("docs.toml", "docs/more.md", &.{ "--sh", "/opt/interp", "--bind", "section-sql=s", "demo-sql=d" }, 0);
}
