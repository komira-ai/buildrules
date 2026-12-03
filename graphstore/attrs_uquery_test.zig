//! attrs_from_uquery: the `attrs` rows the producer builds from uquery JSON (from_buck2.zig): a node row per target of the cell and a package row
//! per package. A selector, concatenation and select failure object are a select, a concat and a select failure (`DEFAULT` the default, the
//! other conditions sorted by key); an object that only looks like one is a dict, its keys sorted; a number that is not an integer is its text.
//! `tests` and `buck.configuration_deps` keep their label strings in order; `buck.oncall`, `buck.tree_modifiers` and `buck.package` are read as
//! the document says; dependencies keep their order and repeats; inputs are the sorted source paths; package rows list their names sorted; a
//! target of another cell has no row.
const std = @import("std");
const fb = @import("from_buck2.zig");
const at = @import("attrs_table.zig");
const keys = @import("keys.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

/// The checkout and the rows built from `json`.
const Built = struct {
    x: B.Tmp,
    g: fb.Graph,

    fn init(json: []const u8) !Built {
        var x = try B.Tmp.init(1);
        errdefer x.deinit();
        const g = try B.build(t.allocator, json, x.repo);
        return .{ .x = x, .g = g };
    }

    fn deinit(b: *Built) void {
        b.g.deinit();
        b.x.deinit();
    }

    /// The value of the `attrs` row under `key`, or null.
    fn row(b: *const Built, key: []const u8) ?[]const u8 {
        for (b.g.of(.attrs)) |e| {
            if (std.mem.eql(u8, e.key, key)) return e.value;
        }
        return null;
    }

    fn node(b: *const Built, a: std.mem.Allocator, label: []const u8) !at.Node {
        return at.decodeNode(a, b.row(&at.key(at.node_row, keys.h64(label))) orelse return error.NoRow);
    }

    fn package(b: *const Built, a: std.mem.Allocator, name: []const u8) !at.Package {
        return at.decodePackage(a, b.row(&at.key(at.package_row, keys.h64(name))) orelse return error.NoRow);
    }
};

fn attr(n: at.Node, name: []const u8) !at.Value {
    for (n.attrs) |x| {
        if (std.mem.eql(u8, x.name, name)) return x.value;
    }
    return error.MissingAttribute;
}

fn expectDictKeys(v: at.Value, want: []const []const u8) !void {
    try t.expect(v == .dict);
    try t.expectEqual(want.len, v.dict.len);
    for (want, v.dict) |k, e| try t.expectEqualStrings(k, e.key.string);
}

fn expectStrings(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "attrs_from_uquery: a selector, a concat and the select failures are their shapes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try Built.init(
        \\{"buildrules//p:t":{"buck.type":"x","buck.deps":[],
        \\"sel":{"__type":"selector","entries":{"ovr//b":"2","DEFAULT":"d","ovr//a":["x"]}},
        \\"bare":{"__type":"selector","entries":{"k":true}},
        \\"only_default":{"__type":"selector","entries":{"DEFAULT":1}},
        \\"cat":{"__type":"concat","items":["a",{"__type":"selector","entries":{"DEFAULT":null}}]},
        \\"fail":{"__type":"select_fail","message":"nope"},
        \\"inc":{"__type":"select_incompatible","message":"no"}}}
    );
    defer b.deinit();
    const n = try b.node(a, "buildrules//p:t");
    const d: at.Value = .{ .string = "d" };
    const one: at.Value = .{ .int = 1 };
    const none: at.Value = .none;
    try t.expectEqualDeep(at.Value{ .select = .{
        .entries = &.{
            .{ .key = "ovr//a", .value = .{ .list = &.{.{ .string = "x" }} } },
            .{ .key = "ovr//b", .value = .{ .string = "2" } },
        },
        .default = &d,
    } }, try attr(n, "sel"));
    try t.expectEqualDeep(at.Value{ .select = .{ .entries = &.{.{ .key = "k", .value = .{ .bool = true } }} } }, try attr(n, "bare"));
    try t.expectEqualDeep(at.Value{ .select = .{ .entries = &.{}, .default = &one } }, try attr(n, "only_default"));
    try t.expectEqualDeep(at.Value{ .concat = &.{
        .{ .string = "a" },
        .{ .select = .{ .entries = &.{}, .default = &none } },
    } }, try attr(n, "cat"));
    try t.expectEqualDeep(at.Value{ .select_fail = "nope" }, try attr(n, "fail"));
    try t.expectEqualDeep(at.Value{ .select_incompatible = "no" }, try attr(n, "inc"));
    // The attributes are sorted by name.
    try t.expectEqual(@as(usize, 6), n.attrs.len);
    for (n.attrs[1..], n.attrs[0 .. n.attrs.len - 1]) |y, x| try t.expect(std.mem.lessThan(u8, x.name, y.name));
}

test "attrs_from_uquery: an object that only looks like a select is a dict with its keys sorted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try Built.init(
        \\{"buildrules//p:t":{"buck.type":"x","buck.deps":[],
        \\"type_int":{"x":2,"__type":1},
        \\"three":{"z":1,"__type":"concat","items":[]},
        \\"one":{"__type":"concat"},
        \\"unknown":{"items":[],"__type":"other"},
        \\"entries_arr":{"__type":"selector","entries":[1]},
        \\"entries_missing":{"__type":"selector","x":1},
        \\"items_str":{"__type":"concat","items":"s"},
        \\"items_missing":{"__type":"concat","x":[]},
        \\"msg_int":{"__type":"select_fail","message":3},
        \\"msg_missing":{"__type":"select_fail","x":"m"},
        \\"inc_msg_missing":{"__type":"select_incompatible","x":"m"},
        \\"plain":{"b":1,"a":{"d":true}}}}
    );
    defer b.deinit();
    const n = try b.node(a, "buildrules//p:t");
    try t.expectEqualDeep(at.Value{ .dict = &.{
        .{ .key = .{ .string = "__type" }, .value = .{ .int = 1 } },
        .{ .key = .{ .string = "x" }, .value = .{ .int = 2 } },
    } }, try attr(n, "type_int"));
    try t.expectEqualDeep(at.Value{ .dict = &.{
        .{ .key = .{ .string = "a" }, .value = .{ .dict = &.{.{ .key = .{ .string = "d" }, .value = .{ .bool = true } }} } },
        .{ .key = .{ .string = "b" }, .value = .{ .int = 1 } },
    } }, try attr(n, "plain"));
    try expectDictKeys(try attr(n, "three"), &.{ "__type", "items", "z" });
    try expectDictKeys(try attr(n, "one"), &.{"__type"});
    try expectDictKeys(try attr(n, "unknown"), &.{ "__type", "items" });
    try expectDictKeys(try attr(n, "entries_arr"), &.{ "__type", "entries" });
    try expectDictKeys(try attr(n, "entries_missing"), &.{ "__type", "x" });
    try expectDictKeys(try attr(n, "items_str"), &.{ "__type", "items" });
    try expectDictKeys(try attr(n, "items_missing"), &.{ "__type", "x" });
    try expectDictKeys(try attr(n, "msg_int"), &.{ "__type", "message" });
    try expectDictKeys(try attr(n, "msg_missing"), &.{ "__type", "x" });
    try expectDictKeys(try attr(n, "inc_msg_missing"), &.{ "__type", "x" });
}

test "attrs_from_uquery: null, booleans and integers are kept, other numbers are their text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try Built.init(
        \\{"buildrules//p:t":{"buck.type":"x","buck.deps":[],
        \\"fl":1.5,"neg":-0.25,"big":123456789012345678901234567890,"nul":null,"yes":true,"no":false,"int":-5,
        \\"list":[1,[2,null],"s"]}}
    );
    defer b.deinit();
    const n = try b.node(a, "buildrules//p:t");
    try t.expectEqualDeep(at.Value{ .string = "1.5" }, try attr(n, "fl"));
    try t.expectEqualDeep(at.Value{ .string = "-0.25" }, try attr(n, "neg"));
    try t.expectEqualDeep(at.Value{ .string = "123456789012345678901234567890" }, try attr(n, "big"));
    try t.expectEqualDeep(at.Value.none, try attr(n, "nul"));
    try t.expectEqualDeep(at.Value{ .bool = true }, try attr(n, "yes"));
    try t.expectEqualDeep(at.Value{ .bool = false }, try attr(n, "no"));
    try t.expectEqualDeep(at.Value{ .int = -5 }, try attr(n, "int"));
    try t.expectEqualDeep(at.Value{ .list = &.{
        .{ .int = 1 },
        .{ .list = &.{ .{ .int = 2 }, .none } },
        .{ .string = "s" },
    } }, try attr(n, "list"));
}

test "attrs_from_uquery: tests and configuration dependencies keep only the label strings, in order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try Built.init(
        \\{"buildrules//p:t1":{"buck.type":"x","buck.deps":[],
        \\"tests":["buildrules//p:a","nolabel",5,"other//q:b","buildrules//p:c"],
        \\"buck.configuration_deps":["buildrules//c:z",null,"bad","buildrules//c:y"]},
        \\"buildrules//p:t2":{"buck.type":"x","buck.deps":[],"tests":"buildrules//p:a","buck.configuration_deps":{"a":1}},
        \\"buildrules//p:t3":{"buck.type":"x","buck.deps":[]}}
    );
    defer b.deinit();
    const n1 = try b.node(a, "buildrules//p:t1");
    try expectStrings(&.{ "buildrules//p:a", "other//q:b", "buildrules//p:c" }, n1.tests);
    try expectStrings(&.{ "buildrules//c:z", "buildrules//c:y" }, n1.configuration_deps);
    try t.expectEqual(@as(usize, 1), n1.attrs.len);
    const n2 = try b.node(a, "buildrules//p:t2");
    try t.expectEqual(@as(usize, 0), n2.tests.len);
    try t.expectEqual(@as(usize, 0), n2.configuration_deps.len);
    try t.expectEqualDeep(at.Value{ .string = "buildrules//p:a" }, try attr(n2, "tests"));
    const n3 = try b.node(a, "buildrules//p:t3");
    try t.expectEqual(@as(usize, 0), n3.tests.len);
    try t.expectEqual(@as(usize, 0), n3.configuration_deps.len);
    try t.expectEqual(@as(usize, 0), n3.attrs.len);
}

test "attrs_from_uquery: oncall, tree modifiers and the build file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try Built.init(
        \\{"buildrules//p:o1":{"buck.type":"x","buck.deps":[],"buck.oncall":"team","buck.tree_modifiers":{"m":["x"]},
        \\"buck.package":"buildrules//dir/TARGETS"},
        \\"buildrules//p:o2":{"buck.type":"x","buck.deps":[],"buck.oncall":null,"buck.tree_modifiers":null,"buck.package":"TARGETS"},
        \\"buildrules//p:o3":{"buck.type":"x","buck.deps":[]},
        \\"buildrules//p:o4":{"buck.type":"x","buck.deps":[],"buck.oncall":7,"buck.package":7}}
    );
    defer b.deinit();
    const o1 = try b.node(a, "buildrules//p:o1");
    try t.expectEqualStrings("team", o1.oncall.?);
    try t.expectEqualDeep(
        at.Value{ .dict = &.{.{ .key = .{ .string = "m" }, .value = .{ .list = &.{.{ .string = "x" }} } }} },
        o1.tree_modifiers.?,
    );
    try t.expectEqualStrings("TARGETS", o1.buildfile);
    for ([_][]const u8{ "buildrules//p:o2", "buildrules//p:o3", "buildrules//p:o4" }) |label| {
        const n = try b.node(a, label);
        try t.expectEqual(@as(?[]const u8, null), n.oncall);
        try t.expectEqual(@as(?at.Value, null), n.tree_modifiers);
        try t.expectEqualStrings("BUCK", n.buildfile);
    }
}

test "attrs_from_uquery: dependencies keep their order and repeats, inputs are the sorted source paths, kinds are not told" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try Built.init(
        \\{"buildrules//p:t":{"buck.type":"x","buck.deps":["buildrules//p:b","buildrules//p:a","buildrules//p:b","other//x:y"],
        \\"srcs":["buildrules//p/z.zig","buildrules//p/a.zig","buildrules//p/z.zig"],"data":{"buildrules//p/m.zig":1}}}
    );
    defer b.deinit();
    const n = try b.node(a, "buildrules//p:t");
    try expectStrings(&.{ "buildrules//p:b", "buildrules//p:a", "buildrules//p:b", "other//x:y" }, n.deps);
    try expectStrings(&.{ "buildrules//p/a.zig", "buildrules//p/m.zig", "buildrules//p/z.zig" }, n.inputs);
    try t.expectEqual(@as(?at.Kinds, null), n.kinds);
    try t.expectEqualStrings("buildrules//p:t", n.label);
}

test "attrs_from_uquery: a package row per package with its names sorted, and nothing for a target of another cell" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try Built.init(
        \\{"buildrules//p:b":{"buck.type":"x","buck.deps":[]},"buildrules//p:a":{"buck.type":"x","buck.deps":[]},
        \\"buildrules//q:z":{"buck.type":"x","buck.deps":[]},"buildrules//:VERSION":{"buck.type":"x","buck.deps":[]},
        \\"other//p:x":5}
    );
    defer b.deinit();
    try t.expectEqual(@as(usize, 7), b.g.of(.attrs).len);
    const p = try b.package(a, "buildrules//p");
    try t.expectEqualStrings("buildrules", p.cell);
    try t.expectEqualStrings("p", p.path);
    try expectStrings(&.{ "a", "b" }, p.names);
    const q = try b.package(a, "buildrules//q");
    try expectStrings(&.{"z"}, q.names);
    const root = try b.package(a, "buildrules//");
    try t.expectEqualStrings("buildrules", root.cell);
    try t.expectEqualStrings("", root.path);
    try expectStrings(&.{"VERSION"}, root.names);
    try t.expectEqual(@as(?[]const u8, null), b.row(&at.key(at.node_row, keys.h64("other//p:x"))));
    try t.expectEqual(@as(?[]const u8, null), b.row(&at.key(at.package_row, keys.h64("other//p"))));
}

/// Every shape the node rows read, in targets of two packages: a select with `DEFAULT` and other conditions, a concatenation, both select
/// failures, a dict, lists, a number that is not an integer, a number too big for an integer, tests, configuration dependencies, an oncall, tree
/// modifiers, a build file, dependencies and source files.
const every_shape =
    \\{"buildrules//p:a":{"buck.type":"x","buck.deps":["buildrules//p:b","other//x:y"],"buck.package":"buildrules//p/BUCK",
    \\"buck.oncall":"team","buck.tree_modifiers":{"m":["x",1.5]},"buck.configuration_deps":["buildrules//c:z"],
    \\"tests":["buildrules//p:b"],"srcs":["buildrules//p/a.zig"],"data":{"buildrules//p/b.zig":"b"},
    \\"sel":{"__type":"selector","entries":{"ovr//b":"2","DEFAULT":"d","ovr//a":["x",null,true]}},
    \\"cat":{"__type":"concat","items":["a",{"__type":"selector","entries":{"DEFAULT":null}}]},
    \\"fail":{"__type":"select_fail","message":"nope"},"inc":{"__type":"select_incompatible","message":"no"},
    \\"plain":{"b":1,"a":{"d":false}},"fl":-0.25,"big":123456789012345678901234567890,"int":7},
    \\"buildrules//p:b":{"buck.type":"y","buck.deps":[]},
    \\"buildrules//q:c":{"buck.type":"z","buck.deps":["buildrules//p:a"],"buck.oncall":null,"buck.tree_modifiers":null}}
;

const BuildIn = struct { repo: std.fs.Dir, json: []const u8 };

fn buildOom(gpa: std.mem.Allocator, in: BuildIn) anyerror!void {
    var g = try fb.build(gpa, in.json, in.repo, .{ .cell = B.cell }, null);
    g.deinit();
}

test "attrs_from_uquery: an allocation that fails anywhere in building the node and package rows is OutOfMemory" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    try B.sweepOom(BuildIn{ .repo = x.repo, .json = every_shape }, buildOom);
}

test "attrs_from_uquery: every shape builds, with its package rows" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try Built.init(every_shape);
    defer b.deinit();
    try t.expectEqual(@as(usize, 5), b.g.of(.attrs).len);
    const n = try b.node(a, "buildrules//p:a");
    try t.expectEqualStrings("BUCK", n.buildfile);
    try t.expectEqualStrings("team", n.oncall.?);
    try expectStrings(&.{ "buildrules//p:b", "other//x:y" }, n.deps);
    try expectStrings(&.{"buildrules//c:z"}, n.configuration_deps);
    try expectStrings(&.{"buildrules//p:b"}, n.tests);
    try expectStrings(&.{ "buildrules//p/a.zig", "buildrules//p/b.zig" }, n.inputs);
    try t.expectEqualDeep(at.Value{ .string = "-0.25" }, try attr(n, "fl"));
    try t.expectEqualDeep(at.Value{ .string = "123456789012345678901234567890" }, try attr(n, "big"));
    try expectStrings(&.{ "a", "b" }, (try b.package(a, "buildrules//p")).names);
    try expectStrings(&.{"c"}, (try b.package(a, "buildrules//q")).names);
}

fn collidePackages(bytes: []const u8) @import("graph_tables.zig").H64 {
    if (std.mem.eql(u8, bytes, "buildrules//p") or std.mem.eql(u8, bytes, "buildrules//q")) return @splat(0x42);
    return keys.h64(bytes);
}

test "attrs_from_uquery: two packages with one h64 stop the producer with HashCollision, naming both" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var p = fb.Problem{};
    try t.expectError(error.HashCollision, fb.build(t.allocator, every_shape, x.repo, .{ .cell = B.cell, .hash = collidePackages }, &p));
    try t.expectEqualStrings("the packages buildrules//p and buildrules//q have one h64, 4242424242424242", p.text());
}
