//! The coercion of `attrs.query()` and of the query macros of `attrs.arg` (deps.zig, `query`; reprint.zig): the query parsed, each target
//! literal read as a label of the package, and the value the reprint of the parsed expression as Buck2 at commit
//! 5b3b13d3eacefe325bf971369197e33c5f4b3968 shows it, with each occurrence of a literal kept with its byte range in the reprint; the
//! refusals of a query that does not parse, of a function no table names and of a literal that is not a label; and what equality and
//! the texts of a value read.

const std = @import("std");
const kit = @import("kit_test.zig");
const reprint = @import("reprint.zig");

test "query: a bare word, a quoted word and a word of set() are literals, each the label in full in the reprint, with the range of its text without the quotes" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(literals(q, ":a"), [(0, 11, "root//foo:a")])
        \\assert_eq(literals(q, "'//x:y'"), [(0, 9, "root//x:y")])
        \\assert_eq(literals(q, "deps('//x:y', 1)"), [(5, 14, "root//x:y")])
        \\assert_eq(literals(q, 'deps("//x:y")'), [(5, 14, "root//x:y")])
        \\assert_eq(literals(q, "set(:a :b)"), [(4, 15, "root//foo:a"), (16, 27, "root//foo:b")])
        \\assert_eq(literals(q, "set()"), [])
        \\assert_eq(literals(q, "fileset(a.c)"), [])
    );
}

test "query: the operands of an operator and the nested arguments of a function are literals, in the order they stand in the reprint; a regex, an attribute and a depth are not" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(literals(q, ":b + :a - //x:z"), [(3, 14, "root//foo:b"), (17, 28, "root//foo:a"), (32, 41, "root//x:z")])
        \\assert_eq(literals(q, ":a union :b"), [(2, 13, "root//foo:a"), (16, 27, "root//foo:b")])
        \\assert_eq(literals(q, "filter('^//x', deps(:a)) ^ kind(cxx, :b)"), [(22, 33, "root//foo:a"), (50, 61, "root//foo:b")])
        \\assert_eq(literals(q, "attrfilter(labels, a, :b)"), [(26, 37, "root//foo:b")])
        \\assert_eq(literals(q, "deps(:a, 2)"), [(5, 16, "root//foo:a")])
        \\assert_eq(literals(q, "deps(:a, 1, filter(x, target_deps()))"), [(5, 16, "root//foo:a")])
        \\assert_eq(literals(q, "rdeps(:a, :b)"), [(6, 17, "root//foo:a"), (19, 30, "root//foo:b")])
    );
}

test "query: a literal is read as a label of the package, in the cell it names, with its sub-target; a text met twice is a literal at each range" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(literals(q, ":a + //foo:a + :a"), [(3, 14, "root//foo:a"), (17, 28, "root//foo:a"), (32, 43, "root//foo:a")])
        \\assert_eq(literals(q, ":a + :b + :a"), [(3, 14, "root//foo:a"), (17, 28, "root//foo:b"), (32, 43, "root//foo:a")])
        \\assert_eq(literals(q, "':a[s]' + other//x:y + @o//x:y + :a"),
        \\    [(5, 19, "root//foo:a[s]"), (23, 33, "other//x:y"), (37, 47, "other//x:y"), (51, 62, "root//foo:a")])
        \\assert_eq(literals(q, "kind(:a, :a)"), [(5, 16, "root//foo:a"), (18, 29, "root//foo:a")])
    );
}

test "query: a query macro of an attrs.arg keeps the literals of its reprint, in each of its forms" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\assert_eq(literals(a, "$(query_targets 'deps(:a)')"), [(5, 16, "root//foo:a")])
        \\assert_eq(literals(a, "x $(query_outputs deps(//x:y, 1)) y"), [(5, 14, "root//x:y")])
        \\assert_eq(literals(a, "$(query_targets_and_outputs ',' ':a + :b')"), [(2, 13, "root//foo:a"), (16, 27, "root//foo:b")])
        \\assert_eq(literals(a, "$(query_targets_and_outputs ':b')"), [(0, 11, "root//foo:b")])
    );
}

test "query: the value is the reprint of the parsed expression: labels in full, a function's arguments joined by a comma and a space, integers and None as they are" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(coerced(q, ":a"), '"root//foo:a"')
        \\assert_eq(coerced(q, "deps(:a)"), '"deps(root//foo:a)"')
        \\assert_eq(coerced(q, "deps(//x:y,1)"), '"deps(root//x:y, 1)"')
        \\assert_eq(coerced(q, "deps(:a, 0)"), '"deps(root//foo:a, 0)"')
        \\assert_eq(coerced(q, "deps(:a, 18446744073709551615)"), '"deps(root//foo:a, 18446744073709551615)"')
        \\assert_eq(coerced(q, "deps(:a, None)"), '"deps(root//foo:a, None)"')
        \\assert_eq(coerced(q, "None"), '"None"')
        \\assert_eq(coerced(q, "deps(filter(x, @o//x:y), 2)"), '"deps(filter(\'x\', other//x:y), 2)"')
        \\assert_eq(canonical(q, "deps(:a) + //x:y"), 'query("( deps(root//foo:a) + root//x:y)")')
    );
}

test "query: a binary operator is written ( a + b) with one ( for each operator of a sequence, and a nested sequence keeps its own" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(coerced(q, ":a + :b"), '"( root//foo:a + root//foo:b)"')
        \\assert_eq(coerced(q, ":a union :b"), '"( root//foo:a + root//foo:b)"')
        \\assert_eq(coerced(q, ":a - :b"), '"( root//foo:a - root//foo:b)"')
        \\assert_eq(coerced(q, ":a ^ :b"), '"( root//foo:a ^ root//foo:b)"')
        \\assert_eq(coerced(q, ":a + :b - :c ^ :d"), '"((( root//foo:a + root//foo:b) - root//foo:c) ^ root//foo:d)"')
        \\assert_eq(coerced(q, "(:a + :b) - :c"), '"( ( root//foo:a + root//foo:b) - root//foo:c)"')
        \\assert_eq(coerced(q, ":a - (:b + :c)"), '"( root//foo:a - ( root//foo:b + root//foo:c))"')
        \\assert_eq(coerced(q, "(:a)"), '"root//foo:a"')
        \\assert_eq(coerced(q, "deps(:a + :b, 1) ^ kind(x, :c)"), '"( deps(( root//foo:a + root//foo:b), 1) ^ kind(\'x\', root//foo:c))"')
    );
}

test "query: a string that is no literal is quoted with ', or with \" when it holds a ', and a word of set() or fileset() is bare when it is an unquoted word" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(coerced(q, "kind(cxx, :a)"), '"kind(\'cxx\', root//foo:a)"')
        \\assert_eq(coerced(q, "kind('^cxx$', :a)"), '"kind(\'^cxx$\', root//foo:a)"')
        \\assert_eq(coerced(q, 'kind("it\'s", :a)'), '"kind("it\'s", root//foo:a)"')
        \\assert_eq(coerced(q, "kind('say\"hi', :a)"), '"kind(\'say"hi\', root//foo:a)"')
        \\assert_eq(coerced(q, "kind('', :a)"), '"kind(\'\', root//foo:a)"')
        \\assert_eq(coerced(q, "owner(a.c)"), '"owner(\'a.c\')"')
        \\assert_eq(coerced(q, "set(:a //x:y)"), '"set(root//foo:a root//x:y)"')
        \\assert_eq(coerced(q, "fileset('a b' c.c 'x' \"it's\")"), '"fileset(\'a b\' c.c x "it\'s")"')
        \\assert_eq(coerced(q, "fileset()"), '"fileset()"')
    );
}

test "query: a string that names a literal is that label wherever it stands, an argument that is not a target included" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(coerced(q, "kind(:a, :a)"), '"kind(root//foo:a, root//foo:a)"')
        \\assert_eq(coerced(q, "deps(:a) + kind('//x:y', //x:y)"), '"( deps(root//foo:a) + kind(root//x:y, root//x:y))"')
    );
}

test "query: a label outside the unquoted-word grammar, a sub-target or a target name with a +, is quoted, and its literal is the range inside the quotes" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\a = attrs.arg()
        \\assert_eq(coerced(q, "deps(':a[s]')"), '"deps(\'root//foo:a[s]\')"')
        \\assert_eq(literals(q, "deps(':a[s]')"), [(6, 20, "root//foo:a[s]")])
        \\assert_eq(coerced(q, "deps('//x:libc++')"), '"deps(\'root//x:libc++\')"')
        \\assert_eq(literals(q, "deps('//x:libc++')"), [(6, 20, "root//x:libc++")])
        \\assert_eq(coerced(q, "deps(':libc++') + :a"), '"( deps(\'root//foo:libc++\') + root//foo:a)"')
        \\assert_eq(literals(q, "deps(':libc++') + :a"), [(8, 24, "root//foo:libc++"), (29, 40, "root//foo:a")])
        \\assert_eq(coerced(a, "$(query_targets deps(':libc++'))"), '"$(query_targets deps(\'root//foo:libc++\'))"')
        \\assert_eq(coerced(q, "set('//x:y[s]' :b)"), '"set(\'root//x:y[s]\' root//foo:b)"')
    );
}

test "query: a query that does not parse, a function no table names and a literal that is not a label are refused with the chain Buck2 gives" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\a = attrs.arg()
        \\def refused(attr, text, why):
        \\    return "Error coercing attribute `x` of type `%s`: Error coercing %r: %s" % (repr(attr), text, why)
        \\def query(text, why):
        \\    return refused(q, text, why)
        \\assert_eq(each_refused(q, "deps("), query("deps(", "cannot parse the query at byte 5: expected `,` or `)`:\n    deps(\n         ^\n"))
        \\assert_eq(each_refused(q, "nope(:a)"), query("nope(:a)", "unknown function `nope`:\n    nope(:a)\n    ^------^\n"))
        \\assert_eq(each_refused(q, "deps(:a, 1, filter(x, :b), :c)"), query("deps(:a, 1, filter(x, :b), :c)",
        \\    "too many args. function `deps` accepts maximum 3 args, got 4:\n    deps(:a, 1, filter(x, :b), :c)\n    ^----------------------------^\n"))
        \\assert_eq(each_refused(q, "$declared_deps"), query("$declared_deps",
        \\    "Error evaluating expression:\n    $declared_deps\n    ^------------^\n: Error parsing target pattern `$declared_deps`: Expected pattern to contain `:`, trailing `/...` or literal `...`."))
        \\assert_eq(each_refused(q, "//foo:"), query("//foo:", "Error evaluating expression:\n    //foo:\n    ^----^\n: Expected a label, got the pattern `//foo:`."))
        \\assert_eq(each_refused(q, "deps(//foo/...)"), query("deps(//foo/...)",
        \\    "Error evaluating expression:\n    deps(//foo/...)\n    ^-------------^\n: Error evaluating expression:\n    deps(//foo/...)\n         ^-------^\n: Expected a label, got the pattern `//foo/...`."))
        \\assert_eq(each_refused(q, "nope//a:b"), query("nope//a:b", "Error evaluating expression:\n    nope//a:b\n    ^-------^\n: Error parsing target pattern `nope//a:b`: unknown cell alias: `nope`. In cell `root`, known aliases are: `nested, o, other, root`"))
        \\assert_eq(each_refused(q, "file.c"), query("file.c", "Error evaluating expression:\n    file.c\n    ^----^\n: Error parsing target pattern `file.c`: Expected pattern to contain `:`, trailing `/...` or literal `...`."))
        \\assert_eq(each_refused(a, "$(query_targets 'deps(//foo:)')"), refused(a, "$(query_targets 'deps(//foo:)')",
        \\    "Error evaluating expression:\n    deps(//foo:)\n    ^----------^\n: Error evaluating expression:\n    deps(//foo:)\n         ^----^\n: Expected a label, got the pattern `//foo:`."))
        \\assert_eq(each_refused(a, "$(query_outputs nope(:a))"), refused(a, "$(query_outputs nope(:a))", "unknown function `nope`:\n    nope(:a)\n    ^------^\n"))
    );
}

test "query: a file literal of owner() is not read as a label, and a query is read only where its cell is known" {
    try kit.expectRuns(
        \\assert_eq(literals(attrs.query(), "owner(a.c)"), [])
    );
    try kit.expectError(
        \\bare(attrs.query(), ":a")
    , "Error coercing \":a\": Error evaluating expression:\n    :a\n    ^\n: A label is read only where its cell is known, and this coercion has none");
}

test "query: equality and the hash read the reprint and its literals: spellings of one expression are equal, and a different expression is not" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\a = attrs.arg()
        \\assert_eq(same(q, "deps(:a)", q, "deps(:a)"), True)
        \\assert_eq(same(q, "deps(:a)", q, "deps(//foo:a)"), True)
        \\assert_eq(same(q, "deps(:a)", q, "deps('//foo:a')"), True)
        \\assert_eq(same(q, "deps(:a)", q, "deps(:b)"), False)
        \\assert_eq(same(q, "deps(:a)", q, "deps(:a, 1)"), False)
        \\assert_eq(same(q, "kind(x, :a)", q, "kind('x', :a)"), True)
        \\assert_eq(same(q, ":a + :b", q, "(:a + :b)"), True)
        \\assert_eq(same(q, ":a union :b", q, ":a + :b"), True)
        \\assert_eq(same(q, ":a + :b + :c", q, "(:a + :b) + :c"), False)
        \\assert_eq(same(q, ":a + :b", q, ":a - :b"), False)
        \\assert_eq(same(q, ":a", attrs.arg(), "$(query_targets :a)"), False)
        \\assert_eq(same(a, "$(query_targets deps(:q))", a, "$(query_targets deps(//foo:q))"), True)
        \\assert_eq(same(a, "$(query_targets deps(:q))", a, "$(query_outputs deps(:q))"), False)
        \\assert_eq(same(a, "$(query_targets deps(:q))", a, "$(query_targets deps(:r))"), False)
    );
}

test "query: a query macro is shown as its expansion and the reprint of its query" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\assert_eq(coerced(a, "$(query_targets deps(:a))"), '"$(query_targets deps(root//foo:a))"')
        \\assert_eq(coerced(a, "$(query_outputs ':a + //x:y')"), '"$(query_outputs ( root//foo:a + root//x:y))"')
        \\assert_eq(coerced(a, "$(query_targets_and_outputs ';' kind(cxx, :a))"), '"$(query_targets_and_outputs \';\' kind(\'cxx\', root//foo:a))"')
        \\assert_eq(canonical(a, "$(query_targets deps(:a))"), 'arg(query(query_targets, None, "deps(root//foo:a)"))')
    );
}

/// An allocator over `backing` that refuses its `fail_at`-th allocation and never grows an allocation in place, so a list that outgrows
/// its capacity asks for a new allocation wherever it grows.
const Refusing = struct {
    backing: std.mem.Allocator,
    fail_at: usize,
    count: usize = 0,
    refused: bool = false,

    fn allocator(r: *Refusing) std.mem.Allocator {
        return .{ .ptr = r, .vtable = &.{
            .alloc = alloc,
            .resize = std.mem.Allocator.noResize,
            .remap = std.mem.Allocator.noRemap,
            .free = std.mem.Allocator.noFree,
        } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const r: *Refusing = @ptrCast(@alignCast(ptr));
        defer r.count += 1;
        if (r.count == r.fail_at) {
            r.refused = true;
            return null;
        }
        return r.backing.rawAlloc(len, alignment, ret_addr);
    }
};

test "reprint: each allocation refused while the reprint grows stops it with out of memory, wherever in the text the growth falls, and the rest are the same reprint" {
    const longest = 330;
    const pad_bytes: [longest]u8 = @splat('x');
    for (0..longest + 1) |n| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const pad = pad_bytes[0..n];
        const text = try std.fmt.allocPrint(a, "kind('{s}', deps(:a + //x:y, 12) ^ :a - set(w 'v x' :a) + fileset(f.c 'g h' \"it's\"))", .{pad});
        const want = try std.fmt.allocPrint(a, "kind('{s}', ((( deps(( root//foo:a + root//x:y), 12) ^ root//foo:a) - set(w 'v x' root//foo:a)) + fileset(f.c 'g h' \"it's\")))", .{pad});
        var failure: @import("query_syntax").Failure = .{};
        const expr = try @import("query_syntax").syntax.parse(a, text, &failure);
        var targets: reprint.Targets = .empty;
        try targets.put(a, ":a", .{ .label = .{ .cell = "root", .package = "foo", .name = "a" }, .text = "root//foo:a" });
        try targets.put(a, "//x:y", .{ .label = .{ .cell = "root", .package = "x", .name = "y" }, .text = "root//x:y" });
        var k: usize = 0;
        while (true) : (k += 1) {
            var refusing: Refusing = .{ .backing = a, .fail_at = k };
            const got = reprint.query(refusing.allocator(), &expr, &targets);
            if (refusing.refused) {
                try std.testing.expectError(error.OutOfMemory, got);
                continue;
            }
            const value = try got;
            try std.testing.expectEqualStrings(want, value.text);
            try std.testing.expectEqual(@as(usize, 4), value.literals.len);
            break;
        }
    }
}
