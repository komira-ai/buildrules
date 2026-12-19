//! literals.zig: the target literals of a parsed query, their byte ranges, the order of the visit, what each reader keeps of it, and where
//! a failure of the visit is placed.

const std = @import("std");
const failures = @import("failure.zig");
const literals = @import("literals.zig");
const syntax = @import("syntax.zig");
const t = std.testing;

const Want = struct { []const u8, usize, usize };

fn expectLiterals(want: []const Want, got: []const literals.Literal, query: []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqualStrings(w[0], g.text);
        try t.expectEqual(w[1], g.start);
        try t.expectEqual(w[2], g.end);
        // The range is the text's place in the query.
        try t.expectEqualStrings(g.text, query[g.start..g.end]);
    }
}

/// The literals `query` visits, in order.
fn visited(a: std.mem.Allocator, query: []const u8) ![]const literals.Literal {
    var f: failures.Failure = .{};
    const top = try syntax.parse(a, query, &f);
    return literals.collect(a, query, &top, &f);
}

fn expectVisits(query: []const u8, want: []const Want) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try expectLiterals(want, try visited(arena.allocator(), query), query);
}

test "literals: a bare, single-quoted or double-quoted string is a literal whose range leaves out the quotes" {
    try expectVisits("//a:b", &.{.{ "//a:b", 0, 5 }});
    try expectVisits("'//a:b'", &.{.{ "//a:b", 1, 6 }});
    try expectVisits("\"//a:b\"", &.{.{ "//a:b", 1, 6 }});
    try expectVisits("  //a:b  ", &.{.{ "//a:b", 2, 7 }});
    try expectVisits("(//a:b)", &.{.{ "//a:b", 1, 6 }});
    try expectVisits("deps('')", &.{.{ "", 6, 6 }});
}

test "literals: None, an integer and a fileset are not literals" {
    try expectVisits("None", &.{});
    try expectVisits("3", &.{});
    try expectVisits("fileset(a/b.txt 'c d')", &.{});
    try expectVisits("deps(//a:b, None)", &.{.{ "//a:b", 5, 10 }});
}

test "literals: each word of set() is a literal, quoted or not" {
    try expectVisits("set(//a:b 'c:d' \"e:f\")", &.{ .{ "//a:b", 4, 9 }, .{ "c:d", 11, 14 }, .{ "e:f", 17, 20 } });
    try expectVisits("set()", &.{});
}

test "literals: the operands of + - ^ and of except, intersect and union are literals, in order" {
    try expectVisits("//a:b + //c:d - set(e:f) ^ 'g:h'", &.{ .{ "//a:b", 0, 5 }, .{ "//c:d", 8, 13 }, .{ "e:f", 20, 23 }, .{ "g:h", 28, 31 } });
    try expectVisits("a:a union b:b except c:c intersect d:d", &.{ .{ "a:a", 0, 3 }, .{ "b:b", 10, 13 }, .{ "c:c", 21, 24 }, .{ "d:d", 35, 38 } });
    try expectVisits("deps(a:a + b:b)", &.{ .{ "a:a", 5, 8 }, .{ "b:b", 11, 14 } });
}

test "literals: an argument is a literal when its type is a target set or a target-or-file set" {
    // targets
    try expectVisits("buildfile(//a:b)", &.{.{ "//a:b", 10, 15 }});
    try expectVisits("rdeps(//u:u, //t:t, 2)", &.{ .{ "//u:u", 6, 11 }, .{ "//t:t", 13, 18 } });
    try expectVisits("allpaths(a:a, b:b)", &.{ .{ "a:a", 9, 12 }, .{ "b:b", 14, 17 } });
    try expectVisits("somepath('a:a', \"b:b\")", &.{ .{ "a:a", 10, 13 }, .{ "b:b", 17, 20 } });
    try expectVisits("testsof(a:a)", &.{.{ "a:a", 8, 11 }});
    // targets or files
    try expectVisits("filter('^//x', //a:b)", &.{.{ "//a:b", 15, 20 }});
    try expectVisits("filter(x, set(a:a b:b))", &.{ .{ "a:a", 14, 17 }, .{ "b:b", 18, 21 } });
}

test "literals: a string argument of another type is no literal: a regex, an attribute, a value, an integer, a file, a captured string" {
    try expectVisits("kind('^foo', //a:b)", &.{.{ "//a:b", 13, 18 }});
    try expectVisits("kind(foo, //a:b)", &.{.{ "//a:b", 10, 15 }});
    try expectVisits("attrfilter(name, 'v', //a:b)", &.{.{ "//a:b", 22, 27 }});
    try expectVisits("nattrfilter(name, v, //a:b)", &.{.{ "//a:b", 21, 26 }});
    try expectVisits("attrregexfilter(name, '^v', //a:b)", &.{.{ "//a:b", 28, 33 }});
    try expectVisits("owner('path/to/file')", &.{});
    try expectVisits("deps(//a:b, 1, '//c:d')", &.{.{ "//a:b", 5, 10 }});
    try expectVisits("deps(//a:b, 12)", &.{.{ "//a:b", 5, 10 }});
}

test "literals: the expression a function captures is visited, and the strings in it are read by the types of its own functions" {
    try expectVisits("deps(//a:b, 1, filter('x', set(//c:d)))", &.{ .{ "//a:b", 5, 10 }, .{ "//c:d", 31, 36 } });
    try expectVisits("deps(//a:b, 1, kind('x', //c:d) + //e:f)", &.{ .{ "//a:b", 5, 10 }, .{ "//c:d", 25, 30 }, .{ "//e:f", 34, 39 } });
    try expectVisits("rdeps(//u:u, //t:t, 1, first_order_deps())", &.{ .{ "//u:u", 6, 11 }, .{ "//t:t", 13, 18 } });
    try expectVisits("deps(//a:b, 1, target_deps())", &.{.{ "//a:b", 5, 10 }});
}

test "literals: a text is visited each time it occurs, in the order of the text, and collect keeps every visit" {
    try expectVisits("set(a:a b:b a:a %s)", &.{ .{ "a:a", 4, 7 }, .{ "b:b", 8, 11 }, .{ "a:a", 12, 15 }, .{ "%s", 16, 18 } });
}

test "literals: extractTargetLiterals keeps each text once, in the order first visited, and leaves out %s" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var f: failures.Failure = .{};
    const q = "set(b:b a:a b:b %s) + '%s' + a:a + c:c";
    const got = try literals.extractTargetLiterals(arena.allocator(), q, &f);
    try expectLiterals(&.{ .{ "b:b", 4, 7 }, .{ "a:a", 8, 11 }, .{ "c:c", 35, 38 } }, got, q);
}

test "literals: extractTargetLiterals fails on a query that does not parse and on an unknown function" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var f: failures.Failure = .{};
    try t.expectError(error.QueryFailed, literals.extractTargetLiterals(arena.allocator(), "deps(", &f));
    try t.expectEqual(failures.Class.syntax, f.class);
    try t.expectError(error.QueryFailed, literals.extractTargetLiterals(arena.allocator(), "nosuch(a:a)", &f));
    try t.expectEqual(failures.Class.unknown_function, f.class);
}

test "literals: coercionSet keeps each text once, sorted by text, with the range of its first visit" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const q = "set(z:z a:a z:z) + m:m + %s + %s";
    const got = try literals.coercionSet(a, try visited(a, q));
    try expectLiterals(&.{ .{ "%s", 25, 27 }, .{ "a:a", 8, 11 }, .{ "m:m", 19, 22 }, .{ "z:z", 4, 7 } }, got, q);
    try expectLiterals(&.{}, try literals.coercionSet(a, &.{}), q);
}

/// The two lines that point at the `len` bytes at `at` of `q`, written apart from syntax.zig.
fn pointing(a: std.mem.Allocator, q: []const u8, at: usize, len: usize) ![]const u8 {
    const pad = try a.alloc(u8, at);
    @memset(pad, ' ');
    const pointer = if (len < 3) "^" else try std.mem.concat(a, u8, &.{ "^", try dashes(a, len - 2), "^" });
    return std.fmt.allocPrint(a, "\n    {s}\n    {s}{s}\n", .{ q, pad, pointer });
}

fn dashes(a: std.mem.Allocator, n: usize) ![]const u8 {
    const out = try a.alloc(u8, n);
    @memset(out, '-');
    return out;
}

fn expectRefused(q: []const u8, class: failures.Class, message: []const u8, at: usize, len: usize, outer: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: failures.Failure = .{};
    const top = try syntax.parse(a, q, &f);
    try t.expectError(error.QueryFailed, literals.collect(a, q, &top, &f));
    try t.expectEqual(class, f.class);
    try t.expectEqual(outer.len + 1, f.chain.len);
    for (outer, f.chain[0..outer.len]) |o, got| {
        // `outer` holds the start and length of each enclosing expression as "start,len".
        var it = std.mem.splitScalar(u8, o, ',');
        const s = try std.fmt.parseInt(usize, it.next().?, 10);
        const n = try std.fmt.parseInt(usize, it.next().?, 10);
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "Error evaluating expression:", try pointing(a, q, s, n) }), got);
    }
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ message, ":", try pointing(a, q, at, len) }), f.chain[outer.len]);
    try t.expectEqual(at, f.span.?.start);
}

test "literals: an unknown function fails with Buck2's message at the function, and each expression around it adds its own" {
    try expectRefused("foo(//a:b)", .unknown_function, "unknown function `foo`", 0, 10, &.{});
    try expectRefused("deps(foo(x))", .unknown_function, "unknown function `foo`", 5, 6, &.{"0,12"});
    try expectRefused("a:a + deps(//a:b, 1, foo())", .unknown_function, "unknown function `foo`", 21, 5, &.{ "0,27", "6,21" });
}

test "literals: a function only cquery's set has, classpath, is unknown here" {
    try expectRefused("classpath(a:a, 1)", .unknown_function, "unknown function `classpath`", 0, 17, &.{});
}

test "literals: an argument past the last the function takes fails at the function, counted at that argument" {
    try expectRefused(
        "deps(set(1), 1, first_order_deps(), nosuchfunction())",
        .arguments,
        "too many args. function `deps` accepts maximum 3 args, got 4",
        0,
        53,
        &.{},
    );
    try expectRefused("first_order_deps(x)", .arguments, "too many args. function `first_order_deps` accepts maximum 0 args, got 1", 0, 19, &.{});
    try expectRefused("kind(a, b:b, c, d)", .arguments, "too many args. function `kind` accepts maximum 2 args, got 3", 0, 18, &.{});
}

test "literals: the arguments are checked in order, so an earlier unknown function wins over a later extra argument" {
    try expectRefused("kind(a, b:b, nosuch(), d)", .arguments, "too many args. function `kind` accepts maximum 2 args, got 3", 0, 25, &.{});
    try expectRefused("deps(nosuch(), 1, 2, 3)", .unknown_function, "unknown function `nosuch`", 5, 8, &.{"0,23"});
}

const Refuse = struct {
    bad: []const u8,
    seen: usize = 0,

    fn pattern(ptr: *anyopaque, a: std.mem.Allocator, literal: literals.Literal, failure: *failures.Failure) failures.Error!void {
        const self: *Refuse = @ptrCast(@alignCast(ptr));
        self.seen += 1;
        if (!std.mem.eql(u8, literal.text, self.bad)) return;
        if (std.mem.eql(u8, literal.text, "oom")) return error.OutOfMemory;
        return failures.fail(a, failure, .literal, &.{"not a label"});
    }

    fn visitor(self: *Refuse) literals.Visitor {
        return .{ .ptr = self, .pattern = pattern };
    }
};

test "literals: a failure of the visitor is put after Error evaluating expression: of the literal and of each expression around it" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: failures.Failure = .{};
    const q = "a:a + deps(bad)";
    const top = try syntax.parse(a, q, &f);
    var v: Refuse = .{ .bad = "bad" };
    try t.expectError(error.QueryFailed, literals.visit(a, q, &top, v.visitor(), &f));
    try t.expectEqual(failures.Class.literal, f.class);
    try t.expectEqual(@as(usize, 2), v.seen);
    try t.expectEqual(@as(usize, 4), f.chain.len);
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "Error evaluating expression:", try pointing(a, q, 0, 15) }), f.chain[0]);
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "Error evaluating expression:", try pointing(a, q, 6, 9) }), f.chain[1]);
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "Error evaluating expression:", try pointing(a, q, 11, 3) }), f.chain[2]);
    try t.expectEqualStrings("not a label", f.chain[3]);
    try t.expectEqual(@as(usize, 11), f.span.?.start);
}

test "literals: a word of set() fails at the whole set, whose words have no span of their own" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: failures.Failure = .{};
    const q = "set(a:a bad c:c)";
    const top = try syntax.parse(a, q, &f);
    var v: Refuse = .{ .bad = "bad" };
    try t.expectError(error.QueryFailed, literals.visit(a, q, &top, v.visitor(), &f));
    try t.expectEqual(@as(usize, 2), v.seen);
    try t.expectEqual(@as(usize, 2), f.chain.len);
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "Error evaluating expression:", try pointing(a, q, 0, 16) }), f.chain[0]);
    try t.expectEqualStrings("not a label", f.chain[1]);
}

test "literals: an allocation failure of the visitor is not a failure of the query and is passed on untouched" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: failures.Failure = .{};
    const q = "deps(oom)";
    const top = try syntax.parse(a, q, &f);
    var v: Refuse = .{ .bad = "oom" };
    try t.expectError(error.OutOfMemory, literals.visit(a, q, &top, v.visitor(), &f));
    try t.expectEqual(@as(usize, 0), f.chain.len);
}

const Outcome = union(enum) { ok: usize, refused: failures.Class };

/// Runs `query` through every reader with the allocation `fail_index` failing, and answers what it came to.
fn sweepOnce(query: []const u8, fail_index: usize) !Outcome {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = fail_index });
    const a = failing.allocator();
    var f: failures.Failure = .{};
    const top = syntax.parse(arena.allocator(), query, &f) catch unreachable;
    var v: Refuse = .{ .bad = "bad" };
    const all = literals.collect(a, query, &top, &f) catch |err| return refusal(err, &f);
    literals.visit(a, query, &top, v.visitor(), &f) catch |err| return refusal(err, &f);
    const unique = literals.extractTargetLiterals(a, query, &f) catch |err| return refusal(err, &f);
    const sorted = try literals.coercionSet(a, all);
    return .{ .ok = unique.len + sorted.len };
}

fn refusal(err: failures.Error, f: *const failures.Failure) !Outcome {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    return .{ .refused = f.class };
}

test "literals: each allocation failing in turn is OutOfMemory, then the same outcome as with none failing" {
    const Case = struct { q: []const u8, want: Outcome };
    for ([_]Case{
        .{ .q = "deps(set(a:a b:b), 1, kind(x, c:c)) + d:d", .want = .{ .ok = 8 } },
        .{ .q = "deps(foo(x))", .want = .{ .refused = .unknown_function } },
        .{ .q = "deps(a:a, 1, 2, 3)", .want = .{ .refused = .arguments } },
        .{ .q = "a:a + deps(bad)", .want = .{ .refused = .literal } },
    }) |c| {
        var i: usize = 0;
        while (true) : (i += 1) {
            const got = sweepOnce(c.q, i) catch |err| {
                try t.expectEqual(error.OutOfMemory, err);
                continue;
            };
            try t.expectEqualDeep(c.want, got);
            break;
        }
        try t.expect(i > 0);
    }
}
