//! examples.zig and the verbs `examples` and `digest` of cli.zig: which files are example-untested and the exact refusal, what a docs.toml
//! that does not read or decode gives, the digest of the srcs and its framing, the flags and their refusals, the files that cannot be read
//! or written, and an allocation that fails on every path.

const std = @import("std");
const cli = @import("cli.zig");
const examples = @import("examples.zig");
const report = @import("report.zig");
const sandbox = @import("sandbox.zig");

/// `examples` and `digest` start no program: the host's spawn is never called.
fn noSpawn(_: ?*anyopaque, _: std.mem.Allocator, _: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
    unreachable;
}

const host: cli.Host = .{ .cwd = "/nowhere", .spawner = .{ .ctx = null, .spawn = noSpawn } };
const t = std.testing;
const Sha256 = std.crypto.hash.sha2.Sha256;

const docs_toml =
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
    \\roots = ["examples", "single.conf"]
    \\
;

/// A temporary directory holding `text` as docs.toml.
fn repo(text: []const u8) !std.testing.TmpDir {
    var tmp = t.tmpDir(.{});
    errdefer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = text });
    return tmp;
}

/// The refusals of `examples.check` over `files` and `listed`, as the lines the verb prints.
fn check(arena: *std.heap.ArenaAllocator, text: []const u8, files: []const []const u8, listed: []const []const u8) ![]const u8 {
    var tmp = try repo(text);
    defer tmp.cleanup();
    const a = arena.allocator();
    const got = switch (try examples.check(a, tmp.dir, .{ .docs = "docs.toml", .files = files, .listed = listed })) {
        .refusals => |r| r,
        .unreadable => return error.Unreadable,
    };
    std.mem.sort(report.Refusal, got, {}, report.before);
    return report.lines(a, got);
}

const untested_b = "examples/b.conf:1:example-untested: no doc_examples target lists this file, which is under the example root `examples` " ++
    "(docs.toml:12): list it in the `srcs` of the doc_examples target whose run tests it\n";

test "untested_file_fails_with_example-untested" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // b.conf is under the root and no target lists it; a.conf is listed; other/c.conf is under no root, so it is not judged.
    try t.expectEqualStrings(untested_b, try check(&arena, docs_toml, &.{ "examples/a.conf", "examples/b.conf", "other/c.conf" }, &.{"examples/a.conf"}));
    // Every unlisted file is refused, one line each, in a file deeper down too; a root that names one file holds that file.
    try t.expectEqualStrings("examples/deep/x.conf:1:example-untested: no doc_examples target lists this file, which is under the example root " ++
        "`examples` (docs.toml:12): list it in the `srcs` of the doc_examples target whose run tests it\n" ++
        "single.conf:1:example-untested: no doc_examples target lists this file, which is under the example root `single.conf` (docs.toml:12): " ++
        "list it in the `srcs` of the doc_examples target whose run tests it\n", try check(&arena, docs_toml, &.{ "examples/deep/x.conf", "single.conf" }, &.{}));
}

test "listed_file_passes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("", try check(&arena, docs_toml, &.{ "examples/a.conf", "examples/b.conf", "single.conf" }, &.{ "examples/a.conf", "examples/b.conf", "single.conf" }));
    // A file beside a root, with a name that starts like it, is under no root; a listed file that is not on disk, or under no root, is no refusal.
    try t.expectEqualStrings("", try check(&arena, docs_toml, &.{ "examples2/a.conf", "single.conf.expected" }, &.{ "elsewhere/x.conf", "examples/gone.conf" }));
    // No file at all, and no [examples] table: nothing to judge.
    try t.expectEqualStrings("", try check(&arena, docs_toml, &.{}, &.{}));
    try t.expectEqualStrings("", try check(&arena, docs_toml[0 .. std.mem.indexOf(u8, docs_toml, "[examples]").?], &.{"examples/a.conf"}, &.{}));
}

test "a docs.toml TOML refuses gives its refusals alone; one that decodes with refusals gives them and judges the roots that decoded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("docs.toml:2:toml-syntax: column 6: expected `=` after a key\n", try check(&arena, "schema = 1\nname \"demo\"\n", &.{"examples/a.conf"}, &.{}));
    const bad_root = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\nlicense = \"MIT\"\nlang = \"en\"\nhome = \"docs/index.md\"\n" ++
        "[pages]\nroots = [\"docs\"]\n[examples]\nroots = [\"../up\", \"examples\"]\n";
    try t.expectEqualStrings("docs.toml:10:type: `examples.roots` names `../up`, which is not a relative path of the tree (no leading `/`, no `\\`, no empty, " ++
        "`.` or `..` part)\n" ++
        "examples/b.conf:1:example-untested: no doc_examples target lists this file, which is under the example root `examples` (docs.toml:10): " ++
        "list it in the `srcs` of the doc_examples target whose run tests it\n", try check(&arena, bad_root, &.{"examples/b.conf"}, &.{}));
}

test "check: a docs.toml that cannot be read stops the run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    switch (try examples.check(arena.allocator(), tmp.dir, .{ .docs = "docs.toml", .files = &.{}, .listed = &.{} })) {
        .refusals => return error.Read,
        .unreadable => |why| try t.expectEqualStrings("cannot read --docs docs.toml: FileNotFound", why),
    }
}

test "digest: the kind, path, length and bytes of each src in order, so a change of any is another digest" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a.txt", .data = "hi" });
    try tmp.dir.writeFile(.{ .sub_path = "b.txt", .data = "" });
    // The stream written out by hand: `src <path>\n`, the length as 8 little-endian bytes, the bytes.
    var want = Sha256.init(.{});
    want.update("src a.txt\n" ++ "\x02\x00\x00\x00\x00\x00\x00\x00" ++ "hi");
    want.update("src b.txt\n" ++ "\x00" ** 8);
    const sum = try examples.digest(a, tmp.dir, &.{ "a.txt", "b.txt" });
    try t.expectEqual(want.finalResult(), sum.sha256);
    // Another order, other bytes, another name: each another digest.
    const swapped = try examples.digest(a, tmp.dir, &.{ "b.txt", "a.txt" });
    try t.expect(!std.mem.eql(u8, &sum.sha256, &swapped.sha256));
    try tmp.dir.writeFile(.{ .sub_path = "c.txt", .data = "hi" });
    const renamed = try examples.digest(a, tmp.dir, &.{ "c.txt", "b.txt" });
    try t.expect(!std.mem.eql(u8, &sum.sha256, &renamed.sha256));
    try tmp.dir.writeFile(.{ .sub_path = "a.txt", .data = "ho" });
    const changed = try examples.digest(a, tmp.dir, &.{ "a.txt", "b.txt" });
    try t.expect(!std.mem.eql(u8, &sum.sha256, &changed.sha256));
    switch (try examples.digest(a, tmp.dir, &.{ "a.txt", "gone.txt" })) {
        .sha256 => return error.Read,
        .unreadable => |why| try t.expectEqualStrings("cannot read --src gone.txt: FileNotFound", why),
    }
}

// ---- the verbs ----

const usage_text = "usage: docblocks manifest --docs FILE --report FILE [--page FILE...] [--bind NAME=KIND...] [--cli-reference NAME]\n" ++
    "       docblocks run --docs FILE --page FILE --work DIR --report FILE [--runner LANG=PROGRAM...] [--sh PROGRAM] [--python PROGRAM]\n" ++
    "                     [--rustc PROGRAM] [--node PROGRAM --tsc FILE] [--zig PROGRAM] [--mojo PROGRAM] [--tool NAME=PROGRAM...]\n" ++
    "                     [--bind NAME=PROGRAM...]\n" ++
    "       docblocks examples --docs FILE --report FILE [--file FILE...] [--listed FILE...]\n" ++
    "       docblocks digest --out FILE --src FILE...\n" ++
    "       docblocks links --docs FILE --report FILE [--page FILE...] [--example-root DIR...]\n" ++
    "       docblocks selftest-refuse --report FILE\n" ++
    "       docblocks selftest-pass --report FILE\n";

fn run(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, args: []const []const u8) !cli.Outcome {
    const a = arena.allocator();
    return cli.run(a, dir, try std.mem.concat(a, []const u8, &.{ &.{"docblocks"}, args }), host);
}

fn read(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, path: []const u8) ![]u8 {
    return dir.readFileAlloc(arena.allocator(), path, 1 << 16);
}

fn absent(dir: std.fs.Dir, path: []const u8) !void {
    try t.expectError(error.FileNotFound, dir.access(path, .{}));
}

/// `args` refused with exit 2, the reason `why` and the usage after it, and nothing written.
fn refused(args: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = try repo(docs_toml);
    defer tmp.cleanup();
    const got = try run(&arena, tmp.dir, args);
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings(try std.mem.concat(arena.allocator(), u8, &.{ "docblocks: ", why, "\n", usage_text }), got.stdout);
    try absent(tmp.dir, "r.json");
    try absent(tmp.dir, "m.sha256");
}

test "examples: the flags and their refusals" {
    try refused(&.{"examples"}, "--docs is required");
    try refused(&.{ "examples", "--docs", "docs.toml" }, "--report is required");
    try refused(&.{ "examples", "docs.toml" }, "unknown flag docs.toml");
    try refused(&.{ "examples", "--docs" }, "--docs needs a value");
    try refused(&.{ "examples", "--docs", "a", "b", "--report", "r.json" }, "--docs takes one value, not empty");
    try refused(&.{ "examples", "--docs=", "--report", "r.json" }, "--docs takes one value, not empty");
    try refused(&.{ "examples", "--docs", "a", "--docs", "b", "--report", "r.json" }, "--docs given twice");
    try refused(&.{ "examples", "--docs", "/docs.toml", "--report", "r.json" }, "--docs /docs.toml is not a relative path of the tree");
    try refused(&.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--file", "examples/a.conf", "/abs.conf" }, "--file /abs.conf is not a relative path of the tree");
    try refused(&.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--listed=../a.conf" }, "--listed ../a.conf is not a relative path of the tree");
    try refused(&.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--file", "a", "--file", "b", "a" }, "--file a given twice");
    try refused(&.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--listed", "a", "a" }, "--listed a given twice");
    try refused(&.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--page", "a.md" }, "unknown flag --page");
    try refused(&.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--=x" }, "unknown flag --");
}

test "examples: exit 1 and the exact report for an untested file; exit 0 and an empty report once it is listed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = try repo(docs_toml);
    defer tmp.cleanup();
    const base: []const []const u8 = &.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--file", "examples/b.conf", "examples/a.conf" };
    const red = try run(&arena, tmp.dir, try std.mem.concat(arena.allocator(), []const u8, &.{ base, &.{ "--listed", "examples/a.conf" } }));
    try t.expectEqual(@as(u8, 1), red.code);
    try t.expectEqualStrings(untested_b, red.stdout);
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"examples/b.conf\",\"line\":1,\"code\":\"example-untested\",\"message\":\"no doc_examples target lists " ++
        "this file, which is under the example root `examples` (docs.toml:12): list it in the `srcs` of the doc_examples target whose run tests it\"}]}\n", try read(&arena, tmp.dir, "r.json"));
    const green = try run(&arena, tmp.dir, try std.mem.concat(arena.allocator(), []const u8, &.{ base, &.{ "--listed", "examples/a.conf", "--listed=examples/b.conf" } }));
    try t.expectEqual(@as(u8, 0), green.code);
    try t.expectEqualStrings("", green.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try read(&arena, tmp.dir, "r.json"));
    // examples writes no marker.
    try absent(tmp.dir, "r.json.sha256");
}

test "examples: a docs.toml that cannot be read, a report that cannot be written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = try repo(docs_toml);
    defer tmp.cleanup();
    const no_docs = try run(&arena, tmp.dir, &.{ "examples", "--docs", "missing.toml", "--report", "r.json" });
    try t.expectEqual(@as(u8, 2), no_docs.code);
    try t.expectEqualStrings("docblocks: cannot read --docs missing.toml: FileNotFound\n", no_docs.stdout);
    try absent(tmp.dir, "r.json");
    const no_report = try run(&arena, tmp.dir, &.{ "examples", "--docs", "docs.toml", "--report", "missing/r.json" });
    try t.expectEqual(@as(u8, 2), no_report.code);
    try t.expectEqualStrings("docblocks: cannot write missing/r.json: FileNotFound\n", no_report.stdout);
}

test "digest: the flags and their refusals" {
    try refused(&.{"digest"}, "--out is required");
    try refused(&.{ "digest", "--src", "a.txt" }, "--out is required");
    try refused(&.{ "digest", "--out", "m.sha256" }, "--src is required");
    try refused(&.{ "digest", "--out", "m.sha256", "--out", "n.sha256", "--src", "a.txt" }, "--out given twice");
    try refused(&.{ "digest", "--out", "m.sha256", "--src", "a.txt", "--src=a.txt" }, "--src a.txt given twice");
    try refused(&.{ "digest", "--out", "m.sha256", "--src", "/a.txt" }, "--src /a.txt is not a relative path of the tree");
    try refused(&.{ "digest", "--out", "m.sha256", "--report", "r.json" }, "unknown flag --report");
}

test "digest: the marker is the digest of the srcs sorted by path, in hex and a newline, whatever order they are given in" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a.txt", .data = "hi" });
    try tmp.dir.writeFile(.{ .sub_path = "b.txt", .data = "" });
    const want = (try examples.digest(a, tmp.dir, &.{ "a.txt", "b.txt" })).sha256;
    const hex = std.fmt.bytesToHex(want, .lower);
    const line = try std.mem.concat(a, u8, &.{ &hex, "\n" });
    for ([_][]const []const u8{ &.{ "--src", "a.txt", "b.txt" }, &.{ "--src", "b.txt", "--src", "a.txt" } }) |srcs| {
        tmp.dir.deleteFile("m.sha256") catch {};
        const got = try run(&arena, tmp.dir, try std.mem.concat(a, []const u8, &.{ &.{ "digest", "--out", "m.sha256" }, srcs }));
        try t.expectEqual(@as(u8, 0), got.code);
        try t.expectEqualStrings("", got.stdout);
        try t.expectEqualStrings(line, try read(&arena, tmp.dir, "m.sha256"));
    }
}

test "digest: a src that cannot be read writes nothing, an out that cannot be written is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a.txt", .data = "hi" });
    const no_src = try run(&arena, tmp.dir, &.{ "digest", "--out", "m.sha256", "--src", "a.txt", "gone.txt" });
    try t.expectEqual(@as(u8, 2), no_src.code);
    try t.expectEqualStrings("docblocks: cannot read --src gone.txt: FileNotFound\n", no_src.stdout);
    try absent(tmp.dir, "m.sha256");
    const no_out = try run(&arena, tmp.dir, &.{ "digest", "--out", "missing/m.sha256", "--src", "a.txt" });
    try t.expectEqual(@as(u8, 2), no_out.code);
    try t.expectEqualStrings("docblocks: cannot write missing/m.sha256: FileNotFound\n", no_out.stdout);
}

/// Runs `args` in a repository of `docs_toml` and `a.txt` with the n-th allocation failing, for every n until the run succeeds: each
/// failure is returned as `error.OutOfMemory`, never a crash or a different outcome, and the run that succeeds exits `code`.
fn everyAllocationFails(args: []const []const u8, code: u8) !void {
    var tmp = try repo(docs_toml);
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a.txt", .data = "hi" });
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const argv = try std.mem.concat(arena.allocator(), []const u8, &.{ &.{"docblocks"}, args });
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (cli.run(failing.allocator(), tmp.dir, argv, host)) |got| {
            try t.expectEqual(code, got.code);
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "examples and digest: every allocation that fails is returned as OutOfMemory" {
    try everyAllocationFails(&.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--file", "examples/b.conf", "--listed", "examples/a.conf" }, 1);
    try everyAllocationFails(&.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--file", "examples/a.conf", "--listed", "examples/a.conf" }, 0);
    try everyAllocationFails(&.{ "examples", "--docs", "missing.toml", "--report", "r.json" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs", "/docs.toml", "--report", "r.json" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs" }, 2);
    try everyAllocationFails(&.{ "examples", "docs.toml" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs", "a", "--docs", "b" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs=" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs", "a", "--other", "x" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs", "a", "--file", "/x" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs", "a", "--report", "r.json", "--file", "x", "x" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs", "a" }, 2);
    try everyAllocationFails(&.{ "examples", "--docs", "docs.toml", "--report", "missing/r.json" }, 2);
    try everyAllocationFails(&.{ "digest", "--out", "m.sha256", "--src", "a.txt" }, 0);
    try everyAllocationFails(&.{ "digest", "--out", "m.sha256", "--src", "gone.txt" }, 2);
    try everyAllocationFails(&.{ "digest", "--out", "m.sha256" }, 2);
    try everyAllocationFails(&.{ "digest", "--out", "missing/m.sha256", "--src", "a.txt" }, 2);
}
