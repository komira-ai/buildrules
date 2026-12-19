//! The coercion of `attrs.query()` and of the query macros of `attrs.arg` (deps.zig, `query`): the query parsed, each target literal read
//! as a label of the package, and the literals kept with their byte ranges, each text once, sorted by text; the refusals of a query that
//! does not parse, of a function no table names and of a literal that is not a label; and what equality and the texts of a value read.

const std = @import("std");
const kit = @import("kit_test.zig");

test "query: a bare word, a quoted word and a word of set() are literals, each with the range of its text without the quotes" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(literals(q, ":a"), [(0, 2, "root//foo:a")])
        \\assert_eq(literals(q, "'//x:y'"), [(1, 6, "root//x:y")])
        \\assert_eq(literals(q, "deps('//x:y', 1)"), [(6, 11, "root//x:y")])
        \\assert_eq(literals(q, 'deps("//x:y")'), [(6, 11, "root//x:y")])
        \\assert_eq(literals(q, "set(:a :b)"), [(4, 6, "root//foo:a"), (7, 9, "root//foo:b")])
        \\assert_eq(literals(q, "set()"), [])
        \\assert_eq(literals(q, "fileset(a.c)"), [])
    );
}

test "query: the operands of an operator and the nested arguments of a function are literals; a regex, an attribute and a depth are not" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(literals(q, ":b + :a - //x:z"), [(10, 15, "root//x:z"), (5, 7, "root//foo:a"), (0, 2, "root//foo:b")])
        \\assert_eq(literals(q, ":a union :b"), [(0, 2, "root//foo:a"), (9, 11, "root//foo:b")])
        \\assert_eq(literals(q, "filter('^//x', deps(:a)) ^ kind(cxx, :b)"), [(20, 22, "root//foo:a"), (37, 39, "root//foo:b")])
        \\assert_eq(literals(q, "attrfilter(labels, a, :b)"), [(22, 24, "root//foo:b")])
        \\assert_eq(literals(q, "deps(:a, 2)"), [(5, 7, "root//foo:a")])
        \\assert_eq(literals(q, "deps(:a, 1, filter(x, target_deps()))"), [(5, 7, "root//foo:a")])
        \\assert_eq(literals(q, "rdeps(:a, :b)"), [(6, 8, "root//foo:a"), (10, 12, "root//foo:b")])
    );
}

test "query: a literal is read as a label of the package, in the cell it names, with its sub-target; a text met twice is kept once, at its first range" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(literals(q, ":a + //foo:a + :a"), [(5, 12, "root//foo:a"), (0, 2, "root//foo:a")])
        \\assert_eq(literals(q, ":a + :b + :a"), [(0, 2, "root//foo:a"), (5, 7, "root//foo:b")])
        \\assert_eq(literals(q, "':a[s]' + other//x:y + @o//x:y + :a"), [(33, 35, "root//foo:a"), (1, 6, "root//foo:a[s]"), (23, 30, "other//x:y"), (10, 20, "other//x:y")])
    );
}

test "query: a query macro of an attrs.arg keeps the literals of its query, in each of its forms" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\assert_eq(literals(a, "$(query_targets 'deps(:a)')"), [(5, 7, "root//foo:a")])
        \\assert_eq(literals(a, "x $(query_outputs deps(//x:y, 1)) y"), [(5, 10, "root//x:y")])
        \\assert_eq(literals(a, "$(query_targets_and_outputs ',' ':a + :b')"), [(0, 2, "root//foo:a"), (5, 7, "root//foo:b")])
        \\assert_eq(literals(a, "$(query_targets_and_outputs ':b')"), [(0, 2, "root//foo:b")])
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

test "query: equality, the hash and both texts read the query text alone, the literals are kept beside it" {
    try kit.expectRuns(
        \\q = attrs.query()
        \\assert_eq(coerced(q, "deps(:a) + //x:y"), '"deps(:a) + //x:y"')
        \\assert_eq(canonical(q, "deps(:a) + //x:y"), 'query("deps(:a) + //x:y")')
        \\assert_eq(same(q, "deps(:a)", q, "deps(:a)"), True)
        \\assert_eq(same(q, "deps(:a)", q, "deps(//foo:a)"), False)
        \\assert_eq(same(q, ":a", attrs.arg(), "$(query_targets :a)"), False)
    );
}
