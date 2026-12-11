//! Properties of the coercion of select() (coerce.zig) beyond one row of cases.tsv: a sum of selects, a select at every depth, a branch
//! of the wrong type, an attribute that is not configurable, `DEFAULT` alone, the keys (read where the value is, refused when two name
//! the same label, as Buck2 looks for them on either side of 32 keys), a dict changed after `select` took it, and a select that holds
//! itself.

const std = @import("std");
const kit = @import("kit_test.zig");
const functions_test = @import("functions_test.zig");

test "concat of two selects with different keys keeps each select's keys and order, as one concat of both" {
    try kit.expectRuns(
        \\a = attrs.list(attrs.string())
        \\v = select({":linux": ["-l"], ":mac": ["-m"]}) + select({"//cfg:debug": ["-g"], "DEFAULT": []})
        \\assert_eq(coerced(a, v), 'select({"root//foo:linux": ["-l"], "root//foo:mac": ["-m"]})+select({"root//cfg:debug": ["-g"], "DEFAULT": []})')
        \\assert_eq(canonical(a, v), 'concat(select({"root//foo:linux": ["-l"], "root//foo:mac": ["-m"]}), select({"root//cfg:debug": ["-g"], DEFAULT: []}))')
        \\w = ["-W"] + select({":linux": ["-l"]}) + select({":mac": ["-m"]}) + ["-X"]
        \\assert_eq(canonical(a, w), 'concat(["-W"], select({"root//foo:linux": ["-l"]}), select({"root//foo:mac": ["-m"]}), ["-X"])')
    );
}

test "nested select inside a list and a dict: each element and each value of a dict may be a select, at any depth" {
    try kit.expectRuns(
        \\l = attrs.list(attrs.list(attrs.string()))
        \\assert_eq(coerced(l, [["a", select({":x": "b"})], select({"DEFAULT": ["c"]})]), '[["a", select({"root//foo:x": "b"})], select({"DEFAULT": ["c"]})]')
        \\d = attrs.dict(attrs.string(), attrs.list(attrs.int()))
        \\assert_eq(coerced(d, {"k": select({"DEFAULT": [1]}), "j": [2] + select({":y": [3]})}), '{"k": select({"DEFAULT": [1]}), "j": [2]+select({"root//foo:y": [3]})}')
        \\dl = attrs.dict(attrs.string(), attrs.list(attrs.string()))
        \\assert_eq(coerced(dl, select({"DEFAULT": {"k": ["a", select({":z": "b"})]}})), 'select({"DEFAULT": {"k": ["a", select({"root//foo:z": "b"})]}})')
    );
}

// Buck2 refuses a branch of the wrong type with the error of its value, under the attribute's context: the text names the attribute and
// the branch's value, and no key (coerced_attr.rs returns the branch's error as it is).
test "a branch of the wrong type is refused with Buck2's chain: the attribute, then the value of the branch" {
    try kit.expectError(
        \\target(attrs.bool(), select({":linux": True, ":mac": 1}))
    , "Error coercing attribute `x` of type `attrs.bool()`: Error coercing 1: Expected `bool`, but got `int (repr: 1)`");
    try kit.expectError(
        \\target(attrs.list(attrs.int()), [0] + select({"DEFAULT": [1, "two"]}))
    , "Error coercing attribute `x` of type `attrs.list(attrs.int())`: Error coercing [1, \"two\"]: Error coercing \"two\": Expected `int`, but got `string (repr: \"two\")`");
    try kit.expectError(
        \\target(attrs.string(), select({"DEFAULT": select({":inner": 3})}))
    , "Error coercing attribute `x` of type `attrs.string()`: Error coercing 3: Expected `str`, but got `int (repr: 3)`");
}

test "select in a non-configurable attr refused, at the top and inside a list; a plain value is taken" {
    try kit.expectError("fixed(attrs.string(), select({\"DEFAULT\": \"a\"}))", "Error coercing attribute `x` of type `attrs.string()`: select() cannot be used in non-configurable attribute");
    try kit.expectError("fixed(attrs.string(), \"a\" + select({\"DEFAULT\": \"b\"}))", "Error coercing attribute `x` of type `attrs.string()`: select() cannot be used in non-configurable attribute");
    try kit.expectRuns(
        \\assert_eq(fixed(attrs.string(), "a"), '"a"')
        \\assert_eq(fixed(attrs.list(attrs.string()), ["a", "b"]), '["a", "b"]')
        \\assert_eq(target(attrs.string(), select({"DEFAULT": "a"})), 'select({"DEFAULT": "a"})')
    );
}

test "DEFAULT only: the select's default and no condition, read with or without a cell" {
    try kit.expectRuns(
        \\s = select({"DEFAULT": "a"})
        \\assert_eq(coerced(attrs.string(), s), 'select({"DEFAULT": "a"})')
        \\assert_eq(canonical(attrs.string(), s), 'select({DEFAULT: "a"})')
        \\assert_eq(bare(attrs.string(), s), 'select({"DEFAULT": "a"})')
        \\assert_eq(target(attrs.list(attrs.int()), select({"DEFAULT": [1]}) + [2]), 'select({"DEFAULT": [1]})+[2]')
    );
    try kit.expectError("bare(attrs.string(), select({\":x\": \"a\", \"DEFAULT\": \"b\"}))", "A label is read only where its cell is known, and this coercion has none");
}

/// A program whose select has the keys `:a`, `:b`, `root//foo:b`, `root//foo:a`, then `more` keys of their own, for attrs.int().
fn duplicates(comptime more: usize) []const u8 {
    return std.fmt.comptimePrint(
        \\d = {{":a": 1, ":b": 2, "root//foo:b": 3, "root//foo:a": 4}}
        \\for i in range({d}):
        \\    d[":k%d" % i] = i
        \\coerced(attrs.int(), select(d))
    , .{more});
}

test "two keys that name the same label are refused: for 32 keys or fewer, the first with a later duplicate; past 32, the first repeat" {
    try kit.expectError("coerced(attrs.int(), select({\":a\": 1, \"root//foo:a\": 2, \"//foo:a\": 3}))", "duplicate key `root//foo:a` in `select()`");
    try kit.expectError(duplicates(0), "duplicate key `root//foo:a` in `select()`");
    try kit.expectError(duplicates(28), "duplicate key `root//foo:a` in `select()`");
    try kit.expectError(duplicates(29), "duplicate key `root//foo:b` in `select()`");
    try kit.expectRuns(
        \\d = {}
        \\for i in range(40):
        \\    d[":k%d" % i] = i
        \\assert_eq(coerced(attrs.int(), select(d)).count("root//foo:k"), 40)
    );
}

test "a key that is not a string, put in the dict after select took it, is refused with Buck2's message" {
    try kit.expectError(
        \\d = {"DEFAULT": 1}
        \\s = select(d)
        \\d[2] = 3
        \\coerced(attrs.int(), s)
    , "select() condition was not a string, got `2`.");
}

test "a coerced select is a copy: a change to the dict after it was coerced reaches no node value" {
    try kit.expectRuns(
        \\d = {"DEFAULT": ["a"]}
        \\s = select(d)
        \\a = attrs.list(attrs.string())
        \\first = coerced(a, s)
        \\d["DEFAULT"].append("b")
        \\d[":x"] = []
        \\assert_eq(first, 'select({"DEFAULT": ["a"]})')
        \\assert_eq(coerced(a, s), 'select({"root//foo:x": [], "DEFAULT": ["a", "b"]})')
    );
}

test "a select_fail or select_incompatible branch is its message wherever the type refuses it" {
    try kit.expectRuns(
        \\s = select({":a": select_fail("no a"), ":b": select_incompatible("not b"), "DEFAULT": "c"})
        \\assert_eq(coerced(attrs.string(), s), 'select({"root//foo:a": select_fail("no a"), "root//foo:b": select_incompatible("not b"), "DEFAULT": "c"})')
        \\assert_eq(canonical(attrs.string(), select({"DEFAULT": select_fail('q"')})), 'select({DEFAULT: select_fail("q\\"")})')
        \\assert_eq(coerced(attrs.list(attrs.int()), [1] + select({"DEFAULT": select_incompatible("i")})), '[1]+select({"DEFAULT": select_incompatible("i")})')
    );
}

test "a select that holds itself is coerced only as deep as calls may nest" {
    try kit.expectError(
        \\d = {}
        \\d["DEFAULT"] = select(d)
        \\coerced(attrs.string(), d["DEFAULT"])
    , "Starlark call stack overflow");
}

test "a sum nesting 1000 sums is coerced whole, one concat of every value" {
    try kit.expectOnce(functions_test.chain ++
        \\v = coerced(attrs.list(attrs.int()), chain(1000))
        \\assert_eq(v.count("+"), 1000)
        \\assert_eq(v.startswith('select({"root//foo:c": [0]})+[0]+[1]+'), True)
    , null);
}
