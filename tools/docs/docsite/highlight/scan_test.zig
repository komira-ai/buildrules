//! scan.zig: the words a language knows, a number's bytes, a string or comment to its close (or to the line ending, or to the end), the
//! start of a line, and the two passes of collect, an allocation that fails included.

const std = @import("std");
const scan = @import("scan.zig");
const t = std.testing;

fn at(src: []const u8, pos: usize) scan.Scanner {
    return .{ .src = src, .pos = pos };
}

test "Words: keyword, literal, listed type, capitalised type, and none" {
    const w = scan.Words{ .keywords = &.{"fn"}, .literals = &.{"true"}, .types = &.{"u8"}, .camel_types = true };
    try t.expectEqual(scan.Kind.keyword, w.kind("fn").?);
    try t.expectEqual(scan.Kind.literal, w.kind("true").?);
    try t.expectEqual(scan.Kind.type, w.kind("u8").?);
    try t.expectEqual(scan.Kind.type, w.kind("HashMap").?);
    try t.expectEqual(null, w.kind("MAX"));
    try t.expectEqual(null, w.kind("F1"));
    try t.expectEqual(null, w.kind("x"));
    // Without camel_types a capitalised word is no type.
    const plain = scan.Words{ .types = &.{"u8"} };
    try t.expectEqual(null, plain.kind("HashMap"));
}

test "Words: any_case compares without regard to case, and only then" {
    const sql = scan.Words{ .keywords = &.{"SELECT"}, .any_case = true };
    try t.expectEqual(scan.Kind.keyword, sql.kind("select").?);
    try t.expectEqual(scan.Kind.keyword, sql.kind("SELECT").?);
    try t.expectEqual(null, sql.kind("selects"));
    const exact = scan.Words{ .keywords = &.{"SELECT"} };
    try t.expectEqual(null, exact.kind("select"));
}

test "camel: an upper-case first letter and a lower-case one after it" {
    try t.expect(scan.camel("Ab"));
    try t.expect(scan.camel("ABc"));
    try t.expect(!scan.camel("A"));
    try t.expect(!scan.camel("AB_1"));
    try t.expect(!scan.camel("aB"));
    try t.expect(!scan.camel("_A"));
}

test "isWordStart and isWord: letters, _, bytes of UTF-8, and digits after the first" {
    for ("azAZ_\x80\xff") |c| try t.expect(scan.isWordStart(c));
    for ("09$-. \x00") |c| try t.expect(!scan.isWordStart(c));
    for ("09aZ_\xc3") |c| try t.expect(scan.isWord(c));
    for ("-. \x00") |c| try t.expect(!scan.isWord(c));
}

test "at: the byte ahead, 0 past the end; done, startsWith and skip" {
    var s = at("ab", 0);
    try t.expectEqual('a', s.at(0));
    try t.expectEqual('b', s.at(1));
    try t.expectEqual(0, s.at(2));
    try t.expect(s.startsWith("ab"));
    try t.expect(!s.startsWith("abc"));
    try t.expect(!s.done());
    s.skip(1);
    try t.expectEqual(1, s.pos);
    s.skip(5);
    try t.expectEqual(2, s.pos);
    try t.expect(s.done());
}

test "lineEnd: stops before the line ending, or at the end" {
    var s = at("ab\ncd", 0);
    s.lineEnd();
    try t.expectEqual(2, s.pos);
    s.lineEnd();
    try t.expectEqual(2, s.pos);
    s.pos = 3;
    s.lineEnd();
    try t.expectEqual(5, s.pos);
}

test "word and known: a word's bytes, emitted only when the words know it" {
    var spans: [2]scan.Span = undefined;
    var s = scan.Scanner{ .src = "fn x1é+", .out = &spans };
    const w = scan.Words{ .keywords = &.{"fn"} };
    s.known(w);
    s.pos += 1;
    try t.expectEqualStrings("x1é", s.word());
    s.pos = 3;
    s.known(w);
    try t.expectEqual(1, s.count);
    try t.expectEqual(scan.Span{ .start = 0, .end = 2, .kind = .keyword }, spans[0]);
    try t.expectEqual('+', s.at(0));
}

test "through: past the close, an escaped close kept, the line ending, multiline, and the end" {
    var s = at("a\\\"b\"c", 0);
    s.through("\"", .{});
    try t.expectEqual(5, s.pos);
    s = at("a\\\"b\"c", 0);
    s.through("\"", .{ .escapes = false });
    try t.expectEqual(3, s.pos);
    s = at("ab\ncd\"", 0);
    s.through("\"", .{});
    try t.expectEqual(2, s.pos);
    s = at("ab\ncd\"x", 0);
    s.through("\"", .{ .multiline = true });
    try t.expectEqual(6, s.pos);
    s = at("ab*/", 0);
    s.through("*/", .{ .escapes = false });
    try t.expectEqual(4, s.pos);
    // A backslash before a line ending: not multiline, the line ending is not taken and the span stops; multiline, it is taken.
    s = at("a\\\nb\"", 0);
    s.through("\"", .{});
    try t.expectEqual(2, s.pos);
    s = at("a\\\nb\"", 0);
    s.through("\"", .{ .multiline = true });
    try t.expectEqual(5, s.pos);
    // Not closed: to the end, a backslash as the last byte included.
    s = at("ab\\", 0);
    s.through("\"", .{});
    try t.expectEqual(3, s.pos);
    s = at("ab", 0);
    s.through("\"", .{ .multiline = true });
    try t.expectEqual(2, s.pos);
}

test "string: three quotes over lines, one quote on its line, and triple off" {
    var s = at("\"\"\"a\n\"b\"\"\"c", 0);
    s.string('"', true, true);
    try t.expectEqual(10, s.pos);
    s = at("'a\\'b'c", 0);
    s.string('\'', true, true);
    try t.expectEqual(6, s.pos);
    s = at("'a\\'b'c", 0);
    s.string('\'', true, false);
    try t.expectEqual(4, s.pos);
    // With triple off, three quotes are an empty string and a quote.
    s = at("\"\"\"a", 0);
    s.string('"', false, true);
    try t.expectEqual(2, s.pos);
    s = at("\"a\nb\"", 0);
    s.string('"', true, true);
    try t.expectEqual(2, s.pos);
}

fn numberEnd(src: []const u8) !usize {
    var s = at(src, 0);
    s.number();
    return s.pos;
}

test "number: digits, letters and _, a . with a digit after it, and an exponent's sign" {
    try t.expectEqual(5, try numberEnd("1_000"));
    try t.expectEqual(5, try numberEnd("10u32+"));
    try t.expectEqual(4, try numberEnd("1.25.x"));
    try t.expectEqual(1, try numberEnd("1..2"));
    try t.expectEqual(1, try numberEnd("1.e"));
    try t.expectEqual(4, try numberEnd("1e+5"));
    try t.expectEqual(4, try numberEnd("1E-5"));
    try t.expectEqual(2, try numberEnd("1e+x"));
    try t.expectEqual(1, try numberEnd("1+2"));
    try t.expectEqual(1, try numberEnd("1-2"));
    try t.expectEqual(1, try numberEnd("1*2"));
    // In a hex number the exponent mark is p, and e is a digit.
    try t.expectEqual(6, try numberEnd("0x1p-3"));
    try t.expectEqual(6, try numberEnd("0X1P+3"));
    try t.expectEqual(4, try numberEnd("0x1e+2"));
    try t.expectEqual(2, try numberEnd("1p-3"));
}

test "lineStart: only blanks back to the line ending or the start" {
    const src = "a\n  b c\n\td";
    const s = at(src, 0);
    try t.expect(s.lineStart(0));
    try t.expect(s.lineStart(2));
    try t.expect(s.lineStart(4));
    try t.expect(!s.lineStart(6));
    try t.expect(s.lineStart(9));
    try t.expect(at("  x", 0).lineStart(2));
}

test "nextSolid: past blanks and line endings, 0 at the end" {
    try t.expectEqual(':', at(" \t\r\n:", 0).nextSolid());
    try t.expectEqual(0, at("x  \n", 1).nextSolid());
}

fn words(s: *scan.Scanner) void {
    while (!s.done()) {
        if (scan.isWordStart(s.src[s.pos])) {
            s.known(.{ .keywords = &.{"if"} });
        } else {
            s.pos += 1;
        }
    }
}

test "collect: counts, then writes into memory of exactly that size" {
    const a = t.allocator;
    const got = try scan.collect(a, "if x if", words);
    defer a.free(got);
    try t.expectEqualSlices(scan.Span, &.{
        .{ .start = 0, .end = 2, .kind = .keyword },
        .{ .start = 5, .end = 7, .kind = .keyword },
    }, got);
    const none = try scan.collect(a, "", words);
    defer a.free(none);
    try t.expectEqual(0, none.len);
}

test "collect: an allocation that fails is returned as OutOfMemory" {
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, scan.collect(failing.allocator(), "if", words));
}
