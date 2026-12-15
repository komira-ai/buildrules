//! The regular expressions of the engine, used by the query language (engine/query) and by `cmd_args` `replace_regex` (engine/analysis).
//! Buck2 compiles the pattern of `kind`, `filter` and `attrregexfilter` with the `fancy_regex` crate, and the `--output-attribute` list
//! with the `regex` crate, and asks `is_match` (a match anywhere in the text); `replace_regex` uses the `regex` crate's
//! `Regex::replace_all(text, &str)`. This reads the syntax these share, which is the `regex` crate's, and answers `isMatch` the same
//! way, and `replaceAll` as the `regex` crate does, with a Pike VM over the characters of the text (time linear in the text, whatever
//! the pattern).
//!
//! `replaceAll` replaces each match of the leftmost-first search (Perl-like priority: an alternation tries its left side first, a
//! greedy repetition prefers more, a lazy one fewer, and `U` swaps the two), left to right and not overlapping. An empty match that
//! starts where the previous match ended is skipped, and the search goes on one character (never a part of one) after an empty match.
//! The replacement is expanded as the `regex` crate's `Captures::expand`: `$$` is `$`; `${name}` and `$name` (the longest run of
//! `[_0-9A-Za-z]`) are the group of that number if the name is a number and else the group of that name, and the empty text for a group
//! that does not exist or took no part in the match; a `$` that starts neither is itself. A group in a repetition holds its last
//! iteration's text.
//!
//! Read: literals and escaped punctuation; `\n \t \r \f \v \a \e`, `\xHH`, `\x{H..}`, `\uHHHH`, `\u{H..}`, `\UHHHHHHHH`; `.`; classes
//! `[...]` and `[^...]` with ranges, escapes, `[:name:]` ASCII classes and nested classes (a union); `\d \D \s \S \w \W`; anchors `^ $ \A
//! \z \b \B`; groups `(...)`, `(?:...)`, `(?P<name>...)`, `(?<name>...)`, each but `(?:...)` numbered from 1 by its `(`; flags `i m s U`
//! set with `(?flags)` or `(?flags:...)`, `-` to clear; `|`; `* + ? {n} {n,} {n,m}` and their lazy forms.
//!
//! Refused by name (class `regex`, with a reason of this module's own words): what the `regex` crate refuses (an unclosed group or
//! class, a repetition with nothing to repeat, a bad escape); what `fancy_regex` adds to it, which Buck2 accepts for `kind`, `filter`
//! and `attrregexfilter` (back references, look-around, atomic groups, and possessive repetitions such as `a*+`, which the `regex`
//! crate reads as a repetition of `a*`); and what this does not match the way Rust does: Unicode classes `\p` and `\P`, the class
//! operations `&&`, `--` and `~~`, the flags `x`, `u` and `R`, and the word boundaries `\<`, `\>` and `\b{...}`.
//!
//! Unicode. Rust's `\d`, `\s`, `\w`, `\b` and `(?i)` follow Unicode's tables; on ASCII text they are the ASCII classes and case pairs
//! this holds. A pattern that uses one of them refuses a text with a byte above 0x7F (`error.UnicodeText`), and a `(?i)` pattern with a
//! character above 0x7F is refused at compile time, so a text this cannot judge as Rust does fails by name and never answers differently.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{ OutOfMemory, InvalidRegex };

pub const MatchError = error{UnicodeText};

/// The largest program a pattern compiles to (one instruction per character, class, assertion, branch and group edge, after `{n,m}`
/// copies).
pub const max_program = 1 << 16;

const Range = struct { lo: u21, hi: u21 };

const Assertion = enum { text_start, text_end, line_start, line_end, word, not_word };

const Inst = union(enum) {
    char: u21,
    /// A set of characters: the sorted, disjoint ranges of the class after negation.
    class: []const Range,
    any_but_newline,
    any,
    split: [2]u32,
    jmp: u32,
    assert: Assertion,
    /// Records the position in capture slot `n` (group `n / 2`'s start if even, its end if odd) on the way through.
    save: u32,
    match,
};

pub const Regex = struct {
    program: []const Inst,
    /// Whether the pattern uses a class or flag that follows Unicode's tables in Rust.
    unicode_tables: bool,
    /// The groups, the whole match (group 0) included.
    groups: u32,
    /// The name of each group, null for one without; `names[0]` is null.
    names: []const ?[]const u8,

    /// `text` with each match of the pattern replaced by `replacement` expanded as the `regex` crate's `Captures::expand` does (see the
    /// file comment), as Rust's `Regex::replace_all`. A text with a non-ASCII byte is refused when the pattern uses a Unicode table.
    pub fn replaceAll(self: Regex, a: Allocator, text: []const u8, replacement: []const u8) (Allocator.Error || MatchError)![]const u8 {
        try self.checkText(text);
        var vm = try Vm.init(a, self.program, 2 * @as(usize, self.groups));
        var out: std.ArrayList(u8) = .empty;
        // The text before `copied` is in `out`; the next search starts at `pos`, after the character `prev`.
        var copied: usize = 0;
        var pos: usize = 0;
        var prev: ?u21 = null;
        var last_end: ?usize = null;
        while (vm.search(text, pos, prev)) |found| {
            var m = found;
            if (vm.best[0] == vm.best[1] and vm.best[1] == last_end) {
                // An empty match where the last match ended is not one: look again one character further.
                if (pos >= text.len) break;
                const c = decode(text, pos);
                pos += c[1];
                m = vm.search(text, pos, c[0]) orelse break;
            }
            try out.appendSlice(a, text[copied..vm.best[0]]);
            try self.expand(a, &out, text, vm.best, replacement);
            copied = vm.best[1];
            last_end = copied;
            pos = copied;
            prev = m.end_prev;
        }
        try out.appendSlice(a, text[copied..]);
        return out.items;
    }

    /// Appends `replacement` with each `$` reference replaced by the text of its group in `caps`.
    fn expand(self: Regex, a: Allocator, out: *std.ArrayList(u8), text: []const u8, caps: []const usize, replacement: []const u8) Allocator.Error!void {
        var i: usize = 0;
        while (std.mem.indexOfScalarPos(u8, replacement, i, '$')) |d| {
            try out.appendSlice(a, replacement[i..d]);
            const rest = replacement[d + 1 ..];
            if (rest.len > 0 and rest[0] == '$') {
                try out.append(a, '$');
                i = d + 2;
                continue;
            }
            const ref = reference(rest) orelse {
                try out.append(a, '$');
                i = d + 1;
                continue;
            };
            i = d + 1 + ref.len;
            const g = self.groupNamed(ref.name) orelse continue;
            if (caps[2 * g] != unset and caps[2 * g + 1] != unset) try out.appendSlice(a, text[caps[2 * g]..caps[2 * g + 1]]);
        }
        try out.appendSlice(a, replacement[i..]);
    }

    /// The group a reference names: its number if the name is one, else the group of that name; null if there is none.
    fn groupNamed(self: Regex, name: []const u8) ?usize {
        const digits = for (name) |c| {
            if (!std.ascii.isDigit(c)) break false;
        } else true;
        if (digits) {
            if (std.fmt.parseInt(usize, name, 10)) |n| return if (n < self.groups) n else null else |_| {}
        }
        for (self.names, 0..) |n, g| {
            if (n != null and std.mem.eql(u8, n.?, name)) return g;
        }
        return null;
    }

    fn checkText(self: Regex, text: []const u8) MatchError!void {
        if (self.unicode_tables) {
            for (text) |b| {
                if (b > 0x7F) return error.UnicodeText;
            }
        }
    }

    /// Whether the pattern matches somewhere in `text`, as Rust's `Regex::is_match`. A text with a non-ASCII byte is refused when the
    /// pattern uses a Unicode table.
    pub fn isMatch(self: Regex, a: Allocator, text: []const u8) (Allocator.Error || MatchError)!bool {
        try self.checkText(text);
        return run(a, self.program, text);
    }
};

/// Compiles `pattern`. A refusal writes its reason to `why` (static text) and answers `error.InvalidRegex`.
pub fn compile(a: Allocator, pattern: []const u8, why: *[]const u8) Error!Regex {
    var p: Parser = .{ .a = a, .s = pattern, .why = why };
    try p.names.append(a, null);
    const node = try p.alternation();
    if (p.i < p.s.len) return p.refuse("unopened group: a `)` with no `(` before it");
    var c: Compiler = .{ .a = a, .why = why };
    _ = try c.push(.{ .save = 0 });
    try c.emit(node);
    _ = try c.push(.{ .save = 1 });
    _ = try c.push(.match);
    return .{ .program = c.out.items, .unicode_tables = p.unicode_tables, .groups = p.ngroups, .names = p.names.items };
}

const Flags = struct { i: bool = false, m: bool = false, s: bool = false, u: bool = false };

const Node = union(enum) {
    empty,
    char: u21,
    class: []const Range,
    dot: bool,
    assert: Assertion,
    concat: []const Node,
    alt: []const Node,
    repeat: Repeat,
    group: Group,
};

/// `lazy`: the repetition prefers fewer iterations.
const Repeat = struct { node: *const Node, min: u32, max: ?u32, lazy: bool };

/// A capture group: `index` is its number, from 1.
const Group = struct { node: *const Node, index: u32 };

const Parser = struct {
    a: Allocator,
    s: []const u8,
    i: usize = 0,
    flags: Flags = .{},
    unicode_tables: bool = false,
    /// The groups so far, group 0 included, and the name of each.
    ngroups: u32 = 1,
    names: std.ArrayList(?[]const u8) = .empty,
    why: *[]const u8,

    fn refuse(p: *Parser, why: []const u8) Error {
        p.why.* = why;
        return error.InvalidRegex;
    }

    fn peek(p: *Parser) ?u8 {
        return if (p.i < p.s.len) p.s[p.i] else null;
    }

    fn alternation(p: *Parser) Error!Node {
        const saved = p.flags;
        defer p.flags = saved;
        var alts: std.ArrayList(Node) = .empty;
        try alts.append(p.a, try p.concatenation());
        while (p.peek() == '|') {
            p.i += 1;
            try alts.append(p.a, try p.concatenation());
        }
        if (alts.items.len == 1) return alts.items[0];
        return .{ .alt = alts.items };
    }

    fn concatenation(p: *Parser) Error!Node {
        var items: std.ArrayList(Node) = .empty;
        while (p.peek()) |c| {
            if (c == '|' or c == ')') break;
            if (c == '*' or c == '+' or c == '?' or c == '{') {
                if (items.items.len == 0) return p.refuse("repetition operator missing expression");
                const last = &items.items[items.items.len - 1];
                last.* = try p.repetition(last.*);
                continue;
            }
            if (try p.atom()) |n| try items.append(p.a, n);
        }
        if (items.items.len == 0) return .empty;
        if (items.items.len == 1) return items.items[0];
        return .{ .concat = items.items };
    }

    fn repetition(p: *Parser, node: Node) Error!Node {
        const c = p.s[p.i];
        p.i += 1;
        var min: u32 = 0;
        var max: ?u32 = null;
        switch (c) {
            '*' => {},
            '+' => min = 1,
            '?' => max = 1,
            else => {
                min = try p.decimal();
                max = min;
                if (p.peek() == ',') {
                    p.i += 1;
                    max = if (p.peek() == '}') null else try p.decimal();
                }
                if (p.peek() != '}') return p.refuse("unclosed counted repetition");
                p.i += 1;
                if (max) |m| if (m < min) return p.refuse("invalid repetition range: the minimum is above the maximum");
            },
        }
        var lazy = p.flags.u;
        if (p.peek() == '?') {
            p.i += 1;
            lazy = !lazy;
        }
        // `fancy_regex` reads a `+` here as a possessive repetition, which matches fewer texts than a repetition of the repetition.
        if (p.peek() == '+') return p.refuse("possessive repetitions are not supported");
        const boxed = try p.a.create(Node);
        boxed.* = node;
        return .{ .repeat = .{ .node = boxed, .min = min, .max = max, .lazy = lazy } };
    }

    fn decimal(p: *Parser) Error!u32 {
        const start = p.i;
        while (p.peek()) |c| {
            if (!std.ascii.isDigit(c)) break;
            p.i += 1;
        }
        if (p.i == start) return p.refuse("repetition quantifier expects a valid decimal");
        return std.fmt.parseInt(u32, p.s[start..p.i], 10) catch p.refuse("repetition count is too large");
    }

    /// One atom; null for a flag group, which only sets flags.
    fn atom(p: *Parser) Error!?Node {
        const c = p.s[p.i];
        switch (c) {
            '(' => return p.group(),
            '[' => {
                p.i += 1;
                return .{ .class = try p.class() };
            },
            '.' => {
                p.i += 1;
                return .{ .dot = p.flags.s };
            },
            '^' => {
                p.i += 1;
                return .{ .assert = if (p.flags.m) .line_start else .text_start };
            },
            '$' => {
                p.i += 1;
                return .{ .assert = if (p.flags.m) .line_end else .text_end };
            },
            '\\' => return try p.escape(),
            else => return try p.literal(try p.char()),
        }
    }

    fn literal(p: *Parser, c: u21) Error!Node {
        if (!p.flags.i) return .{ .char = c };
        if (c > 0x7F) return p.refuse("a character above U+007F under the flag `i`: Rust folds its case by Unicode's tables");
        p.unicode_tables = true;
        const ranges = try p.fold(&.{.{ .lo = c, .hi = c }});
        return if (ranges.len == 1) .{ .char = c } else .{ .class = ranges };
    }

    /// The next character of the pattern (a UTF-8 sequence; a byte that starts none stands for itself).
    fn char(p: *Parser) Error!u21 {
        const len = std.unicode.utf8ByteSequenceLength(p.s[p.i]) catch 1;
        if (p.i + len <= p.s.len) {
            if (std.unicode.utf8Decode(p.s[p.i .. p.i + len])) |c| {
                p.i += len;
                return c;
            } else |_| {}
        }
        p.i += 1;
        return p.s[p.i - 1];
    }

    fn group(p: *Parser) Error!?Node {
        p.i += 1;
        if (std.mem.startsWith(u8, p.s[p.i..], "?")) {
            p.i += 1;
            if (std.mem.startsWith(u8, p.s[p.i..], "P<") or (std.mem.startsWith(u8, p.s[p.i..], "<") and !std.mem.startsWith(u8, p.s[p.i..], "<=") and !std.mem.startsWith(u8, p.s[p.i..], "<!"))) {
                const start = p.i + @as(usize, if (p.s[p.i] == 'P') 2 else 1);
                const close = std.mem.indexOfScalarPos(u8, p.s, p.i, '>') orelse return p.refuse("unclosed capture group name");
                p.i = close + 1;
                return try p.capture(p.s[start..close]);
            }
            if (std.mem.startsWith(u8, p.s[p.i..], "=") or std.mem.startsWith(u8, p.s[p.i..], "!") or std.mem.startsWith(u8, p.s[p.i..], "<"))
                return p.refuse("look-around, including look-ahead and look-behind, is not supported");
            if (std.mem.startsWith(u8, p.s[p.i..], ">")) return p.refuse("atomic groups are not supported");
            var set = true;
            var flags = p.flags;
            while (p.peek()) |c| : (p.i += 1) {
                switch (c) {
                    'i' => flags.i = set,
                    'm' => flags.m = set,
                    's' => flags.s = set,
                    'U' => flags.u = set,
                    '-' => set = false,
                    ':' => {
                        p.i += 1;
                        const saved = p.flags;
                        p.flags = flags;
                        defer p.flags = saved;
                        return try p.groupBody();
                    },
                    ')' => {
                        p.i += 1;
                        p.flags = flags;
                        return null;
                    },
                    'x', 'u', 'R' => return p.refuse("the flags `x`, `u` and `R` are not read here"),
                    else => return p.refuse("unrecognized flag"),
                }
            }
            return p.refuse("expected flag but got end of regex");
        }
        return try p.capture(null);
    }

    /// A capture group after its `(` and name: numbered by its `(`, so before the groups inside it.
    fn capture(p: *Parser, name: ?[]const u8) Error!Node {
        const index = p.ngroups;
        p.ngroups += 1;
        try p.names.append(p.a, name);
        const boxed = try p.a.create(Node);
        boxed.* = try p.groupBody();
        return .{ .group = .{ .node = boxed, .index = index } };
    }

    fn groupBody(p: *Parser) Error!Node {
        const inner = try p.alternation();
        if (p.peek() != ')') return p.refuse("unclosed group");
        p.i += 1;
        return inner;
    }

    fn escape(p: *Parser) Error!Node {
        p.i += 1;
        const c = p.peek() orelse return p.refuse("incomplete escape sequence, reached end of pattern prematurely");
        switch (c) {
            'A' => return p.assertion(.text_start),
            'z' => return p.assertion(.text_end),
            'b' => {
                if (std.mem.startsWith(u8, p.s[p.i..], "b{")) return p.refuse("the word boundaries `\\b{...}` are not read here");
                p.unicode_tables = true;
                return p.assertion(.word);
            },
            'B' => {
                p.unicode_tables = true;
                return p.assertion(.not_word);
            },
            'd', 'D', 's', 'S', 'w', 'W' => {
                p.i += 1;
                return .{ .class = try p.perl(c) };
            },
            else => return try p.literal(try p.escapedChar()),
        }
    }

    fn assertion(p: *Parser, a: Assertion) Node {
        p.i += 1;
        return .{ .assert = a };
    }

    /// The class of `\d \D \s \S \w \W`, ASCII (see the file comment).
    fn perl(p: *Parser, c: u8) Error![]const Range {
        p.unicode_tables = true;
        const base: []const Range = switch (std.ascii.toLower(c)) {
            'd' => &.{.{ .lo = '0', .hi = '9' }},
            's' => &.{ .{ .lo = '\t', .hi = '\r' }, .{ .lo = ' ', .hi = ' ' } },
            else => &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = '_', .hi = '_' }, .{ .lo = 'a', .hi = 'z' } },
        };
        return if (std.ascii.isUpper(c)) try negate(p.a, base) else base;
    }

    /// The character after a `\` that is not a class or an assertion.
    fn escapedChar(p: *Parser) Error!u21 {
        const c = p.s[p.i];
        p.i += 1;
        switch (c) {
            'n' => return '\n',
            't' => return '\t',
            'r' => return '\r',
            'f' => return 0x0C,
            'v' => return 0x0B,
            'a' => return 0x07,
            'e' => return 0x1B,
            'x' => return p.hex(2),
            'u' => return p.hex(4),
            'U' => return p.hex(8),
            'p', 'P' => return p.refuse("Unicode classes `\\p` and `\\P` are not read here"),
            '<', '>' => return p.refuse("the word boundaries `\\<` and `\\>` are not read here"),
            '0'...'9' => return p.refuse("backreferences are not supported"),
            else => {
                if (std.ascii.isAlphanumeric(c) or c > 0x7F) return p.refuse("unrecognized escape sequence");
                return c;
            },
        }
    }

    /// `n` hexadecimal digits, or `{` digits `}`, as a character.
    fn hex(p: *Parser, n: usize) Error!u21 {
        var digits: []const u8 = undefined;
        if (p.peek() == '{') {
            const close = std.mem.indexOfScalarPos(u8, p.s, p.i, '}') orelse return p.refuse("unclosed hexadecimal escape");
            digits = p.s[p.i + 1 .. close];
            p.i = close + 1;
        } else {
            if (p.i + n > p.s.len) return p.refuse("incomplete hexadecimal escape");
            digits = p.s[p.i .. p.i + n];
            p.i += n;
        }
        const v = std.fmt.parseInt(u32, digits, 16) catch return p.refuse("invalid hexadecimal escape");
        if (v > 0x10FFFF or (v >= 0xD800 and v <= 0xDFFF)) return p.refuse("hexadecimal escape is not a Unicode scalar value");
        return @intCast(v);
    }

    /// A class after its `[`, up to and with its `]`: its ranges, folded under `i`, negated after a `^`.
    fn class(p: *Parser) Error![]const Range {
        var negated = false;
        if (p.peek() == '^') {
            negated = true;
            p.i += 1;
        }
        var ranges: std.ArrayList(Range) = .empty;
        var first = true;
        while (true) : (first = false) {
            const c = p.peek() orelse return p.refuse("unclosed character class");
            if (c == ']' and !first) {
                p.i += 1;
                break;
            }
            for ([_][]const u8{ "&&", "--", "~~" }) |op| {
                if (std.mem.startsWith(u8, p.s[p.i..], op)) return p.refuse("the class operations `&&`, `--` and `~~` are not read here");
            }
            if (std.mem.startsWith(u8, p.s[p.i..], "[:")) {
                if (try p.asciiClass()) |r| {
                    try ranges.appendSlice(p.a, r);
                    continue;
                }
            }
            if (c == '[') {
                p.i += 1;
                try ranges.appendSlice(p.a, try p.class());
                continue;
            }
            if (c == '\\' and p.i + 1 < p.s.len and std.mem.indexOfScalar(u8, "dDsSwW", p.s[p.i + 1]) != null) {
                p.i += 2;
                try ranges.appendSlice(p.a, try p.perl(p.s[p.i - 1]));
                continue;
            }
            const lo = try p.classChar();
            if (std.mem.startsWith(u8, p.s[p.i..], "--")) return p.refuse("the class operations `&&`, `--` and `~~` are not read here");
            var hi = lo;
            if (p.peek() == '-' and p.i + 1 < p.s.len and p.s[p.i + 1] != ']') {
                p.i += 1;
                hi = try p.classChar();
                if (hi < lo) return p.refuse("invalid character class range: the start is above the end");
            }
            try ranges.append(p.a, .{ .lo = lo, .hi = hi });
        }
        var set = try normalize(p.a, ranges.items);
        if (p.flags.i) {
            for (set) |r| {
                if (r.hi > 0x7F) return p.refuse("a character above U+007F under the flag `i`: Rust folds its case by Unicode's tables");
            }
            p.unicode_tables = true;
            set = try p.fold(set);
        }
        return if (negated) negate(p.a, set) else set;
    }

    fn classChar(p: *Parser) Error!u21 {
        if (p.peek() == '\\') {
            p.i += 1;
            if (p.peek() == null) return p.refuse("incomplete escape sequence, reached end of pattern prematurely");
            return p.escapedChar();
        }
        return p.char();
    }

    /// `[:name:]` or `[:^name:]`, the ASCII class of that name; null (nothing read) when the text is not one, as Rust reads `[[:a]` as a
    /// nested class.
    fn asciiClass(p: *Parser) Error!?[]const Range {
        const close = std.mem.indexOfPos(u8, p.s, p.i, ":]") orelse return null;
        var name = p.s[p.i + 2 .. close];
        const negated = name.len > 0 and name[0] == '^';
        if (negated) name = name[1..];
        const classes = [_]struct { []const u8, []const Range }{
            .{ "alnum", &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 'a', .hi = 'z' } } },
            .{ "alpha", &.{ .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 'a', .hi = 'z' } } },
            .{ "ascii", &.{.{ .lo = 0, .hi = 0x7F }} },
            .{ "blank", &.{ .{ .lo = '\t', .hi = '\t' }, .{ .lo = ' ', .hi = ' ' } } },
            .{ "cntrl", &.{ .{ .lo = 0, .hi = 0x1F }, .{ .lo = 0x7F, .hi = 0x7F } } },
            .{ "digit", &.{.{ .lo = '0', .hi = '9' }} },
            .{ "graph", &.{.{ .lo = '!', .hi = '~' }} },
            .{ "lower", &.{.{ .lo = 'a', .hi = 'z' }} },
            .{ "print", &.{.{ .lo = ' ', .hi = '~' }} },
            .{ "punct", &.{ .{ .lo = '!', .hi = '/' }, .{ .lo = ':', .hi = '@' }, .{ .lo = '[', .hi = '`' }, .{ .lo = '{', .hi = '~' } } },
            .{ "space", &.{ .{ .lo = '\t', .hi = '\r' }, .{ .lo = ' ', .hi = ' ' } } },
            .{ "upper", &.{.{ .lo = 'A', .hi = 'Z' }} },
            .{ "word", &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = '_', .hi = '_' }, .{ .lo = 'a', .hi = 'z' } } },
            .{ "xdigit", &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'F' }, .{ .lo = 'a', .hi = 'f' } } },
        };
        for (classes) |cl| {
            if (!std.mem.eql(u8, cl[0], name)) continue;
            p.i = close + 2;
            return if (negated) try negate(p.a, cl[1]) else cl[1];
        }
        return p.refuse("invalid ASCII character class");
    }

    /// `set` with the other case of each ASCII letter in it added.
    fn fold(p: *Parser, set: []const Range) Error![]const Range {
        var out: std.ArrayList(Range) = .empty;
        try out.appendSlice(p.a, set);
        for (set) |r| {
            for ([_][2]u21{ .{ 'a', 'z' }, .{ 'A', 'Z' } }) |letters| {
                const lo = @max(r.lo, letters[0]);
                const hi = @min(r.hi, letters[1]);
                if (lo > hi) continue;
                // The two cases of an ASCII letter differ in the bit 0x20.
                try out.append(p.a, .{ .lo = lo ^ 0x20, .hi = hi ^ 0x20 });
            }
        }
        return normalize(p.a, out.items);
    }
};

fn lessByLo(_: void, x: Range, y: Range) bool {
    return x.lo < y.lo;
}

/// The ranges sorted and merged where they overlap or touch.
fn normalize(a: Allocator, ranges: []const Range) Allocator.Error![]const Range {
    const sorted = try a.dupe(Range, ranges);
    std.mem.sort(Range, sorted, {}, lessByLo);
    var out: std.ArrayList(Range) = .empty;
    for (sorted) |r| {
        if (out.items.len > 0 and r.lo <= out.items[out.items.len - 1].hi +| 1) {
            const last = &out.items[out.items.len - 1];
            last.hi = @max(last.hi, r.hi);
        } else try out.append(a, r);
    }
    return out.items;
}

/// Every character not in `set` (sorted and disjoint).
fn negate(a: Allocator, set: []const Range) Allocator.Error![]const Range {
    var out: std.ArrayList(Range) = .empty;
    var next: u21 = 0;
    for (set) |r| {
        if (r.lo > next) try out.append(a, .{ .lo = next, .hi = r.lo - 1 });
        if (r.hi == 0x10FFFF) return out.items;
        next = r.hi + 1;
    }
    try out.append(a, .{ .lo = next, .hi = 0x10FFFF });
    return out.items;
}

const Compiler = struct {
    a: Allocator,
    out: std.ArrayList(Inst) = .empty,
    why: *[]const u8,

    fn push(c: *Compiler, inst: Inst) Error!u32 {
        if (c.out.items.len >= max_program) {
            c.why.* = "the compiled regex is too large";
            return error.InvalidRegex;
        }
        try c.out.append(c.a, inst);
        return @intCast(c.out.items.len - 1);
    }

    fn emit(c: *Compiler, node: Node) Error!void {
        switch (node) {
            .empty => {},
            .char => |ch| _ = try c.push(.{ .char = ch }),
            .class => |r| _ = try c.push(.{ .class = r }),
            .dot => |all| _ = try c.push(if (all) .any else .any_but_newline),
            .assert => |x| _ = try c.push(.{ .assert = x }),
            .group => |g| {
                _ = try c.push(.{ .save = 2 * g.index });
                try c.emit(g.node.*);
                _ = try c.push(.{ .save = 2 * g.index + 1 });
            },
            .concat => |items| for (items) |n| try c.emit(n),
            .alt => |alts| {
                var jumps: std.ArrayList(u32) = .empty;
                for (alts, 0..) |n, k| {
                    if (k + 1 == alts.len) {
                        try c.emit(n);
                        break;
                    }
                    const split = try c.push(.{ .split = .{ 0, 0 } });
                    try c.emit(n);
                    try jumps.append(c.a, try c.push(.{ .jmp = 0 }));
                    c.out.items[split].split = .{ split + 1, @intCast(c.out.items.len) };
                }
                for (jumps.items) |j| c.out.items[j].jmp = @intCast(c.out.items.len);
            },
            .repeat => |r| {
                // Copies of a node that takes no character are the one copy (which sets the groups in it), so the count, which can be
                // four billion, is not walked.
                if (empty(r.node.*)) {
                    if (r.min > 0) try c.emit(r.node.*);
                    return;
                }
                var k: u32 = 0;
                while (k < r.min) : (k += 1) try c.emit(r.node.*);
                if (r.max) |max| {
                    var holes: std.ArrayList(u32) = .empty;
                    while (k < max) : (k += 1) {
                        try holes.append(c.a, try c.push(.{ .split = .{ 0, 0 } }));
                        try c.emit(r.node.*);
                    }
                    const end: u32 = @intCast(c.out.items.len);
                    for (holes.items) |h| c.out.items[h].split = order(r.lazy, h + 1, end);
                } else {
                    const split = try c.push(.{ .split = .{ 0, 0 } });
                    try c.emit(r.node.*);
                    _ = try c.push(.{ .jmp = split });
                    c.out.items[split].split = order(r.lazy, split + 1, @intCast(c.out.items.len));
                }
            },
        }
    }
};

/// The two branches of a repetition's split, the one tried first first: one more iteration (`more`), or the end of the repetition.
fn order(lazy: bool, more: u32, end: u32) [2]u32 {
    return if (lazy) .{ end, more } else .{ more, end };
}

/// Whether `node` takes no character: it matches the empty text only.
fn empty(node: Node) bool {
    return switch (node) {
        .empty => true,
        .group => |g| empty(g.node.*),
        .concat => |items| for (items) |n| {
            if (!empty(n)) break false;
        } else true,
        .repeat => |r| if (r.max) |m| m == 0 or empty(r.node.*) else empty(r.node.*),
        else => false,
    };
}

/// The character at `i` of `text` and its length (a byte that starts no UTF-8 sequence is one character of its own).
fn decode(text: []const u8, i: usize) struct { u21, usize } {
    const len = std.unicode.utf8ByteSequenceLength(text[i]) catch return .{ text[i], 1 };
    if (i + len > text.len) return .{ text[i], 1 };
    const c = std.unicode.utf8Decode(text[i .. i + len]) catch return .{ text[i], 1 };
    return .{ c, len };
}

/// Whether `c` is a word character. A pattern with `\b` or `\B` matches ASCII text only (see `Regex.isMatch`).
fn isWord(c: ?u21) bool {
    const x = c orelse return false;
    return std.ascii.isAlphanumeric(@intCast(x)) or x == '_';
}

fn holds(ranges: []const Range, c: u21) bool {
    for (ranges) |r| {
        if (c >= r.lo and c <= r.hi) return true;
    }
    return false;
}

const Threads = struct {
    pcs: []u32,
    len: usize = 0,
    /// The step at which each instruction was last added, so that it is added once per step.
    seen: []usize,
};

/// The Pike VM: every thread advances one character at a time; a thread reaching `match` answers true. A new thread starts at every
/// position, so the match may start anywhere.
fn run(a: Allocator, program: []const Inst, text: []const u8) Allocator.Error!bool {
    const n = program.len;
    const seen = try a.alloc(usize, 2 * n);
    @memset(seen, std.math.maxInt(usize));
    const pcs = try a.alloc(u32, 2 * n);
    var cur: Threads = .{ .pcs = pcs[0..n], .seen = seen[0..n] };
    var next: Threads = .{ .pcs = pcs[n..], .seen = seen[n..] };
    const stack = try a.alloc(u32, n);
    var i: usize = 0;
    var prev: ?u21 = null;
    var step: usize = 0;
    while (true) : (step += 1) {
        const here: ?struct { u21, usize } = if (i < text.len) decode(text, i) else null;
        const ch: ?u21 = if (here) |h| h[0] else null;
        if (add(program, &cur, stack, 0, step, prev, ch)) return true;
        const c = ch orelse return false;
        next.len = 0;
        for (cur.pcs[0..cur.len]) |pc| {
            const ok = switch (program[pc]) {
                .char => |x| x == c,
                .class => |r| holds(r, c),
                .any_but_newline => c != '\n',
                .any => true,
                else => false,
            };
            if (!ok) continue;
            const after = if (i + here.?[1] < text.len) decode(text, i + here.?[1])[0] else null;
            if (add(program, &next, stack, pc + 1, step + 1, c, after)) return true;
        }
        std.mem.swap(Threads, &cur, &next);
        prev = c;
        i += here.?[1];
    }
}

/// Adds the thread at `start` to `list`, following jumps, splits and assertions (judged between `prev` and `ch`); true when it reaches
/// `match`.
fn add(program: []const Inst, list: *Threads, stack: []u32, start: u32, step: usize, prev: ?u21, ch: ?u21) bool {
    var top: usize = 0;
    stack[top] = start;
    top += 1;
    while (top > 0) {
        top -= 1;
        const pc = stack[top];
        if (list.seen[pc] == step) continue;
        list.seen[pc] = step;
        switch (program[pc]) {
            .match => return true,
            .jmp => |to| {
                stack[top] = to;
                top += 1;
            },
            .split => |to| {
                stack[top] = to[1];
                stack[top + 1] = to[0];
                top += 2;
            },
            .save => {
                stack[top] = pc + 1;
                top += 1;
            },
            .assert => |x| {
                if (holdsAt(x, prev, ch)) {
                    stack[top] = pc + 1;
                    top += 1;
                }
            },
            else => {
                list.pcs[list.len] = pc;
                list.len += 1;
            },
        }
    }
    return false;
}

/// Whether the assertion `x` holds between the characters `prev` and `ch` (null at the start and at the end of the text).
fn holdsAt(x: Assertion, prev: ?u21, ch: ?u21) bool {
    return switch (x) {
        .text_start => prev == null,
        .text_end => ch == null,
        .line_start => prev == null or prev.? == '\n',
        .line_end => ch == null or ch.? == '\n',
        .word => isWord(prev) != isWord(ch),
        .not_word => isWord(prev) == isWord(ch),
    };
}

/// The value of a capture slot the match did not set.
const unset = std.math.maxInt(usize);

/// What the walk through a thread's empty moves has left to do: visit an instruction, or put a slot back as it was.
const Frame = union(enum) { visit: u32, restore: struct { slot: u32, old: usize } };

/// The threads of one step of the capturing Pike VM, in priority order: the instruction each waits at and the capture slots it carries.
const List = struct {
    pcs: []u32,
    caps: []usize,
    /// The step at which each instruction was last added, so that it is added once per step.
    seen: []usize,
    len: usize = 0,
};

/// The capturing Pike VM behind `replaceAll`. A thread's priority is its place in its list, which the order of the splits of the
/// program fixes (the preferred branch first); the first thread to match ends the search of every thread after it.
const Vm = struct {
    program: []const Inst,
    slots: usize,
    lists: [2]List,
    /// The slots of the thread being added, which `Frame.restore` returns to what they were.
    work: []usize,
    stack: []Frame,
    /// The slots of the last match found.
    best: []usize,
    /// The step number the next search starts at: above every number in a `seen`.
    step: usize = 0,

    /// What `search` knows of a match besides its slots: the character before its end.
    const Found = struct { end_prev: ?u21 };

    fn init(a: Allocator, program: []const Inst, slots: usize) Allocator.Error!Vm {
        const n = program.len;
        var vm: Vm = .{ .program = program, .slots = slots, .lists = undefined, .work = undefined, .stack = undefined, .best = undefined };
        for (&vm.lists) |*l| {
            l.* = .{ .pcs = try a.alloc(u32, n), .caps = try a.alloc(usize, n * slots), .seen = try a.alloc(usize, n) };
            @memset(l.seen, unset);
        }
        vm.work = try a.alloc(usize, slots);
        vm.stack = try a.alloc(Frame, n + 2);
        vm.best = try a.alloc(usize, slots);
        return vm;
    }

    /// The first match, by priority, that starts at or after `from`, in `best`; `prev` is the character before `from`.
    fn search(vm: *Vm, text: []const u8, from: usize, prev0: ?u21) ?Found {
        var cur = &vm.lists[0];
        var next = &vm.lists[1];
        cur.len = 0;
        next.len = 0;
        var i = from;
        var prev = prev0;
        var step = vm.step;
        var found: ?Found = null;
        while (true) : (step += 1) {
            const here: ?struct { u21, usize } = if (i < text.len) decode(text, i) else null;
            const ch: ?u21 = if (here) |h| h[0] else null;
            // Until a match is found, a thread starts at each position, after those that started before.
            if (found == null) {
                @memset(vm.work, unset);
                vm.add(cur, 0, step, i, prev, ch);
            }
            if (cur.len == 0 and (found != null or here == null)) break;
            next.len = 0;
            for (0..cur.len) |k| {
                const pc = cur.pcs[k];
                if (vm.program[pc] == .match) {
                    @memcpy(vm.best, cur.caps[k * vm.slots ..][0..vm.slots]);
                    found = .{ .end_prev = prev };
                    break;
                }
                const cc = ch orelse continue;
                const ok = switch (vm.program[pc]) {
                    .char => |x| x == cc,
                    .class => |r| holds(r, cc),
                    .any_but_newline => cc != '\n',
                    .any => true,
                    else => unreachable,
                };
                if (!ok) continue;
                const len = here.?[1];
                const after = if (i + len < text.len) decode(text, i + len)[0] else null;
                @memcpy(vm.work, cur.caps[k * vm.slots ..][0..vm.slots]);
                vm.add(next, pc + 1, step + 1, i + len, cc, after);
            }
            const c = ch orelse break;
            std.mem.swap(*List, &cur, &next);
            prev = c;
            i += here.?[1];
        }
        vm.step = step + 2;
        return found;
    }

    /// Adds the thread at `start` to `list`, following jumps, splits (preferred branch first), slot saves (to `pos`) and assertions
    /// (judged between `prev` and `ch`), carrying the slots in `work`; the threads it ends in are the ones that wait on a character or
    /// match.
    fn add(vm: *Vm, list: *List, start: u32, step: usize, pos: usize, prev: ?u21, ch: ?u21) void {
        var top: usize = 1;
        vm.stack[0] = .{ .visit = start };
        while (top > 0) {
            top -= 1;
            const pc = switch (vm.stack[top]) {
                .restore => |r| {
                    vm.work[r.slot] = r.old;
                    continue;
                },
                .visit => |pc| pc,
            };
            if (list.seen[pc] == step) continue;
            list.seen[pc] = step;
            switch (vm.program[pc]) {
                .jmp => |to| {
                    vm.stack[top] = .{ .visit = to };
                    top += 1;
                },
                .split => |to| {
                    vm.stack[top] = .{ .visit = to[1] };
                    vm.stack[top + 1] = .{ .visit = to[0] };
                    top += 2;
                },
                .save => |slot| {
                    vm.stack[top] = .{ .restore = .{ .slot = slot, .old = vm.work[slot] } };
                    vm.stack[top + 1] = .{ .visit = pc + 1 };
                    top += 2;
                    vm.work[slot] = pos;
                },
                .assert => |x| {
                    if (holdsAt(x, prev, ch)) {
                        vm.stack[top] = .{ .visit = pc + 1 };
                        top += 1;
                    }
                },
                else => {
                    list.pcs[list.len] = pc;
                    @memcpy(list.caps[list.len * vm.slots ..][0..vm.slots], vm.work);
                    list.len += 1;
                },
            }
        }
    }
};

/// The group a `$` reference at the start of `s` (the text after the `$`) names: its name, and the length of the reference. Null when
/// `s` starts none: `${name}` or the longest run of `[_0-9A-Za-z]`.
fn reference(s: []const u8) ?struct { name: []const u8, len: usize } {
    const braced = s.len > 0 and s[0] == '{';
    const from: usize = if (braced) 1 else 0;
    var k = from;
    while (k < s.len and (std.ascii.isAlphanumeric(s[k]) or s[k] == '_')) k += 1;
    if (k == from) return null;
    if (!braced) return .{ .name = s[0..k], .len = k };
    if (k >= s.len or s[k] != '}') return null;
    return .{ .name = s[1..k], .len = k + 1 };
}
