//! regex.zig: what each form matches, as Rust's `regex` and `fancy_regex` crates answer `is_match` for it, each form refused with its
//! reason, and `replaceAll` as the `regex` crate's `Regex::replace_all` answers it: the spans of leftmost-first matching, the groups, the
//! iteration over empty matches and the expansion of `$` references.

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

const Replacement = struct { pattern: []const u8, text: []const u8, with: []const u8, want: []const u8 };

const replacements = [_]Replacement{
    // Leftmost-first: the left side of an alternation wins over a longer match; the leftmost match wins over an earlier-listed one.
    .{ .pattern = "a|ab", .text = "ab", .with = "X", .want = "Xb" },
    .{ .pattern = "ab|a", .text = "ab", .with = "X", .want = "X" },
    .{ .pattern = "b|ab", .text = "ab", .with = "X", .want = "X" },
    .{ .pattern = "z", .text = "ab", .with = "X", .want = "ab" },
    // Greedy and lazy repetitions, and the flag `U` that swaps them.
    .{ .pattern = "a+", .text = "baaac", .with = "X", .want = "bXc" },
    .{ .pattern = "a+?", .text = "baaac", .with = "X", .want = "bXXXc" },
    .{ .pattern = "(?U)a+", .text = "baaac", .with = "X", .want = "bXXXc" },
    .{ .pattern = "(?U)a+?", .text = "baaac", .with = "X", .want = "bXc" },
    .{ .pattern = "(?U:a+)a", .text = "aaa", .with = "X", .want = "Xa" },
    .{ .pattern = "(?U)(?-U)a+", .text = "aaa", .with = "X", .want = "X" },
    .{ .pattern = "a{2,3}", .text = "aaaaa", .with = "X", .want = "XX" },
    .{ .pattern = "a{2,3}?", .text = "aaaaa", .with = "X", .want = "XXa" },
    .{ .pattern = "<.*>", .text = "<a><b>", .with = "X", .want = "X" },
    .{ .pattern = "<.*?>", .text = "<a><b>", .with = "X", .want = "XX" },
    .{ .pattern = "a?", .text = "ab", .with = "X", .want = "XbX" },
    .{ .pattern = "a??", .text = "ab", .with = "X", .want = "XaXbX" },
    // Numbered and named groups.
    .{ .pattern = "([a-z]+)-([a-z]+)", .text = "foo-bar", .with = "$2-$1", .want = "bar-foo" },
    .{ .pattern = "(?P<k>[a-z]+)=(?<v>[0-9]+)", .text = "x=12", .with = "${v}:$k", .want = "12:x" },
    .{ .pattern = "b+", .text = "abbc", .with = "[$0]", .want = "a[bb]c" },
    .{ .pattern = "((a)(b))", .text = "ab", .with = "$3$2$1", .want = "baab" },
    .{ .pattern = "(?:a)(b)", .text = "ab", .with = "$1", .want = "b" },
    .{ .pattern = "(a)(?P<n>b)", .text = "ab", .with = "$2=$n", .want = "b=b" },
    .{ .pattern = "(a|ab)(c|bcd)(d*)", .text = "abcd", .with = "[$1|$2|$3]", .want = "[a|bcd|]" },
    .{ .pattern = "(a)|(b)", .text = "b", .with = "[$1][$2]", .want = "[][b]" },
    // A group in a repetition holds its last iteration, and what an earlier iteration set stays when a later one does not set it.
    .{ .pattern = "(a)+", .text = "aaa", .with = "[$1]", .want = "[a]" },
    .{ .pattern = "(a|b)+", .text = "abab", .with = "[$1]", .want = "[b]" },
    .{ .pattern = "(?:(a)|b)+", .text = "ab", .with = "[$1]", .want = "[a]" },
    .{ .pattern = "(a){2}", .text = "aa", .with = "[$1]", .want = "[a]" },
    .{ .pattern = "x(){4000000000}y", .text = "xy", .with = "[$1]", .want = "[]" },
    // `$` in the replacement.
    .{ .pattern = "a", .text = "a", .with = "$$1", .want = "$1" },
    .{ .pattern = "a", .text = "a", .with = "$$$$", .want = "$$" },
    .{ .pattern = "(a)", .text = "a", .with = "${1}x", .want = "ax" },
    .{ .pattern = "(a)", .text = "a", .with = "$1x", .want = "" },
    .{ .pattern = "(?P<x1>a)", .text = "a", .with = "$x1", .want = "a" },
    .{ .pattern = "(a)", .text = "a", .with = "$1_$1-", .want = "a-" },
    .{ .pattern = "(a)", .text = "a", .with = "${x}${1}", .want = "a" },
    .{ .pattern = "a", .text = "a", .with = "[$2][$nope][${3}]", .want = "[][][]" },
    .{ .pattern = "(a)", .text = "a", .with = "$99999999999999999999.", .want = "." },
    .{ .pattern = "(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)", .text = "abcdefghij", .with = "$10$9$1", .want = "jia" },
    .{ .pattern = "a", .text = "a", .with = "${1", .want = "${1" },
    .{ .pattern = "a", .text = "a", .with = "${}", .want = "${}" },
    .{ .pattern = "(a)", .text = "a", .with = "${1 }", .want = "${1 }" },
    .{ .pattern = "(a)", .text = "a", .with = "${1-}", .want = "${1-}" },
    .{ .pattern = "a", .text = "a", .with = "$", .want = "$" },
    .{ .pattern = "a", .text = "a", .with = "$ $-", .want = "$ $-" },
    .{ .pattern = "a", .text = "a", .with = "no references", .want = "no references" },
    .{ .pattern = "a", .text = "a", .with = "", .want = "" },
    // Empty matches: not where the last match ended, and then one character on.
    .{ .pattern = "a*", .text = "baaac", .with = "-", .want = "-b-c-" },
    .{ .pattern = "x*", .text = "", .with = "-", .want = "-" },
    .{ .pattern = "", .text = "abc", .with = "-", .want = "-a-b-c-" },
    .{ .pattern = "^", .text = "ab", .with = "X", .want = "Xab" },
    .{ .pattern = "$", .text = "ab", .with = "X", .want = "abX" },
    .{ .pattern = "a*", .text = "aa", .with = "-", .want = "-" },
    .{ .pattern = "a*?", .text = "aa", .with = "-", .want = "-a-a-" },
    // Characters are kept whole: UTF-8 sequences, and bytes that start none.
    .{ .pattern = "", .text = "\u{e9}", .with = "-", .want = "-\u{e9}-" },
    .{ .pattern = "a*", .text = "\u{e9}\u{10348}", .with = "-", .want = "-\u{e9}-\u{10348}-" },
    .{ .pattern = ".", .text = "\u{e9}a", .with = "X", .want = "XX" },
    .{ .pattern = "\u{e9}", .text = "caf\u{e9}", .with = "e", .want = "cafe" },
    .{ .pattern = "f(.)", .text = "caf\u{e9}!", .with = "<$1>", .want = "ca<\u{e9}>!" },
    .{ .pattern = ".", .text = "a\xffb", .with = "X", .want = "XXX" },
    .{ .pattern = "", .text = "\xc3", .with = "-", .want = "-\xc3-" },
    // Word boundaries and anchors are judged against the text before the place a search starts.
    .{ .pattern = "\\$OUT\\b", .text = "$OUT", .with = "%OUT%", .want = "%OUT%" },
    .{ .pattern = "\\$OUT\\b", .text = "$OUTPUT", .with = "%OUT%", .want = "$OUTPUT" },
    .{ .pattern = "\\$OUT\\b", .text = "x $OUT y $OUT", .with = "%OUT%", .want = "x %OUT% y %OUT%" },
    .{ .pattern = "\\b", .text = "ab cd", .with = "|", .want = "|ab| |cd|" },
    .{ .pattern = "\\B", .text = "abc", .with = "-", .want = "a-b-c" },
    .{ .pattern = "^a", .text = "aaa", .with = "X", .want = "Xaa" },
    .{ .pattern = "a$", .text = "aaa", .with = "X", .want = "aaX" },
    .{ .pattern = "(?m)^", .text = "a\nb", .with = "> ", .want = "> a\n> b" },
    .{ .pattern = "(?m)$", .text = "a\nb", .with = ";", .want = "a;\nb;" },
    .{ .pattern = "\\Aa|b\\z", .text = "aab", .with = "X", .want = "XaX" },
    .{ .pattern = "a", .text = "aaa", .with = "[$0]", .want = "[a][a][a]" },
};

fn replaceOk(a: std.mem.Allocator, r: Replacement) ![]const u8 {
    var why: []const u8 = "";
    const re = regex.compile(a, r.pattern, &why) catch |err| {
        std.debug.print("pattern `{s}`: {s} ({s})\n", .{ r.pattern, @errorName(err), why });
        return err;
    };
    return re.replaceAll(a, r.text, r.with);
}

test "replaceAll: each pattern replaces the spans, groups and empty matches Rust's replace_all does, with the replacement expanded" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    for (replacements) |r| {
        const got = try replaceOk(arena.allocator(), r);
        if (!std.mem.eql(u8, r.want, got)) std.debug.print("pattern `{s}` on `{s}` with `{s}`: got `{s}`\n", .{ r.pattern, r.text, r.with, got });
        try t.expectEqualStrings(r.want, got);
    }
}

test "replaceAll: a pattern that uses Unicode's tables refuses a non-ASCII text, and one that does not replaces in it" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    for ([_][]const u8{ "\\w", "\\b", "(?i)a" }) |p| {
        const re = try regex.compile(a, p, &why);
        try t.expectError(error.UnicodeText, re.replaceAll(a, "caf\u{e9}", "-"));
    }
    const re = try regex.compile(a, "\\w+", &why);
    try t.expectEqualStrings("-!", try re.replaceAll(a, "cafe!", "-"));
}

test "replaceAll: each allocation failing in turn gives error.OutOfMemory, then the same answer" {
    for (replacements) |r| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
            const got = replaceOk(failing.allocator(), r) catch |err| {
                try t.expectEqual(error.OutOfMemory, err);
                continue;
            };
            try t.expectEqualStrings(r.want, got);
            break;
        }
    }
}

const growth_suffixes = [_][]const u8{
    "(b|c|d){1,3}e*f+",
    "(?:b|c|d){2,}?(e)f??",
    "(?i)[a-c]b(?P<n>c|d)*",
    "((((((((((a))))))))))(b)",
    "(?U)a{2,4}b*",
};

test "replaceAll: an allocation failing at any growth of the program, the group names or the matcher gives error.OutOfMemory, then the same answer" {
    var prefix: [48]u8 = @splat('x');
    for (growth_suffixes) |suffix| {
        for (0..prefix.len) |k| {
            const pattern = try std.mem.concat(t.allocator, u8, &.{ prefix[0..k], suffix });
            defer t.allocator.free(pattern);
            const r: Replacement = .{ .pattern = pattern, .text = "xxxbcdefabcdbcc", .with = "<$1>", .want = "" };
            var want: []const u8 = "";
            {
                var arena: std.heap.ArenaAllocator = .init(t.allocator);
                defer arena.deinit();
                want = try t.allocator.dupe(u8, try replaceOk(arena.allocator(), r));
            }
            defer t.allocator.free(want);
            var i: usize = 0;
            while (true) : (i += 1) {
                var arena: std.heap.ArenaAllocator = .init(t.allocator);
                defer arena.deinit();
                var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
                const got = replaceOk(failing.allocator(), r) catch |err| {
                    try t.expectEqual(error.OutOfMemory, err);
                    continue;
                };
                try t.expectEqualStrings(want, got);
                break;
            }
        }
    }
}
