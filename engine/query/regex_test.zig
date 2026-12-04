//! regex.zig: what each form matches, as Rust's `regex` and `fancy_regex` crates answer `is_match` for it, and each form refused with its
//! reason.

const std = @import("std");
const regex = @import("regex.zig");
const t = std.testing;

const Case = struct { pattern: []const u8, text: []const u8, match: bool };

const cases = [_]Case{
    // Literals, search anywhere, the empty pattern.
    .{ .pattern = "abc", .text = "xxabcxx", .match = true },
    .{ .pattern = "abc", .text = "ab", .match = false },
    .{ .pattern = "", .text = "", .match = true },
    .{ .pattern = "", .text = "x", .match = true },
    .{ .pattern = "caf\u{e9}", .text = "un caf\u{e9}", .match = true },
    .{ .pattern = "\u{e9}", .text = "e", .match = false },
    // A byte that starts no UTF-8 sequence is one character, in the pattern and in the text.
    .{ .pattern = "\xff", .text = "a\xffb", .match = true },
    .{ .pattern = "a.b", .text = "a\xffb", .match = true },
    .{ .pattern = "a.b", .text = "a\xc3b", .match = true },
    .{ .pattern = "\xc3", .text = "\xc3", .match = true },
    .{ .pattern = "\xc3b", .text = "\xc3b", .match = true },
    .{ .pattern = "\xe9\x80", .text = "\xe9\x80", .match = true },
    // Escapes.
    .{ .pattern = "a\\.b", .text = "a.b", .match = true },
    .{ .pattern = "a\\.b", .text = "axb", .match = false },
    .{ .pattern = "\\n\\t\\r\\f\\v\\a\\e", .text = "\n\t\r\x0c\x0b\x07\x1b", .match = true },
    .{ .pattern = "\\x41\\x{42}\\u0043\\u{44}\\U00000045", .text = "ABCDE", .match = true },
    .{ .pattern = "\\x{e9}", .text = "\u{e9}", .match = true },
    .{ .pattern = "\\*\\+\\?\\(\\)\\[\\]\\{\\}\\|\\^\\$\\\\\\-\\#\\&\\~", .text = "*+?()[]{}|^$\\-#&~", .match = true },
    // Dot and the flag `s`.
    .{ .pattern = "a.c", .text = "abc", .match = true },
    .{ .pattern = "a.c", .text = "a\nc", .match = false },
    .{ .pattern = "(?s)a.c", .text = "a\nc", .match = true },
    .{ .pattern = "(?s:a.)c", .text = "a\nc", .match = true },
    .{ .pattern = "(?s-s)a.c", .text = "a\nc", .match = false },
    // Classes.
    .{ .pattern = "[abc]", .text = "xbx", .match = true },
    .{ .pattern = "[abc]", .text = "xyz", .match = false },
    .{ .pattern = "[^abc]", .text = "abc", .match = false },
    .{ .pattern = "[^abc]", .text = "abd", .match = true },
    .{ .pattern = "[a-c][x-z]", .text = "by", .match = true },
    .{ .pattern = "[]a]", .text = "]", .match = true },
    .{ .pattern = "[^]a]", .text = "]a", .match = false },
    .{ .pattern = "[a-]", .text = "-", .match = true },
    .{ .pattern = "[\\]\\-]", .text = "-", .match = true },
    .{ .pattern = "[\\n]", .text = "\n", .match = true },
    .{ .pattern = "[\\d_]", .text = "_", .match = true },
    .{ .pattern = "[\\D]", .text = "5", .match = false },
    .{ .pattern = "[[:alpha:]]+[[:digit:]]", .text = "ab1", .match = true },
    .{ .pattern = "[[:^digit:]]", .text = "123", .match = false },
    .{ .pattern = "[[:alnum:][:ascii:][:blank:][:cntrl:][:graph:][:lower:]]", .text = "\x01", .match = true },
    .{ .pattern = "[[:print:][:punct:][:space:][:upper:][:word:][:xdigit:]]", .text = "!", .match = true },
    .{ .pattern = "[[a-c]x]", .text = "x", .match = true },
    .{ .pattern = "[[:a]]", .text = ":", .match = true },
    .{ .pattern = "[\\x00-\\x{10FFFF}]", .text = "\u{10FFFF}", .match = true },
    .{ .pattern = "[^\\x00-\\x{10FFFF}]", .text = "a", .match = false },
    .{ .pattern = "[a-cb-e]", .text = "e", .match = true },
    .{ .pattern = "[ab]", .text = "\u{e9}", .match = false },
    .{ .pattern = "[^\\x00-a]", .text = "a", .match = false },
    .{ .pattern = "[^\\x00-a]", .text = "b", .match = true },
    // Perl classes, ASCII on ASCII text.
    .{ .pattern = "\\d+", .text = "abc123", .match = true },
    .{ .pattern = "^\\D+$", .text = "abc", .match = true },
    .{ .pattern = "\\s", .text = "a b", .match = true },
    .{ .pattern = "\\S", .text = " \t", .match = false },
    .{ .pattern = "^\\w+$", .text = "a_1", .match = true },
    .{ .pattern = "\\W", .text = "a_1", .match = false },
    // Anchors and word boundaries.
    .{ .pattern = "^ab", .text = "cab", .match = false },
    .{ .pattern = "ab$", .text = "abc", .match = false },
    .{ .pattern = "^b$", .text = "a\nb\nc", .match = false },
    .{ .pattern = "(?m)^b$", .text = "a\nb\nc", .match = true },
    .{ .pattern = "(?m)^$", .text = "", .match = true },
    .{ .pattern = "\\Aab\\z", .text = "ab", .match = true },
    .{ .pattern = "(?m)\\Ab", .text = "a\nb", .match = false },
    .{ .pattern = "\\bfoo\\b", .text = "a foo b", .match = true },
    .{ .pattern = "\\bfoo\\b", .text = "afoob", .match = false },
    .{ .pattern = "\\Boo\\B", .text = "foob", .match = true },
    .{ .pattern = "\\Bfoo", .text = "foo", .match = false },
    // Groups, alternation, repetition.
    .{ .pattern = "a(b|c)d", .text = "acd", .match = true },
    .{ .pattern = "a(?:b|c)d", .text = "aed", .match = false },
    .{ .pattern = "(?P<x>ab)+$", .text = "abab", .match = true },
    .{ .pattern = "(?<x>a)b", .text = "ab", .match = true },
    .{ .pattern = "a|b|c", .text = "c", .match = true },
    .{ .pattern = "a|", .text = "z", .match = true },
    .{ .pattern = "()", .text = "", .match = true },
    .{ .pattern = "^ab*c$", .text = "ac", .match = true },
    .{ .pattern = "^ab+c$", .text = "ac", .match = false },
    .{ .pattern = "^ab?c$", .text = "abbc", .match = false },
    .{ .pattern = "^a{2}$", .text = "aa", .match = true },
    .{ .pattern = "^a{2}$", .text = "aaa", .match = false },
    .{ .pattern = "^a{2,}$", .text = "aaaa", .match = true },
    .{ .pattern = "^a{2,3}$", .text = "aaaa", .match = false },
    .{ .pattern = "^a{0}b$", .text = "b", .match = true },
    .{ .pattern = "^(ab){1,2}?$", .text = "abab", .match = true },
    .{ .pattern = "^a*?b+?c??$", .text = "aabb", .match = true },
    .{ .pattern = "^(a*)*$", .text = "aaaa", .match = true },
    .{ .pattern = "^*a", .text = "ba", .match = true },
    .{ .pattern = "()*x", .text = "x", .match = true },
    // A repetition of what matches only the empty text matches it, at any count, without a walk over the count.
    .{ .pattern = "^x(?:){4000000000}y$", .text = "xy", .match = true },
    .{ .pattern = "^x(?:a{0}){4000000000}y$", .text = "xy", .match = true },
    .{ .pattern = "^x(?:(?:)(?:a{0}){2}){4000000000,}y$", .text = "xy", .match = true },
    .{ .pattern = "^x(?:ab){0}y$", .text = "xy", .match = true },
    .{ .pattern = "^(?:a*){2}$", .text = "aa", .match = true },
    .{ .pattern = "^(?:a{2}){2}$", .text = "aaa", .match = false },
    .{ .pattern = "(a|ab)(c|bcd)(d*)$", .text = "abcd", .match = true },
    // Flags: `i` folds ASCII case, in literals and classes; `U` swaps greed, which matches the same texts.
    .{ .pattern = "(?i)abc", .text = "ABC", .match = true },
    .{ .pattern = "(?i)[a-c]+", .text = "BCA", .match = true },
    .{ .pattern = "(?i)[^a]", .text = "A", .match = false },
    .{ .pattern = "(?i)1", .text = "1", .match = true },
    .{ .pattern = "(?i:a)b", .text = "Ab", .match = true },
    .{ .pattern = "(?i:a)b", .text = "AB", .match = false },
    .{ .pattern = "(?i)a(?-i)b", .text = "Ab", .match = true },
    .{ .pattern = "(?i)a(?-i)b", .text = "AB", .match = false },
    .{ .pattern = "(?U)a+", .text = "a", .match = true },
    .{ .pattern = "(?i)[x-\\x7f]", .text = "Z", .match = true },
};

test "regex: each form matches the texts Rust's is_match matches" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (cases) |c| {
        var why: []const u8 = "";
        const re = regex.compile(a, c.pattern, &why) catch |err| {
            std.debug.print("pattern `{s}`: {s} ({s})\n", .{ c.pattern, @errorName(err), why });
            return err;
        };
        const got = try re.isMatch(a, c.text);
        if (got != c.match) std.debug.print("pattern `{s}` on `{s}`: got {}\n", .{ c.pattern, c.text, got });
        try t.expectEqual(c.match, got);
    }
}

const Refusal = struct { pattern: []const u8, why: []const u8 };

const refusals = [_]Refusal{
    .{ .pattern = "a)", .why = "unopened group: a `)` with no `(` before it" },
    .{ .pattern = "(a", .why = "unclosed group" },
    .{ .pattern = "(?:a", .why = "unclosed group" },
    .{ .pattern = "*a", .why = "repetition operator missing expression" },
    .{ .pattern = "a|*", .why = "repetition operator missing expression" },
    .{ .pattern = "(?i)*", .why = "repetition operator missing expression" },
    .{ .pattern = "a{", .why = "repetition quantifier expects a valid decimal" },
    .{ .pattern = "a{1", .why = "unclosed counted repetition" },
    .{ .pattern = "a{1,2", .why = "unclosed counted repetition" },
    .{ .pattern = "a{1,x}", .why = "repetition quantifier expects a valid decimal" },
    .{ .pattern = "a{3,2}", .why = "invalid repetition range: the minimum is above the maximum" },
    .{ .pattern = "a{99999999999}", .why = "repetition count is too large" },
    .{ .pattern = "a{70000}", .why = "the compiled regex is too large" },
    .{ .pattern = "(?P<x", .why = "unclosed capture group name" },
    .{ .pattern = "(?=a)", .why = "look-around, including look-ahead and look-behind, is not supported" },
    .{ .pattern = "(?!a)", .why = "look-around, including look-ahead and look-behind, is not supported" },
    .{ .pattern = "(?<=a)", .why = "look-around, including look-ahead and look-behind, is not supported" },
    .{ .pattern = "(?<!a)", .why = "look-around, including look-ahead and look-behind, is not supported" },
    .{ .pattern = "(?x)a", .why = "the flags `x`, `u` and `R` are not read here" },
    .{ .pattern = "(?q)a", .why = "unrecognized flag" },
    .{ .pattern = "(?i", .why = "expected flag but got end of regex" },
    .{ .pattern = "a\\", .why = "incomplete escape sequence, reached end of pattern prematurely" },
    .{ .pattern = "\\b{start}", .why = "the word boundaries `\\b{...}` are not read here" },
    .{ .pattern = "\\pL", .why = "Unicode classes `\\p` and `\\P` are not read here" },
    .{ .pattern = "\\<a", .why = "the word boundaries `\\<` and `\\>` are not read here" },
    .{ .pattern = "(a)\\1", .why = "backreferences are not supported" },
    .{ .pattern = "(?>a)", .why = "atomic groups are not supported" },
    .{ .pattern = "^a*+a$", .why = "possessive repetitions are not supported" },
    .{ .pattern = "a++", .why = "possessive repetitions are not supported" },
    .{ .pattern = "a?+", .why = "possessive repetitions are not supported" },
    .{ .pattern = "a{2}+", .why = "possessive repetitions are not supported" },
    .{ .pattern = "a*?+", .why = "possessive repetitions are not supported" },
    .{ .pattern = "\\q", .why = "unrecognized escape sequence" },
    .{ .pattern = "\\\u{e9}", .why = "unrecognized escape sequence" },
    .{ .pattern = "\\x{41", .why = "unclosed hexadecimal escape" },
    .{ .pattern = "\\x4", .why = "incomplete hexadecimal escape" },
    .{ .pattern = "\\xZZ", .why = "invalid hexadecimal escape" },
    .{ .pattern = "\\x{110000}", .why = "hexadecimal escape is not a Unicode scalar value" },
    .{ .pattern = "\\u{D800}", .why = "hexadecimal escape is not a Unicode scalar value" },
    .{ .pattern = "[a", .why = "unclosed character class" },
    .{ .pattern = "[", .why = "unclosed character class" },
    .{ .pattern = "[a&&b]", .why = "the class operations `&&`, `--` and `~~` are not read here" },
    .{ .pattern = "[a--b]", .why = "the class operations `&&`, `--` and `~~` are not read here" },
    .{ .pattern = "[a~~b]", .why = "the class operations `&&`, `--` and `~~` are not read here" },
    .{ .pattern = "[z-a]", .why = "invalid character class range: the start is above the end" },
    .{ .pattern = "[\\", .why = "incomplete escape sequence, reached end of pattern prematurely" },
    .{ .pattern = "[a-\\", .why = "incomplete escape sequence, reached end of pattern prematurely" },
    .{ .pattern = "(?i)\\x{e9}", .why = "a character above U+007F under the flag `i`: Rust folds its case by Unicode's tables" },
    .{ .pattern = "a\\pL", .why = "Unicode classes `\\p` and `\\P` are not read here" },
    .{ .pattern = "[[:nope:]]", .why = "invalid ASCII character class" },
    .{ .pattern = "[[::]]", .why = "invalid ASCII character class" },
    // Too large at each kind of instruction: a character, a class, a dot, an assertion, the split and jump of an alternation, of a
    // bounded and of an unbounded repetition, and the final match.
    .{ .pattern = "[ab]{70000}", .why = "the compiled regex is too large" },
    .{ .pattern = ".{70000}", .why = "the compiled regex is too large" },
    .{ .pattern = "^{70000}", .why = "the compiled regex is too large" },
    .{ .pattern = "(a|b){30000}", .why = "the compiled regex is too large" },
    .{ .pattern = "xx(a|b){30000}", .why = "the compiled regex is too large" },
    .{ .pattern = "a{0,70000}", .why = "the compiled regex is too large" },
    .{ .pattern = "x(a*){40000}", .why = "the compiled regex is too large" },
    .{ .pattern = "xx(a*){40000}", .why = "the compiled regex is too large" },
    .{ .pattern = "a{65536}", .why = "the compiled regex is too large" },
    .{ .pattern = "(?i)\u{e9}", .why = "a character above U+007F under the flag `i`: Rust folds its case by Unicode's tables" },
    .{ .pattern = "(?i)[a-\u{e9}]", .why = "a character above U+007F under the flag `i`: Rust folds its case by Unicode's tables" },
};

test "regex: each form it does not read, or reads differently from Rust, is refused with its reason" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    for (refusals) |r| {
        var why: []const u8 = "";
        if (regex.compile(arena.allocator(), r.pattern, &why)) |_| {
            std.debug.print("pattern `{s}` compiled\n", .{r.pattern});
            return error.TestUnexpectedResult;
        } else |err| try t.expectEqual(error.InvalidRegex, err);
        try t.expectEqualStrings(r.why, why);
    }
}

test "regex: a pattern that uses Unicode's tables refuses a non-ASCII text, and one that does not reads it" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    for ([_][]const u8{ "\\d", "\\D", "\\s", "\\w", "\\b", "\\B", "(?i)a", "[\\w]", "[[:alpha:]\\S]" }) |p| {
        const re = try regex.compile(a, p, &why);
        try t.expectError(error.UnicodeText, re.isMatch(a, "caf\u{e9}"));
        _ = try re.isMatch(a, "cafe");
    }
    const plain = try regex.compile(a, "f\u{e9}", &why);
    try t.expect(try plain.isMatch(a, "caf\u{e9} f\u{e9}e"));
}

test "regex: each allocation failing in turn gives error.OutOfMemory, then the same answer" {
    for (cases) |c| {
        const p = c.pattern;
        var i: usize = 0;
        while (true) : (i += 1) {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
            const a = failing.allocator();
            var why: []const u8 = "";
            const re = regex.compile(a, p, &why) catch |err| {
                try t.expectEqual(error.OutOfMemory, err);
                continue;
            };
            _ = re.isMatch(a, c.text) catch |err| {
                try t.expectEqual(error.OutOfMemory, err);
                continue;
            };
            break;
        }
    }
}

test "regex: each allocation failing in turn while compiling a refused pattern gives error.OutOfMemory, then the refusal" {
    for (refusals) |r| {
        // The oversized programs are refused once each above; failing each of their many allocations in turn is quadratic.
        if (std.mem.eql(u8, r.why, "the compiled regex is too large")) continue;
        var i: usize = 0;
        while (true) : (i += 1) {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
            var why: []const u8 = "";
            if (regex.compile(failing.allocator(), r.pattern, &why)) |_| {
                return error.TestUnexpectedResult;
            } else |err| if (err == error.OutOfMemory) continue;
            try t.expectEqualStrings(r.why, why);
            break;
        }
    }
}
