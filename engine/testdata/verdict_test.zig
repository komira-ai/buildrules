//! The judgement of one run: the exit first, then each kind of match, each failure's exact message; Buck2's golden comparison; the line
//! split and the CI-label filter it rests on.

const std = @import("std");
const t = std.testing;
const tables = @import("tables.zig");
const verdict = @import("verdict.zig");
const kit = @import("kit_test.zig");

fn case(exit: tables.Exit, stream: ?tables.Stream, match: tables.Match, text: []const u8) tables.Case {
    return .{ .line = 1, .id = "x", .dir = "d", .argv = &.{"targets"}, .setup = null, .exit = exit, .stream = stream, .match = match, .text = text, .source = "x.rs:1" };
}

/// The verdict of `c` on `got` (null: passed), with the golden `golden`.
fn judged(a: std.mem.Allocator, c: tables.Case, got: verdict.Outcome, golden: []const u8) !?[]const u8 {
    return verdict.judge(a, c, got, golden);
}

test "a contains or exact match one character off fails, naming the text or the byte where it differs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got: verdict.Outcome = .{ .exit = 0, .stdout = "root//:hello\n", .stderr = "" };
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .stdout, .contains, "root//:hello"), got, ""));
    try t.expectEqualStrings("stdout does not contain `root//:hellp`", (try judged(a, case(.{ .code = 0 }, .stdout, .contains, "root//:hellp"), got, "")).?);
    try t.expectEqualStrings("stdout does not contain `root//:hello!`", (try judged(a, case(.{ .code = 0 }, .stdout, .contains, "root//:hello!"), got, "")).?);
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .stdout, .exact, "root//:hello\n"), got, ""));
    try t.expectEqualStrings("stdout differs from the expected text at byte 11", (try judged(a, case(.{ .code = 0 }, .stdout, .exact, "root//:hellO\n"), got, "")).?);
    // One character more, and one fewer: the shorter text's length is where they differ.
    try t.expectEqualStrings("stdout differs from the expected text at byte 13", (try judged(a, case(.{ .code = 0 }, .stdout, .exact, "root//:hello\n\n"), got, "")).?);
    try t.expectEqualStrings("stdout differs from the expected text at byte 12", (try judged(a, case(.{ .code = 0 }, .stdout, .exact, "root//:hello"), got, "")).?);
}

test "lacks passes on an absent text and fails, naming it, on a present one; stderr is read when the case says so" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got: verdict.Outcome = .{ .exit = 0, .stdout = "out", .stderr = "print me\n" };
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .stdout, .lacks, "print me"), got, ""));
    try t.expectEqualStrings("stderr contains `print me`", (try judged(a, case(.{ .code = 0 }, .stderr, .lacks, "print me"), got, "")).?);
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .stderr, .contains, "print me"), got, ""));
}

test "the exit is judged before the stream: a wrong code, a zero where any nonzero is wanted, with stderr's first line when there is one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const contains = case(.{ .code = 0 }, .stdout, .contains, "x");
    try t.expectEqualStrings("exit 1, want 0", (try judged(a, contains, .{ .exit = 1, .stdout = "x", .stderr = "" }, "")).?);
    try t.expectEqualStrings("exit 2, want 0 (stderr: unknown flag --x | usage)", (try judged(a, contains, .{ .exit = 2, .stdout = "x", .stderr = "unknown flag --x\nusage\n" }, "")).?);
    try t.expectEqualStrings("exit 1, want 0 (stderr: no newline)", (try judged(a, contains, .{ .exit = 1, .stdout = "x", .stderr = "no newline" }, "")).?);
    const failure = case(.nonzero, .stderr, .contains, "boom");
    try t.expectEqualStrings("exit 0, want nonzero", (try judged(a, failure, .{ .exit = 0, .stdout = "", .stderr = "" }, "")).?);
    try t.expectEqual(null, try judged(a, failure, .{ .exit = 3, .stdout = "", .stderr = "boom" }, ""));
    try t.expectEqualStrings("exit 1, want 7", (try judged(a, case(.{ .code = 7 }, .stdout, .lacks, "x"), .{ .exit = 1, .stdout = "", .stderr = "" }, "")).?);
}

test "a golden matches the output with Buck2's header, line ends and CI labels as golden() compares them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = verdict.golden_header;
    try t.expect(try verdict.goldenMatches(a, "[\n  \"a\"\n]\n", h ++ "[\n  \"a\"\n]\n"));
    // Output without a final newline: golden() ends every line with one.
    try t.expect(try verdict.goldenMatches(a, "x", h ++ "x\n"));
    // `\r\n` output against a `\n` golden.
    try t.expect(try verdict.goldenMatches(a, "x\r\ny\r\n", h ++ "x\ny\n"));
    // A CI label in either text is dropped before the comparison.
    try t.expect(try verdict.goldenMatches(a, "[\n  \"ci:linux\",\n  \"a\"\n]\n", h ++ "[\n  \"a\"\n]\n"));
    try t.expect(try verdict.goldenMatches(a, "[\n  \"a\"\n]\n", h ++ "[\n\t\"ci:mac\"\n  \"a\"\n]\n"));
    // Without the header, one character off, or a line more: no match.
    try t.expect(!try verdict.goldenMatches(a, "x\n", "x\n"));
    try t.expect(!try verdict.goldenMatches(a, "x\n", h ++ "y\n"));
    try t.expect(!try verdict.goldenMatches(a, "x\n", h ++ "x\nx\n"));
    const golden = case(.{ .code = 0 }, .stdout, .golden, "golden/out.json");
    try t.expectEqual(null, try judged(a, golden, .{ .exit = 0, .stdout = "x\n", .stderr = "" }, h ++ "x\n"));
    try t.expectEqualStrings("stdout differs from the golden golden/out.json", (try judged(a, golden, .{ .exit = 0, .stdout = "y\n", .stderr = "" }, h ++ "x\n")).?);
}

test "hashed compares the stream, each configuration hash <HASH>, exactly with the text, and names the byte where they differ" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got: verdict.Outcome = .{ .exit = 0, .stdout = "root//:gum (root//:p#80a6d043e3330ec7)\n", .stderr = "" };
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .stdout, .hashed, "root//:gum (root//:p#<HASH>)\n"), got, ""));
    // A second line, or the hash itself as the text, is another text.
    try t.expectEqualStrings("stdout, each hash <HASH>, differs from the expected text at byte 29", (try judged(a, case(.{ .code = 0 }, .stdout, .hashed, "root//:gum (root//:p#<HASH>)\nroot//:x\n"), got, "")).?);
    try t.expectEqualStrings("stdout, each hash <HASH>, differs from the expected text at byte 21", (try judged(a, case(.{ .code = 0 }, .stdout, .hashed, "root//:gum (root//:p#80a6d043e3330ec7)\n"), got, "")).?);
}

test "replaceHash replaces sixteen lowercase hex digits between word boundaries, and nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "", "" },
        .{ "0123456789abcdef", "<HASH>" },
        .{ "#0123456789abcdef)", "#<HASH>)" },
        .{ "0123456789abcdef 0123456789abcdef", "<HASH> <HASH>" },
        // Fifteen and seventeen digits, an upper-case digit: no hash.
        .{ "#0123456789abcde)", "#0123456789abcde)" },
        .{ "#0123456789abcdef0)", "#0123456789abcdef0)" },
        .{ "#0123456789abcdeF)", "#0123456789abcdeF)" },
        // A word character on either side: a letter, a digit, `_`, a byte of a character beyond ASCII.
        .{ "x0123456789abcdef", "x0123456789abcdef" },
        .{ "0123456789abcdef_", "0123456789abcdef_" },
        .{ "\xc3\xa90123456789abcdef", "\xc3\xa90123456789abcdef" },
        .{ "0123456789abcdefg", "0123456789abcdefg" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], try verdict.replaceHash(a, c[0]));
}

test "exit reads no stream: the exit status alone passes or fails the case" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const failure = case(.nonzero, null, .exit, "");
    try t.expectEqual(null, try judged(a, failure, .{ .exit = 1, .stdout = "anything", .stderr = "at all" }, ""));
    try t.expectEqualStrings("exit 0, want nonzero", (try judged(a, failure, .{ .exit = 0, .stdout = "", .stderr = "" }, "")).?);
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, null, .exit, ""), .{ .exit = 0, .stdout = "", .stderr = "" }, ""));
}

test "json passes on the same value however it is spaced or its keys ordered, and fails on another value or on text that is not JSON" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty = case(.{ .code = 0 }, .stdout, .json, "[]");
    try t.expectEqual(null, try judged(a, empty, .{ .exit = 0, .stdout = "[\n]\n", .stderr = "" }, ""));
    try t.expectEqualStrings("stdout is another JSON value than `[]`", (try judged(a, empty, .{ .exit = 0, .stdout = "[{}]", .stderr = "" }, "")).?);
    try t.expectEqualStrings("stdout is not JSON", (try judged(a, empty, .{ .exit = 0, .stdout = "[", .stderr = "" }, "")).?);
    const object = case(.{ .code = 0 }, .stderr, .json, "{\"a\": [1, 2.5, \"s\", true, null], \"b\": {}}");
    try t.expectEqual(null, try judged(a, object, .{ .exit = 0, .stdout = "", .stderr = "{\"b\":{},\"a\":[1.0,2.5,\"s\",true,null]}" }, ""));
    try t.expectEqualStrings("stderr is another JSON value than `{\"a\": [1, 2.5, \"s\", true, null], \"b\": {}}`", (try judged(a, object, .{ .exit = 0, .stdout = "", .stderr = "{\"a\":[1,2.5,\"s\",true,null],\"c\":{}}" }, "")).?);
    // A case whose text is not JSON (the table refuses one) fails, never passes.
    try t.expectEqualStrings("the case's text `[` is not JSON", (try judged(a, case(.{ .code = 0 }, .stdout, .json, "["), .{ .exit = 0, .stdout = "[]", .stderr = "" }, "")).?);
}

test "jsonEqual: each kind of value equal to itself and to nothing of another kind or value" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const texts = [_][]const u8{ "null", "true", "false", "1", "2", "1.5", "2.5", "123456789012345678901234567890", "123456789012345678901234567891", "\"s\"", "\"t\"", "[1]", "[2]", "[1, 1]", "{\"a\": 1}", "{\"a\": 2}", "{\"b\": 1}", "{\"a\": 1, \"b\": 1}" };
    var values: [texts.len]std.json.Value = undefined;
    for (texts, &values) |x, *v| v.* = try std.json.parseFromSliceLeaky(std.json.Value, a, x, .{});
    try t.expect(values[7] == .number_string);
    for (values, 0..) |x, i| {
        for (values, 0..) |y, j| try t.expectEqual(i == j, verdict.jsonEqual(x, y));
    }
    // An integer and a float are one number when the float is that integer, either way round.
    const one = try std.json.parseFromSliceLeaky(std.json.Value, a, "1.0", .{});
    try t.expect(verdict.jsonEqual(values[3], one));
    try t.expect(verdict.jsonEqual(one, values[3]));
    try t.expect(!verdict.jsonEqual(one, values[4]));
}

test "labels reads the targets as target_list() does, from a JSON array or JSON lines, sorted, and fails naming both lists" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const array = "[\n  {\"buck.package\": \"root//b\", \"name\": \"b\"},\n  {\"name\": \"a\", \"buck.package\": \"prelude//a\"}\n]\n";
    const lines = "{\"buck.package\": \"root//b\", \"name\": \"b\"}\n\n{\"buck.package\": \"prelude//a\", \"name\": \"a\"}\n";
    // The case's labels in any order: the targets are compared sorted.
    const two = case(.{ .code = 0 }, .stdout, .labels, "root//b:b prelude//a:a");
    try t.expectEqual(null, try judged(a, two, .{ .exit = 0, .stdout = array, .stderr = "" }, ""));
    try t.expectEqual(null, try judged(a, two, .{ .exit = 0, .stdout = lines, .stderr = "" }, ""));
    try t.expectEqualStrings("stdout lists the targets `prelude//a:a root//b:b`, want `prelude//a:a`", (try judged(a, case(.{ .code = 0 }, .stdout, .labels, "prelude//a:a"), .{ .exit = 0, .stdout = array, .stderr = "" }, "")).?);
    try t.expectEqualStrings("stdout lists the targets ``, want `prelude//a:a`", (try judged(a, case(.{ .code = 0 }, .stdout, .labels, "prelude//a:a"), .{ .exit = 0, .stdout = "[]", .stderr = "" }, "")).?);
    const not_targets = "stdout is not targets as JSON: each needs a `buck.package` and a `name`";
    for ([_][]const u8{ "[", "{}", "[1]", "[{\"name\": \"a\"}]", "[{\"buck.package\": \"r//a\"}]", "[{\"buck.package\": 1, \"name\": \"a\"}]", "[{\"buck.package\": \"r//a\", \"name\": 1}]", "{\"name\": \"a\"\n", "root//:t\n" }) |out| {
        try t.expectEqualStrings(not_targets, (try judged(a, two, .{ .exit = 0, .stdout = out, .stderr = "" }, "")).?);
    }
}

test "lines split at every break Python's splitlines knows, and nowhere else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try verdict.splitLines(a, "a\nb\rc\r\nd\x0be\x0cf\x1cg\x1dh\x1ei\xc2\x85j\xe2\x80\xa8k\xe2\x80\xa9l");
    const want = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l" };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
    // Lead bytes that start another character, and a lone `\r` at the end.
    const other = try verdict.splitLines(a, "\xc2\xa9\xe2\x80\x94\xe2\x82\xac\r");
    try t.expectEqual(@as(usize, 1), other.len);
    try t.expectEqualStrings("\xc2\xa9\xe2\x80\x94\xe2\x82\xac", other[0]);
    try t.expectEqual(@as(usize, 0), (try verdict.splitLines(a, "")).len);
    try t.expectEqual(@as(usize, 2), (try verdict.splitLines(a, "\n\n")).len);
}

test "a CI label is a quoted ci: string alone on its line, with an optional comma" {
    for ([_][]const u8{ "\"ci:x\"", "  \"ci:linux\",", "\t\"ci:\"" }) |l| try t.expect(verdict.isCiLabel(l));
    for ([_][]const u8{ "\"cix\"", "\"ci:x\",,", "\"ci:x\" ", "\"ci:x", "x \"ci:x\"", "\"ci:x\"]" }) |l| try t.expect(!verdict.isCiLabel(l));
}

test "a judgement answers OutOfMemory, never a wrong verdict, when an allocation fails" {
    const h = verdict.golden_header;
    const runs = [_]struct { c: tables.Case, got: verdict.Outcome, golden: []const u8 }{
        .{ .c = case(.{ .code = 0 }, .stdout, .contains, "y"), .got = .{ .exit = 1, .stdout = "", .stderr = "e\n" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .contains, "y"), .got = .{ .exit = 1, .stdout = "", .stderr = "" }, .golden = "" },
        .{ .c = case(.nonzero, .stdout, .contains, "y"), .got = .{ .exit = 0, .stdout = "", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .contains, "y"), .got = .{ .exit = 0, .stdout = "x", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .lacks, "x"), .got = .{ .exit = 0, .stdout = "x", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .exact, "y"), .got = .{ .exit = 0, .stdout = "x", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .hashed, "y"), .got = .{ .exit = 0, .stdout = "x 0123456789abcdef", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .golden, "golden/g"), .got = .{ .exit = 0, .stdout = "x\n\"ci:a\"\n", .stderr = "" }, .golden = h ++ "y\n" },
        .{ .c = case(.{ .code = 0 }, .stdout, .golden, "golden/g"), .got = .{ .exit = 0, .stdout = "x", .stderr = "" }, .golden = h ++ "y" },
        .{ .c = case(.{ .code = 0 }, .stdout, .json, "[1]"), .got = .{ .exit = 0, .stdout = "[2]", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .json, "[1]"), .got = .{ .exit = 0, .stdout = "[", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .json, "["), .got = .{ .exit = 0, .stdout = "[1]", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .labels, "r//a:a r//b:b"), .got = .{ .exit = 0, .stdout = "[{\"buck.package\":\"r//a\",\"name\":\"a\"}]", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .labels, "r//a:a"), .got = .{ .exit = 0, .stdout = "[", .stderr = "" }, .golden = "" },
        .{ .c = case(.{ .code = 0 }, .stdout, .labels, "r//a:a"), .got = .{ .exit = 0, .stdout = "{\"buck.package\":\"r//a\",\"name\":\"b\"}\n{\"x", .stderr = "" }, .golden = "" },
    };
    for (runs) |r| {
        var fa = kit.Failing.init();
        defer fa.deinit();
        while (true) {
            const why = verdict.judge(fa.allocator(), r.c, r.got, r.golden) catch continue;
            try t.expect(why != null);
            break;
        }
    }
    // And a passing judgement of each match that allocates answers OutOfMemory, then null.
    const passing = [_]struct { c: tables.Case, out: []const u8 }{
        .{ .c = case(.{ .code = 0 }, .stdout, .json, "{\"a\": [1]}"), .out = "{\"a\":[1]}" },
        .{ .c = case(.{ .code = 0 }, .stdout, .hashed, "p#<HASH>"), .out = "p#0123456789abcdef" },
        .{ .c = case(.{ .code = 0 }, .stdout, .labels, "r//b:b r//a:a"), .out = "{\"buck.package\":\"r//a\",\"name\":\"a\"}\n{\"buck.package\":\"r//b\",\"name\":\"b\"}\n" },
        .{ .c = case(.{ .code = 0 }, .stdout, .labels, "r//a:a"), .out = "[{\"buck.package\":\"r//a\",\"name\":\"a\"}]" },
    };
    for (passing) |r| {
        var fa = kit.Failing.init();
        defer fa.deinit();
        while (true) {
            const why = verdict.judge(fa.allocator(), r.c, .{ .exit = 0, .stdout = r.out, .stderr = "" }, "") catch continue;
            try t.expectEqual(null, why);
            break;
        }
    }
}

const build = @import("build.zig");

test "output:LABEL and mode:LABEL read the one default output of a target the build made; a label with no cell is the root cell's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: build.Built = .{ .a = a, .root = "root" };
    try b.made.append(a, .{ .label = "root//p:t", .outputs = &.{.{ .path = "buck-out/t", .what = .{ .file = .{ .mode = 0o755, .bytes = "hi\n" } } }} });
    const got: verdict.Outcome = .{ .exit = 0, .stdout = "", .stderr = "", .built = &b };
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .{ .output = "//p:t" }, .exact, "hi\n"), got, ""));
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .{ .output = "root//p:t" }, .contains, "hi"), got, ""));
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .{ .mode = "//p:t" }, .exact, "755"), got, ""));
    try t.expectEqualStrings("the mode of the default output of //p:t differs from the expected text at byte 0", (try judged(a, case(.{ .code = 0 }, .{ .mode = "//p:t" }, .exact, "644"), got, "")).?);
    try t.expectEqualStrings("the default output of //p:t differs from the expected text at byte 2", (try judged(a, case(.{ .code = 0 }, .{ .output = "//p:t" }, .exact, "hi"), got, "")).?);
    // A mode below 0o100 keeps its three digits.
    var low: build.Built = .{ .a = a, .root = "root" };
    try low.made.append(a, .{ .label = "root//p:t", .outputs = &.{.{ .path = "t", .what = .{ .file = .{ .mode = 0o44, .bytes = "" } } }} });
    try t.expectEqual(null, try judged(a, case(.{ .code = 0 }, .{ .mode = "//p:t" }, .exact, "044"), .{ .exit = 0, .stdout = "", .stderr = "", .built = &low }, ""));
}

test "output:LABEL fails, saying why, with no build, no such target, not one default output, or one that is no file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: build.Built = .{ .a = a, .root = "root" };
    try b.made.append(a, .{ .label = "root//:none", .outputs = &.{} });
    try b.made.append(a, .{ .label = "root//:dir", .outputs = &.{.{ .path = "d", .what = .directory }} });
    try b.made.append(a, .{ .label = "root//:link", .outputs = &.{.{ .path = "l", .what = .{ .symlink = "x" } }} });
    try b.made.append(a, .{ .label = "root//:part", .outputs = &.{.{ .path = "d/x", .what = .inside }} });
    const got: verdict.Outcome = .{ .exit = 0, .stdout = "", .stderr = "", .built = &b };
    const cases = [_]struct { label: []const u8, why: []const u8 }{
        .{ .label = "//:other", .why = "the build made no target //:other" },
        .{ .label = "//:none", .why = "//:none has 0 default outputs, not one" },
        .{ .label = "//:dir", .why = "the default output of //:dir is a directory, not a file" },
        .{ .label = "//:link", .why = "the default output of //:link is a symbolic link, not a file" },
        .{ .label = "//:part", .why = "the default output of //:part is a path inside a directory output, which the harness does not read" },
    };
    for (cases) |c| {
        try t.expectEqualStrings(c.why, (try judged(a, case(.{ .code = 0 }, .{ .output = c.label }, .exact, ""), got, "")).?);
        try t.expectEqualStrings(c.why, (try judged(a, case(.{ .code = 0 }, .{ .mode = c.label }, .exact, ""), got, "")).?);
    }
    try t.expectEqualStrings("the command is no build: it made no outputs", (try judged(a, case(.{ .code = 0 }, .{ .output = "//:t" }, .exact, ""), .{ .exit = 0, .stdout = "", .stderr = "" }, "")).?);
    // The exit is judged first: a failed build reads no output.
    try t.expectEqualStrings("exit 1, want 0", (try judged(a, case(.{ .code = 0 }, .{ .output = "//:t" }, .exact, ""), .{ .exit = 1, .stdout = "", .stderr = "" }, "")).?);
}

test "output:LABEL and mode:LABEL: under each allocation's failure in turn a verdict is out of memory, and the first with memory enough is the whole one (defect: a failure taken for a verdict)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b: build.Built = .{ .a = a, .root = "root" };
    try b.made.append(a, .{ .label = "root//p:t", .outputs = &.{.{ .path = "t", .what = .{ .file = .{ .mode = 0o755, .bytes = "hi\n" } } }} });
    try b.made.append(a, .{ .label = "root//:none", .outputs = &.{} });
    try b.made.append(a, .{ .label = "root//:dir", .outputs = &.{.{ .path = "d", .what = .directory }} });
    try b.made.append(a, .{ .label = "root//:link", .outputs = &.{.{ .path = "l", .what = .{ .symlink = "x" } }} });
    try b.made.append(a, .{ .label = "root//:part", .outputs = &.{.{ .path = "d/x", .what = .inside }} });
    const got: verdict.Outcome = .{ .exit = 0, .stdout = "", .stderr = "", .built = &b };
    const cases = [_]tables.Case{
        case(.{ .code = 0 }, .{ .output = "//p:t" }, .exact, "hi"),
        case(.{ .code = 0 }, .{ .mode = "//p:t" }, .exact, "644"),
        case(.{ .code = 0 }, .{ .mode = "//p:t" }, .exact, "755"),
        case(.{ .code = 0 }, .{ .output = "//:other" }, .exact, ""),
        case(.{ .code = 0 }, .{ .output = "//:none" }, .exact, ""),
        case(.{ .code = 0 }, .{ .output = "//:dir" }, .exact, ""),
        case(.{ .code = 0 }, .{ .mode = "//:link" }, .exact, ""),
        case(.{ .code = 0 }, .{ .output = "//:part" }, .exact, ""),
    };
    for (cases) |c| {
        const want = try judged(a, c, got, "");
        var fa = kit.Failing.init();
        defer fa.deinit();
        while (fa.i < 100_000) {
            const v = judged(fa.allocator(), c, got, "") catch |e| {
                try t.expectEqual(error.OutOfMemory, e);
                continue;
            };
            if (want) |w| try t.expectEqualStrings(w, v.?) else try t.expectEqual(null, v);
            break;
        } else return error.TestNeverHadMemoryEnough;
    }
}
