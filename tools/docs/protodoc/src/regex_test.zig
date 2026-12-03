// SPDX-License-Identifier: Apache-2.0
//! The regular-expression matcher the JSON Schema validator of the tests uses for "pattern": the part of ECMA-262 patterns that the
//! generated schemas and the meta-schemas use, and nothing more. It takes literal ASCII characters, a backslash before ASCII punctuation,
//! ".", character classes with ranges, a leading "^" for negation and a "-" first or last, the anchors "^" and "$", groups, "|", and the
//! greedy quantifiers "?", "*", "+", "{n}", "{n,}" and "{n,m}". Every other pattern (a letter escape such as \d, a "(?" group, a
//! backreference, a byte outside ASCII, an unbalanced bracket or parenthesis, a quantifier with nothing before it, a lazy quantifier) is
//! refused with error.UnsupportedPattern when the pattern is compiled, so no pattern is ever matched in a way its author did not mean.
//! A match is a search, as in JSON Schema: the pattern may match anywhere in the text unless it is anchored. The text is read as bytes.
//! The pattern is compiled to a small program and run over (instruction, position) states, each visited once, so a pattern such as
//! "(a*)*" ends. The tests match each pattern of the generated schemas and of the meta-schemas against strings that fit and strings that
//! do not, the edges of the repetition counts, alternation, nested groups, the search rule, and each refusal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const t = std.testing;

pub const Error = error{ OutOfMemory, UnsupportedPattern };

/// The largest count a "{n,m}" may hold, and the most instructions a compiled pattern may take.
const max_count = 1000;
const max_program = 100_000;

const Set = [256]bool;

const Node = union(enum) {
    char: u8,
    any,
    class: *const Set,
    begin,
    end,
    alt: []const []const Node,
    rep: Rep,
};

const Rep = struct { node: *const Node, min: u32, max: ?u32 };

const Quant = struct { min: u32, max: ?u32 };

const Parser = struct {
    a: Allocator,
    src: []const u8,
    pos: usize = 0,

    fn peek(p: *const Parser) ?u8 {
        return if (p.pos < p.src.len) p.src[p.pos] else null;
    }

    fn parseAlt(p: *Parser) Error![]const []const Node {
        var branches: std.ArrayList([]const Node) = .empty;
        while (true) {
            try branches.append(p.a, try p.parseSeq());
            if (p.peek() == '|') {
                p.pos += 1;
                continue;
            }
            return branches.items;
        }
    }

    fn parseSeq(p: *Parser) Error![]const Node {
        var nodes: std.ArrayList(Node) = .empty;
        while (p.peek()) |c| {
            if (c == '|' or c == ')') break;
            var node = try p.parseAtom(c);
            const is_anchor = std.meta.activeTag(node) == .begin or std.meta.activeTag(node) == .end;
            if (try p.parseQuantifier()) |q| {
                if (is_anchor) return error.UnsupportedPattern;
                const inner = try p.a.create(Node);
                inner.* = node;
                node = .{ .rep = .{ .node = inner, .min = q.min, .max = q.max } };
            }
            try nodes.append(p.a, node);
        }
        return nodes.items;
    }

    fn parseAtom(p: *Parser, c: u8) Error!Node {
        p.pos += 1;
        switch (c) {
            '(' => {
                if (p.peek() == '?') return error.UnsupportedPattern;
                const alts = try p.parseAlt();
                if (p.peek() != ')') return error.UnsupportedPattern;
                p.pos += 1;
                return .{ .alt = alts };
            },
            '[' => return p.parseClass(),
            '.' => return .any,
            '^' => return .begin,
            '$' => return .end,
            '\\' => return .{ .char = try p.escaped() },
            '*', '+', '?', '{', '}', ']' => return error.UnsupportedPattern,
            else => {
                if (c >= 0x80) return error.UnsupportedPattern;
                return .{ .char = c };
            },
        }
    }

    /// The byte after a backslash: ASCII punctuation only, as itself.
    fn escaped(p: *Parser) Error!u8 {
        const c = p.peek() orelse return error.UnsupportedPattern;
        p.pos += 1;
        if (c < 0x21 or c > 0x7e or std.ascii.isAlphanumeric(c)) return error.UnsupportedPattern;
        return c;
    }

    fn parseQuantifier(p: *Parser) Error!?Quant {
        const c = p.peek() orelse return null;
        const q: Quant = switch (c) {
            '*' => blk: {
                p.pos += 1;
                break :blk .{ .min = 0, .max = null };
            },
            '+' => blk: {
                p.pos += 1;
                break :blk .{ .min = 1, .max = null };
            },
            '?' => blk: {
                p.pos += 1;
                break :blk .{ .min = 0, .max = 1 };
            },
            '{' => try p.braces(),
            else => return null,
        };
        if (p.peek() == '?') return error.UnsupportedPattern;
        return q;
    }

    fn braces(p: *Parser) Error!Quant {
        p.pos += 1;
        const min = try p.number();
        var max: ?u32 = min;
        if (p.peek() == ',') {
            p.pos += 1;
            max = if (p.peek() == '}') null else try p.number();
        }
        if (p.peek() != '}') return error.UnsupportedPattern;
        p.pos += 1;
        if (max) |m| if (m < min) return error.UnsupportedPattern;
        return .{ .min = min, .max = max };
    }

    fn number(p: *Parser) Error!u32 {
        const start = p.pos;
        var n: u32 = 0;
        while (p.peek()) |c| {
            if (c < '0' or c > '9') break;
            n = n * 10 + (c - '0');
            if (n > max_count) return error.UnsupportedPattern;
            p.pos += 1;
        }
        if (p.pos == start) return error.UnsupportedPattern;
        return n;
    }

    fn parseClass(p: *Parser) Error!Node {
        const set = try p.a.create(Set);
        set.* = [_]bool{false} ** 256;
        const negate = p.peek() == '^';
        if (negate) p.pos += 1;
        var first = true;
        while (true) {
            const c = p.peek() orelse return error.UnsupportedPattern;
            if (c == ']') {
                if (first) return error.UnsupportedPattern;
                p.pos += 1;
                break;
            }
            first = false;
            const lo = try p.classChar();
            if (p.peek() == '-' and p.pos + 1 < p.src.len and p.src[p.pos + 1] != ']') {
                p.pos += 1;
                const hi = try p.classChar();
                if (hi < lo) return error.UnsupportedPattern;
                var b: usize = lo;
                while (b <= hi) : (b += 1) set[b] = true;
            } else {
                set[lo] = true;
            }
        }
        if (negate) {
            for (set) |*b| b.* = !b.*;
        }
        return .{ .class = set };
    }

    fn classChar(p: *Parser) Error!u8 {
        const c = p.peek() orelse return error.UnsupportedPattern;
        p.pos += 1;
        if (c == '\\') return p.escaped();
        if (c >= 0x80) return error.UnsupportedPattern;
        return c;
    }
};

const Inst = union(enum) {
    char: u8,
    any,
    class: *const Set,
    begin,
    end,
    split: [2]usize,
    jmp: usize,
    match,
};

const Compiler = struct {
    a: Allocator,
    prog: std.ArrayList(Inst) = .empty,

    fn emit(c: *Compiler, i: Inst) Error!void {
        if (c.prog.items.len >= max_program) return error.UnsupportedPattern;
        try c.prog.append(c.a, i);
    }

    fn node(c: *Compiler, n: Node) Error!void {
        switch (n) {
            .char => |ch| try c.emit(.{ .char = ch }),
            .any => try c.emit(.any),
            .class => |s| try c.emit(.{ .class = s }),
            .begin => try c.emit(.begin),
            .end => try c.emit(.end),
            .alt => |branches| try c.alt(branches),
            .rep => |r| try c.rep(r),
        }
    }

    fn seq(c: *Compiler, nodes: []const Node) Error!void {
        for (nodes) |n| try c.node(n);
    }

    fn alt(c: *Compiler, branches: []const []const Node) Error!void {
        if (branches.len == 1) return c.seq(branches[0]);
        var jumps: std.ArrayList(usize) = .empty;
        for (branches, 0..) |b, i| {
            if (i + 1 < branches.len) {
                const sp = c.prog.items.len;
                try c.emit(.{ .split = .{ sp + 1, 0 } });
                try c.seq(b);
                try jumps.append(c.a, c.prog.items.len);
                try c.emit(.{ .jmp = 0 });
                c.prog.items[sp].split[1] = c.prog.items.len;
            } else {
                try c.seq(b);
            }
        }
        for (jumps.items) |j| c.prog.items[j] = .{ .jmp = c.prog.items.len };
    }

    fn rep(c: *Compiler, r: Rep) Error!void {
        var i: u32 = 0;
        while (i < r.min) : (i += 1) try c.node(r.node.*);
        if (r.max) |m| {
            var splits: std.ArrayList(usize) = .empty;
            var k = r.min;
            while (k < m) : (k += 1) {
                const sp = c.prog.items.len;
                try c.emit(.{ .split = .{ sp + 1, 0 } });
                try splits.append(c.a, sp);
                try c.node(r.node.*);
            }
            for (splits.items) |sp| c.prog.items[sp].split[1] = c.prog.items.len;
        } else {
            const sp = c.prog.items.len;
            try c.emit(.{ .split = .{ sp + 1, 0 } });
            try c.node(r.node.*);
            try c.emit(.{ .jmp = sp });
            c.prog.items[sp].split[1] = c.prog.items.len;
        }
    }
};

/// Whether `pattern` matches anywhere in `text`. error.UnsupportedPattern when the pattern is outside the supported part.
pub fn matches(alloc: Allocator, pattern: []const u8, text: []const u8) Error!bool {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Parser{ .a = a, .src = pattern };
    const alts = try p.parseAlt();
    if (p.pos != pattern.len) return error.UnsupportedPattern;
    var c = Compiler{ .a = a };
    try c.alt(alts);
    try c.emit(.match);
    return run(a, c.prog.items, text);
}

/// Searches for a path through `prog` from any start position. A state is entered at most once: with no captures, a state that failed
/// fails again, and one met again on its own path is a loop that consumed nothing.
fn run(a: Allocator, prog: []const Inst, text: []const u8) Error!bool {
    const width = text.len + 1;
    const seen = try a.alloc(bool, prog.len * width);
    @memset(seen, false);
    var stack: std.ArrayList([2]usize) = .empty;
    var start: usize = 0;
    while (start <= text.len) : (start += 1) try stack.append(a, .{ 0, start });
    while (stack.pop()) |st| {
        const pc = st[0];
        const pos = st[1];
        const idx = pc * width + pos;
        if (seen[idx]) continue;
        seen[idx] = true;
        switch (prog[pc]) {
            .char => |ch| if (pos < text.len and text[pos] == ch) try stack.append(a, .{ pc + 1, pos + 1 }),
            .any => if (pos < text.len and text[pos] != '\n' and text[pos] != '\r') try stack.append(a, .{ pc + 1, pos + 1 }),
            .class => |s| if (pos < text.len and s[text[pos]]) try stack.append(a, .{ pc + 1, pos + 1 }),
            .begin => if (pos == 0) try stack.append(a, .{ pc + 1, pos }),
            .end => if (pos == text.len) try stack.append(a, .{ pc + 1, pos }),
            .split => |s| {
                try stack.append(a, .{ s[0], pos });
                try stack.append(a, .{ s[1], pos });
            },
            .jmp => |j| try stack.append(a, .{ j, pos }),
            .match => return true,
        }
    }
    return false;
}

fn yes(pattern: []const u8, text: []const u8) !void {
    try t.expect(try matches(t.allocator, pattern, text));
}

fn no(pattern: []const u8, text: []const u8) !void {
    try t.expect(!(try matches(t.allocator, pattern, text)));
}

fn refused(pattern: []const u8) !void {
    try t.expectError(error.UnsupportedPattern, matches(t.allocator, pattern, "x"));
}

test "regex: the int64 and uint64 patterns take digits within their length and nothing else" {
    try yes("^-?[0-9]{1,19}$", "0");
    try yes("^-?[0-9]{1,19}$", "-9223372036854775808");
    try yes("^-?[0-9]{1,19}$", "1234567890123456789");
    try no("^-?[0-9]{1,19}$", "12345678901234567890");
    try no("^-?[0-9]{1,19}$", "");
    try no("^-?[0-9]{1,19}$", "-");
    try no("^-?[0-9]{1,19}$", "--1");
    try no("^-?[0-9]{1,19}$", "1.5");
    try no("^-?[0-9]{1,19}$", "12a");
    try no("^-?[0-9]{1,19}$", "1\n");
    try yes("^[0-9]{1,20}$", "18446744073709551615");
    try no("^[0-9]{1,20}$", "184467440737095516150");
    try no("^[0-9]{1,20}$", "-1");
    try no("^[0-9]{1,20}$", "");
}

test "regex: the map key patterns" {
    try yes("^-?[0-9]{1,10}$", "-2147483648");
    try no("^-?[0-9]{1,10}$", "12345678901");
    try yes("^[0-9]{1,10}$", "4294967295");
    try no("^[0-9]{1,10}$", "-4");
    try yes("^-?[0-9]{1,19}$", "-5");
    try yes("^[0-9]{1,20}$", "5");
}

test "regex: the bytes pattern has a class that ends with a dash, a star and a bounded count" {
    const p = "^[A-Za-z0-9+/_-]*={0,2}$";
    try yes(p, "");
    try yes(p, "aGVsbG8=");
    try yes(p, "aGVsbG8==");
    try yes(p, "a-b_c+d/e");
    try no(p, "aGVsbG8===");
    try no(p, "a b");
    try no(p, "a=b");
    try no(p, "a.b");
}

test "regex: the timestamp pattern" {
    const p = "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,9})?(Z|[+-][0-9]{2}:[0-9]{2})$";
    try yes(p, "2026-09-01T10:20:30Z");
    try yes(p, "2026-09-01T10:20:30.5Z");
    try yes(p, "2026-09-01T10:20:30.123456789+02:00");
    try yes(p, "2026-09-01T10:20:30-07:00");
    try no(p, "2026-09-01T10:20:30");
    try no(p, "2026-09-01T10:20:30.Z");
    try no(p, "2026-09-01T10:20:30.1234567890Z");
    try no(p, "2026-09-01 10:20:30Z");
    try no(p, "2026-09-01T10:20:30+0200");
    try no(p, "2026-09-01T10:20:30z");
    try no(p, "2026-9-01T10:20:30Z");
    try no(p, "2026-09-01T10:20:30Zx");
}

test "regex: the duration pattern" {
    const p = "^-?[0-9]{1,12}(\\.[0-9]{1,9})?s$";
    try yes(p, "3s");
    try yes(p, "-3.000000001s");
    try yes(p, "123456789012s");
    try no(p, "1234567890123s");
    try no(p, "3");
    try no(p, "3.s");
    try no(p, "3.0000000001s");
    try no(p, "s");
    try no(p, "3 s");
}

test "regex: the two meta-schema patterns" {
    try yes("^[^#]*#?$", "");
    try yes("^[^#]*#?$", "a");
    try yes("^[^#]*#?$", "a#");
    try yes("^[^#]*#?$", "https://x.example/y/z");
    try yes("^[^#]*#?$", "#");
    try no("^[^#]*#?$", "a#frag");
    try no("^[^#]*#?$", "a##");
    try no("^[^#]*#?$", "#/a");
    try yes("^[A-Za-z_][-A-Za-z0-9._]*$", "a");
    try yes("^[A-Za-z_][-A-Za-z0-9._]*$", "_x-1.2_y");
    try yes("^[A-Za-z_][-A-Za-z0-9._]*$", "meta");
    try no("^[A-Za-z_][-A-Za-z0-9._]*$", "");
    try no("^[A-Za-z_][-A-Za-z0-9._]*$", "1bad");
    try no("^[A-Za-z_][-A-Za-z0-9._]*$", "-x");
    try no("^[A-Za-z_][-A-Za-z0-9._]*$", "a b");
    try no("^[A-Za-z_][-A-Za-z0-9._]*$", "a#b");
}

test "regex: a repeat count accepts its bounds and refuses outside them" {
    try yes("^a{3}$", "aaa");
    try no("^a{3}$", "aa");
    try no("^a{3}$", "aaaa");
    try yes("^a{2,}$", "aa");
    try yes("^a{2,}$", "aaaaaaaaaa");
    try no("^a{2,}$", "a");
    try yes("^a{0,2}$", "");
    try yes("^a{0,2}$", "aa");
    try no("^a{0,2}$", "aaa");
    try yes("^a{0}$", "");
    try no("^a{0}$", "a");
    try yes("^(ab){2}$", "abab");
    try no("^(ab){2}$", "ab");
    try no("^(ab){2}$", "ababab");
}

test "regex: the quantifiers ? * and +" {
    try yes("^ab?c$", "ac");
    try yes("^ab?c$", "abc");
    try no("^ab?c$", "abbc");
    try yes("^ab*c$", "ac");
    try yes("^ab*c$", "abbbc");
    try no("^ab*c$", "adc");
    try yes("^ab+c$", "abc");
    try no("^ab+c$", "ac");
}

test "regex: alternation, at the top and inside a group, with an empty branch" {
    try yes("^(cat|dog)$", "cat");
    try yes("^(cat|dog)$", "dog");
    try no("^(cat|dog)$", "cow");
    try no("^(cat|dog)$", "catdog");
    try yes("^cat|dog$", "cat and more");
    try yes("^cat|dog$", "a hot dog");
    try no("^cat|dog$", "a cat");
    try yes("^a|b|c$", "xxc");
    try yes("^(a|)b$", "b");
    try yes("^(a|)b$", "ab");
    try no("^(a|)b$", "aab");
    try yes("", "anything");
    try yes("a|", "zzz");
}

test "regex: nested groups with quantifiers backtrack" {
    try yes("^((a|b)c)+$", "acbcac");
    try no("^((a|b)c)+$", "acbc c");
    try yes("^(a(b(c)?)?)*d$", "abcabad");
    try no("^(a(b(c)?)?)*d$", "abcabax");
    try yes("^(a+)+b$", "aaab");
    try no("^(a+)+b$", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaac");
    try yes("^a*a$", "aaaa");
    try yes("^(a*)*$", "aaa");
    try yes("^(a*)*b", "aab");
    try yes("^(a?)+$", "");
}

test "regex: matching is a search unless the pattern is anchored" {
    try yes("b", "abc");
    try yes("b", "b");
    try no("b", "xyz");
    try no("b", "");
    try yes("^a", "abc");
    try no("^b", "abc");
    try yes("c$", "abc");
    try no("b$", "abc");
    try yes("^$", "");
    try no("^$", "a");
    try yes("a.c", "xxabcxx");
}

test "regex: a dot matches any byte but a line break" {
    try yes("^.$", "x");
    try yes("^.$", " ");
    try yes("^...$", "a.c");
    try no("^.$", "\n");
    try no("^.$", "\r");
    try no("^.$", "");
    try no("^.$", "ab");
}

test "regex: classes take ranges, negation, escapes and a dash first or last" {
    try yes("^[a-c]+$", "abccba");
    try no("^[a-c]+$", "abd");
    try yes("^[^a-c]+$", "xyz");
    try no("^[^a-c]+$", "xaz");
    try yes("^[-a]+$", "a-a");
    try yes("^[a-]+$", "a-a");
    try no("^[-a]+$", "b");
    try yes("^[+/_-]+$", "+/_-");
    try yes("^[\\]\\-\\\\]+$", "]-\\");
    try no("^[\\]\\-\\\\]+$", "a");
    try yes("^[.]$", ".");
    try no("^[.]$", "a");
    try yes("^[a-cx-z]+$", "azbycx");
    try yes("^[0-9a-fA-F]+$", "09afAF");
    try yes("^[[]$", "[");
    try yes("^[^#]$", "\xc3");
}

test "regex: an escaped punctuation character is that character" {
    try yes("^a\\.b$", "a.b");
    try no("^a\\.b$", "axb");
    try yes("^\\-$", "-");
    try yes("^\\\\$", "\\");
    try yes("^\\(\\)\\[\\]\\{\\}$", "()[]{}");
    try yes("^\\^\\$\\|\\*\\+\\?$", "^$|*+?");
    try yes("^\\/$", "/");
}

test "regex: literal punctuation that is not special" {
    try yes("^a-b$", "a-b");
    try yes("^a,b$", "a,b");
    try yes("^a b$", "a b");
    try yes("^a#b/c:d=e$", "a#b/c:d=e");
}

test "regex: each pattern outside the supported part is refused" {
    try refused("\\d");
    try refused("\\w+");
    try refused("[\\d]");
    try refused("\\b");
    try refused("\\1");
    try refused("(?=a)");
    try refused("(?!a)");
    try refused("(?<=a)b");
    try refused("(?:a)");
    try refused("(a");
    try refused("a)");
    try refused("[a");
    try refused("[");
    try refused("a]");
    try refused("[]");
    try refused("[^]");
    try refused("[b-a]");
    try refused("[a-\\d]");
    try refused("*");
    try refused("+a");
    try refused("?");
    try refused("a**");
    try refused("a+*");
    try refused("^*");
    try refused("$+");
    try refused("a*?");
    try refused("a{1,2}?");
    try refused("{1}");
    try refused("a}");
    try refused("a{");
    try refused("a{1");
    try refused("a{x}");
    try refused("a{,2}");
    try refused("a{1,x}");
    try refused("a{3,2}");
    try refused("a{1001}");
    try refused("a\\");
    try refused("[a\\");
    try refused("\xc3\xa9");
    try refused("[\xc3\xa9]");
    try refused("[a-\xc3\xa9]");
    try refused("a{1000}{1000}");
}

test "regex: a refused pattern is refused whatever the text" {
    try t.expectError(error.UnsupportedPattern, matches(t.allocator, "\\d", ""));
    try t.expectError(error.UnsupportedPattern, matches(t.allocator, "(a", "(a"));
}

test "regex: every allocation failing is an error, never a wrong answer" {
    var fa = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, matches(fa.allocator(), "^a{1,3}(b|c)[d-f]$", "abd"));
    var n: usize = 1;
    while (n < 40) : (n += 1) {
        var f = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = n });
        if (matches(f.allocator(), "^a{1,3}(b|c)[d-f]$", "abd")) |r| {
            try t.expect(r);
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}
