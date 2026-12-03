//! How the runner fails: its command line, a file it cannot read or write, an interpreter it cannot start, memory that runs out, a stream it
//! cannot write to; and the report's lines for an interpreter's long or blank messages.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const runner = @import("runner.zig");
const sys = @import("sys.zig");

fn expectRefusal(r: kit.Result, message: []const u8) !void {
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(message, r.err);
}

test "errors: the command line: a flag without its value, an unknown one, a required one missing, a dialect that is not one of the three" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    var s = kit.Scripted{};
    const u = runner.usage ++ "\n";
    try expectRefusal(kit.run(a, s.sys(), &.{}), "starlark_conformance: --interp is required\n" ++ u);
    try expectRefusal(kit.run(a, s.sys(), &.{"--interp"}), "starlark_conformance: --interp wants a value\n" ++ u);
    try expectRefusal(kit.run(a, s.sys(), &.{ "--interp", "i", "--bogus", "x" }), "starlark_conformance: unknown argument --bogus\n" ++ u);
    try expectRefusal(
        kit.run(a, s.sys(), &.{ "--interp", "i", "--data", "d", "--asserts", "f", "--expected-pass", "e" }),
        "starlark_conformance: --work is required\n" ++ u,
    );
    try expectRefusal(
        kit.run(a, s.sys(), &.{ "--interp", "i", "--data", "d", "--asserts", "f", "--expected-pass", "e", "--work", "w", "--dialect", "python" }),
        "starlark_conformance: --dialect python: want standard, bzl or buck\n",
    );
    try t.expectEqual(@as(usize, 0), s.runs.items.len);
}

test "errors: the interpreter is run as the contract says: run --dialect (bzl unless given) --module-dir WORK/modules WORK/<script>/<n>.star" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "x.star", .text = "a\n---\nb\n" }}, kit.no_rules, kit.no_rules, "x.star\n");
    var s = kit.Scripted{};
    try t.expectEqual(@as(u8, 0), kit.run(a, s.sys(), try p.args(a, "the-interp", &.{})).status);
    const modules = try std.fmt.allocPrint(a, "{s}/modules", .{p.work});
    try kit.expectLines(s.runs.items[0], &.{ "the-interp", "run", "--dialect", "bzl", "--module-dir", modules, try std.fmt.allocPrint(a, "{s}/x.star/1.star", .{p.work}) });
    try kit.expectLines(s.runs.items[1], &.{ "the-interp", "run", "--dialect", "bzl", "--module-dir", modules, try std.fmt.allocPrint(a, "{s}/x.star/2.star", .{p.work}) });
    var b = kit.Scripted{};
    try t.expectEqual(@as(u8, 0), kit.run(a, b.sys(), try p.args(a, "the-interp", &.{ "--dialect", "buck" })).status);
    try t.expectEqualStrings("buck", b.runs.items[0][3]);
}

test "errors: a file that cannot be read is named, whichever it is, and nothing is run" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "x.star", .text = "x = 1\n" }}, kit.no_rules, kit.no_rules, "");
    // Deleted in the reverse of the order the runner reads them, so each run stops at the file just deleted.
    const gone = [_][]const u8{ "asserts.star", "data/eval_go/x.star", "expected_pass.txt", "data/tolerated.tsv", "data/exclusions.tsv", "data/PINS.tsv" };
    for (gone) |name| {
        try c.tmp.dir.deleteFile(name);
        var s = kit.Scripted{};
        const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{}));
        try expectRefusal(r, try std.fmt.allocPrint(a, "starlark_conformance: cannot read {s}: FileNotFound\n", .{try c.at(name)}));
        try t.expectEqual(@as(usize, 0), s.runs.items.len);
    }
}

test "errors: a file that cannot be written is named: the module directory, a chunk, the report" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "x.star", .text = "x = 1\n" }}, kit.no_rules, kit.no_rules, "x.star\n");
    // The work directory is a file: its modules directory cannot be made.
    try c.put("work", "a file\n");
    var s = kit.Scripted{};
    try expectRefusal(kit.run(a, s.sys(), try p.args(a, "interp", &.{})), try std.fmt.allocPrint(a, "starlark_conformance: cannot write {s}/modules/asserts.star: NotDir\n", .{p.work}));
    // The script's directory is a file: its chunk cannot be written.
    try c.tmp.dir.deleteFile("work");
    try c.put("work/x.star", "a file\n");
    try expectRefusal(kit.run(a, s.sys(), try p.args(a, "interp", &.{})), try std.fmt.allocPrint(a, "starlark_conformance: cannot write {s}/x.star/1.star: NotDir\n", .{p.work}));
    try t.expectEqual(@as(usize, 0), s.runs.items.len);
    // --out is under a file: the run is done (its report is on stdout) and the report cannot be kept.
    try c.tmp.dir.deleteFile("work/x.star");
    const out = try c.at("work/modules/asserts.star/report.txt");
    const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{ "--out", out }));
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expectEqualStrings("x.star chunk 1 (line 1) PASS\nx.star 1/1 PASS\nscripts 1/1 chunks 1/1\n", r.out);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "starlark_conformance: cannot write {s}: NotDir\n", .{out}), r.err);
}

test "errors: an interpreter that fails to start (scripted) stops the run, and the error is named" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "x.star", .text = "x = 1\n" }}, kit.no_rules, kit.no_rules, "");
    var s = kit.Scripted{ .refuse = error.AccessDenied };
    try expectRefusal(kit.run(a, s.sys(), try p.args(a, "interp", &.{})), "starlark_conformance: cannot run the interpreter interp: AccessDenied\n");
}

test "errors: the report's message of a chunk is the first line of stderr that is not blank, cut at 200 bytes" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "x.star", .text = "a\n---\nb\n" }}, kit.no_rules, kit.no_rules, "");
    var s = kit.Scripted{ .rows = &.{
        .{ .id = "x.star/1", .outcome = .{ .exited = 3, .stderr = "  \r\n\t\n" ++ "y" ** 250 ++ "\nnext\n" } },
        .{ .id = "x.star/2", .outcome = .{ .exited = 1, .stderr = " \n \n" } },
    } };
    const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{}));
    try kit.expectLines(try kit.linesOf(a, r.out, "x.star chunk "), &.{
        "x.star chunk 1 (line 1) FAIL: exited 3, want 0: " ++ "y" ** 200,
        "x.star chunk 2 (line 3) FAIL: exited 1, want 0: (nothing on stderr)",
    });
}

test "errors: a message longer than the runner keeps is cut, not lost" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    var s = kit.Scripted{};
    const long = "--" ++ "x" ** 2000;
    const r = kit.run(a, s.sys(), &.{ "--interp", "i", long, "v" });
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expectEqualStrings("starlark_conformance: unknown argument " ++ ("--" ++ "x" ** 2000)[0 .. 1024 - "unknown argument ".len] ++ "\n", r.err);
}

test "errors: a stream that cannot be written to drops the text, and the status is still the run's" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    var shut: [0]u8 = undefined;
    var closed = std.Io.Writer.fixed(&shut);
    var s = kit.Scripted{};
    try t.expectEqual(@as(u8, 2), runner.entry(a, .{ .out = &closed, .err = &closed }, s.sys(), &.{}));
    const p = try kit.fixture(&c, &.{.{ .name = "x.star", .text = "x = 1\n" }}, kit.no_rules, kit.no_rules, "x.star\n");
    try t.expectEqual(@as(u8, 0), runner.entry(a, .{ .out = &closed, .err = &closed }, s.sys(), try p.args(a, "interp", &.{})));
}

test "errors: the real file functions: a write to a bare name in the working directory, and a read of a file that is not there" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const name = "starlark_conformance_errors_test.txt";
    try sys.writeFile(undefined, name, "written\n");
    defer std.fs.cwd().deleteFile(name) catch {};
    try t.expectEqualStrings("written\n", try sys.readFile(undefined, arena.allocator(), name));
    try t.expectError(error.FileNotFound, sys.readFile(undefined, arena.allocator(), "starlark_conformance_no_such_file"));
}

/// Whether every resize of an allocation in place fails too: then a list that shrinks to its length (`toOwnedSlice`) or grows allocates, and
/// that allocation is one the sweep makes fail.
const Resize = enum { works, fails };

/// Runs `args` with every allocation, in turn, failing; each run ends with status 2 (out of memory, or the read or the run that needed the
/// memory), until a run needs no more allocations than were allowed and ends as `status`.
fn sweep(c: *kit.Case, s: runner.Sys, args: []const []const u8, status: u8, resize: Resize) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i, .resize_fail_index = if (resize == .fails) 0 else std.math.maxInt(usize) });
        const r = kit.runWith(c.alloc(), failing.allocator(), s, args);
        if (!failing.has_induced_failure) {
            try t.expectEqual(status, r.status);
            try t.expect(i > 10);
            return;
        }
        if (r.status != 2) {
            std.debug.print("allocation {d} failed and the run ended {d}: {s}\n", .{ i, r.status, r.err });
            return error.TestUnexpectedResult;
        }
    }
}

test "errors: memory that runs out at any allocation of a run ends it with status 2, whatever the run would have done" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    // Each kind of chunk ending, and an expected error starting with each kind of pattern element, so each is the first to allocate somewhere.
    const a_star =
        \\drop
        \\x ### `x$`
        \\---
        \\y = 1 # tolerated
        \\---
        \\z ### "z"
        \\---
        \\e ### `\.e`
        \\---
        \\d ### `.*d`
        \\---
        \\o ### `.d`
        \\---
        \\q ### "a\\.b \"q\""
        \\---
        \\n ### ""
        \\---
        \\s = 1
        \\---
        \\w ### `w`
        \\
    ;
    const p = try kit.fixture(&c, &.{
        .{ .name = "a.star", .text = a_star },
        .{ .name = "b.star", .text = "b = 1\n" },
    }, kit.no_rules ++ "a.star\tdrop\twhy\n", "a.star\ttolerated\twhy\n", "b.star\n");
    var s = kit.Scripted{ .rows = &.{
        .{ .id = "a.star/1", .outcome = .{ .exited = 1, .stderr = "x\n" } },
        .{ .id = "a.star/2", .outcome = .{ .exited = 1, .stderr = "no\n" } },
        .{ .id = "a.star/3", .outcome = .{ .exited = 1, .stderr = "other\n" } },
        .{ .id = "a.star/4", .outcome = .{ .exited = 1, .stderr = ".e\n" } },
        .{ .id = "a.star/5", .outcome = .{ .exited = 1, .stderr = "d\n" } },
        .{ .id = "a.star/6", .outcome = .{ .exited = 1, .stderr = "xd\n" } },
        .{ .id = "a.star/7", .outcome = .{ .exited = 1, .stderr = "a.b \"q\"\n" } },
        .{ .id = "a.star/8", .outcome = .{ .exited = 1, .stderr = "" } },
        .{ .id = "a.star/9", .outcome = .{ .exited = null, .stderr = "" } },
    } };
    const args = try p.args(a, "interp", &.{ "--out", p.out });
    const r = kit.run(a, s.sys(), args);
    try t.expectEqualStrings(
        \\a.star chunk 1 (line 1) PASS
        \\a.star chunk 2 (line 4) FAIL (tolerated): exited 1, want 0: no
        \\a.star chunk 3 (line 6) FAIL: exited 1, and the error does not match "z": other
        \\a.star chunk 4 (line 8) PASS
        \\a.star chunk 5 (line 10) PASS
        \\a.star chunk 6 (line 12) PASS
        \\a.star chunk 7 (line 14) PASS
        \\a.star chunk 8 (line 16) PASS
        \\a.star chunk 9 (line 18) FAIL: killed by a signal: (nothing on stderr)
        \\a.star chunk 10 (line 20) FAIL: exited 0, want an error matching "w"
        \\a.star 6/10 FAIL
        \\b.star chunk 1 (line 1) PASS
        \\b.star 1/1 PASS
        \\scripts 1/2 chunks 7/11
        \\
    , r.out);
    try t.expectEqual(@as(u8, 0), r.status);
    for ([_]Resize{ .works, .fails }) |resize| {
        try sweep(&c, s.sys(), args, 0, resize);
        try sweep(&c, s.sys(), try p.args(a, "interp", &.{}), 0, resize);
    }
    // A run the ratchet stops is swept the same way.
    const listed = try kit.fixture(&c, &.{.{ .name = "b.star", .text = "b = 1\n" }}, kit.no_rules, kit.no_rules, "");
    try sweep(&c, s.sys(), try listed.args(a, "interp", &.{}), 1, .fails);
}
