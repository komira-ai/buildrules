//! report.zig: the order of a report, its exact bytes, the refusal of an absolute path, the exit status, and an allocation that fails.

const std = @import("std");
const report = @import("report.zig");
const Refusal = report.Refusal;
const t = std.testing;

fn r(file: []const u8, line: u32, code: []const u8, message: []const u8) Refusal {
    return .{ .file = file, .line = line, .code = code, .message = message };
}

test "report_sorted_by_file_line_code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Found in an order that is none of file, line or code: a writer that kept it would print b.md first.
    var found = [_]Refusal{
        r("docs/b.md", 1, "stale", "m"),
        r("docs/a.md", 12, "stale", "m"),
        r("docs/a.md", 3, "unknown", "m"),
        r("docs/a.md", 3, "missing", "y"),
        r("docs/a.md", 3, "missing", "x"),
    };
    const bytes = try report.render(a, &found);
    try t.expectEqualStrings("{\"refusals\":[" ++
        "{\"file\":\"docs/a.md\",\"line\":3,\"code\":\"missing\",\"message\":\"x\"}," ++
        "{\"file\":\"docs/a.md\",\"line\":3,\"code\":\"missing\",\"message\":\"y\"}," ++
        "{\"file\":\"docs/a.md\",\"line\":3,\"code\":\"unknown\",\"message\":\"m\"}," ++
        "{\"file\":\"docs/a.md\",\"line\":12,\"code\":\"stale\",\"message\":\"m\"}," ++
        "{\"file\":\"docs/b.md\",\"line\":1,\"code\":\"stale\",\"message\":\"m\"}" ++
        "]}\n", bytes);
    // The caller's slice is left in report order, and the lines follow it.
    try t.expectEqualStrings("docs/a.md:3:missing: x\n" ++
        "docs/a.md:3:missing: y\n" ++
        "docs/a.md:3:unknown: m\n" ++
        "docs/a.md:12:stale: m\n" ++
        "docs/b.md:1:stale: m\n", try report.lines(a, &found));
    // The same refusals found in another order give the same bytes.
    var again = [_]Refusal{ found[4], found[2], found[0], found[3], found[1] };
    try t.expectEqualStrings(bytes, try report.render(a, &again));
}

test "report order: each key decides only when the keys before it are equal" {
    const before = report.before;
    try t.expect(before({}, r("a", 9, "z", "z"), r("b", 1, "a", "a")));
    try t.expect(!before({}, r("b", 1, "a", "a"), r("a", 9, "z", "z")));
    try t.expect(before({}, r("a", 2, "z", "z"), r("a", 10, "a", "a")));
    try t.expect(!before({}, r("a", 10, "a", "a"), r("a", 2, "z", "z")));
    try t.expect(before({}, r("a", 1, "a", "z"), r("a", 1, "b", "a")));
    try t.expect(!before({}, r("a", 1, "b", "a"), r("a", 1, "a", "z")));
    try t.expect(before({}, r("a", 1, "a", "a"), r("a", 1, "a", "b")));
    try t.expect(!before({}, r("a", 1, "a", "b"), r("a", 1, "a", "a")));
    try t.expect(!before({}, r("a", 1, "a", "a"), r("a", 1, "a", "a")));
}

test "report_has_no_absolute_path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A file named by an absolute path is not written into a report, wherever it is in the list.
    var leaks = [_]Refusal{ r("docs/a.md", 1, "c", "m"), r("/abs/repo/docs/b.md", 2, "c", "m") };
    try t.expectError(error.AbsolutePath, report.render(a, &leaks));
    // A relative path is written as it was given, with no prefix.
    var ok = [_]Refusal{r("docs/b.md", 2, "c", "m")};
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"docs/b.md\",\"line\":2,\"code\":\"c\",\"message\":\"m\"}]}\n", try report.render(a, &ok));
}

test "exit_one_on_refusal_zero_on_none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var none = [_]Refusal{};
    try t.expectEqual(@as(u8, 0), report.exitCode(&none));
    try t.expectEqualStrings("{\"refusals\":[]}\n", try report.render(a, &none));
    try t.expectEqualStrings("", try report.lines(a, &none));
    const one = [_]Refusal{r("docs/a.md", 1, "c", "m")};
    try t.expectEqual(@as(u8, 1), report.exitCode(&one));
    const two = [_]Refusal{ r("docs/a.md", 1, "c", "m"), r("docs/a.md", 2, "c", "m") };
    try t.expectEqual(@as(u8, 1), report.exitCode(&two));
}

test "report strings: quote, backslash, newline and control bytes are escaped, other bytes kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var one = [_]Refusal{r("docs/\"q\".md", 4294967295, "c\\d", "a\nb\tc\x01d\x1f\x0be é")};
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"docs/\\\"q\\\".md\",\"line\":4294967295,\"code\":\"c\\\\d\"," ++
        "\"message\":\"a\\nb\\u0009c\\u0001d\\u001f\\u000be é\"}]}\n", try report.render(a, &one));
    var zero = [_]Refusal{r("a", 0, "c", "m")};
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"a\",\"line\":0,\"code\":\"c\",\"message\":\"m\"}]}\n", try report.render(a, &zero));
}

test "report: an allocation that fails is returned, not hidden" {
    var one = [_]Refusal{r("a", 1, "c", "m")};
    try t.expectError(error.OutOfMemory, report.render(t.failing_allocator, &one));
    try t.expectError(error.OutOfMemory, report.lines(t.failing_allocator, &one));
}

test "report: text that is not UTF-8 is not written, in any of file, code or message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bad_file = [_]Refusal{r("docs/\xff.md", 1, "c", "m")};
    try t.expectError(error.InvalidUtf8, report.render(a, &bad_file));
    var bad_code = [_]Refusal{r("docs/a.md", 1, "c\x80", "m")};
    try t.expectError(error.InvalidUtf8, report.render(a, &bad_code));
    var bad_message = [_]Refusal{r("docs/a.md", 1, "c", "cut \xc3")};
    try t.expectError(error.InvalidUtf8, report.render(a, &bad_message));
}
