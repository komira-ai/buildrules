//! gate.zig on trees made from the fixtures of docblocks, run with the built docblocks:
//!
//! - code_without_fixture_fails: a family whose codes are a copy of an enum of docblocks with one code more fails, naming that code;
//! - one_byte_in_expected_turns_red: in a copy of a fixture of each verb, one byte of expect.json changed fails its run, naming the line;
//! - tool_with_bless_flag_fails: a tool whose help names --bless-expected fails, as do a help that names no flag, a tool that does not
//!   run, a README program not given and a README that cannot be read;
//! - every_language_row_has_pass_syntax_run_fixtures: the fixtures of docblocks have the three of each language of its table, and a tree
//!   that lacks one, or holds a language the table does not have, fails;
//! - a manifest fixture's cli.txt is the --cli-reference of its run: the fixture with none is refused as its expect.json says, one with
//!   cli.txt is not, and cli.txt added to the first changes its report;
//! - each other fault of a fixture (no expect.json, one that is not a report or names another family's code, a bind.txt, cli.txt or
//!   expect.json that cannot be read, a docblocks that exits 2, is killed, writes no report or does not start), and every allocation
//!   failing.
//!
//! The programs are the environment variables DOCBLOCKS, FIXTURE_RUNNER and FAKE_TOOL of the test action (testdata/fake_tool.zig says
//! what the fake does), and the fixtures of docblocks are `fixtures/` of its writable directory BUILDRULES_TEST_WORK (`exec_tools` and
//! `data` in the BUCK file): how the build rule hands a test its inputs, not settings of the gate, which reads no environment variable.

const std = @import("std");
const gate = @import("gate.zig");
const plan = @import("plan.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn env(a: Allocator, name: []const u8) ![]const u8 {
    return std.process.getEnvVarOwned(a, name);
}

/// The fixtures of docblocks, by an absolute path.
fn fixtures(a: Allocator) ![]const u8 {
    const work = try std.fs.cwd().realpathAlloc(a, try env(a, "BUILDRULES_TEST_WORK"));
    return std.fs.path.join(a, &.{ work, "fixtures" });
}

/// Copies the directory `from` (an absolute path) to `to` under `dir`, file by file.
fn copyTree(a: Allocator, from: []const u8, dir: std.fs.Dir, to: []const u8) !void {
    var src = try std.fs.openDirAbsolute(from, .{ .iterate = true });
    defer src.close();
    try dir.makePath(to);
    var dst = try dir.openDir(to, .{});
    defer dst.close();
    var walker = try src.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| switch (e.kind) {
        .directory => try dst.makePath(e.path),
        else => try src.copyFile(e.path, dst, e.path, .{}),
    };
}

/// A tree of fixtures made in a temporary directory, and the gate run on it.
const Tree = struct {
    tmp: std.testing.TmpDir,
    a: Allocator,
    root: []const u8,
    runs: usize = 0,

    fn init(a: Allocator) !Tree {
        var tmp = std.testing.tmpDir(.{});
        try tmp.dir.makePath("tree/langs");
        return .{ .tmp = tmp, .a = a, .root = try tmp.dir.realpathAlloc(a, "tree") };
    }

    /// Copies the fixture `rel` of docblocks to the same place in the tree.
    fn copy(tr: *Tree, rel: []const u8) !void {
        try copyTree(tr.a, try std.fs.path.join(tr.a, &.{ try fixtures(tr.a), rel }), tr.tmp.dir, try std.fs.path.join(tr.a, &.{ "tree", rel }));
    }

    fn write(tr: *Tree, rel: []const u8, data: []const u8) !void {
        const p = try std.fs.path.join(tr.a, &.{ "tree", rel });
        try tr.tmp.dir.makePath(std.fs.path.dirname(p).?);
        try tr.tmp.dir.writeFile(.{ .sub_path = p, .data = data });
    }

    fn read(tr: *Tree, rel: []const u8) ![]u8 {
        return tr.tmp.dir.readFileAlloc(tr.a, try std.fs.path.join(tr.a, &.{ "tree", rel }), 1 << 20);
    }

    /// A new empty work directory, by an absolute path.
    fn work(tr: *Tree) ![]const u8 {
        tr.runs += 1;
        const name = try std.fmt.allocPrint(tr.a, "work{d}", .{tr.runs});
        try tr.tmp.dir.makeDir(name);
        return tr.tmp.dir.realpathAlloc(tr.a, name);
    }

    fn input(tr: *Tree, families: []const plan.Family) !gate.Input {
        return .{
            .fixtures = tr.root,
            .families = families,
            .languages = &.{},
            .docblocks = try env(tr.a, "DOCBLOCKS"),
            .runner = try env(tr.a, "FIXTURE_RUNNER"),
            .work = try tr.work(),
            .tools = &.{},
            .readme = no_tools,
        };
    }

    /// The faults of `in`, a line each.
    fn faults(tr: *Tree, in: gate.Input) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (try gate.check(tr.a, in)) |f| try out.print(tr.a, "{s}\n", .{f});
        return out.items;
    }
};

/// Runs `in` with every allocation of the check failing in turn, each in a new work directory: each run must give error.OutOfMemory,
/// and the first that allocates all it asks for the faults `want`.
fn sweep(tr: *Tree, in: gate.Input, want: []const u8) !void {
    var n: usize = 0;
    var each_in = in;
    while (true) : (n += 1) {
        var each = std.heap.ArenaAllocator.init(t.allocator);
        defer each.deinit();
        each_in.work = try tr.work();
        var failing = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = n });
        if (gate.check(failing.allocator(), each_in)) |faults| {
            var out: std.ArrayList(u8) = .empty;
            for (faults) |f| try out.print(tr.a, "{s}\n", .{f});
            try t.expectEqualStrings(want, out.items);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

/// A README whose table names no program.
const no_tools = "| tool | what it does | where it lives |\n|---|---|---|\n";

fn family(name: []const u8, root: []const u8, verb: plan.Verb, key: plan.Key, codes: []const []const u8) plan.Family {
    return .{ .name = name, .root = root, .verb = verb, .key = key, .codes = codes };
}

test "code_without_fixture_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tr = try Tree.init(arena.allocator());
    defer tr.tmp.cleanup();
    try tr.copy("manifest/refused/page-h1");
    // A copy of the manifest codes of docblocks, cut to the one this tree has a fixture of, and then with a code more.
    const Copy = enum { @"page-h1" };
    const More = enum { @"page-h1", @"page-gone" };
    const copy = [_]plan.Family{family("manifest", "manifest/refused", .manifest, .code, &comptime plan.names(Copy))};
    try t.expectEqualStrings("", try tr.faults(try tr.input(&copy)));
    const more = [_]plan.Family{family("manifest", "manifest/refused", .manifest, .code, &comptime plan.names(More))};
    const want = "manifest page-gone: no fixture under manifest/refused/ whose expect.json names it\n";
    try t.expectEqualStrings(want, try tr.faults(try tr.input(&more)));
    try sweep(&tr, try tr.input(&more), want);
}

test "one_byte_in_expected_turns_red" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tr = try Tree.init(a);
    defer tr.tmp.cleanup();
    // A fixture of each verb: manifest, links, and run with a refusal of the fence reader and with a row of a class.
    const fixtures_of = [_][]const u8{ "manifest/refused/page-h1", "links/dead_anchor", "fence/fence-unclosed", "classes/ran" };
    for (fixtures_of) |f| try tr.copy(f);
    const families = [_]plan.Family{
        family("manifest", "manifest/refused", .manifest, .code, &.{"page-h1"}),
        family("links", "links", .links, .code, &.{"anchor-dead"}),
        family("fence", "fence", .run, .code, &.{"fence-unclosed"}),
        family("run class", "classes", .run, .class, &.{"ran"}),
    };
    try t.expectEqualStrings("", try tr.faults(try tr.input(&families)));
    for (fixtures_of) |f| {
        const rel = try std.fs.path.join(a, &.{ f, "expect.json" });
        const good = try tr.read(rel);
        // The first digit of the first line number, one more (9 is 0): the same report but for one byte.
        const at = std.mem.indexOf(u8, good, "\"line\":").? + "\"line\":".len;
        const bad = try a.dupe(u8, good);
        bad[at] = if (good[at] == '9') '0' else good[at] + 1;
        try tr.write(rel, bad);
        const line = std.mem.trimRight(u8, good, "\n");
        const want = try std.fmt.allocPrint(a, "{s}: the report of docblocks differs from expect.json from line 1: expect.json has `{s}`, the report `{s}`\n", .{ f, std.mem.trimRight(u8, bad, "\n"), line });
        try t.expectEqualStrings(want, try tr.faults(try tr.input(&families)));
        // Every allocation failing, once, on the fixture of manifest changed.
        if (std.mem.eql(u8, f, fixtures_of[0])) try sweep(&tr, try tr.input(families[0..1]), want);
        try tr.write(rel, good);
    }
    try t.expectEqualStrings("", try tr.faults(try tr.input(&families)));
}

test "tool_with_bless_flag_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tr = try Tree.init(a);
    defer tr.tmp.cleanup();
    var in = try tr.input(&.{});
    in.tools = &.{
        .{ .name = "docblocks", .program = try env(a, "DOCBLOCKS") },
        .{ .name = "fake", .program = try env(a, "FAKE_TOOL") },
        .{ .name = "gone", .program = try std.fs.path.join(a, &.{ tr.root, "no-such-tool" }) },
        .{ .name = "runner", .program = try env(a, "FIXTURE_RUNNER") },
    };
    in.readme = no_tools ++ "| docblocks | Now. | `tools/docs/docblocks/` |\n| fake | Now. | `tools/docs/fake/` (not in a release yet) |\n" ++
        "| absent-tool | Now. | `tools/docs/absent-tool/` |\n| planned | Later. | `tools/docs/planned/` (not added yet) |\n";
    const want =
        \\tool absent-tool: tools/docs/README.md names it, and it is not given (--tool absent-tool=PROGRAM)
        \\tool fake: the flag --bless-expected holds `bless`: no docs tool has an update or bless flag, an expected file is written by hand
        \\tool gone: did not run to its end: FileNotFound
        \\tool runner: its --help names no flag, so none can be checked
        \\
    ;
    try t.expectEqualStrings(want, try tr.faults(in));
    try sweep(&tr, in, want);
    var docblocks_only = try tr.input(&.{});
    docblocks_only.tools = in.tools[0..1];
    docblocks_only.readme = "# No table\n";
    try t.expectEqualStrings("tools/docs/README.md: no table\n", try tr.faults(docblocks_only));
    try sweep(&tr, docblocks_only, "tools/docs/README.md: no table\n");
}

test "every_language_row_has_pass_syntax_run_fixtures" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tr = try Tree.init(a);
    defer tr.tmp.cleanup();
    // The fixtures of docblocks have the three of each language of its table.
    var real = try tr.input(&.{});
    real.fixtures = try fixtures(a);
    real.languages = plan.languages;
    try t.expectEqualStrings("", try tr.faults(real));
    // A tree whose python lacks the expect.txt of run_error, with no zig at all, and with a language the table does not have.
    for ([_][]const u8{ "pass", "syntax_error" }) |case| {
        for (plan.case_files) |file| try tr.write(try std.fs.path.join(a, &.{ "langs/python", case, file }), "x\n");
    }
    try tr.write("langs/python/run_error/page.md", "x\n");
    try tr.write("langs/cobol/pass/page.md", "x\n");
    try tr.write("langs/docs.toml", "x\n");
    var lacking = try tr.input(&.{});
    lacking.languages = &.{ "python", "zig" };
    const want =
        \\langs/cobol: no language of the runner table
        \\language python: no run_error fixture: langs/python/run_error/expect.txt is not there
        \\language zig: no pass fixture: langs/zig/pass/expect.txt is not there
        \\language zig: no pass fixture: langs/zig/pass/page.md is not there
        \\language zig: no run_error fixture: langs/zig/run_error/expect.txt is not there
        \\language zig: no run_error fixture: langs/zig/run_error/page.md is not there
        \\language zig: no syntax_error fixture: langs/zig/syntax_error/expect.txt is not there
        \\language zig: no syntax_error fixture: langs/zig/syntax_error/page.md is not there
        \\
    ;
    try t.expectEqualStrings(want, try tr.faults(lacking));
    try sweep(&tr, lacking, want);
    try tr.tmp.dir.deleteTree("tree/langs");
    try t.expectEqualStrings("langs: cannot open the directory: FileNotFound\n", try tr.faults(try tr.input(&.{})));
    try sweep(&tr, try tr.input(&.{}), "langs: cannot open the directory: FileNotFound\n");
}

test "each other fault of a fixture, with a docblocks that ends badly" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tr = try Tree.init(a);
    defer tr.tmp.cleanup();
    const one = "{\"refusals\":[{\"code\":\"a\"}]}\n";
    try tr.write("fam/README.md", "A file directly under the root is no fixture.\n");
    try tr.write("fam/noexpect/docs.toml", "x\n");
    try tr.write("fam/notjson/expect.json", "nope\n");
    try tr.write("fam/other/expect.json", "{\"refusals\":[{\"code\":\"b-of-another\"}]}\n");
    try tr.write("fam/other/fake.txt", "silent\n");
    try tr.write("fam/signal/expect.json", one);
    try tr.write("fam/signal/fake.txt", "signal\n");
    try tr.write("fam/exit2/expect.json", one);
    try tr.write("fam/exit2/fake.txt", "exit 2\n");
    try tr.write("fam/bind/expect.json", one);
    try tr.tmp.dir.symLink("no-such-file", "tree/fam/bind/bind.txt", .{});
    try tr.write("fam/cli/expect.json", one);
    try tr.tmp.dir.symLink("no-such-file", "tree/fam/cli/cli.txt", .{});
    try tr.tmp.dir.makePath("tree/fam/dangling");
    try tr.tmp.dir.symLink("no-such-file", "tree/fam/dangling/expect.json", .{});
    const families = [_]plan.Family{
        family("fam", "fam", .manifest, .code, &.{"a"}),
        family("gone", "gone", .manifest, .code, &.{"g"}),
    };
    var in = try tr.input(&families);
    in.docblocks = try env(a, "FAKE_TOOL");
    const want =
        \\fam/bind/bind.txt: cannot read: FileNotFound
        \\fam/cli/cli.txt: cannot read: FileNotFound
        \\fam/dangling/expect.json: cannot read: FileNotFound
        \\fam/exit2: docblocks exited 2: fake: exit 2, report <work>/1.json
        \\fam/noexpect: no expect.json, the report the fixture gives, written by hand
        \\fam/notjson/expect.json: not a report of docblocks: not JSON: SyntaxError
        \\fam/other/expect.json: names b-of-another, which is no fam code of docblocks
        \\fam/other: the report of docblocks: cannot read: FileNotFound
        \\fam/signal: docblocks was ended by a signal
        \\gone g: no fixture under gone/ whose expect.json names it
        \\gone: cannot open the directory: FileNotFound
        \\
    ;
    try t.expectEqualStrings(want, try tr.faults(in));
    try sweep(&tr, in, want);
    // A docblocks that does not start.
    var absent = try tr.input(families[0..1]);
    absent.docblocks = try std.fs.path.join(a, &.{ tr.root, "no-such-docblocks" });
    const got = try tr.faults(absent);
    try t.expect(std.mem.indexOf(u8, got, "fam/exit2: docblocks did not run to its end: FileNotFound\n") != null);
    try sweep(&tr, absent, got);
}

test "a manifest fixture's cli.txt is the --cli-reference of its run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tr = try Tree.init(a);
    defer tr.tmp.cleanup();
    // cli-reference-missing has no cli.txt, so it is refused with that code; mcp-instructions-long names a cli too and has a cli.txt, so
    // its report holds its own refusal alone.
    try tr.copy("manifest/refused/cli-reference-missing");
    try tr.copy("manifest/refused/mcp-instructions-long");
    const families = [_]plan.Family{family("manifest", "manifest/refused", .manifest, .code, &.{ "cli-reference-missing", "mcp-instructions-long" })};
    try t.expectEqualStrings("", try tr.faults(try tr.input(&families)));
    // With the cli.txt it lacks, its report has no refusal, which its expect.json does not say.
    try tr.write("manifest/refused/cli-reference-missing/cli.txt", "demo-cli\n");
    const expect = std.mem.trimRight(u8, try tr.read("manifest/refused/cli-reference-missing/expect.json"), "\n");
    const got = try tr.faults(try tr.input(&families));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "manifest/refused/cli-reference-missing: the report of docblocks differs from expect.json from " ++
        "line 1: expect.json has `{s}`, the report `{{\"refusals\":[]}}`\n", .{expect}), got);
    try sweep(&tr, try tr.input(&families), got);
}

test "check fails cleanly on every allocation that fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tr = try Tree.init(a);
    defer tr.tmp.cleanup();
    try tr.copy("manifest/refused/binding-unused");
    try tr.write("langs/python/pass/page.md", "x\n");
    const families = [_]plan.Family{family("manifest", "manifest/refused", .manifest, .code, &.{ "binding-unused", "page-gone" })};
    var in = try tr.input(&families);
    in.languages = &.{"python"};
    in.tools = &.{.{ .name = "docblocks", .program = try env(a, "DOCBLOCKS") }};
    in.readme = no_tools ++ "| docblocks | Now. | `tools/docs/docblocks/` |\n";
    var n: usize = 0;
    while (true) : (n += 1) {
        var each = std.heap.ArenaAllocator.init(t.allocator);
        defer each.deinit();
        in.work = try tr.work();
        var failing = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = n });
        if (gate.check(failing.allocator(), in)) |faults| {
            // The code no fixture names, and the five files python lacks.
            try t.expectEqual(@as(usize, 6), faults.len);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}
