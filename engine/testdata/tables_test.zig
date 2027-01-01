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

test "cases.tsv rows: the command split into words, the setup, exit, stream and match read, escapes read, a golden's path kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    const text =
        "# header\n" ++
        "a\tdir/sub\ttargets root//: --json\t-\t0\tstdout\tlacks\tprint me\tx.rs:17\n" ++
        "b\tdir\tuquery //:\t.buckconfig+=[project]\\nignore = a}\\n\tnonzero\tstderr\tcontains\tone\\ntwo\\tthree\\\\\tx.rs:9\n" ++
        "c\tdir\tbuild //:\tsub/PACKAGE=x = 1\t3\tstdout\texact\tx\ty.rs:1\n" ++
        "d\tdir\taudit x\t-\t0\tstdout\tgolden\tgolden/a\\n.json\ty.rs:2\n" ++
        "e\tdir\ttargets //a/... --json-lines\t-\t0\tstdout\tlabels\tprelude//a:a root//b:b\ty.rs:3\n" ++
        "f\tdir\ttargets --json x/...\t-\t0\tstdout\tjson\t[{\"a\": \"b\\n\"}]\ty.rs:4\n" ++
        "g\tdir\ttargets --json y/...\tf=\tnonzero\t-\texit\t-\ty.rs:5\n" ++
        "h\tdir\tbuild //p:t\t-\t0\toutput://p:t\texact\tx\ty.rs:6\n" ++
        "i\tdir\tbuild //p:t\t-\t0\tmode:root//p:t\texact\t755\ty.rs:7\n";
    const cs = try tables.cases(arena.allocator(), text, &d);
    try t.expectEqual(@as(usize, 9), cs.len);
    try t.expectEqual(@as(usize, 2), cs[0].line);
    try t.expectEqualStrings("a", cs[0].id);
    try t.expectEqualStrings("dir/sub", cs[0].dir);
    try t.expectEqual(@as(usize, 3), cs[0].argv.len);
    try t.expectEqualStrings("--json", cs[0].argv[2]);
    try t.expectEqual(@as(?tables.Setup, null), cs[0].setup);
    try t.expectEqual(tables.Exit{ .code = 0 }, cs[0].exit);
    try t.expectEqual(@as(tables.Stream, .stdout), cs[0].stream.?);
    try t.expectEqual(tables.Match.lacks, cs[0].match);
    try t.expectEqualStrings("print me", cs[0].text);
    try t.expectEqualStrings("x.rs:17", cs[0].source);
    // A setup appends (`+=`) or writes (`=`) its text, escapes read, to a path of the data directory.
    try t.expectEqualStrings(".buckconfig", cs[1].setup.?.path);
    try t.expectEqualStrings("[project]\nignore = a}\n", cs[1].setup.?.text);
    try t.expect(cs[1].setup.?.append);
    try t.expectEqual(tables.Exit.nonzero, cs[1].exit);
    try t.expectEqual(@as(tables.Stream, .stderr), cs[1].stream.?);
    try t.expectEqualStrings("one\ntwo\tthree\\", cs[1].text);
    try t.expectEqualStrings("sub/PACKAGE", cs[2].setup.?.path);
    try t.expectEqualStrings("x = 1", cs[2].setup.?.text);
    try t.expect(!cs[2].setup.?.append);
    try t.expectEqual(tables.Exit{ .code = 3 }, cs[2].exit);
    try t.expectEqual(tables.Match.exact, cs[2].match);
    try t.expectEqual(tables.Match.golden, cs[3].match);
    // A golden is a path: its backslash is not an escape.
    try t.expectEqualStrings("golden/a\\n.json", cs[3].text);
    try t.expectEqual(tables.Match.labels, cs[4].match);
    try t.expectEqualStrings("prelude//a:a root//b:b", cs[4].text);
    // A JSON text has its escapes read before it is parsed.
    try t.expectEqual(tables.Match.json, cs[5].match);
    try t.expectEqualStrings("[{\"a\": \"b\\n\"}]", cs[5].text);
    // `exit` reads no stream and no text; an empty setup text writes an empty file.
    try t.expectEqual(tables.Match.exit, cs[6].match);
    try t.expectEqual(@as(?tables.Stream, null), cs[6].stream);
    try t.expectEqualStrings("", cs[6].text);
    try t.expectEqualStrings("", cs[6].setup.?.text);
    // A build's default output, by its label, as its bytes or its mode.
    try t.expectEqualStrings("//p:t", cs[7].stream.?.output);
    try t.expectEqualStrings("root//p:t", cs[8].stream.?.mode);
}

test "cases.tsv: `\\s` is a space inside one word of the command, one word of a setup text and one word of an escaped text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    const text = "a\td\tcquery attrfilter(text,\\shello,\\sroot//:plain) --json\tf=a\\sb\t0\tstdout\tcontains\tx\\sy\\\\s\tf.rs:1\n";
    const cs = try tables.cases(arena.allocator(), text, &d);
    try t.expectEqual(@as(usize, 3), cs[0].argv.len);
    try t.expectEqualStrings("attrfilter(text, hello, root//:plain)", cs[0].argv[1]);
    try t.expectEqualStrings("--json", cs[0].argv[2]);
    try t.expectEqualStrings("a b", cs[0].setup.?.text);
    try t.expectEqualStrings("x y\\s", cs[0].text);
}

test "cases.tsv refuses each malformed row with its line" {
    const ok = "\t-\t0\tstdout\tcontains\tx\tf.rs:1\n";
    const cases = [_][2][]const u8{
        .{ "a\td\tbuild" ++ ok ++ "a\td\tbuild" ++ ok, "cases.tsv:2: the id a is on line 1 already" },
        .{ "a\t../d\tbuild" ++ ok, "cases.tsv:1: `../d` is not a path under the group's directory" },
        .{ "a\td/\tbuild" ++ ok, "cases.tsv:1: `d/` is not a path under the group's directory" },
        .{ "a\td/./e\tbuild" ++ ok, "cases.tsv:1: `d/./e` is not a path under the group's directory" },
        .{ "a\td\tbuild  //:" ++ ok, "cases.tsv:1: the command `build  //:` has an empty word; its words are separated by one space" },
        .{ "a\td\tbuild\tx\t0\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the setup `x` is not -, PATH=TEXT or PATH+=TEXT" },
        .{ "a\td\tbuild\t=x\t0\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the setup `=x` writes ``, which is not a path under the data directory" },
        .{ "a\td\tbuild\t+=x\t0\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the setup `+=x` writes ``, which is not a path under the data directory" },
        .{ "a\td\tbuild\t../x+=y\t0\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the setup `../x+=y` writes `../x`, which is not a path under the data directory" },
        .{ "a\td\tbuild\tx=\\q\t0\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: `\\q` holds a backslash that is not \\n, \\t, \\s or \\\\" },
        .{ "a\td\tcquery a\\q\t-\t0\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: `a\\q` holds a backslash that is not \\n, \\t, \\s or \\\\" },
        .{ "a\td\tcquery a\\\t-\t0\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: `a\\` holds a backslash that is not \\n, \\t, \\s or \\\\" },
        .{ "a\td\tbuild\t-\t256\tstdout\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the exit `256` is not 0 to 255 or `nonzero`" },
        .{ "a\td\tbuild\t-\t0\tstdin\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the stream `stdin` is not stdout, stderr, output:LABEL or mode:LABEL" },
        .{ "a\td\tbuild\t-\t0\t-\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the stream `-` is not stdout, stderr, output:LABEL or mode:LABEL" },
        .{ "a\td\tbuild\t-\t0\toutput:t\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the stream `output:t` is not stdout, stderr, output:LABEL or mode:LABEL" },
        .{ "a\td\tbuild\t-\t0\tmode:t\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the stream `mode:t` is not stdout, stderr, output:LABEL or mode:LABEL" },
        .{ "a\td\tbuild\t-\t0\tmode://t\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the stream `mode://t` is not stdout, stderr, output:LABEL or mode:LABEL" },
        .{ "a\td\tbuild\t-\t0\toutput://t\tcontains\tx\tf.rs:1\n", "cases.tsv:1: the stream `output://t` is not stdout, stderr, output:LABEL or mode:LABEL" },
        .{ "a\td\tbuild\t-\t0\tstdout\tmatches\tx\tf.rs:1\n", "cases.tsv:1: the match `matches` is not contains, lacks, exact, hashed, golden, json, labels or exit" },
        .{ "a\td\tbuild\t-\t0\tstdout\texit\t-\tf.rs:1\n", "cases.tsv:1: the match exit reads no stream, and the stream is `stdout`, not -" },
        .{ "a\td\tbuild\t-\t0\t-\texit\tx\tf.rs:1\n", "cases.tsv:1: the match exit reads no text, and the text is `x`, not -" },
        .{ "a\td\tbuild\t-\t0\tstdout\tcontains\tx\\q\tf.rs:1\n", "cases.tsv:1: `x\\q` holds a backslash that is not \\n, \\t, \\s or \\\\" },
        .{ "a\td\tbuild\t-\t0\tstdout\tcontains\tx\\\tf.rs:1\n", "cases.tsv:1: `x\\` holds a backslash that is not \\n, \\t, \\s or \\\\" },
        .{ "a\td\tbuild\t-\t0\tstdout\tgolden\tout.json\tf.rs:1\n", "cases.tsv:1: the golden `out.json` is not a path under the data directory holding `golden`" },
        .{ "a\td\tbuild\t-\t0\tstdout\tgolden\t/golden.json\tf.rs:1\n", "cases.tsv:1: the golden `/golden.json` is not a path under the data directory holding `golden`" },
        .{ "a\td\tbuild\t-\t0\tstdout\tlabels\troot//a:a  root//b:b\tf.rs:1\n", "cases.tsv:1: `root//a:a  root//b:b` is not labels (cell//package:name) separated by one space" },
        .{ "a\td\tbuild\t-\t0\tstdout\tlabels\troot//a\tf.rs:1\n", "cases.tsv:1: `root//a` is not labels (cell//package:name) separated by one space" },
        .{ "a\td\tbuild\t-\t0\tstdout\tlabels\ta:a\tf.rs:1\n", "cases.tsv:1: `a:a` is not labels (cell//package:name) separated by one space" },
        .{ "a\td\tbuild\t-\t0\tstdout\tjson\t[1,\tf.rs:1\n", "cases.tsv:1: the text `[1,` is not JSON" },
        .{ "a\td\tbuild\t-\t0\tstdout\tjson\t\\q\tf.rs:1\n", "cases.tsv:1: the text `\\q` is not JSON" },
        .{ "a\td\tbuild\t-\t0\tstdout\tcontains\tx\tf.rs\n", "cases.tsv:1: the source `f.rs` is not FILE.rs:LINE" },
        .{ "a\td\tbuild\t-\t0\tstdout\tcontains\tx\tf.py:3\n", "cases.tsv:1: the source `f.py:3` is not FILE.rs:LINE" },
        .{ "a\td\tbuild\t-\t0\tstdout\tcontains\tx\tf.rs:0\n", "cases.tsv:1: the source `f.rs:0` is not FILE.rs:LINE" },
        .{ "a\td\tbuild\t-\t0\tstdout\tcontains\tx\tf.rs:x\n", "cases.tsv:1: the source `f.rs:x` is not FILE.rs:LINE" },
        .{ "a\td\tbuild\n", "cases.tsv:1: 3 fields, want 9, separated by tabs" },
    };
    for (cases) |c| try expectRefused(tables.cases, c[0], c[1]);
}

test "exclusions.tsv rows: each reason of the closed list read, and the refusal of another reason, a repeated id or a malformed source" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    const text = "# h\nx::y\tx.rs:3\tdaemon-only\tit restarts the daemon\nx::z\tx.rs:4\tlater:build\tthe engine has no `build` over a tree\n" ++
        "x::c\tx.rs:5\tconsole-only\tc\nx::l\tx.rs:6\trage/log-only\tl\nx::d\tx.rs:7\tlater:load-data\td\n";
    const xs = try tables.exclusions(arena.allocator(), text, &d);
    try t.expectEqual(@as(usize, 5), xs.len);
    try t.expectEqual(@as(usize, 2), xs[0].line);
    try t.expectEqualStrings("x::y", xs[0].id);
    try t.expectEqualStrings("x.rs:3", xs[0].source);
    try t.expectEqual(tables.Reason.daemon, xs[0].reason);
    try t.expectEqualStrings("it restarts the daemon", xs[0].why);
    try t.expectEqual(tables.Reason{ .later = .build }, xs[1].reason);
    try t.expectEqual(tables.Reason.console, xs[2].reason);
    try t.expectEqual(tables.Reason.log, xs[3].reason);
    try t.expectEqual(tables.Reason{ .later = .@"load-data" }, xs[4].reason);
    try expectRefused(tables.exclusions, "x\tx.rs:1\tdaemon-only\tw\nx\tx.rs:2\tdaemon-only\tw\n", "exclusions.tsv:2: the id x is on line 1 already");
    try expectRefused(tables.exclusions, "x\tx.rs\tdaemon-only\tw\n", "exclusions.tsv:1: the source `x.rs` is not FILE.rs:LINE");
    const closed = "is not daemon-only, console-only, rage/log-only or later:WORK (README.md)";
    try expectRefused(tables.exclusions, "x\tx.rs:1\tthe engine has no `build` over a tree\tw\n", "exclusions.tsv:1: the reason `the engine has no `build` over a tree` " ++ closed);
    try expectRefused(tables.exclusions, "x\tx.rs:1\tlater:soon\tw\n", "exclusions.tsv:1: the reason `later:soon` " ++ closed);
    try expectRefused(tables.exclusions, "x\tx.rs:1\tlater\tw\n", "exclusions.tsv:1: the reason `later` " ++ closed);
    try expectRefused(tables.exclusions, "x\tx.rs:1\tdaemon-only\n", "exclusions.tsv:1: 3 fields, want 4, separated by tabs");
}

test "the reasons: each written as exclusions.tsv writes it and read back, in the order the report counts them" {
    try t.expectEqual(3 + @typeInfo(tables.Later).@"enum".fields.len, tables.Reason.all.len);
    for (tables.Reason.all, 0..) |r, i| {
        try t.expectEqual(i, r.index());
        try t.expectEqual(r, tables.Reason.parse(r.text()).?);
    }
    try t.expectEqualStrings("daemon-only", tables.Reason.all[0].text());
    try t.expectEqualStrings("console-only", tables.Reason.all[1].text());
    try t.expectEqualStrings("rage/log-only", tables.Reason.all[2].text());
    try t.expectEqualStrings("later:audit", tables.Reason.all[3].text());
    try t.expectEqualStrings("later:buckconfig", tables.Reason.all[4].text());
    try t.expectEqualStrings("later:sub-packages", (tables.Reason{ .later = .@"sub-packages" }).text());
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
    const case = "a\td\tbuild x\t-\t0\tstdout\tcontains\ta\\nb\tf.rs:1\nb\td\tbuild\tp+=x\\n\tnonzero\tstderr\tgolden\tgolden/x\tf.rs:2\n" ++
        "j\td\tbuild\t-\t0\tstdout\tjson\t{\"a\": [1, 2.5]}\tf.rs:4\nl\td\tbuild\t-\t0\tstdout\tlabels\tr//a:a r//b:b\tf.rs:5\n";
    try sweep(tables.cases, case);
    try sweep(tables.cases, case ++ "c\td\tb\t-\t0\tstdout\tlacks\tq\\z\tf.rs:3\n");
    try sweep(tables.cases, "c\td\tb\t-\t0\tstdout\tjson\t[1,\tf.rs:3\n");
    try sweep(tables.exclusions, "x\tx.rs:1\tdaemon-only\tw\ny\tx.rs:2\tlater:query\tw\n");
    try sweep(tables.exclusions, "x\tx.rs:1\tdaemon-only\tw\nx\tx.rs:2\tdaemon-only\tw\n");
    try sweep(tables.exclusions, "x\tx.rs:1\tsoon\tw\n");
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
