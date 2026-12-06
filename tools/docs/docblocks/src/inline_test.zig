//! inline.zig: code spans, link destinations and titles, schemes, autolinks, escapes, percent-decoding and the text of a message, held to
//! CommonMark as cmark-gfm reads it. Each expectation is written by hand from the rules in the header of inline.zig.

const std = @import("std");
const inl = @import("inline.zig");
const t = std.testing;

test "isPunct is true for the 32 ASCII punctuation characters and nothing else" {
    const punct = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~";
    try t.expectEqual(@as(usize, 32), punct.len);
    for (punct) |c| try t.expect(inl.isPunct(c));
    for ("09azAZ \t\n\x00\x7f\x80\xff") |c| try t.expect(!inl.isPunct(c));
}

test "isSpace is true for space and the controls 9 to 13 only" {
    for (" \t\n\x0b\x0c\r") |c| try t.expect(inl.isSpace(c));
    for ("a0\x00\x08\x0e\x1f!\x7f\x80") |c| try t.expect(!inl.isSpace(c));
}

test "run counts the repeats of a byte at an index" {
    try t.expectEqual(@as(usize, 3), inl.run("aaab", 0, 'a'));
    try t.expectEqual(@as(usize, 2), inl.run("aaab", 1, 'a'));
    try t.expectEqual(@as(usize, 0), inl.run("aaab", 3, 'a'));
    try t.expectEqual(@as(usize, 2), inl.run("baa", 1, 'a'));
    try t.expectEqual(@as(usize, 0), inl.run("", 0, 'a'));
}

fn expectSpan(s: []const u8, i: usize, from: usize, to: usize, end: usize) !void {
    const sp = inl.span(s, i) orelse return error.NoSpan;
    try t.expectEqual(from, sp.from);
    try t.expectEqual(to, sp.to);
    try t.expectEqual(end, sp.end);
}

test "span is closed by the next run of backticks of the same length" {
    try expectSpan("`a`", 0, 1, 2, 3);
    try expectSpan("x`a`y", 1, 2, 3, 4);
    try expectSpan("``a`b``", 0, 2, 5, 7);
    try expectSpan("`a``b`", 0, 1, 5, 6);
    try expectSpan("```a``b```", 0, 3, 7, 10);
}

test "span is null when no run of the same length closes it" {
    try t.expect(inl.span("`a", 0) == null);
    try t.expect(inl.span("``a`", 0) == null);
    try t.expect(inl.span("`a``", 0) == null);
    try t.expect(inl.span("`", 0) == null);
    try t.expect(inl.span("``", 0) == null);
}

test "spanEnd is after the closing run, or after the opening run when there is none" {
    try t.expectEqual(@as(usize, 3), inl.spanEnd("`a`", 0));
    try t.expectEqual(@as(usize, 4), inl.spanEnd("x`a`y", 1));
    try t.expectEqual(@as(usize, 2), inl.spanEnd("``a", 0));
    try t.expectEqual(@as(usize, 3), inl.spanEnd("a``", 1));
    try t.expectEqual(@as(usize, 1), inl.spanEnd("`", 0));
}

fn expectSpanText(raw: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try inl.spanText(arena.allocator(), raw));
}

test "spanText turns each line ending into a space" {
    try expectSpanText("a\nb", "a b");
    try expectSpanText("a\rb", "a b");
    try expectSpanText("a\r\nb", "a  b");
    try expectSpanText("a\n\nb", "a  b");
}

test "spanText takes one space off each end only when both ends have one" {
    try expectSpanText(" a ", "a");
    try expectSpanText("  a  ", " a ");
    try expectSpanText("\na\n", "a");
    try expectSpanText(" a", " a");
    try expectSpanText("a ", "a ");
    try expectSpanText("abc", "abc");
    try expectSpanText("a", "a");
    try expectSpanText("", "");
}

test "spanText keeps a text of spaces whole" {
    try expectSpanText(" ", " ");
    try expectSpanText("   ", "   ");
    try expectSpanText("\n\n", "  ");
}

test "spanText without a line ending or a strip is the input itself" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const raw: []const u8 = "abc";
    const got = try inl.spanText(arena.allocator(), raw);
    try t.expect(got.ptr == raw.ptr);
    try t.expectEqual(@as(usize, 3), got.len);
    const stripped: []const u8 = " a ";
    const inner = try inl.spanText(arena.allocator(), stripped);
    try t.expect(inner.ptr == stripped.ptr + 1);
    try t.expectEqual(@as(usize, 1), inner.len);
}

fn expectDest(s: []const u8, j: usize, raw: []const u8, at: usize, end: usize) !void {
    const d = inl.destination(s, j) orelse return error.NoDestination;
    try t.expectEqualStrings(raw, d.raw);
    try t.expectEqual(at, d.at);
    try t.expectEqual(end, d.end);
}

fn expectNoDest(s: []const u8, j: usize) !void {
    try t.expect(inl.destination(s, j) == null);
}

test "destination: a bare destination ends at the closing parenthesis" {
    try expectDest("a)", 0, "a", 0, 2);
    try expectDest("[x](a)", 4, "a", 4, 6);
    try expectDest(")", 0, "", 0, 1);
    try expectDest("\xc3\xa9)", 0, "\xc3\xa9", 0, 3);
}

test "destination: white space before it, at most one line ending" {
    try expectDest("  a)", 0, "a", 2, 4);
    try expectDest("\ta)", 0, "a", 1, 3);
    try expectDest("\na)", 0, "a", 1, 3);
    try expectDest(" \n a )", 0, "a", 3, 6);
    try expectNoDest("\n\na)", 0);
    try expectNoDest("\r\na)", 0);
}

test "destination: parentheses of a bare destination are balanced" {
    try expectDest("a(b)c)", 0, "a(b)c", 0, 6);
    try expectDest("a(b(c))d)", 0, "a(b(c))d", 0, 9);
    try expectNoDest("a(b)", 0);
    try expectNoDest("a(", 0);
    try expectNoDest("a(b c)", 0);
}

test "destination: a backslash escapes punctuation and is a backslash before anything else" {
    try expectDest("a\\)b)", 0, "a\\)b", 0, 5);
    try expectDest("a\\(b)", 0, "a\\(b", 0, 5);
    try expectDest("a\\b)", 0, "a\\b", 0, 4);
    try expectDest("a\\\\)", 0, "a\\\\", 0, 4);
    try expectNoDest("a\\", 0);
}

test "destination: a control character or white space ends a bare destination" {
    try expectNoDest("a\x01b)", 0);
    try expectNoDest("a\x7fb)", 0);
    try expectNoDest("a\tb)", 0);
    try expectNoDest("a\x00)", 0);
}

test "destination: an angle destination may hold spaces and ends at the first unescaped greater-than" {
    try expectDest("<a b>)", 0, "a b", 0, 6);
    try expectDest("  <a>)", 0, "a", 2, 6);
    try expectDest("<>)", 0, "", 0, 3);
    try expectDest("<a\\>b>)", 0, "a\\>b", 0, 7);
    try expectDest("<a\\<b>)", 0, "a\\<b", 0, 7);
    try expectDest("<a\\b>)", 0, "a\\b", 0, 6);
    try expectDest("<a> )", 0, "a", 0, 5);
}

test "destination: an angle destination refuses a line ending, an unescaped less-than and a missing greater-than" {
    try expectNoDest("<a\nb>)", 0);
    try expectNoDest("<a<b>)", 0);
    try expectNoDest("<ab", 0);
    try expectNoDest("<", 0);
    try expectNoDest("<a\\", 0);
}

test "destination: a title in double quotes, single quotes or parentheses" {
    try expectDest("a \"t\")", 0, "a", 0, 6);
    try expectDest("a 't')", 0, "a", 0, 6);
    try expectDest("a (t))", 0, "a", 0, 6);
    try expectDest("<a> \"t\")", 0, "a", 0, 8);
    try expectDest("a \"t\" )", 0, "a", 0, 7);
    try expectDest("a\n\"t\"\n)", 0, "a", 0, 7);
    // A title needs white space before it, after `<a>` as after a bare destination: with none, this is no link.
    try expectNoDest("<a>\"t\")", 0);
}

test "destination: a backslash in a title keeps the quote from closing it" {
    try expectDest("a \"t\\\"u\")", 0, "a", 0, 9);
    try expectNoDest("a \"\\", 0);
}

test "destination: a bare destination takes a quote that follows it without white space" {
    try expectDest("a\"t\")", 0, "a\"t\"", 0, 5);
    try expectDest("a(b))", 0, "a(b)", 0, 5);
}

test "destination: a title that is not closed, or not followed by a closing parenthesis, is no link" {
    try expectNoDest("a \"t)", 0);
    try expectNoDest("a \"t\"", 0);
    try expectNoDest("a \"t\" x)", 0);
    try expectNoDest("a \"t\"  ", 0);
}

test "destination: what follows the destination must be a title or the closing parenthesis" {
    try expectNoDest("a x)", 0);
    try expectNoDest("a\tb)", 0);
    try expectNoDest("a", 0);
    try expectNoDest("a ", 0);
    try expectNoDest("", 0);
    try expectNoDest("<a>", 0);
}

fn expectScheme(s: []const u8, want: []const u8) !void {
    const got = inl.scheme(s) orelse return error.NoScheme;
    try t.expectEqualStrings(want, got);
}

test "scheme is a letter, then letters, digits, plus, dot or minus, then a colon" {
    try expectScheme("https://x", "https");
    try expectScheme("ab:", "ab");
    try expectScheme("a+.-1:x", "a+.-1");
    try expectScheme("a1:", "a1");
    try expectScheme("Z9:", "Z9");
}

test "scheme refuses one that is too short, too long, badly spelled or without a colon" {
    try t.expect(inl.scheme("") == null);
    try t.expect(inl.scheme("a") == null);
    try t.expect(inl.scheme("a:b") == null);
    try t.expect(inl.scheme(":x") == null);
    try t.expect(inl.scheme("1a:") == null);
    try t.expect(inl.scheme("+a:") == null);
    try t.expect(inl.scheme("ab_c:") == null);
    try t.expect(inl.scheme("a b:") == null);
    try t.expect(inl.scheme("abc") == null);
    try t.expect(inl.scheme("abc/d:") == null);
}

test "scheme is at most 32 characters" {
    const s32 = ("a" ** 32) ++ ":x";
    const s33 = ("a" ** 33) ++ ":x";
    try expectScheme(s32, "a" ** 32);
    try t.expect(inl.scheme(s33) == null);
    try expectScheme(("a" ** 31) ++ ":", "a" ** 31);
}

fn expectAuto(s: []const u8, i: usize, url: []const u8, end: usize) !void {
    const a = inl.autolink(s, i) orelse return error.NoAutolink;
    try t.expectEqualStrings(url, a.url);
    try t.expectEqual(end, a.end);
}

test "autolink: a URL between brackets, and where it ends" {
    try expectAuto("<https://example.com/a>", 0, "https://example.com/a", 23);
    try expectAuto("x <mailto:a@b.c> y", 2, "mailto:a@b.c", 16);
    try expectAuto("<ab:>", 0, "ab:", 5);
}

test "autolink refuses white space, controls and a less-than inside, and a missing greater-than" {
    try t.expect(inl.autolink("<http://a b>", 0) == null);
    try t.expect(inl.autolink("<http://a\tb>", 0) == null);
    try t.expect(inl.autolink("<http://a<b>", 0) == null);
    try t.expect(inl.autolink("<http://a\x01b>", 0) == null);
    try t.expect(inl.autolink("<http://a\x7fb>", 0) == null);
    try t.expect(inl.autolink("<http://a", 0) == null);
    try t.expect(inl.autolink("<ab:", 0) == null);
}

test "autolink refuses text without a scheme, an email address and a bare bracket" {
    try t.expect(inl.autolink("<abc>", 0) == null);
    try t.expect(inl.autolink("<a@b.c>", 0) == null);
    try t.expect(inl.autolink("<a:>", 0) == null);
    try t.expect(inl.autolink("<1a:b>", 0) == null);
    try t.expect(inl.autolink("<", 0) == null);
    try t.expect(inl.autolink("a <", 2) == null);
    try t.expect(inl.autolink("<" ++ ("a" ** 33) ++ ":x>", 0) == null);
}

fn expectUnescape(raw: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try inl.unescape(arena.allocator(), raw));
}

test "unescape takes the backslash off before punctuation only" {
    try expectUnescape("a\\(b", "a(b");
    try expectUnescape("\\*\\_x", "*_x");
    try expectUnescape("a\\\\b", "a\\b");
    try expectUnescape("a\\bc", "a\\bc");
    try expectUnescape("a\\", "a\\");
    try expectUnescape("\\", "\\");
    try expectUnescape("a\\ b", "a\\ b");
}

test "unescape without a backslash is the input itself" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const raw: []const u8 = "abc(d)";
    const got = try inl.unescape(arena.allocator(), raw);
    try t.expect(got.ptr == raw.ptr);
    try t.expectEqual(raw.len, got.len);
}

fn expectDecoded(raw: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try inl.percentDecode(arena.allocator(), raw));
}

test "percentDecode makes each percent and two hex digits the byte it stands for" {
    try expectDecoded("a%20b", "a b");
    try expectDecoded("%4A", "J");
    try expectDecoded("%4a", "J");
    try expectDecoded("%6a%6B", "jk");
    try expectDecoded("%41%42", "AB");
    try expectDecoded("x%4A", "xJ");
    try expectDecoded("%C3%A9", "\xc3\xa9");
    try expectDecoded("%00", "\x00");
    try expectDecoded("%FF", "\xff");
    try expectDecoded("%25", "%");
    try expectDecoded("%2541", "%41");
}

test "percentDecode leaves a percent that is not followed by two hex digits" {
    try expectDecoded("%zz", "%zz");
    try expectDecoded("%4z", "%4z");
    try expectDecoded("%z4", "%z4");
    try expectDecoded("100%", "100%");
    try expectDecoded("100%4", "100%4");
    try expectDecoded("%4", "%4");
    try expectDecoded("%", "%");
    try expectDecoded("a%%41", "a%A");
}

test "percentDecode without a percent is the input itself" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const raw: []const u8 = "a/b.md";
    const got = try inl.percentDecode(arena.allocator(), raw);
    try t.expect(got.ptr == raw.ptr);
    try t.expectEqual(raw.len, got.len);
}

fn expectShown(s: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try inl.shown(arena.allocator(), s));
}

test "shown is valid UTF-8 as it is" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const s: []const u8 = "a \xc3\xa9 \xe2\x82\xac \xf0\x9f\x98\x80";
    const got = try inl.shown(arena.allocator(), s);
    try t.expect(got.ptr == s.ptr);
    try t.expectEqual(s.len, got.len);
    try expectShown("", "");
}

test "shown replaces each byte that does not start a valid character with U+FFFD" {
    try expectShown("a\xffb", "a\u{FFFD}b");
    try expectShown("a\x80b", "a\u{FFFD}b");
    try expectShown("\xc0\x80", "\u{FFFD}\u{FFFD}");
}

test "shown replaces a sequence cut short at the end and a bad continuation" {
    try expectShown("a\xc3", "a\u{FFFD}");
    try expectShown("\xe2\x82", "\u{FFFD}\u{FFFD}");
    try expectShown("\xc3(", "\u{FFFD}(");
    try expectShown("\xe2\x82(", "\u{FFFD}\u{FFFD}(");
}

test "shown keeps the valid characters around the invalid bytes" {
    try expectShown("\xc3\xa9\xffz\xe2\x82", "\xc3\xa9\u{FFFD}z\u{FFFD}\u{FFFD}");
    try expectShown("\xe2\x82\xac\xf0\x9f\x98\x80\xff", "\xe2\x82\xac\xf0\x9f\x98\x80\u{FFFD}");
}

/// Runs `f(raw)` with the n-th allocation failing, for every n until it succeeds: each failure is `error.OutOfMemory`, and the success is `want`.
fn everyAllocationFails(comptime f: anytype, raw: []const u8, want: []const u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (f(failing.allocator(), raw)) |got| {
            try t.expectEqualStrings(want, got);
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    try everyAllocationFails(inl.spanText, "a\nb", "a b");
    try everyAllocationFails(inl.spanText, " a\r\n ", "a  ");
    try everyAllocationFails(inl.unescape, "\\a\\*b\\(c", "\\a*b(c");
    try everyAllocationFails(inl.percentDecode, "%41%42%43%44%45%46%47%48%49", "ABCDEFGHI");
    try everyAllocationFails(inl.percentDecode, "a%zz%20b", "a%zz b");
    try everyAllocationFails(inl.shown, "a\xffb\xc3", "a\u{FFFD}b\u{FFFD}");
    try everyAllocationFails(inl.shown, "\xc3\xa9\xff", "\xc3\xa9\u{FFFD}");
    // An invalid first byte: the replacement character is the first thing written, so its append is the one that allocates.
    try everyAllocationFails(inl.shown, "\xffa", "\u{FFFD}a");
}
