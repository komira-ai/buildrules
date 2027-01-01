//! A coerced value printed as Buck2 prints it: its display (the node's text, `target`) and its JSON (json.zig, `node_json`), for five
//! fixtures with a select, then each kind of value in JSON, a key that gives no string, and a writer or an allocator that fails.

const std = @import("std");
const kit = @import("kit_test.zig");
const attrs = @import("attrs");
const json = @import("json.zig");
const NodeValue = attrs.NodeValue;
const t = std.testing;

/// A program asserting that `target(attr, value)` is `display` and `node_json(attr, value)` is `want`.
fn printed(comptime attr: []const u8, comptime value: []const u8, comptime display: []const u8, comptime want: []const u8) []const u8 {
    return comptime ("a = " ++ attr ++ "\nv = " ++ value ++ "\nassert_eq(target(a, v), " ++ quote(display) ++ ")\nassert_eq(node_json(a, v), " ++ quote(want) ++ ")\n");
}

/// `s` as a Starlark string literal.
fn quote(comptime s: []const u8) []const u8 {
    comptime var out: []const u8 = "\"";
    inline for (s) |c| out = out ++ switch (c) {
        '"' => "\\\"",
        '\\' => "\\\\",
        '\n' => "\\n",
        else => &[_]u8{c},
    };
    return out ++ "\"";
}

test "printing of a select equals Buck2's: tests/core/configurations test_nested_select_coercion_data, the default in the inner select" {
    try kit.expectRuns(printed(
        "attrs.bool(default = True)",
        "select({\"DEFAULT\": select({\"DEFAULT\": None})})",
        "select({\"DEFAULT\": select({\"DEFAULT\": True})})",
        \\{
        \\  "__type": "selector",
        \\  "entries": {
        \\    "DEFAULT": {
        \\      "__type": "selector",
        \\      "entries": {
        \\        "DEFAULT": true
        \\      }
        \\    }
        \\  }
        \\}
    ));
}

test "printing of a select equals Buck2's: tests/core/configurations test_select_concat_data, a concat inside a select" {
    try kit.expectRuns(printed(
        "attrs.one_of(attrs.list(attrs.string()), attrs.int())",
        "[] + select({\"DEFAULT\": [] + select({\"DEFAULT\": []})})",
        "[]+select({\"DEFAULT\": []+select({\"DEFAULT\": []})})",
        \\{
        \\  "__type": "concat",
        \\  "items": [
        \\    [],
        \\    {
        \\      "__type": "selector",
        \\      "entries": {
        \\        "DEFAULT": {
        \\          "__type": "concat",
        \\          "items": [
        \\            [],
        \\            {
        \\              "__type": "selector",
        \\              "entries": {
        \\                "DEFAULT": []
        \\              }
        \\            }
        \\          ]
        \\        }
        \\      }
        \\    }
        \\  ]
        \\}
    ));
}

test "printing of a select equals Buck2's: two conditions and DEFAULT, displayed in their order, sorted in JSON" {
    try kit.expectRuns(printed(
        "attrs.list(attrs.string())",
        "select({\"//cfg:mac\": [\"-m\"], \":linux\": [\"-l\"], \"DEFAULT\": []})",
        "select({\"root//cfg:mac\": [\"-m\"], \"root//foo:linux\": [\"-l\"], \"DEFAULT\": []})",
        \\{
        \\  "__type": "selector",
        \\  "entries": {
        \\    "DEFAULT": [],
        \\    "root//cfg:mac": [
        \\      "-m"
        \\    ],
        \\    "root//foo:linux": [
        \\      "-l"
        \\    ]
        \\  }
        \\}
    ));
}

test "printing of a select equals Buck2's: select_fail, select_incompatible and a dict" {
    try kit.expectRuns(printed(
        "attrs.dict(attrs.string(), attrs.string())",
        "select({\":a\": select_fail(\"no a\"), \":b\": select_incompatible(\"not b\"), \"DEFAULT\": {\"k\": \"v\"}})",
        "select({\"root//foo:a\": select_fail(\"no a\"), \"root//foo:b\": select_incompatible(\"not b\"), \"DEFAULT\": {\"k\": \"v\"}})",
        \\{
        \\  "__type": "selector",
        \\  "entries": {
        \\    "DEFAULT": {
        \\      "k": "v"
        \\    },
        \\    "root//foo:a": {
        \\      "__type": "select_fail",
        \\      "message": "no a"
        \\    },
        \\    "root//foo:b": {
        \\      "__type": "select_incompatible",
        \\      "message": "not b"
        \\    }
        \\  }
        \\}
    ));
}

test "printing of a select equals Buck2's: dependencies added to a select whose condition names a sub-target" {
    try kit.expectRuns(printed(
        "attrs.list(attrs.dep())",
        "[\":lib\"] + select({\":cfg[sub]\": [\":a\"], \"DEFAULT\": []})",
        "[\"root//foo:lib\"]+select({\"root//foo:cfg[sub]\": [\"root//foo:a\"], \"DEFAULT\": []})",
        \\{
        \\  "__type": "concat",
        \\  "items": [
        \\    [
        \\      "root//foo:lib"
        \\    ],
        \\    {
        \\      "__type": "selector",
        \\      "entries": {
        \\        "DEFAULT": [],
        \\        "root//foo:cfg[sub]": [
        \\          "root//foo:a"
        \\        ]
        \\      }
        \\    }
        \\  ]
        \\}
    ));
}

test "each kind of value in JSON: scalars, escapes, containers, labels, sources, transitions, and an empty select" {
    try kit.expectRuns(
        \\assert_eq(node_json(attrs.option(attrs.int(), default = None), None), "null")
        \\assert_eq(node_json(attrs.bool(), False), "false")
        \\assert_eq(node_json(attrs.int(), -7), "-7")
        \\assert_eq(node_json(attrs.string(), "q\"b\\n\n\r\t\x08\x0c\x0b\x01\x1f\x7f"), '"q\\"b\\\\n\\n\\r\\t\\b\\f\\u000b\\u0001\\u001f\x7f"')
        \\assert_eq(node_json(attrs.enum(["red"]), "RED"), '"red"')
        \\assert_eq(node_json(attrs.tuple(attrs.int(), attrs.string()), (1, "a")), '[\n  1,\n  "a"\n]')
        \\assert_eq(node_json(attrs.list(attrs.int()), []), "[]")
        \\assert_eq(node_json(attrs.dict(attrs.string(), attrs.int()), {}), "{}")
        \\assert_eq(node_json(attrs.one_of(attrs.int(), attrs.string()), "s"), '"s"')
        \\assert_eq(node_json(attrs.dict(attrs.string(), attrs.int()), {"b": 1, "a": 2}), '{\n  "a": 2,\n  "b": 1\n}')
        \\assert_eq(node_json(attrs.dict(attrs.dep(), attrs.int()), {":a": 1, "//foo:a": 2}), '{\n  "root//foo:a": 2\n}')
        \\assert_eq(node_json(attrs.dep(), ":a"), '"root//foo:a"')
        \\assert_eq(node_json(attrs.label(), "//cfg:l"), '"root//cfg:l"')
        \\assert_eq(node_json(attrs.source(), ":gen"), '"root//foo:gen"')
        \\assert_eq(node_json(attrs.source(), "a.c"), '"root//foo/a.c"')
        \\assert_eq(node_json(attrs.plugin_dep(kind = LintPlugin), ":p"), '"root//foo:p"')
        \\assert_eq(node_json(attrs.arg(), "$(location :a)"), '"$(location root//foo:a)"')
        \\assert_eq(node_json(attrs.query(), "deps(:a)"), '"deps(root//foo:a)"')
        \\assert_eq(node_json(attrs.transition_dep(cfg = "//cfg:t"), ":a"), '"root//foo:a"')
        \\assert_eq(node_json(attrs.transition_dep(), (":a", "//cfg:t")), '[\n  "root//foo:a",\n  "root//cfg:t"\n]')
        \\assert_eq(node_json(attrs.configured_dep(), (":a[s]", "//cfg:p")), '[\n  "root//foo:a[s]",\n  "root//cfg:p"\n]')
        \\assert_eq(node_json(attrs.string(), select({})), '{\n  "__type": "selector",\n  "entries": {}\n}')
    );
}

test "a dict's key in JSON is the text of the key, of every kind that gives a string" {
    try kit.expectRuns(
        \\def key(k, v):
        \\    return node_json(attrs.dict(k, attrs.int()), {v: 1})
        \\assert_eq(key(attrs.enum(["red"]), "red"), '{\n  "red": 1\n}')
        \\assert_eq(key(attrs.dep(), ":a"), '{\n  "root//foo:a": 1\n}')
        \\assert_eq(key(attrs.label(), ":a"), '{\n  "root//foo:a": 1\n}')
        \\assert_eq(key(attrs.source(), ":gen"), '{\n  "root//foo:gen": 1\n}')
        \\assert_eq(key(attrs.source(), "a.c"), '{\n  "root//foo/a.c": 1\n}')
        \\assert_eq(key(attrs.plugin_dep(kind = LintPlugin), ":p"), '{\n  "root//foo:p": 1\n}')
        \\assert_eq(key(attrs.arg(), "x"), '{\n  "x": 1\n}')
        \\assert_eq(key(attrs.query(), ":q"), '{\n  "root//foo:q": 1\n}')
        \\assert_eq(key(attrs.transition_dep(cfg = "//cfg:t"), ":a"), '{\n  "root//foo:a": 1\n}')
        \\assert_eq(key(attrs.one_of(attrs.int(), attrs.string()), "s"), '{\n  "s": 1\n}')
    );
}

test "a dict's key that gives no JSON string is refused with Buck2's message" {
    const message = "Cannot serialize dict attr with non-string key type";
    try kit.expectError("node_json(attrs.dict(attrs.int(), attrs.int()), {1: 2})", message);
    try kit.expectError("node_json(attrs.dict(attrs.option(attrs.string()), attrs.int()), {None: 2})", message);
    try kit.expectError("node_json(attrs.dict(attrs.bool(), attrs.int()), {True: 2})", message);
    try kit.expectError("node_json(attrs.dict(attrs.tuple(attrs.string()), attrs.int()), {(\"a\",): 2})", message);
    try kit.expectError("node_json(attrs.dict(attrs.one_of(attrs.int(), attrs.string()), attrs.int()), {1: 2})", message);
    try kit.expectError("node_json(attrs.dict(attrs.transition_dep(), attrs.int()), {(\":a\", \"//cfg:t\"): 2})", message);
    try kit.expectError("node_json(attrs.dict(attrs.configured_dep(), attrs.int()), {(\":a\", \"//cfg:p\"): 2})", message);
    try kit.expectError("node_json(attrs.list(attrs.dict(attrs.int(), attrs.int())), [{}, {1: 2}])", message);
}

test "a writer that runs out of room, or an allocator that refuses, stops the writing with its error, a configured dependency's pair too" {
    const branches = [_]attrs.node_value.Select.Branch{.{ .condition = "root//c:b", .value = .{ .string = "x" } }};
    const default: NodeValue = .{ .list = &.{ .{ .int = 1 }, .none } };
    const sel: attrs.node_value.Select = .{ .branches = &branches, .default = &default };
    const entries = [_]attrs.node_value.Entry{.{ .key = .{ .string = "k" }, .value = .{ .select = &sel } }};
    const pair: attrs.node_value.TransitionDep = .{ .target = .{ .label = undefined, .text = "root//foo:a" }, .transition = .{ .label = undefined, .text = "root//cfg:t" } };
    const built: attrs.node_value.ConfiguredDep = .{ .target = .{ .label = undefined, .text = "root//foo:b" }, .platform = .{ .label = undefined, .text = "root//cfg:p" } };
    const v: NodeValue = .{ .concat = &.{ .{ .dict = &entries }, .{ .select_fail = "m" }, .{ .transition_dep = &pair }, .{ .configured_dep = &built }, .{ .string = "\"\\\n\r\t\x08\x0c\x01" } } };

    var held = std.heap.ArenaAllocator.init(t.allocator);
    defer held.deinit();
    var whole: std.Io.Writer.Allocating = .init(held.allocator());
    try json.write(held.allocator(), &whole.writer, v);
    const n = whole.written().len;

    var buf: [512]u8 = undefined;
    for (0..n) |room| {
        var w: std.Io.Writer = .fixed(buf[0..room]);
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        try t.expectError(error.WriteFailed, json.write(arena.allocator(), &w, v));
    }
    var k: usize = 0;
    while (true) : (k += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = k });
        var w: std.Io.Writer = .fixed(&buf);
        json.write(failing.allocator(), &w, v) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqualStrings(whole.written(), w.buffered());
        break;
    }
    try t.expect(k > 0);
}

test "a transition dependency that names its transition is no key of a JSON object" {
    const pair: attrs.node_value.TransitionDep = .{ .target = .{ .label = undefined, .text = "root//foo:a" }, .transition = .{ .label = undefined, .text = "root//cfg:t" } };
    const entries = [_]attrs.node_value.Entry{.{ .key = .{ .transition_dep = &pair }, .value = .none }};
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try t.expectError(error.NonStringKey, json.write(arena.allocator(), &w, .{ .dict = &entries }));
}
