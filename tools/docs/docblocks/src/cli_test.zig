//! cli.zig: the verbs, the flag grammar and its refusals, the report a verb writes, the marker of manifest, and an allocation that fails
//! on every path.

const std = @import("std");
const cli = @import("cli.zig");
const report = @import("report.zig");
const manifest = @import("manifest.zig");
const runner = @import("run.zig");
const sandbox = @import("sandbox.zig");
const t = std.testing;

/// What `run` is given of the machine in these tests: a working directory's path, and a spawn that starts nothing. It keeps the last
/// spec it was given and answers with `result`.
const Host = struct {
    cwd: []const u8 = "/nowhere",
    result: sandbox.Result = .{ .class = .ran, .exit = 0 },
    argv: []const []const u8 = &.{},
    dir: []const u8 = "",
    path: []const u8 = "",
    timeout_secs: u32 = 0,
    spawns: usize = 0,

    pub fn spawn(h: *Host, alloc: std.mem.Allocator, spec: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
        h.argv = try alloc.dupe([]const u8, spec.argv);
        h.dir = spec.dir;
        h.path = spec.path;
        h.timeout_secs = spec.timeout_secs;
        h.spawns += 1;
        return h.result;
    }

    fn spawnOf(ctx: ?*anyopaque, alloc: std.mem.Allocator, spec: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
        const h: *Host = @ptrCast(@alignCast(ctx.?));
        return h.spawn(alloc, spec);
    }

    pub fn spawner(h: *Host) runner.Spawner {
        return .{ .ctx = h, .spawn = spawnOf };
    }

    /// The host `cli.run` is given: this one's cwd and spawn.
    fn of(h: *Host) cli.Host {
        return .{ .cwd = h.cwd, .spawner = h.spawner() };
    }
};

const usage_text = "usage: docblocks manifest --docs FILE --report FILE [--page FILE...] [--bind NAME=KIND...] [--cli-reference NAME]\n" ++
    "       docblocks run --docs FILE --page FILE --work DIR --report FILE [--runner LANG=PROGRAM...] [--sh PROGRAM] [--python PROGRAM]\n" ++
    "                     [--rustc PROGRAM] [--node PROGRAM --tsc FILE] [--zig PROGRAM] [--mojo PROGRAM] [--tool NAME=PROGRAM...]\n" ++
    "                     [--bind NAME=PROGRAM...]\n" ++
    "       docblocks examples --docs FILE --report FILE [--file FILE...] [--listed FILE...]\n" ++
    "       docblocks digest --out FILE --src FILE...\n" ++
    "       docblocks links --docs FILE --report FILE [--page FILE...] [--example-root DIR...]\n" ++
    "       docblocks selftest-refuse --report FILE\n" ++
    "       docblocks selftest-pass --report FILE\n";

const selftest_report = "{\"refusals\":[{\"file\":\"tools/docs/docblocks/selftest.md\",\"line\":1,\"code\":\"selftest\"," ++
    "\"message\":\"the refusal selftest-refuse writes\"}]}\n";
const selftest_line = "tools/docs/docblocks/selftest.md:1:selftest: the refusal selftest-refuse writes\n";

const prog: []const []const u8 = &.{"docblocks"};
const selftest: []const []const u8 = &.{"selftest-refuse"};

/// `docblocks <args>` in `dir`; the outcome's bytes live in `arena`.
fn run(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, args: []const []const u8) !cli.Outcome {
    const a = arena.allocator();
    const argv = try std.mem.concat(a, []const u8, &.{ prog, args });
    var host: Host = .{};
    return cli.run(a, dir, argv, host.of());
}

fn read(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, path: []const u8) ![]u8 {
    return dir.readFileAlloc(arena.allocator(), path, 1 << 16);
}

fn absent(dir: std.fs.Dir, path: []const u8) !void {
    try t.expectError(error.FileNotFound, dir.access(path, .{}));
}

/// `args` refused with exit 2, the reason `why` and the usage after it, and no report written.
fn refused(args: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try run(&arena, tmp.dir, args);
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings(try std.mem.concat(arena.allocator(), u8, &.{ "docblocks: ", why, "\n", usage_text }), got.stdout);
    try absent(tmp.dir, "r.json");
}

test "flags_unknown_refused_exit_2" {
    // An unknown flag is refused, not skipped: with it ignored, this run would write the report and exit 1.
    try refused(&.{ "selftest-refuse", "--report", "r.json", "--bogus", "x" }, "unknown flag --bogus");
    try refused(&.{ "selftest-refuse", "--bogus=x", "--report=r.json" }, "unknown flag --bogus");
    // A name without the two dashes is no flag of the verb either.
    try refused(&.{ "selftest-refuse", "report", "r.json" }, "unknown flag report");
}

test "flags: a missing value, a flag given twice, a required flag left out or empty" {
    try refused(&.{ "selftest-refuse", "--report" }, "--report needs a value");
    try refused(&.{ "selftest-refuse", "--report", "r.json", "--report", "s.json" }, "--report given twice");
    try refused(&.{"selftest-refuse"}, "--report is required");
    try refused(&.{ "selftest-refuse", "--report=" }, "--report is required");
}

test "verbs: none, and an unknown one" {
    try refused(&.{}, "no verb");
    try refused(&.{"publish"}, "unknown verb publish");
    // Unknown verbs as long as `links` and `run`: the names are compared byte by byte, not by length.
    try refused(&.{"lints"}, "unknown verb lints");
    try refused(&.{"ran"}, "unknown verb ran");
}

test "selftest-refuse writes the exact report bytes and exits 1, with either flag spelling" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const []const u8{ &.{ "--report", "r.json" }, &.{"--report=r.json"} }) |flag| {
        tmp.dir.deleteFile("r.json") catch {};
        const got = try run(&arena, tmp.dir, try std.mem.concat(arena.allocator(), []const u8, &.{ selftest, flag }));
        try t.expectEqual(@as(u8, 1), got.code);
        try t.expectEqualStrings(selftest_line, got.stdout);
        try t.expectEqualStrings(selftest_report, try read(&arena, tmp.dir, "r.json"));
    }
}

test "selftest_pass_writes_an_empty_report_and_exits_0" {
    // The defect: a verb that exits 0 without writing the report a rule declared as its output, or writes a report with a refusal in it.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const []const u8{ &.{ "selftest-pass", "--report", "p.json" }, &.{ "selftest-pass", "--report=p.json" } }) |args| {
        tmp.dir.deleteFile("p.json") catch {};
        const got = try run(&arena, tmp.dir, args);
        try t.expectEqual(@as(u8, 0), got.code);
        try t.expectEqualStrings("", got.stdout);
        try t.expectEqualStrings("{\"refusals\":[]}\n", try read(&arena, tmp.dir, "p.json"));
    }
}

test "selftest-pass: the flag grammar's refusals, and an unwritable report is exit 2" {
    try refused(&.{"selftest-pass"}, "--report is required");
    try refused(&.{ "selftest-pass", "--report", "r.json", "--bogus", "x" }, "unknown flag --bogus");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try run(&arena, tmp.dir, &.{ "selftest-pass", "--report", "missing/p.json" });
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("docblocks: cannot write missing/p.json: FileNotFound\n", got.stdout);
}

test "writeReport: no refusal is exit 0 and an empty report; an absolute path, text that is not UTF-8 or an unwritable file is exit 2 and no report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();

    var none = [_]report.Refusal{};
    const empty = try cli.writeReport(a, tmp.dir, "r.json", &none, null);
    try t.expectEqual(@as(u8, 0), empty.code);
    try t.expectEqualStrings("", empty.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try read(&arena, tmp.dir, "r.json"));

    var abs = [_]report.Refusal{.{ .file = "/abs/repo/docs/a.md", .line = 1, .code = "c", .message = "m" }};
    const leaked = try cli.writeReport(a, tmp.dir, "abs.json", &abs, null);
    try t.expectEqual(@as(u8, 2), leaked.code);
    try t.expectEqualStrings("docblocks: a refusal names its file by an absolute path; a report names files relative to the repository\n", leaked.stdout);
    try absent(tmp.dir, "abs.json");

    var bad = [_]report.Refusal{.{ .file = "docs/a.md", .line = 1, .code = "c", .message = "\xff" }};
    const not_utf8 = try cli.writeReport(a, tmp.dir, "bad.json", &bad, null);
    try t.expectEqual(@as(u8, 2), not_utf8.code);
    try t.expectEqualStrings("docblocks: a refusal holds text that is not UTF-8; a report is JSON, which is UTF-8\n", not_utf8.stdout);
    try absent(tmp.dir, "bad.json");

    var one = [_]report.Refusal{cli.selftest_refusal};
    const unwritable = try cli.writeReport(a, tmp.dir, "missing/r.json", &one, null);
    try t.expectEqual(@as(u8, 2), unwritable.code);
    try t.expectEqualStrings("docblocks: cannot write missing/r.json: FileNotFound\n", unwritable.stdout);
}

/// Runs `args` with the n-th allocation failing, for every n until the run succeeds: each failure is returned as
/// `error.OutOfMemory`, never a crash or a different outcome.
fn everyAllocationFails(args: []const []const u8) !void {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const argv = try std.mem.concat(arena.allocator(), []const u8, &.{ prog, args });
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        var host: Host = .{};
        if (cli.run(failing.allocator(), tmp.dir, argv, host.of())) |_| {
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    try everyAllocationFails(&.{});
    try everyAllocationFails(&.{"links"});
    try everyAllocationFails(&.{"publish"});
    try everyAllocationFails(&.{"run"});
    try everyAllocationFails(&.{"manifest"});
    try everyAllocationFails(&.{ "manifest", "--docs", "missing.toml", "--report", "r.json" });
    try everyAllocationFails(&.{ "manifest", "--docs=d", "--report", "r.json", "--page", "a.md", "a.md" });
    try everyAllocationFails(&.{ "manifest", "--docs", "d", "--report", "r.json", "--bind", "a=b", "a=c" });
    try everyAllocationFails(&.{ "manifest", "--docs", "d", "--report", "r.json", "--bind", "a=x", "--bind=a=y" });
    try everyAllocationFails(&.{ "manifest", "--docs", "/d", "--report", "r.json" });
    try everyAllocationFails(&.{ "manifest", "--docs", "d", "--report", "r.json", "--bind", "a" });
    try everyAllocationFails(&.{ "manifest", "--docs", "d", "--report", "r.json", "--page", "/a.md" });
    try everyAllocationFails(&.{ "manifest", "--docs", "d", "--docs", "e" });
    try everyAllocationFails(&.{ "manifest", "--docs", "d", "e" });
    try everyAllocationFails(&.{ "manifest", "--docs" });
    try everyAllocationFails(&.{ "manifest", "--report", "r.json" });
    try everyAllocationFails(&.{ "manifest", "--docs", "d", "--other", "x" });
    try everyAllocationFails(&.{ "manifest", "d" });
    try everyAllocationFails(&.{ "selftest-refuse", "--report", "r.json" });
    try everyAllocationFails(&.{ "selftest-refuse", "--report" });
    try everyAllocationFails(&.{ "selftest-refuse", "--bogus", "x" });
    try everyAllocationFails(&.{ "selftest-refuse", "--report", "r.json", "--report", "s.json" });
    try everyAllocationFails(&.{"selftest-refuse"});
    try everyAllocationFails(&.{ "selftest-refuse", "--report", "missing/r.json" });
    try everyAllocationFails(&.{ "selftest-pass", "--report", "p.json" });
    try everyAllocationFails(&.{"selftest-pass"});
}

test "manifest: the flags and their refusals" {
    try refused(&.{"manifest"}, "--docs is required");
    try refused(&.{ "manifest", "--docs", "docs.toml" }, "--report is required");
    try refused(&.{ "manifest", "docs.toml" }, "unknown flag docs.toml");
    try refused(&.{ "manifest", "--docs" }, "--docs needs a value");
    try refused(&.{ "manifest", "--docs", "a", "b", "--report", "r.json" }, "--docs takes one value, not empty");
    try refused(&.{ "manifest", "--docs=", "--report", "r.json" }, "--docs takes one value, not empty");
    try refused(&.{ "manifest", "--docs", "a", "--docs", "b", "--report", "r.json" }, "--docs given twice");
    try refused(&.{ "manifest", "--report", "r.json", "--report=r.json", "--docs", "a" }, "--report given twice");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--page", "docs/a.md", "/abs.md" }, "--page /abs.md is not a relative path of the tree");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--page=" }, "--page  is not a relative path of the tree");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--page", "a.md", "--page", "b.md", "a.md" }, "--page a.md given twice");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--bind", "x" }, "--bind x is not NAME=KIND");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--bind", "=k" }, "--bind =k is not NAME=KIND");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--bind", "n=" }, "--bind n= is not NAME=KIND");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--bind", "a=x", "--bind=a=y" }, "--bind a given twice");
    try refused(&.{ "manifest", "--docs", "/a.toml", "--report", "r.json" }, "--docs /a.toml is not a relative path of the tree");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--pages", "a.md" }, "unknown flag --pages");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--cli-reference" }, "--cli-reference needs a value");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--cli-reference=" }, "--cli-reference takes one value, not empty");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--cli-reference", "x", "y" }, "--cli-reference takes one value, not empty");
    try refused(&.{ "manifest", "--docs", "a", "--report", "r.json", "--cli-reference", "x", "--cli-reference=x" }, "--cli-reference given twice");
}

test "manifest --cli-reference: the program docs.toml's `api.cli` names, given to the check and to its digest" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try cleanRepo();
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = clean_toml ++ "\n[api]\ncli = \"demo-cli\"\n" });
    // docs.toml names `api.cli` and the build writes no command reference: refused, exit 1, no marker.
    const none = try run(&arena, tmp.dir, manifest_args);
    try t.expectEqual(@as(u8, 1), none.code);
    try t.expectEqualStrings("docs.toml:20:cli-reference-missing: `api.cli` names `demo-cli`, and the build writes no command reference of it " ++
        "(`--cli-reference demo-cli`; docs_site's `cli`)\n", none.stdout);
    try absent(tmp.dir, "r.json.sha256");
    // Given its name, clean: the marker is the digest of the inputs with the command reference's program among them.
    const args: []const []const u8 = &.{ "manifest", "--docs", "docs.toml", "--report", "r.json", "--page", "docs/more.md", "docs/index.md", "--bind", "demo-cli=command", "--cli-reference", "demo-cli" };
    const clean = try run(&arena, tmp.dir, args);
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    const input: manifest.Input = .{
        .docs = "docs.toml",
        .pages = &.{ "docs/index.md", "docs/more.md" },
        .binds = &.{.{ .name = "demo-cli", .kind = "command" }},
        .cli_reference = "demo-cli",
    };
    const want = switch (try manifest.run(a, tmp.dir, input)) {
        .checked => |c| c.digest,
        .unreadable => return error.Unreadable,
    };
    const hex = std.fmt.bytesToHex(want, .lower);
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ &hex, "\n" }), try read(&arena, tmp.dir, "r.json.sha256"));
}

const clean_toml =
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
    \\pages = ["docs/index.md", "docs/more.md"]
    \\
    \\[[binding]]
    \\name = "demo-cli"
    \\kind = "command"
    \\
;

/// A temporary directory holding a clean repository: docs.toml and its two pages.
fn cleanRepo() !std.testing.TmpDir {
    var tmp = t.tmpDir(.{});
    errdefer tmp.cleanup();
    try tmp.dir.makePath("docs");
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = clean_toml });
    try tmp.dir.writeFile(.{ .sub_path = "docs/index.md", .data = "# Demo\n" });
    try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "# More\n" });
    return tmp;
}

const manifest_args: []const []const u8 = &.{ "manifest", "--docs", "docs.toml", "--report", "r.json", "--page", "docs/more.md", "docs/index.md", "--bind", "demo-cli=command" };

test "marker_only_when_clean: the marker holds the digest of the inputs after a clean run, and is gone after a refused one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try cleanRepo();
    defer tmp.cleanup();
    const clean = try run(&arena, tmp.dir, manifest_args);
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try read(&arena, tmp.dir, "r.json"));
    // The digest of the same inputs, the pages in either order (the flags sort them).
    const want = switch (try manifest.run(a, tmp.dir, .{
        .docs = "docs.toml",
        .pages = &.{ "docs/index.md", "docs/more.md" },
        .binds = &.{.{ .name = "demo-cli", .kind = "command" }},
    })) {
        .checked => |c| c.digest,
        .unreadable => return error.Unreadable,
    };
    const hex = std.fmt.bytesToHex(want, .lower);
    const marker = try std.mem.concat(a, u8, &.{ &hex, "\n" });
    try t.expectEqualStrings(marker, try read(&arena, tmp.dir, "r.json.sha256"));

    try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "More, with no H1.\n" });
    const refused_run = try run(&arena, tmp.dir, manifest_args);
    try t.expectEqual(@as(u8, 1), refused_run.code);
    try t.expectEqualStrings("docs/more.md:1:page-h1: line 1 is not an H1 (`# ` and the title); a page starts with its one H1\n", refused_run.stdout);
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"docs/more.md\",\"line\":1,\"code\":\"page-h1\",\"message\":\"line 1 is not an H1 " ++
        "(`# ` and the title); a page starts with its one H1\"}]}\n", try read(&arena, tmp.dir, "r.json"));
    try absent(tmp.dir, "r.json.sha256");

    // Refused again with no marker there to remove, then clean again: the marker is back, with the same digest.
    try t.expectEqual(@as(u8, 1), (try run(&arena, tmp.dir, manifest_args)).code);
    try absent(tmp.dir, "r.json.sha256");
    try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "# More\n" });
    try t.expectEqual(@as(u8, 0), (try run(&arena, tmp.dir, manifest_args)).code);
    try t.expectEqualStrings(marker, try read(&arena, tmp.dir, "r.json.sha256"));
}

test "manifest: a file that cannot be read, a marker that cannot be written or removed, a report that cannot be written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = try cleanRepo();
    defer tmp.cleanup();

    const no_docs = try run(&arena, tmp.dir, &.{ "manifest", "--docs", "missing.toml", "--report", "r.json" });
    try t.expectEqual(@as(u8, 2), no_docs.code);
    try t.expectEqualStrings("docblocks: cannot read --docs missing.toml: FileNotFound\n", no_docs.stdout);
    try absent(tmp.dir, "r.json");

    try tmp.dir.makeDir("r.json.sha256");
    const no_marker = try run(&arena, tmp.dir, manifest_args);
    try t.expectEqual(@as(u8, 2), no_marker.code);
    try t.expectEqualStrings("docblocks: cannot write r.json.sha256: IsDir\n", no_marker.stdout);

    try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "No H1.\n" });
    const no_removal = try run(&arena, tmp.dir, manifest_args);
    try t.expectEqual(@as(u8, 2), no_removal.code);
    try t.expectEqualStrings("docblocks: cannot remove r.json.sha256: IsDir\n", no_removal.stdout);

    const no_report = try run(&arena, tmp.dir, &.{ "manifest", "--docs", "docs.toml", "--report", "missing/r.json", "--page", "docs/index.md" });
    try t.expectEqual(@as(u8, 2), no_report.code);
    try t.expectEqualStrings("docblocks: cannot write missing/r.json: FileNotFound\n", no_report.stdout);
}

test "manifest: every allocation that fails is returned as OutOfMemory, clean and refused, with the marker writable and not" {
    var tmp = try cleanRepo();
    defer tmp.cleanup();
    // Round 0 is clean (exit 0), round 1 refused (exit 1); in rounds 2 (clean) and 3 (refused) the marker is a directory, which can be
    // neither written nor removed (exit 2).
    const codes = [_]u8{ 0, 1, 2, 2 };
    for (codes, 0..) |code, round| {
        switch (round) {
            1, 3 => try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "No H1.\n" }),
            2 => {
                try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "# More\n" });
                try tmp.dir.makeDir("r.json.sha256");
            },
            else => {},
        }
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            const argv = try std.mem.concat(arena.allocator(), []const u8, &.{ prog, manifest_args });
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            var host: Host = .{};
            if (cli.run(failing.allocator(), tmp.dir, argv, host.of())) |got| {
                try t.expectEqual(code, got.code);
                break;
            } else |e| {
                try t.expectEqual(error.OutOfMemory, e);
            }
        }
    }
}

const run_docs =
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
    \\pages = ["docs/index.md", "docs/more.md"]
    \\blocks = "run"
    \\
    \\[[section]]
    \\name = "More"
    \\pages = ["docs/text.md"]
    \\
    \\[code]
    \\timeout_secs = 5
    \\
;

const run_page = "# Demo\n\n```fixture\nout hi\n```\n\n```output\nhi\n```\n\n```text\nshown\n```\n";

const run_report = "{\"page\":\"docs/index.md\",\"counts\":{\"blocks\":2,\"failed\":0,\"ran\":1,\"hang\":0,\"output-too-big\":0,\"signal\":0," ++
    "\"oom\":0,\"refused\":0,\"ignored\":0,\"written\":0,\"shown\":1,\"checked\":0,\"skipped\":0,\"refusals\":0},\"rows\":[{\"line\":3,\"lang\":\"fixture\"," ++
    "\"class\":\"ran\",\"exit\":0},{\"line\":11,\"lang\":\"text\",\"class\":\"shown\"}],\"refusals\":[]}\n";

/// A tree for `run`: docs.toml, the page docs/index.md and the text-only page docs/text.md.
fn runTree(tmp: *std.testing.TmpDir, docs: []const u8) !void {
    try tmp.dir.makePath("docs");
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = docs });
    try tmp.dir.writeFile(.{ .sub_path = "docs/index.md", .data = run_page });
    try tmp.dir.writeFile(.{ .sub_path = "docs/text.md", .data = "# Text\n\n```text\nonly shown\n```\n" });
}

/// `docblocks run` in `tmp` with `host`, whose cwd is set to the tree's path.
fn runIn(arena: *std.heap.ArenaAllocator, tmp: *std.testing.TmpDir, host: *Host, args: []const []const u8) !cli.Outcome {
    const a = arena.allocator();
    host.cwd = try tmp.dir.realpathAlloc(a, ".");
    const argv = try std.mem.concat(a, []const u8, &.{ prog, &[_][]const u8{"run"}, args });
    return cli.run(a, tmp.dir, argv, host.of());
}

test "run: the page's blocks with the runner of --runner, the timeout of docs.toml, a work directory under the working directory, and the report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try runTree(&tmp, run_docs);
    var host: Host = .{ .result = .{ .class = .ran, .exit = 0, .stdout = "hi\n" } };
    const got = try runIn(&arena, &tmp, &host, &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "out/w", "--report", "r.json", "--runner", "fixture=tools/fx" });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings(run_report, try read(&arena, tmp.dir, "r.json"));
    const a = arena.allocator();
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "tools/fx" }), host.argv[0]);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "out/w/text/3.fixture" }), host.argv[1]);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "out/w/dirs/b3" }), host.dir);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "out/w/bin" }), host.path);
    try t.expectEqual(@as(u32, 5), host.timeout_secs);
}

test "run: a row that failed is printed and exits 1; an absolute --work and --runner are taken as they are; no timeout is 60" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try runTree(&tmp, run_docs[0 .. std.mem.indexOf(u8, run_docs, "[code]").?]);
    const work = try std.fs.path.join(arena.allocator(), &.{ try tmp.dir.realpathAlloc(arena.allocator(), "."), "abs" });
    var host: Host = .{ .result = .{ .class = .ran, .exit = 0, .stdout = "ho\n" } };
    const failed = try runIn(&arena, &tmp, &host, &.{ "--docs=docs.toml", "--page=docs/index.md", "--work", work, "--report=r.json", "--runner=fixture=/bin/fx" });
    try t.expectEqual(@as(u8, 1), failed.code);
    try t.expectEqualStrings("docs/index.md:3: output differs\ndocs/index.md:8: the first line that differs\n-hi\n+ho\n" ++
        "the whole output, 3 bytes:\nho\n", failed.stdout);
    try t.expectEqualStrings("/bin/fx", host.argv[0]);
    try t.expectEqual(@as(u32, 60), host.timeout_secs);
    try t.expectEqualStrings(try std.fs.path.join(arena.allocator(), &.{ work, "dirs/b3" }), host.dir);
}

test "run: a page of a section of blocks = \"run\" that runs no block is blocks-none; a page of no such section is not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try runTree(&tmp, run_docs);
    try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "# More\n\n```text\nx\n```\n" });
    var host: Host = .{};
    const none = try runIn(&arena, &tmp, &host, &.{ "--docs", "docs.toml", "--page", "docs/more.md", "--work", "w1", "--report", "r.json" });
    try t.expectEqual(@as(u8, 1), none.code);
    try t.expect(std.mem.startsWith(u8, none.stdout, "docs/more.md:1:blocks-none: the page is in a section of `blocks = \"run\"`"));
    const text = try runIn(&arena, &tmp, &host, &.{ "--docs", "docs.toml", "--page", "docs/text.md", "--work", "w2", "--report", "r.json" });
    try t.expectEqual(@as(u8, 0), text.code);
    try t.expectEqual(@as(usize, 0), host.spawns);
}

test "run: a docs.toml TOML refuses, or its schema does, is the report's refusals, and nothing runs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try runTree(&tmp, "schema = \n");
    var host: Host = .{};
    const args: []const []const u8 = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "w", "--report", "r.json", "--runner", "fixture=fx" };
    const syntax = try runIn(&arena, &tmp, &host, args);
    try t.expectEqual(@as(u8, 1), syntax.code);
    try t.expect(std.mem.startsWith(u8, syntax.stdout, "docs.toml:1:toml-syntax: "));
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = "schema = 2\n" });
    const decoded = try runIn(&arena, &tmp, &host, args);
    try t.expectEqual(@as(u8, 1), decoded.code);
    try t.expect(std.mem.indexOf(u8, decoded.stdout, "docs.toml:1:schema-version: ") != null);
    try t.expectEqual(@as(usize, 0), host.spawns);
    try t.expect(std.mem.startsWith(u8, try read(&arena, tmp.dir, "r.json"), "{\"page\":\"docs/index.md\",\"counts\":{\"blocks\":0,"));
}

test "run: exit 2 for a file it cannot read, a work directory it cannot make or that holds what it makes, a report it cannot write" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try runTree(&tmp, run_docs);
    try tmp.dir.writeFile(.{ .sub_path = "afile", .data = "" });
    try tmp.dir.makePath("used/bin");
    var host: Host = .{};
    const cases = [_]struct { args: []const []const u8, out: []const u8 }{
        .{ .args = &.{ "--docs", "missing.toml", "--page", "docs/index.md", "--work", "w", "--report", "r.json" }, .out = "docblocks: cannot read --docs missing.toml: FileNotFound\n" },
        .{ .args = &.{ "--docs", "docs.toml", "--page", "docs/none.md", "--work", "w", "--report", "r.json" }, .out = "docblocks: cannot read --page docs/none.md: FileNotFound\n" },
        .{ .args = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "afile/w", "--report", "r.json" }, .out = "docblocks: cannot make --work afile/w: " },
        .{ .args = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "used", "--report", "r.json", "--runner", "fixture=fx" }, .out = "docblocks: cannot make bin in the work directory: PathAlreadyExists\n" },
        .{ .args = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "w3", "--report", "missing/r.json" }, .out = "docblocks: cannot write missing/r.json: FileNotFound\n" },
    };
    for (cases) |c| {
        const got = try runIn(&arena, &tmp, &host, c.args);
        try t.expectEqual(@as(u8, 2), got.code);
        // The error of a path that holds a file is the file system's to name; the rest of each message is this tool's.
        if (std.mem.endsWith(u8, c.out, ": ")) try t.expect(std.mem.startsWith(u8, got.stdout, c.out)) else try t.expectEqualStrings(c.out, got.stdout);
    }
    try absent(tmp.dir, "r.json");
}

test "run: a report that would hold text that is not UTF-8 is not written, exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try runTree(&tmp, run_docs);
    // A runner's refusal is quoted in its row as the runner gave it: here bytes that are not UTF-8. (No file of the tree is named so:
    // a name that is not UTF-8 under the checkout stops buck2's file watcher.)
    var host: Host = .{ .result = .{ .class = .refused, .refused = "exec: \xff" } };
    const got = try runIn(&arena, &tmp, &host, &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "w", "--report", "r.json", "--runner", "fixture=fx" });
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("docblocks: the report cannot be written: InvalidUtf8\n", got.stdout);
    try absent(tmp.dir, "r.json");
}

test "run: the flags and their refusals" {
    const base: []const []const u8 = &.{ "run", "--docs", "d.toml", "--page", "p.md", "--work", "w", "--report", "r.json" };
    try refused(&.{ "run", "d.toml" }, "unknown flag d.toml");
    try refused(&.{ "run", "--docs" }, "--docs needs a value");
    try refused(&.{ "run", "--docs", "a", "b" }, "--docs takes one value, not empty");
    try refused(&.{ "run", "--docs=" }, "--docs takes one value, not empty");
    try refused(&.{ "run", "--docs", "a", "--docs", "b" }, "--docs given twice");
    try refused(&.{ "run", "--other", "x" }, "unknown flag --other");
    try refused(&.{ "run", "--docs", "d.toml", "--page", "p.md", "--work", "w" }, "--report is required");
    try refused(&.{ "run", "--docs", "/d.toml", "--page", "p.md", "--work", "w", "--report", "r.json" }, "--docs /d.toml is not a relative path of the tree");
    try refused(&.{ "run", "--docs", "d.toml", "--page", "/p.md", "--work", "w", "--report", "r.json" }, "--page /p.md is not a relative path of the tree");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const with = struct {
        fn f(al: std.mem.Allocator, b: []const []const u8, more: []const []const u8) ![]const []const u8 {
            return std.mem.concat(al, []const u8, &.{ b, more });
        }
    }.f;
    try refused(try with(a, base, &.{ "--runner", "=x" }), "--runner =x is not LANG=PROGRAM");
    try refused(try with(a, base, &.{ "--runner", "x=" }), "--runner x= is not LANG=PROGRAM");
    try refused(try with(a, base, &.{ "--runner", "x" }), "--runner x is not LANG=PROGRAM");
    try refused(try with(a, base, &.{ "--runner", "text=/bin/x" }), "--runner text=/bin/x: `text` is only shown");
    try refused(try with(a, base, &.{ "--runner", "a=x", "b=y", "--runner=a=z" }), "--runner a given twice");
    try refused(try with(a, base, &.{ "--runner", "mojo=/bin/m" }), "--runner mojo=/bin/m: `mojo` is run by --mojo");
    try refused(try with(a, base, &.{ "--mojo", "/bin/m", "--mojo=/bin/n" }), "--mojo given twice");
    try refused(try with(a, base, &.{"--mojo="}), "--mojo takes one value, not empty");
    try refused(try with(a, base, &.{ "--mojo", "a", "b" }), "--mojo takes one value, not empty");
}

test "run: --mojo runs a ```mojo block as its program with the compiler given, and what the compiler says names page lines" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const a = arena.allocator();
    try runTree(&tmp, run_docs);
    try tmp.dir.writeFile(.{ .sub_path = "docs/m.md", .data = "# M\n\n```mojo\nprint(x)\n```\n" });
    const work = try std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "."), "abs" });
    const err = try std.fmt.allocPrint(a, "{s}/text/b3.mojo:4:11: error: use of unknown declaration 'x'\n", .{work});
    var host: Host = .{ .result = .{ .class = .ran, .exit = 1, .stderr = err } };
    const got = try runIn(&arena, &tmp, &host, &.{ "--docs", "docs.toml", "--page", "docs/m.md", "--work", work, "--report", "r.json", "--mojo", "tools/mojo" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings("docs/m.md:3: exit 1, expected 0\nstderr:\ndocs/m.md:4:11: error: use of unknown declaration 'x'\n", got.stdout);
    const want = [_][]const u8{ try std.fs.path.join(a, &.{ host.cwd, "tools/mojo" }), "run", "-I", ".", try std.fs.path.join(a, &.{ work, "text/b3.mojo" }) };
    try t.expectEqual(want.len, host.argv.len);
    for (want, host.argv) |w, g| try t.expectEqualStrings(w, g);
    try t.expectEqualStrings("# Generated by docblocks from docs/m.md, the block at line 3. Do not edit: line n is page line n.\n" ++
        "\ndef main() raises:\n    print(x)\n", try read(&arena, tmp.dir, "abs/text/b3.mojo"));
}

test "run: --sh and --python bind the interpreter of their language, linked in lang/, and each --tool is linked in bin/" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try runTree(&tmp, run_docs);
    try tmp.dir.writeFile(.{ .sub_path = "docs/sh.md", .data = "# Sh\n\n```sh\necho hi\n```\n\n```sh no_run\nfalse\n```\n" });
    try tmp.dir.writeFile(.{ .sub_path = "docs/py.md", .data = "# Py\n\n```python\nprint(1)\n```\n" });
    var host: Host = .{};
    // The last spawn of the sh page is its no_run block: `sh -n`.
    const sh = try runIn(&arena, &tmp, &host, &.{ "--docs", "docs.toml", "--page", "docs/sh.md", "--work", "w1", "--report", "r.json", "--sh", "tools/interp", "--tool", "keycheck=tools/kc", "zz=/abs/zz" });
    try t.expectEqual(@as(u8, 0), sh.code);
    try t.expectEqual(@as(usize, 2), host.spawns);
    try t.expectEqual(@as(usize, 3), host.argv.len);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "w1/lang/sh" }), host.argv[0]);
    try t.expectEqualStrings("-n", host.argv[1]);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "w1/text/7.sh" }), host.argv[2]);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "tools/interp" }), try tmp.dir.readLink("w1/lang/sh", &buf));
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "tools/kc" }), try tmp.dir.readLink("w1/bin/keycheck", &buf));
    try t.expectEqualStrings("/abs/zz", try tmp.dir.readLink("w1/bin/zz", &buf));
    // python with its own interpreter, given as an absolute path, beside a bare --runner of a language runner whose flag is not given.
    const py = try runIn(&arena, &tmp, &host, &.{ "--docs", "docs.toml", "--page", "docs/py.md", "--work", "w2", "--report", "r.json", "--python=/abs/python3.12", "--runner", "sh=tools/mysh" });
    try t.expectEqual(@as(u8, 0), py.code);
    try t.expectEqual(@as(usize, 3), host.argv.len);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "w2/lang/python3" }), host.argv[0]);
    try t.expectEqualStrings("-I", host.argv[1]);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "w2/text/3.python" }), host.argv[2]);
    try t.expectEqualStrings("/abs/python3.12", try tmp.dir.readLink("w2/lang/python3", &buf));
    try t.expectError(error.FileNotFound, tmp.dir.access("w2/lang/sh", .{}));
    // Without --python, python is no language of the table: its fence is refused, and nothing runs.
    const none = try runIn(&arena, &tmp, &host, &.{ "--docs", "docs.toml", "--page", "docs/py.md", "--work", "w3", "--report", "r.json", "--sh", "tools/interp" });
    try t.expectEqual(@as(u8, 1), none.code);
    try t.expect(std.mem.startsWith(u8, none.stdout, "docs/py.md:3:fence-unknown-lang: "));
    try t.expectEqual(@as(usize, 3), host.spawns);
}

test "run: the flags of the language runners and the tools, and their refusals" {
    const base: []const []const u8 = &.{ "run", "--docs", "d.toml", "--page", "p.md", "--work", "w", "--report", "r.json" };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const with = struct {
        fn f(al: std.mem.Allocator, b: []const []const u8, more: []const []const u8) ![]const []const u8 {
            return std.mem.concat(al, []const u8, &.{ b, more });
        }
    }.f;
    try refused(try with(a, base, &.{ "--sh", "a", "--sh", "b" }), "--sh given twice");
    try refused(try with(a, base, &.{"--sh="}), "--sh takes one value, not empty");
    try refused(try with(a, base, &.{ "--python", "a", "b" }), "--python takes one value, not empty");
    try refused(try with(a, base, &.{"--python"}), "--python needs a value");
    try refused(try with(a, base, &.{ "--tool", "=x" }), "--tool =x is not NAME=PROGRAM");
    try refused(try with(a, base, &.{ "--tool", "x=" }), "--tool x= is not NAME=PROGRAM");
    try refused(try with(a, base, &.{ "--tool", "x" }), "--tool x is not NAME=PROGRAM");
    const not_a_name = "is not a tool name: 1 to 64 letters, digits, `_`, `-`, `.` and `+`, not starting with `.` or `-`";
    try refused(try with(a, base, &.{ "--tool", "../x=/p" }), "--tool ../x=/p: `../x` " ++ not_a_name);
    try refused(try with(a, base, &.{ "--tool=-v=/p" }), "--tool -v=/p: `-v` " ++ not_a_name);
    try refused(try with(a, base, &.{ "--tool", "a=x", "b=y", "--tool=a=z" }), "--tool a given twice");
    try refused(try with(a, base, &.{ "--bind", "a=x", "--bind=a=y" }), "--bind a given twice");
    try refused(try with(a, base, &.{ "--runner", "sh=x", "--sh", "y" }), "--runner sh and --sh both bind `sh`");
    try refused(try with(a, base, &.{ "--python", "y", "--runner", "fixture=x", "python=x" }), "--runner python and --python both bind `python`");
}

/// One outcome of `run` under an allocation-failure sweep: `args` (WORK a fresh work directory for each try), the runner's result
/// (ran with `stdout`, or refused with `refused`), and the exit code once nothing fails.
const SweepCase = struct { args: []const []const u8, stdout: []const u8 = "hi\n", refused: ?[]const u8 = null, code: u8 };

/// Runs `c` with the n-th allocation failing, for n = 0, 1, 2, ..., until nothing fails: each failure is OutOfMemory, and the run that
/// does not fail exits `c.code`. One test per outcome: a block counter of the coverage build is one byte, and one test that ran a block
/// a multiple of 256 times would read it as not run (rules/coverage/tools/zig_cov_runner.zig).
fn sweepRun(c: SweepCase) !void {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try runTree(&tmp, run_docs);
    try tmp.dir.writeFile(.{ .sub_path = "bad.toml", .data = "schema = \n" });
    try tmp.dir.writeFile(.{ .sub_path = "v2.toml", .data = "schema = 2\n" });
    try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "# More\n\n```text\nx\n```\n" });
    try tmp.dir.writeFile(.{ .sub_path = "docs/m.md", .data = "# M\n\n```mojo\nprint(1)\n```\n" });
    try tmp.dir.makePath("used/bin");
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const work = try std.fmt.allocPrint(a, "w{d}", .{n});
        const args = try a.alloc([]const u8, c.args.len);
        for (c.args, args) |x, *y| y.* = if (std.mem.eql(u8, x, "WORK")) work else x;
        const argv = try std.mem.concat(a, []const u8, &.{ prog, &[_][]const u8{"run"}, args });
        var host: Host = .{ .cwd = try tmp.dir.realpathAlloc(a, "."), .result = if (c.refused) |why| .{ .class = .refused, .refused = why } else .{ .class = .ran, .exit = 0, .stdout = c.stdout } };
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = n });
        if (cli.run(failing.allocator(), tmp.dir, argv, host.of())) |got| {
            try t.expectEqual(c.code, got.code);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "run: every allocation that fails is OutOfMemory: a page that passes, with two runners" {
    try sweepRun(.{ .args = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "WORK", "--report", "r.json", "--runner", "fixture=fx", "b=y" }, .code = 0 });
}

test "run: every allocation that fails is OutOfMemory: a page that passes, with the language runners and tools bound" {
    try sweepRun(.{ .args = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "WORK", "--report", "r.json", "--runner", "fixture=fx", "--sh", "bb", "--python", "/py", "--tool", "kc=kc", "zz=/zz" }, .code = 0 });
}

test "run: every allocation that fails is OutOfMemory: a block whose output differs" {
    try sweepRun(.{ .args = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "WORK", "--report", "r.json", "--runner", "fixture=fx" }, .stdout = "ho\n", .code = 1 });
}

test "run: every allocation that fails is OutOfMemory: a page of a run section with no block that runs" {
    try sweepRun(.{ .args = &.{ "--docs", "docs.toml", "--page", "docs/more.md", "--work", "WORK", "--report", "r.json" }, .code = 1 });
}

test "run: every allocation that fails is OutOfMemory: a docs.toml that does not parse" {
    try sweepRun(.{ .args = &.{ "--docs", "bad.toml", "--page", "docs/index.md", "--work", "WORK", "--report", "r.json" }, .code = 1 });
}

test "run: every allocation that fails is OutOfMemory: a docs.toml the schema refuses" {
    try sweepRun(.{ .args = &.{ "--docs", "v2.toml", "--page", "docs/index.md", "--work", "WORK", "--report", "r.json" }, .code = 1 });
}

test "run: every allocation that fails is OutOfMemory: a Mojo block, with --mojo beside --runner" {
    try sweepRun(.{ .args = &.{ "--docs", "docs.toml", "--page", "docs/m.md", "--work", "WORK", "--report", "r.json", "--runner", "fixture=fx", "--mojo", "mj" }, .code = 0 });
}

test "run: every allocation that fails is OutOfMemory: a flag that is missing" {
    try sweepRun(.{ .args = &.{"--docs=docs.toml"}, .code = 2 });
}

test "run: every allocation that fails is OutOfMemory: a docs.toml that cannot be read" {
    try sweepRun(.{ .args = &.{ "--docs", "missing.toml", "--page", "docs/index.md", "--work", "WORK", "--report", "r.json" }, .code = 2 });
}

test "run: every allocation that fails is OutOfMemory: a work directory already used" {
    try sweepRun(.{ .args = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "used", "--report", "r.json", "--runner", "fixture=fx" }, .code = 2 });
}

test "run: every allocation that fails is OutOfMemory: a report that would hold text that is not UTF-8" {
    try sweepRun(.{ .args = &.{ "--docs", "docs.toml", "--page", "docs/index.md", "--work", "WORK", "--report", "r.json", "--runner", "fixture=fx" }, .refused = "exec: \xff", .code = 2 });
}

test "links: the flags and their refusals" {
    try refused(&.{"links"}, "--docs is required");
    try refused(&.{ "links", "--docs", "docs.toml" }, "--report is required");
    try refused(&.{ "links", "docs.toml" }, "unknown flag docs.toml");
    try refused(&.{ "links", "--docs" }, "--docs needs a value");
    try refused(&.{ "links", "--docs=", "--report", "r.json" }, "--docs takes one value, not empty");
    try refused(&.{ "links", "--docs", "a", "--docs", "b", "--report", "r.json" }, "--docs given twice");
    try refused(&.{ "links", "--docs", "/x", "--report", "r.json" }, "--docs /x is not a relative path of the tree");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--example-root", "/x" }, "--example-root /x is not a relative path of the tree");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--example-root=" }, "--example-root  is not a relative path of the tree");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--example-root", "a", "../b" }, "--example-root ../b is not a relative path of the tree");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--example-root", "ex", "--example-root", "ex" }, "--example-root ex given twice");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--example-root", "ex", "ex" }, "--example-root ex given twice");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--page", "docs/a.md", "/abs.md" }, "--page /abs.md is not a relative path of the tree");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--page", "a.md", "--page=a.md" }, "--page a.md given twice");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--bind", "a=b" }, "unknown flag --bind");
    try refused(&.{ "links", "--docs", "d", "--report", "r.json", "--example-roots", "ex" }, "unknown flag --example-roots");
}

const links_toml =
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
    \\[examples]
    \\roots = ["examples"]
    \\
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md", "docs/more.md"]
    \\
;

const index_clean = "# Demo\n\n[more](more.md#more-things)\n\n[sample](../examples/sample.txt#L3)\n\n<https://example.com/a>\n";
const index_refused = "# Demo\n\n[gone](gone.md)\n\n[old](http://example.com/x)\n\n[nowhere](#nope)\n\n<https://example.org/b>\n";

/// A temporary directory holding a repository whose links are all good: docs.toml, two pages and one example file.
fn linksRepo() !std.testing.TmpDir {
    var tmp = t.tmpDir(.{});
    errdefer tmp.cleanup();
    try tmp.dir.makePath("docs");
    try tmp.dir.makePath("examples");
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = links_toml });
    try tmp.dir.writeFile(.{ .sub_path = "docs/index.md", .data = index_clean });
    try tmp.dir.writeFile(.{ .sub_path = "docs/more.md", .data = "# More things\n" });
    try tmp.dir.writeFile(.{ .sub_path = "examples/sample.txt", .data = "one\ntwo\nthree\n" });
    return tmp;
}

const links_args: []const []const u8 = &.{
    "links", "--docs", "docs.toml", "--report", "r.json", "--page", "docs/more.md", "docs/index.md", "--example-root", "examples",
};

test "links: a clean run, a refused one, the listed rows" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = try linksRepo();
    defer tmp.cleanup();

    const clean = try run(&arena, tmp.dir, links_args);
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqualStrings("{\"refusals\":[],\"listed\":[{\"file\":\"docs/index.md\",\"line\":7,\"code\":\"link-external-listed\"," ++
        "\"message\":\"https://example.com/a\"}]}\n", try read(&arena, tmp.dir, "r.json"));
    // The verb writes no marker.
    try absent(tmp.dir, "r.json.sha256");

    try tmp.dir.writeFile(.{ .sub_path = "docs/index.md", .data = index_refused });
    const refused_run = try run(&arena, tmp.dir, links_args);
    try t.expectEqual(@as(u8, 1), refused_run.code);
    // The listed link is in the report and not on the screen.
    try t.expectEqualStrings("docs/index.md:3:link-dead: the link `gone.md` names `docs/gone.md`, which is not a page\n" ++
        "docs/index.md:5:link-http: the link `http://example.com/x` is plain http:; an external link is https:\n" ++
        "docs/index.md:7:anchor-dead: the link `#nope`: `docs/index.md` has no heading whose anchor is `#nope`\n", refused_run.stdout);
    try t.expectEqualStrings("{\"refusals\":[" ++
        "{\"file\":\"docs/index.md\",\"line\":3,\"code\":\"link-dead\",\"message\":\"the link `gone.md` names `docs/gone.md`, which is not a page\"}," ++
        "{\"file\":\"docs/index.md\",\"line\":5,\"code\":\"link-http\",\"message\":\"the link `http://example.com/x` is plain http:; " ++
        "an external link is https:\"}," ++
        "{\"file\":\"docs/index.md\",\"line\":7,\"code\":\"anchor-dead\",\"message\":\"the link `#nope`: `docs/index.md` has no heading " ++
        "whose anchor is `#nope`\"}],\"listed\":[" ++
        "{\"file\":\"docs/index.md\",\"line\":9,\"code\":\"link-external-listed\",\"message\":\"https://example.org/b\"}]}\n",
        try read(&arena, tmp.dir, "r.json"));

    // No page given: nothing to check, and the empty report.
    const none = try run(&arena, tmp.dir, &.{ "links", "--docs", "docs.toml", "--report=n.json", "--example-root=examples" });
    try t.expectEqual(@as(u8, 0), none.code);
    try t.expectEqualStrings("", none.stdout);
    try t.expectEqualStrings("{\"refusals\":[],\"listed\":[]}\n", try read(&arena, tmp.dir, "n.json"));
}

/// `docblocks links` with `args` in `dir`: exit 2, the line `docblocks: <why>`, and no report at `r.json`.
fn linksFailed(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, args: []const []const u8, why: []const u8) !void {
    const got = try run(arena, dir, args);
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings(try std.mem.concat(arena.allocator(), u8, &.{ "docblocks: ", why, "\n" }), got.stdout);
    try absent(dir, "r.json");
}

test "links: a docs.toml or a page that cannot be read, a docs.toml that fails its schema, example roots that differ, a report that cannot be written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = try linksRepo();
    defer tmp.cleanup();

    try linksFailed(&arena, tmp.dir, &.{ "links", "--docs", "missing.toml", "--report", "r.json" }, "cannot read --docs missing.toml: FileNotFound");
    try linksFailed(&arena, tmp.dir, &.{
        "links", "--docs", "docs.toml", "--report", "r.json", "--page", "docs/none.md", "--example-root", "examples",
    }, "cannot read --page docs/none.md: FileNotFound");

    // The roots of docs.toml and the flags, each way.
    try linksFailed(&arena, tmp.dir, &.{ "links", "--docs", "docs.toml", "--report", "r.json" }, "the `[examples] roots` of docs.toml name examples, which is " ++
        "not given as --example-root");
    try linksFailed(&arena, tmp.dir, &.{
        "links", "--docs", "docs.toml", "--report", "r.json", "--example-root", "examples", "--example-root", "other",
    }, "--example-root other is not one of the `[examples] roots` of docs.toml");

    // A docs.toml that is not TOML, and one that is TOML the schema refuses: `docblocks manifest` is the verb that says why.
    const schema_why = "docs.toml does not pass its schema; `docblocks manifest` reports why";
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = "this is not toml\n" });
    try linksFailed(&arena, tmp.dir, links_args, schema_why);
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = "bogus = 1\n" ++ links_toml });
    try linksFailed(&arena, tmp.dir, links_args, schema_why);

    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = links_toml });
    const unwritable = try run(&arena, tmp.dir, &.{
        "links", "--docs", "docs.toml", "--report", "missing/r.json", "--page", "docs/index.md", "--example-root", "examples",
    });
    try t.expectEqual(@as(u8, 2), unwritable.code);
    try t.expectEqualStrings("docblocks: cannot write missing/r.json: FileNotFound\n", unwritable.stdout);
}

test "writeReport: with `listed` the rows follow the refusals, sorted, and are not printed; an absolute path or non-UTF-8 text in one is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();

    var refusals = [_]report.Refusal{cli.selftest_refusal};
    var listed = [_]report.Refusal{
        .{ .file = "docs/b.md", .line = 2, .code = "link-external-listed", .message = "https://example.com/b" },
        .{ .file = "docs/a.md", .line = 9, .code = "link-external-listed", .message = "mailto:x@b.c" },
    };
    const got = try cli.writeReport(a, tmp.dir, "r.json", &refusals, &listed);
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings(selftest_line, got.stdout);
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"tools/docs/docblocks/selftest.md\",\"line\":1,\"code\":\"selftest\"," ++
        "\"message\":\"the refusal selftest-refuse writes\"}],\"listed\":[" ++
        "{\"file\":\"docs/a.md\",\"line\":9,\"code\":\"link-external-listed\",\"message\":\"mailto:x@b.c\"}," ++
        "{\"file\":\"docs/b.md\",\"line\":2,\"code\":\"link-external-listed\",\"message\":\"https://example.com/b\"}]}\n", try read(&arena, tmp.dir, "r.json"));

    var none = [_]report.Refusal{};
    const only_listed = try cli.writeReport(a, tmp.dir, "l.json", &none, &listed);
    try t.expectEqual(@as(u8, 0), only_listed.code);
    try t.expectEqualStrings("", only_listed.stdout);

    var abs = [_]report.Refusal{.{ .file = "/abs/docs/a.md", .line = 1, .code = "link-external-listed", .message = "https://example.com" }};
    const leaked = try cli.writeReport(a, tmp.dir, "abs.json", &none, &abs);
    try t.expectEqual(@as(u8, 2), leaked.code);
    try t.expectEqualStrings("docblocks: a refusal names its file by an absolute path; a report names files relative to the repository\n", leaked.stdout);
    try absent(tmp.dir, "abs.json");

    var bad = [_]report.Refusal{.{ .file = "docs/a.md", .line = 1, .code = "link-external-listed", .message = "\xff" }};
    const not_utf8 = try cli.writeReport(a, tmp.dir, "bad.json", &none, &bad);
    try t.expectEqual(@as(u8, 2), not_utf8.code);
    try t.expectEqualStrings("docblocks: a refusal holds text that is not UTF-8; a report is JSON, which is UTF-8\n", not_utf8.stdout);
    try absent(tmp.dir, "bad.json");

    const unwritable = try cli.writeReport(a, tmp.dir, "missing/r.json", &refusals, &listed);
    try t.expectEqual(@as(u8, 2), unwritable.code);
    try t.expectEqualStrings("docblocks: cannot write missing/r.json: FileNotFound\n", unwritable.stdout);
}

/// Runs `args` in `dir` with the n-th allocation failing, for every n until the run succeeds with `code`: each failure is
/// `error.OutOfMemory`.
fn linksAllocationsFail(dir: std.fs.Dir, args: []const []const u8, code: u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const argv = try std.mem.concat(arena.allocator(), []const u8, &.{ prog, args });
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        var host: Host = .{};
        if (cli.run(failing.allocator(), dir, argv, host.of())) |got| {
            try t.expectEqual(code, got.code);
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "links: every allocation that fails is returned as OutOfMemory, on every path of the verb" {
    var tmp = try linksRepo();
    defer tmp.cleanup();
    const d = tmp.dir;
    // Clean, with a listed link (exit 0).
    try linksAllocationsFail(d, links_args, 0);
    // The flags it refuses (exit 2).
    try linksAllocationsFail(d, &.{"links"}, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs" }, 2);
    try linksAllocationsFail(d, &.{ "links", "docs.toml" }, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs", "/x", "--report", "r.json" }, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs", "d", "--report", "r.json", "--example-root", "/x" }, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs", "d", "--report", "r.json", "--example-root", "ex", "ex" }, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs", "d", "--report", "r.json", "--bind", "a=b" }, 2);
    // A file it cannot read, roots that differ, a report it cannot write (exit 2).
    try linksAllocationsFail(d, &.{ "links", "--docs", "missing.toml", "--report", "r.json" }, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs", "docs.toml", "--report", "r.json", "--page", "docs/none.md", "--example-root", "examples" }, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs", "docs.toml", "--report", "r.json" }, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs", "docs.toml", "--report", "r.json", "--example-root", "other" }, 2);
    try linksAllocationsFail(d, &.{ "links", "--docs", "docs.toml", "--report", "missing/r.json", "--page", "docs/index.md", "--example-root", "examples" }, 2);
    // A docs.toml that is not TOML, and one the schema refuses (exit 2).
    try d.writeFile(.{ .sub_path = "bad.toml", .data = "this is not toml\n" });
    try linksAllocationsFail(d, &.{ "links", "--docs", "bad.toml", "--report", "r.json" }, 2);
    try d.writeFile(.{ .sub_path = "bogus.toml", .data = "bogus = 1\n" ++ links_toml });
    try linksAllocationsFail(d, &.{ "links", "--docs", "bogus.toml", "--report", "r.json", "--example-root", "examples" }, 2);
    // Refused (exit 1).
    try d.writeFile(.{ .sub_path = "docs/index.md", .data = index_refused });
    try linksAllocationsFail(d, links_args, 1);
}
