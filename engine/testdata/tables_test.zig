//! The tables: PINS.tsv rows and the check of a file against its row, cases.tsv and exclusions.tsv rows, and the exact refusal of each
//! malformed row.

const std = @import("std");
const t = std.testing;
const tables = @import("tables.zig");
const kit = @import("kit_test.zig");

const hex40 = "0123456789abcdef0123456789abcdef01234567";
const hex64 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

fn refusal(comptime f: anytype, bytes: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    if (f(arena.allocator(), bytes, &d)) |_| return error.TestExpectedRefusal else |e| try t.expectEqual(error.Refused, e);
    return t.allocator.dupe(u8, d.message);
}

fn expectRefused(comptime f: anytype, bytes: []const u8, want: []const u8) !void {
    const got = try refusal(f, bytes);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

test "PINS.tsv rows: comments and empty lines skipped, a pinned-but-not-copied `-` row, every field read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    const text = "# header\n\na/b.txt\to/r:x/b.txt\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t12\n-\to/r:c\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t0\n-\to/r:d\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t3\n";
    const ps = try tables.pins(arena.allocator(), text, &d);
    try t.expectEqual(@as(usize, 3), ps.len);
    try t.expectEqual(@as(usize, 3), ps[0].line);
    try t.expectEqualStrings("a/b.txt", ps[0].file);
    try t.expectEqualStrings("o/r:x/b.txt", ps[0].upstream);
    try t.expectEqualStrings(hex40, ps[0].commit);
    try t.expectEqualStrings(hex64, ps[0].sha256);
    try t.expectEqual(@as(u64, 12), ps[0].size);
    try t.expectEqualStrings("-", ps[2].file);
}

test "PINS.tsv refuses each malformed row with its line" {
    const row = "\to/r:p\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t1\n";
    const cases = [_][2][]const u8{
        .{ "a\t\tb\tc\td\n", "PINS.tsv:1: an empty field" },
        .{ "a\tb\n", "PINS.tsv:1: 2 fields, want 5, separated by tabs" },
        .{ "/abs" ++ row, "PINS.tsv:1: `/abs` is not a path under buck2/" },
        .{ "a\tnocolon\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t1\n", "PINS.tsv:1: the upstream `nocolon` is not owner/repository:path" },
        .{ "a\to/r:p\tABC\t" ++ hex64 ++ "\t1\n", "PINS.tsv:1: the commit ABC is not 40 lowercase hex digits" },
        .{ "a\to/r:p\t" ++ ("A" ** 40) ++ "\t" ++ hex64 ++ "\t1\n", "PINS.tsv:1: the commit " ++ ("A" ** 40) ++ " is not 40 lowercase hex digits" },
        .{ "a\to/r:p\t" ++ hex40 ++ "\t" ++ ("g" ** 64) ++ "\t1\n", "PINS.tsv:1: the sha256 " ++ ("g" ** 64) ++ " is not 64 lowercase hex digits" },
        .{ "a\to/r:p\t" ++ hex40 ++ "\t" ++ hex64 ++ "\tten\n", "PINS.tsv:1: the size ten is not a number of bytes" },
        .{ "a" ++ row ++ "a" ++ row, "PINS.tsv:2: a is pinned on line 1 already" },
    };
    for (cases) |c| try expectRefused(tables.pins, c[0], c[1]);
}

test "a file is checked against its row: size first, then sha256, each refusal naming both" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: tables.Diag = .{ .a = a };
    const ps = try tables.pins(a, try kit.pinRow(a, "f", "abc"), &d);
    try tables.check(ps[0], "abc", &d);
    try t.expectError(error.Refused, tables.check(ps[0], "abcd", &d));
    try t.expectEqualStrings("f is 4 bytes, and PINS.tsv:1 pins 3: it is not the upstream file", d.message);
    try t.expectError(error.Refused, tables.check(ps[0], "abd", &d));
    const got = std.fmt.bytesToHex(@import("tree").sha256("abd"), .lower);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "f has sha256 {s}, and PINS.tsv:1 pins {s}: it is not the upstream file", .{ &got, ps[0].sha256 }), d.message);
}

test "cases.tsv rows: the command split into words, the exit, stream and match read, escapes read, a golden's path kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    const text =
        "# header\n" ++
        "a\tdir/sub\ttargets root//: --json\t0\tstdout\tlacks\tprint me\tx.rs:17\n" ++
        "b\tdir\tuquery //:\tnonzero\tstderr\tcontains\tone\\ntwo\\tthree\\\\\tx.rs:9\n" ++
        "c\tdir\tbuild //:\t3\tstdout\texact\tx\ty.rs:1\n" ++
        "d\tdir\taudit x\t0\tstdout\tgolden\tgolden/a\\n.json\ty.rs:2\n";
    const cs = try tables.cases(arena.allocator(), text, &d);
    try t.expectEqual(@as(usize, 4), cs.len);
    try t.expectEqual(@as(usize, 2), cs[0].line);
    try t.expectEqualStrings("a", cs[0].id);
    try t.expectEqualStrings("dir/sub", cs[0].dir);
    try t.expectEqual(@as(usize, 3), cs[0].argv.len);
    try t.expectEqualStrings("--json", cs[0].argv[2]);
    try t.expectEqual(tables.Exit{ .code = 0 }, cs[0].exit);
    try t.expectEqual(tables.Stream.stdout, cs[0].stream);
    try t.expectEqual(tables.Match.lacks, cs[0].match);
    try t.expectEqualStrings("print me", cs[0].text);
    try t.expectEqualStrings("x.rs:17", cs[0].source);
    try t.expectEqual(tables.Exit.nonzero, cs[1].exit);
    try t.expectEqual(tables.Stream.stderr, cs[1].stream);
    try t.expectEqualStrings("one\ntwo\tthree\\", cs[1].text);
    try t.expectEqual(tables.Exit{ .code = 3 }, cs[2].exit);
    try t.expectEqual(tables.Match.exact, cs[2].match);
    try t.expectEqual(tables.Match.golden, cs[3].match);
    // A golden is a path: its backslash is not an escape.
    try t.expectEqualStrings("golden/a\\n.json", cs[3].text);
}

test "cases.tsv refuses each malformed row with its line" {
    const ok = "\t0\tstdout\tcontains\tx\tf.rs:1\n";
    const cases = [_][2][]const u8{
        .{ "a\td\tbuild" ++ ok ++ "a\td\tbuild" ++ ok, "cases.tsv:2: the id a is on line 1 already" },
        .{ "a\t../d\tbuild" ++ ok, "cases.tsv:1: `../d` is not a path under the group's directory" },
        .{ "a\td/\tbuild" ++ ok, "cases.tsv:1: `d/` is not a path under the group's directory" },
        .{ "a\td/./e\tbuild" ++ ok, "cases.tsv:1: `d/./e` is not a path under the group's directory" },
        .{ "a\td\tbuild  //:" ++ ok, "cases.tsv:1: the command `build  //:` has an empty word; its words are separated by one space" },
        .{ "a\td\tbuild\t256\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the exit `256` is not 0 to 255 or `nonzero`" },
        .{ "a\td\tbuild\t0\tstdin\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the stream `stdin` is not stdout or stderr" },
        .{ "a\td\tbuild\t0\tstdout\tmatches\tx\tf.rs:1\n", "cases.tsv:1: the match `matches` is not contains, lacks, exact or golden" },
        .{ "a\td\tbuild\t0\tstdout\tcontains\tx\\q\tf.rs:1\n", "cases.tsv:1: `x\\q` holds a backslash that is not \\n, \\t or \\\\" },
        .{ "a\td\tbuild\t0\tstdout\tcontains\tx\\\tf.rs:1\n", "cases.tsv:1: `x\\` holds a backslash that is not \\n, \\t or \\\\" },
        .{ "a\td\tbuild\t0\tstdout\tgolden\tout.json\tf.rs:1\n", "cases.tsv:1: the golden `out.json` is not a path under the data directory holding `golden`" },
        .{ "a\td\tbuild\t0\tstdout\tgolden\t/golden.json\tf.rs:1\n", "cases.tsv:1: the golden `/golden.json` is not a path under the data directory holding `golden`" },
        .{ "a\td\tbuild\t0\tstdout\tcontains\tx\tf.rs\n", "cases.tsv:1: the source `f.rs` is not FILE.rs:LINE" },
        .{ "a\td\tbuild\t0\tstdout\tcontains\tx\tf.py:3\n", "cases.tsv:1: the source `f.py:3` is not FILE.rs:LINE" },
        .{ "a\td\tbuild\t0\tstdout\tcontains\tx\tf.rs:0\n", "cases.tsv:1: the source `f.rs:0` is not FILE.rs:LINE" },
        .{ "a\td\tbuild\t0\tstdout\tcontains\tx\tf.rs:x\n", "cases.tsv:1: the source `f.rs:x` is not FILE.rs:LINE" },
        .{ "a\td\tbuild\n", "cases.tsv:1: 3 fields, want 8, separated by tabs" },
    };
    for (cases) |c| try expectRefused(tables.cases, c[0], c[1]);
}

test "exclusions.tsv rows, and the refusal of a repeated id or a malformed source" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    const xs = try tables.exclusions(arena.allocator(), "# h\nx::y\tx.rs:3\tdaemon-only\nx::z\tx.rs:4\tthe engine has no `build` over a tree\n", &d);
    try t.expectEqual(@as(usize, 2), xs.len);
    try t.expectEqual(@as(usize, 2), xs[0].line);
    try t.expectEqualStrings("x::y", xs[0].id);
    try t.expectEqualStrings("x.rs:3", xs[0].source);
    try t.expectEqualStrings("daemon-only", xs[0].reason);
    try expectRefused(tables.exclusions, "x\tx.rs:1\tr\nx\tx.rs:2\tr\n", "exclusions.tsv:2: the id x is on line 1 already");
    try expectRefused(tables.exclusions, "x\tx.rs\tr\n", "exclusions.tsv:1: the source `x.rs` is not FILE.rs:LINE");
}

test "isPath: relative, no empty, `.` or `..` part" {
    for ([_][]const u8{ "a", "a/b", ".buckconfig", "a/.b" }) |p| try t.expect(tables.isPath(p));
    for ([_][]const u8{ "", "/a", "a//b", "./a", "a/..", "a/" }) |p| try t.expect(!tables.isPath(p));
}

/// Calls `f` over `text` with each allocation failing in turn: each answers OutOfMemory, then the last call answers as the table reads.
fn sweep(comptime f: anytype, text: []const u8) !void {
    var fa = kit.Failing.init();
    defer fa.deinit();
    while (true) {
        const a = fa.allocator();
        var d: tables.Diag = .{ .a = a };
        _ = f(a, text, &d) catch |e| if (e == error.OutOfMemory) continue;
        break;
    }
}

test "every table answers OutOfMemory, never a wrong answer, when an allocation fails" {
    const pin = "a\to/r:p\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t1\n";
    try sweep(tables.pins, pin ++ "b\to/r:p\t" ++ hex40 ++ "\t" ++ hex64 ++ "\t2\n");
    try sweep(tables.pins, pin ++ "a\to/r:p\t" ++ hex40 ++ "\t" ++ hex64 ++ "\tx\n");
    const case = "a\td\tbuild x\t0\tstdout\tcontains\ta\\nb\tf.rs:1\nb\td\tbuild\tnonzero\tstderr\tgolden\tgolden/x\tf.rs:2\n";
    try sweep(tables.cases, case);
    try sweep(tables.cases, case ++ "c\td\tb\t0\tstdout\tlacks\tq\\z\tf.rs:3\n");
    try sweep(tables.exclusions, "x\tx.rs:1\tr\ny\tx.rs:2\tr\n");
    try sweep(tables.exclusions, "x\tx.rs:1\tr\nx\tx.rs:2\tr\n");
    var fa = kit.Failing.init();
    defer fa.deinit();
    while (true) {
        var d: tables.Diag = .{ .a = fa.allocator() };
        tables.check(.{ .line = 1, .file = "f", .upstream = "o/r:f", .commit = hex40, .sha256 = hex64, .size = 1 }, "x", &d) catch |e| {
            if (e == error.OutOfMemory) continue;
            try t.expectStringStartsWith(d.message, "f has sha256 ");
        };
        break;
    }
}
