//! `--mode syntax` (runner.zig): every corpus file PINS.tsv pins under `parse/` is checked against its pin and given to the interpreter as
//! `PROGRAM parse --dialect D FILE`; the report has a line per file, `parse N/M` and the count of corpus files pinned and not copied; every
//! file must parse. Also the repository's own corpus table: excluded_syntax.tsv names exactly the corpus files PINS.tsv pins with `-`.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const runner = @import("runner.zig");
const tables = @import("tables.zig");
const text = @import("text.zig");

/// A data directory of the corpus files `files` (name, text) under `parse/`, each pinned, a file outside `parse/`, and `-` rows: one of
/// a corpus file not copied, one of another file.
fn corpus(c: *kit.Case, files: []const [2][]const u8) ![]const u8 {
    const a = c.alloc();
    var pins: std.ArrayList(u8) = .empty;
    try pins.appendSlice(a, "# file\tupstream\tcommit\tsha256\tsize\n");
    try c.put("data/eval_go/x.star", "x = 1\n");
    try pins.appendSlice(a, try kit.pinRow(a, "eval_go/x.star", "x = 1\n"));
    try c.put("data/parse/README.md", "the corpus\n");
    try pins.appendSlice(a, try kit.pinRow(a, "parse/README.md", "the corpus\n"));
    for (files) |f| {
        const file = try std.fmt.allocPrint(a, "parse/{s}", .{f[0]});
        try c.put(try std.fmt.allocPrint(a, "data/{s}", .{file}), f[1]);
        try pins.appendSlice(a, try kit.pinRow(a, file, f[1]));
    }
    try pins.appendSlice(a, "-\tup/repo:starlark_syntax/testcases/parse/gone.star\t" ++ "0" ** 40 ++ "\t" ++ "0" ** 64 ++ "\t1\n");
    try pins.appendSlice(a, "-\tup/repo:starlark/src/tests/go.rs\t" ++ "0" ** 40 ++ "\t" ++ "0" ** 64 ++ "\t1\n");
    try c.put("data/PINS.tsv", pins.items);
    return c.at("data");
}

fn expectRefusal(r: kit.Result, message: []const u8) !void {
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(message, r.err);
}

test "syntax: every corpus file parses: a line each, parse N/N, the files not copied counted, exit 0, and --out holds the report" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const data = try corpus(&c, &.{ .{ "a.star", "a = 1\n" }, .{ "b.star", "b = 2\n" } });
    var s = kit.Scripted{};
    const out = try c.at("report.txt");
    const r = kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "the-interp", "--data", data, "--out", out });
    const want = "a.star PASS\nb.star PASS\nparse 2/2\nnot copied 1 (excluded_syntax.tsv)\n";
    try t.expectEqualStrings(want, r.out);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings(want, try c.read("report.txt"));
    // The interpreter contract: `parse --dialect D FILE`, bzl unless given.
    try t.expectEqual(@as(usize, 2), s.runs.items.len);
    try kit.expectLines(s.runs.items[0], &.{ "the-interp", "parse", "--dialect", "bzl", try std.fmt.allocPrint(a, "{s}/parse/a.star", .{data}) });
    var b = kit.Scripted{};
    try t.expectEqual(@as(u8, 0), kit.run(a, b.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", data, "--dialect", "buck" }).status);
    try t.expectEqualStrings("buck", b.runs.items[1][3]);
}

test "syntax: a file that does not parse, or whose parse is killed, fails the run: its line says why, stderr names it, exit 1, no --out" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const data = try corpus(&c, &.{ .{ "a.star", "a = 1\n" }, .{ "b.star", "b = (\n" }, .{ "k.star", "k = 1\n" } });
    var s = kit.Scripted{ .rows = &.{
        .{ .id = "parse/b", .outcome = .{ .exited = 1, .stderr = "\nerror: Parse error: unexpected end of file\n --> b.star:1:6\n" } },
        .{ .id = "parse/k", .outcome = .{ .exited = null, .stderr = "" } },
    } };
    const out = try c.at("report.txt");
    const r = kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", data, "--out", out });
    try t.expectEqualStrings(
        \\a.star PASS
        \\b.star FAIL: exited 1: error: Parse error: unexpected end of file
        \\k.star FAIL: killed by a signal: (nothing on stderr)
        \\parse 1/3
        \\not copied 1 (excluded_syntax.tsv)
        \\
    , r.out);
    try t.expectEqualStrings(
        \\starlark_conformance: ratchet: parse/b.star does not parse
        \\starlark_conformance: ratchet: parse/k.star does not parse
        \\
    , r.err);
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expect(!c.exists("report.txt"));
}

test "syntax: the command line: an unknown mode, a flag of the default mode, --data missing" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    var s = kit.Scripted{};
    const u = runner.usage ++ "\n";
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "lint", "--interp", "i" }), "starlark_conformance: --mode lint: want chunks, syntax or ours\n");
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i" }), "starlark_conformance: --data is required\n" ++ u);
    for ([_][]const u8{ "--asserts", "--expected-pass", "--work" }) |flag| {
        try expectRefusal(
            kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", "d", flag, "x" }),
            try std.fmt.allocPrint(a, "starlark_conformance: {s} is not a flag of --mode syntax\n" ++ u, .{flag}),
        );
    }
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", "d", "--dialect", "py" }), "starlark_conformance: --dialect py: want standard, bzl or buck\n");
    // `--mode chunks` is the default mode, named.
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "chunks", "--interp", "i", "--data", "d" }), "starlark_conformance: --asserts is required\n" ++ u);
    try t.expectEqual(@as(usize, 0), s.runs.items.len);
}

test "syntax: data that is wrong stops the run before or as it is met: no corpus pinned, a file not its pin, PINS.tsv unreadable, an interpreter that does not start, a report that cannot be written" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    var s = kit.Scripted{};
    const none = try corpus(&c, &.{});
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", none }), "starlark_conformance: PINS.tsv pins no parse/*.star file to parse\n");
    const data = try corpus(&c, &.{.{ "a.star", "a = 1\n" }});
    try c.put("data/parse/a.star", "a = 2\n");
    const r = kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", data });
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expect(std.mem.indexOf(u8, r.err, "parse/a.star has sha256 ") != null);
    try t.expectEqual(@as(usize, 0), s.runs.items.len);
    try c.put("data/parse/a.star", "a = 1\n");
    var refusing = kit.Scripted{ .refuse = error.AccessDenied };
    try expectRefusal(kit.run(a, refusing.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", data }), "starlark_conformance: cannot run the interpreter i: AccessDenied\n");
    const out = try c.at("data/PINS.tsv/report.txt");
    const w = kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", data, "--out", out });
    try t.expectEqual(@as(u8, 2), w.status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "starlark_conformance: cannot write {s}: NotDir\n", .{out}), w.err);
    try c.tmp.dir.deleteFile("data/PINS.tsv");
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", data }), try std.fmt.allocPrint(a, "starlark_conformance: cannot read {s}/PINS.tsv: FileNotFound\n", .{data}));
}

test "syntax: memory that runs out at any allocation ends the run with status 2" {
    var c = kit.Case.init();
    defer c.deinit();
    const data = try corpus(&c, &.{ .{ "a.star", "a = 1\n" }, .{ "b.star", "b = (\n" } });
    var s = kit.Scripted{ .rows = &.{.{ .id = "parse/b", .outcome = .{ .exited = 1, .stderr = "error: no\n" } }} };
    const args = [_][]const u8{ "--mode", "syntax", "--interp", "i", "--data", data };
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        const r = kit.runWith(c.alloc(), failing.allocator(), s.sys(), &args);
        if (!failing.has_induced_failure) {
            try t.expectEqual(@as(u8, 1), r.status);
            return;
        }
        try t.expectEqual(@as(u8, 2), r.status);
    }
}

test "syntax: the repository's corpus: every file pinned under parse/ is copied, and excluded_syntax.tsv names each one pinned with - and no other" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = text.Diag{};
    const ps = try tables.pins(a, try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "data/PINS.tsv"), 1 << 20), &d);
    const data = try kit.staged(a, "data");
    // The corpus files pinned with -, by name.
    var gone: std.ArrayList([]const u8) = .empty;
    for (ps) |p| {
        const at = std.mem.indexOf(u8, p.upstream, "/testcases/parse/") orelse continue;
        const name = p.upstream[at + "/testcases/".len ..];
        if (std.mem.eql(u8, p.file, "-")) {
            try gone.append(a, name);
        } else {
            try t.expectEqualStrings(name, p.file);
        }
    }
    try t.expect(gone.items.len > 0);
    // Each row of excluded_syntax.tsv with file - names one of them, at the start of its reason; a row with a file names a copied file.
    const table = try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "excluded_syntax.tsv"), 1 << 20);
    var named: usize = 0;
    var lines = std.mem.splitScalar(u8, table, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var fields = std.mem.splitScalar(u8, line, '\t');
        const file = fields.next().?;
        _ = fields.next().?;
        const reason = fields.next().?;
        try t.expectEqual(@as(?[]const u8, null), fields.next());
        if (std.mem.eql(u8, file, "-")) {
            const name = reason[0..std.mem.indexOfScalar(u8, reason, ':').?];
            var found = false;
            for (gone.items) |g| found = found or std.mem.eql(u8, g, name);
            if (!found) std.debug.print("excluded_syntax.tsv: {s} is not a corpus file pinned with -\n", .{name});
            try t.expect(found);
            named += 1;
        } else {
            try std.fs.cwd().access(try std.fs.path.join(a, &.{ data, file }), .{});
        }
    }
    try t.expectEqual(gone.items.len, named);
}

test "syntax: the vendored corpus, each file parsing: parse N/N, with the files not copied counted" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    var s = kit.Scripted{};
    const data = try kit.staged(a, "data");
    const r = kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", data });
    try t.expectEqual(@as(u8, 0), r.status);
    const n = s.runs.items.len;
    try t.expect(n > 0);
    try kit.expectLines(try kit.linesOf(a, r.out, "parse "), &.{try std.fmt.allocPrint(a, "parse {d}/{d}", .{ n, n })});
    try t.expectEqual(n, (try kit.linesOf(a, r.out, "")).len - 3);
}
