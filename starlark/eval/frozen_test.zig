//! Freezing: a module is frozen when its evaluation ends, so the values another module loads from it never change; a frozen list or dict
//! refuses every change with starlark-rust's message class, and so does a list or dict while a loop or a comprehension iterates over it.

const kit = @import("testkit.zig");

const lib = "lib.star";
const lib_src =
    \\items = [1, 2]
    \\table = {"a": 1}
    \\nested = ([3], {"b": [4]})
    \\def get():
    \\    return items
;

fn loading(src: []const u8, message: []const u8) !void {
    try kit.expectErrorWith(src, message, .{ .modules = &.{.{ lib, lib_src }} });
}

test "a loaded module's list refuses append, extend, clear, element assignment and +=" {
    try loading("load('lib.star', 'items')\nitems.append(3)", "cannot append to frozen list");
    try loading("load('lib.star', 'items')\nitems.extend([3])", "cannot extend frozen list");
    try loading("load('lib.star', 'items')\nitems.clear()", "cannot clear frozen list");
    try loading("load('lib.star', 'items')\nitems[0] = 3", "cannot assign to element of frozen list");
    try loading("load('lib.star', 'items')\ndef f():\n    x = items\n    x += [3]\nf()", "cannot apply += to frozen list");
}

test "a loaded module's dict refuses insertion and assignment" {
    try loading("load('lib.star', 'table')\ntable['b'] = 2", "cannot insert into frozen hash table");
    try loading("load('lib.star', 'table')\ntable['a'] += 1", "cannot insert into frozen hash table");
}

test "freezing reaches into tuples, dicts and lists held by the module, and what its functions return" {
    try loading("load('lib.star', 'nested')\nnested[0].append(1)", "cannot append to frozen list");
    try loading("load('lib.star', 'nested')\nnested[1]['b'].append(1)", "cannot append to frozen list");
    try loading("load('lib.star', 'get')\nget().append(1)", "cannot append to frozen list");
}

test "a frozen value is read as before, and copying it gives a value that can change" {
    try kit.expectRunsWith(
        \\load("lib.star", "items", "table")
        \\assert_eq(items, [1, 2])
        \\assert_eq(table["a"], 1)
        \\copy = list(items)
        \\copy.append(3)
        \\assert_eq(copy, [1, 2, 3])
        \\more = items + [3]
        \\more.append(4)
        \\assert_eq(more, [1, 2, 3, 4])
    , .{ .modules = &.{.{ lib, lib_src }} });
}

test "a list or dict cannot change while it is iterated over, and can again after" {
    try kit.expectError("x = [1]\nfor i in x:\n    x.append(i)", "cannot append to list during iteration");
    try kit.expectError("d = {1: 1}\nfor k in d:\n    d[2] = 2", "cannot insert into hash table during iteration");
    try kit.expectError("x = [1]\ny = [x.append(1) for i in x]", "cannot append to list during iteration");
    try kit.expectError("x = [1, 2]\nfor i in x:\n    for j in x:\n        x[0] = 0", "cannot assign to element of list during iteration");
    try kit.expectRuns(
        \\x = [1]
        \\for i in x:
        \\    pass
        \\x.append(2)
        \\for i in x:
        \\    break
        \\x.append(3)
        \\def f():
        \\    for i in x:
        \\        return i
        \\f()
        \\x.append(4)
        \\assert_eq(x, [1, 2, 3, 4])
    );
}
