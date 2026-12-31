//! syntax.zig: the tree and spans a query parses to, and the byte and expectation a text that does not parse fails at.

const std = @import("std");
const syntax = @import("syntax.zig");
const failures = @import("failure.zig");
const t = std.testing;

fn expectRefused(q: []const u8, at: usize, expected: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: failures.Failure = .{};
    if (syntax.parse(a, q, &f)) |_| {
        std.debug.print("`{s}` parsed\n", .{q});
        return error.TestUnexpectedResult;
    } else |err| try t.expectEqual(error.QueryFailed, err);
    try t.expectEqual(failures.Class.syntax, f.class);
    try t.expectEqual(at, f.span.?.start);
    const pad = try a.alloc(u8, at);
    @memset(pad, ' ');
    const want = try std.fmt.allocPrint(a, "cannot parse the query at byte {d}: expected {s}:\n    {s}\n    {s}^\n", .{ at, expected, q, pad });
    try t.expectEqualStrings(want, f.chain[0]);
}

test "syntax: a text that does not parse names the byte it stopped at and what it expected there" {
    try expectRefused("", 0, "an expression");
    try expectRefused("+", 0, "an expression");
    try expectRefused("deps(", 5, "`,` or `)`");
    try expectRefused("f( )", 2, "`,` or `)`");
    try expectRefused("f(a,)", 3, "`,` or `)`");
    try expectRefused("(a", 2, "`)`");
    try expectRefused("set(a", 5, "a word or `)`");
    try expectRefused("set(a b", 7, "a word or `)`");
    try expectRefused("set(a ", 6, "a word or `)`");
    try expectRefused("set(a 'b", 8, "`'`");
    try expectRefused("set('a", 6, "`'`");
    try expectRefused("fileset(a", 9, "a word or `)`");
    try expectRefused("fileset(a 'b", 12, "`'`");
    try expectRefused("fileset('a", 10, "`'`");
    try expectRefused("set('a'b)", 7, "a word or `)`");
    try expectRefused("'abc", 4, "`'`");
    try expectRefused("\"abc", 4, "`\"`");
    try expectRefused("01", 0, "an integer without a leading 0");
    try expectRefused("99999999999999999999999", 0, "an integer of at most 64 bits");
    try expectRefused("a +", 3, "an expression");
    try expectRefused("a union", 2, "an operator or the end of the expression");
    try expectRefused("a intersectb", 2, "an operator or the end of the expression");
    try expectRefused("a b", 2, "an operator or the end of the expression");
    try expectRefused("None(a)", 4, "an operator or the end of the expression");
    try expectRefused("deps(a) )", 8, "an operator or the end of the expression");
}

test "syntax: the tree of a query, the span of each expression and the words of a set" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: failures.Failure = .{};

    const q = "  deps( //a:b , 2 ,None) - (x ^ 'y z')  ";
    const e = try syntax.parse(a, q, &f);
    try t.expectEqual(@as(usize, 2), e.span.start);
    try t.expectEqual(q.len - 2, e.span.end);
    const ops = e.kind.ops;
    const call = ops.first.kind.function;
    try t.expectEqualStrings("deps", call.name);
    try t.expectEqual(@as(usize, 3), call.args.len);
    try t.expectEqualStrings("//a:b", call.args[0].kind.string);
    try t.expectEqualStrings("//a:b", q[call.args[0].span.start..call.args[0].span.end]);
    try t.expectEqual(@as(u64, 2), call.args[1].kind.integer);
    try t.expect(call.args[2].kind == .none);
    try t.expectEqual(syntax.BinaryOp.except, ops.rest[0].op);
    // A parenthesized operand spans the text inside the parentheses.
    const inner = ops.rest[0].expr;
    try t.expectEqualStrings("x ^ 'y z'", q[inner.span.start..inner.span.end]);
    try t.expectEqual(syntax.BinaryOp.intersect, inner.kind.ops.rest[0].op);
    try t.expectEqualStrings("y z", inner.kind.ops.rest[0].expr.kind.string);

    const s = try syntax.parse(a, "set( a  'b c' \"d\" ) union fileset() + _f() + 0", &f);
    const words = s.kind.ops.first.kind.set;
    try t.expectEqual(@as(usize, 3), words.len);
    try t.expectEqualStrings("b c", words[1].text);
    try t.expectEqual(@as(usize, 8), words[1].span.start);
    try t.expectEqual(syntax.BinaryOp.@"union", s.kind.ops.rest[0].op);
    try t.expectEqual(@as(usize, 0), s.kind.ops.rest[0].expr.kind.fileset.len);
    try t.expectEqualStrings("_f", s.kind.ops.rest[1].expr.kind.function.name);
    try t.expectEqual(@as(u64, 0), s.kind.ops.rest[2].expr.kind.integer);

    try t.expectEqualStrings("None", (try syntax.parse(a, "'None'", &f)).kind.string);
    try t.expect((try syntax.parse(a, "None", &f)).kind == .none);
    try t.expectEqualStrings("a-b", (try syntax.parse(a, "a-b", &f)).kind.string);
    try t.expectEqual(syntax.BinaryOp.except, (try syntax.parse(a, "a -b", &f)).kind.ops.rest[0].op);
    try t.expectEqual(syntax.BinaryOp.@"union", (try syntax.parse(a, "a\t+\nb", &f)).kind.ops.rest[0].op);
    try t.expectEqualStrings("a", (try syntax.parse(a, "(((a)))", &f)).kind.string);
    const g = (try syntax.parse(a, "f((a), 'b', \"c\", d)", &f)).kind.function;
    try t.expectEqual(@as(usize, 4), g.args.len);
    try t.expectEqualStrings("c", g.args[2].kind.string);
}

test "syntax: a word that starts with a digit is a word, not an integer" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: failures.Failure = .{};

    const q = "kind(2to3, //foo:bar)";
    const call = (try syntax.parse(a, q, &f)).kind.function;
    try t.expectEqualStrings("2to3", call.args[0].kind.string);
    try t.expectEqual(@as(usize, 5), call.args[0].span.start);
    try t.expectEqual(@as(usize, 9), call.args[0].span.end);
    try t.expectEqual(@as(u64, 2), (try syntax.parse(a, "deps(//foo:bar, 2)", &f)).kind.function.args[1].kind.integer);
    try t.expectEqualStrings("0abc", (try syntax.parse(a, "kind(0abc, //a:b)", &f)).kind.function.args[0].kind.string);
    try t.expectEqualStrings("01abc", (try syntax.parse(a, "kind(01abc, //a:b)", &f)).kind.function.args[0].kind.string);
    try t.expectEqualStrings("12-3", (try syntax.parse(a, "deps(//a:b, 12-3)", &f)).kind.function.args[1].kind.string);
    try t.expectEqualStrings("1.5", (try syntax.parse(a, "kind(1.5, //a:b)", &f)).kind.function.args[0].kind.string);
    try t.expectEqualStrings("2to3", (try syntax.parse(a, "set(2to3)", &f)).kind.set[0].text);
    // Spaces around `-` keep it an operator.
    try t.expectEqual(syntax.BinaryOp.except, (try syntax.parse(a, "1 - 3", &f)).kind.ops.rest[0].op);
    try expectRefused("kind(2\u{e9}, //foo:bar)", 6, "`,` or `)`");
    try t.expectEqualStrings("2\u{e9}", (try syntax.parse(a, "kind('2\u{e9}', //foo:bar)", &f)).kind.function.args[0].kind.string);
}

test "syntax: each allocation failing in turn gives error.OutOfMemory, then the same tree or failure" {
    const Case = struct { q: []const u8, parses: bool };
    for ([_]Case{
        .{ .q = "deps(set(a b c), 1, kind(x, y)) + (c - d) ^ fileset(e f g)", .parses = true },
        .{ .q = "f(a, ", .parses = false },
    }) |c| {
        // The outcome with no allocation failing: the tree, or the failure.
        var ref_arena: std.heap.ArenaAllocator = .init(t.allocator);
        defer ref_arena.deinit();
        var ref_failure: failures.Failure = .{};
        const ref = syntax.parse(ref_arena.allocator(), c.q, &ref_failure);
        if (c.parses) _ = try ref else try t.expectError(error.QueryFailed, ref);
        var i: usize = 0;
        while (true) : (i += 1) {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
            var f: failures.Failure = .{};
            if (syntax.parse(failing.allocator(), c.q, &f)) |tree| {
                try t.expect(c.parses);
                try t.expectEqualDeep(try ref, tree);
            } else |err| switch (err) {
                error.OutOfMemory => continue,
                error.QueryFailed => {
                    try t.expect(!c.parses);
                    try t.expectEqual(ref_failure.class, f.class);
                    try t.expectEqual(ref_failure.span, f.span);
                    try t.expectEqualDeep(ref_failure.chain, f.chain);
                },
            }
            break;
        }
        // Every allocation the parse makes was failed once on the way.
        try t.expect(i > 0);
    }
}

fn expectContext(a: std.mem.Allocator, q: []const u8, span: failures.Span, shown: []const u8) !void {
    const pad = try a.alloc(u8, span.start);
    @memset(pad, ' ');
    const dashes = try a.alloc(u8, shown.len - 2);
    @memset(dashes, '-');
    const want = try std.fmt.allocPrint(a, "\n    {s}{s}{s}\n    {s}^{s}^\n", .{ q[0..span.start], shown, q[span.end..], pad, dashes });
    try t.expectEqualStrings(want, try syntax.context(a, q, span));
}

test "syntax: context cuts a span of more than 80 bytes in the middle to 80 as Buck2 does, and points at what is shown" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const eighty = "a" ** 80;
    try expectContext(a, eighty, .{ .start = 0, .end = 80 }, eighty);
    const ninety_nine = "a" ** 99;
    try expectContext(a, "f(" ++ ninety_nine ++ ")", .{ .start = 2, .end = 101 }, ("a" ** 34) ++ "<<omitted>>" ++ ("a" ** 34));
}

test "syntax: context cuts a span on character boundaries, the head rounded up and the tail rounded down" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const q = "a" ++ ("\u{e9}" ** 49) ++ "a";
    try t.expectEqual(@as(usize, 100), q.len);
    try expectContext(arena.allocator(), q, .{ .start = 0, .end = 100 }, "a" ++ ("\u{e9}" ** 17) ++ "<<omitted>>" ++ ("\u{e9}" ** 17) ++ "a");
}

test "syntax: context of a span shorter than three bytes is a single caret, and each allocation failing in turn is OutOfMemory" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("\n    ab\n    ^\n", try syntax.context(arena.allocator(), "ab", .{ .start = 0, .end = 0 }));
    try t.expectEqualStrings("\n    ab\n     ^\n", try syntax.context(arena.allocator(), "ab", .{ .start = 1, .end = 2 }));
    const long = "a" ** 100;
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        _ = syntax.context(failing.allocator(), long, .{ .start = 0, .end = 100 }) catch |err| {
            try t.expectEqual(error.OutOfMemory, err);
            continue;
        };
        break;
    }
    try t.expect(i > 0);
}

test "syntax: a text is an unquoted word when it is one or more ASCII letters, digits and bytes of `*/@._:$#%-`, and nothing else" {
    for ([_][]const u8{ "a", "Z9", "root//pkg:name", "*/@._:$#%-", "0", "123abc", "None" }) |s| try t.expect(syntax.isUnquotedWord(s));
    for ([_][]const u8{ "", " ", "a b", "root//pkg:name[sub]", "root//:libc++", "it's", "a\"b", "a,b", "(a)", "a\n", "caf\u{e9}" }) |s| try t.expect(!syntax.isUnquotedWord(s));
}
