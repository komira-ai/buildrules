//! The JSON of target nodes: each kind of value as Buck2's `to_json` writes it, strings escaped as `serde_json` escapes them, a dict key
//! that is not a string refused, and `buck.deps` and `buck.inputs` collected over every attribute, its kind of dependency deciding its
//! place.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const attrs = @import("attrs");
const rule = @import("rule.zig");
const NodeValue = attrs.NodeValue;
const nv = attrs.node_value;
const t = std.testing;

fn lv(text: []const u8, cell: []const u8, package: []const u8, name: []const u8) nv.LabelValue {
    return .{ .label = .{ .cell = cell, .package = package, .name = name }, .text = text };
}

const dep_a = lv("root//a:a", "root", "a", "a");
const dep_b = lv("root//b:b[sub]", "root", "b", "b");
const dep_q = lv("root//q:q", "root", "q", "q");
const one: NodeValue = .{ .int = 1 };
/// `"$(location root//a:a) -c"`, as attrs' macros.zig reads it.
const arg_location: attrs.macros.Arg = .{ .parts = &.{ .{ .macro = .{ .what = .{ .location = .{ .target = dep_a, .kind = .dep } } } }, .{ .literal = " -c" } }, .text = "$(location root//a:a) -c" };
const arg_c: attrs.macros.Arg = .{ .parts = &.{.{ .literal = "c" }}, .text = "c" };

fn written(v: NodeValue) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try rule.json.writeValue(arena.allocator(), &out.writer, v);
    return t.allocator.dupe(u8, out.written());
}

fn expectWritten(want: []const u8, v: NodeValue) !void {
    const got = try written(v);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
    try expectFailures(want, v, writeOne);
}

fn writeOne(v: NodeValue, a: Allocator, w: *std.Io.Writer) rule.json.Error!void {
    return rule.json.writeValue(a, w, v);
}

/// Expects `write` of `ctx` to fail with `error.WriteFailed` into every output shorter than `want`, and with `error.OutOfMemory` for
/// each allocation it makes, refused in turn.
fn expectFailures(want: []const u8, ctx: anytype, comptime write: fn (@TypeOf(ctx), Allocator, *std.Io.Writer) rule.json.Error!void) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const buf = try arena.allocator().alloc(u8, want.len);
    for (0..want.len) |n| {
        var w = std.Io.Writer.fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, write(ctx, arena.allocator(), &w));
    }
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        var w = std.Io.Writer.fixed(buf);
        write(ctx, failing.allocator(), &w) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqualStrings(want, w.buffered());
        break;
    }
}

fn writeNode(n: *const rule.Node, a: Allocator, w: *std.Io.Writer) rule.json.Error!void {
    return rule.json.writeTarget(a, w, n);
}

fn writeNodes(ns: []const *const rule.Node, a: Allocator, w: *std.Io.Writer) rule.json.Error!void {
    return rule.json.writeTargets(a, w, ns);
}

test "json: each kind of value is written as Buck2 writes it" {
    try expectWritten("null", .none);
    try expectWritten("true", .{ .bool = true });
    try expectWritten("false", .{ .bool = false });
    try expectWritten("-12", .{ .int = -12 });
    try expectWritten("\"s\"", .{ .string = "s" });
    try expectWritten("\"variant\"", .{ .enum_variant = "variant" });
    try expectWritten("\"$(location root//a:a) -c\"", .{ .arg = &arg_location });
    try expectWritten("\"deps(:a)\"", .{ .query = &.{ .text = "deps(:a)" } });
    try expectWritten("[1,\"x\"]", .{ .list = &.{ one, .{ .string = "x" } } });
    try expectWritten("[]", .{ .tuple = &.{} });
    try expectWritten("[1,true]", .{ .tuple = &.{ one, .{ .bool = true } } });
    try expectWritten("1", .{ .one_of = .{ .value = &one, .index = 1 } });
    try expectWritten("\"root//a:a\"", .{ .dep = &.{ .target = dep_a, .kind = .exec_dep } });
    try expectWritten("\"root//a:a\"", .{ .transition_dep = &.{ .target = dep_a } });
    try expectWritten("[\"root//a:a\",\"root//b:b[sub]\"]", .{ .transition_dep = &.{ .target = dep_a, .transition = dep_b } });
    try expectWritten("[\"root//b:b[sub]\",\"root//q:q\"]", .{ .configured_dep = &.{ .target = dep_b, .platform = dep_q } });
    try expectWritten("\"root//b:b[sub]\"", .{ .label = &dep_b });
    try expectWritten("\"root//b:b[sub]\"", .{ .source_label = &dep_b });
    try expectWritten("\"root//a:a\"", .{ .plugin_dep = &dep_a });
    try expectWritten("\"root//p/q.c\"", .{ .source_file = &.{ .package = .{ .cell = "root", .path = "p" }, .path = "q.c" } });
    try expectWritten("\"root///q.c\"", .{ .source_file = &.{ .package = .{ .cell = "root", .path = "" }, .path = "q.c" } });
    try expectWritten("{\"__type\":\"select_fail\",\"message\":\"no\"}", .{ .select_fail = "no" });
    try expectWritten("{\"__type\":\"select_incompatible\",\"message\":\"m\"}", .{ .select_incompatible = "m" });
    try expectWritten("{\"__type\":\"concat\",\"items\":[[1],[]]}", .{ .concat = &.{ .{ .list = &.{one} }, .{ .list = &.{} } } });
}

test "json: a select's entries are an object sorted by condition, its default under DEFAULT" {
    const with_default: nv.Select = .{ .branches = &.{ .{ .condition = "root//c:z", .value = one }, .{ .condition = "root//c:a", .value = .none } }, .default = &one };
    try expectWritten("{\"__type\":\"selector\",\"entries\":{\"DEFAULT\":1,\"root//c:a\":null,\"root//c:z\":1}}", .{ .select = &with_default });
    const without: nv.Select = .{ .branches = &.{.{ .condition = "root//c:a", .value = one }}, .default = null };
    try expectWritten("{\"__type\":\"selector\",\"entries\":{\"root//c:a\":1}}", .{ .select = &without });
}

test "json: a dict is an object sorted by key, a key of the same text kept once (the later), and a key that is no string refused" {
    const entries = [_]nv.Entry{
        .{ .key = .{ .string = "b" }, .value = one },
        .{ .key = .{ .enum_variant = "a" }, .value = .none },
        .{ .key = .{ .arg = &arg_c }, .value = one },
        .{ .key = .{ .query = &.{ .text = "d" } }, .value = one },
        .{ .key = .{ .one_of = .{ .value = &.{ .string = "e" }, .index = 0 } }, .value = one },
        .{ .key = .{ .dep = &.{ .target = dep_a, .kind = .dep } }, .value = one },
        .{ .key = .{ .label = &dep_b }, .value = one },
        .{ .key = .{ .source_label = &dep_b }, .value = .{ .bool = false } },
        .{ .key = .{ .plugin_dep = &dep_a }, .value = .{ .bool = true } },
    };
    try expectWritten("{\"a\":null,\"b\":1,\"c\":1,\"d\":1,\"e\":1,\"root//a:a\":true,\"root//b:b[sub]\":false}", .{ .dict = &entries });
    try expectWritten("{}", .{ .dict = &.{} });
    try t.expectError(error.NonStringKey, written(.{ .dict = &.{.{ .key = one, .value = one }} }));
    try t.expectError(error.NonStringKey, written(.{ .dict = &.{.{ .key = .{ .one_of = .{ .value = &one, .index = 0 } }, .value = one }} }));
    try t.expectError(error.NonStringKey, written(.{ .dict = &.{.{ .key = .{ .configured_dep = &.{ .target = dep_a, .platform = dep_q } }, .value = one }} }));
    try t.expectEqualStrings("Cannot serialize dict attr with non-string key type", rule.json.non_string_key);
}

test "json: a string is escaped as serde_json escapes it, other bytes as they are" {
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try rule.json.writeString(&out.writer, "q\"b\\n\nr\rt\tb\x08f\x0c\x00\x01\x0b\x0e\x1f é\x7f");
    var short: [23]u8 = undefined;
    for (0..short.len) |n| {
        var w = std.Io.Writer.fixed(short[0..n]);
        try t.expectError(error.WriteFailed, rule.json.writeString(&w, "q\"\\\n\r\t\x08\x0c\x01"));
    }
    try t.expectEqualStrings("\"q\\\"b\\\\n\\nr\\rt\\tb\\bf\\f\\u0000\\u0001\\u000b\\u000e\\u001f é\x7f\"", out.written());
}

/// A rule of the attributes `names`, each of type any with no default, made by hand.
fn handRule(a: Allocator, path: []const u8, names: []const []const u8) !*rule.Rule {
    const any: *const attrs.AttrType = &.any;
    const spec = try a.alloc(rule.spec.Entry, names.len);
    for (spec, names) |*e, n| {
        const at = try a.create(attrs.Attr);
        at.* = .{ .ty = any, .default = .none, .doc = "" };
        e.* = .{ .name = n, .attr = at };
    }
    const r = try a.create(rule.Rule);
    r.* = .{ .impl = .none, .path = path, .name = "r", .spec = spec, .doc = "", .kind = .normal, .cfg = null, .supports_incoming_transition = false, .uses_plugins = &.{}, .host = undefined, .module = undefined };
    return r;
}

test "json: buck.deps holds each dependency once per kind, in Buck2's order of kinds; buck.inputs each file, repeats kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try handRule(a, "other//defs.bzl", &.{ "name", "deep", "plain" });
    const tool = lv("root//t:cc", "root", "t", "cc");
    const exec = lv("root//t:run", "root", "t", "run");
    const dir: nv.SourceFile = .{ .package = .{ .cell = "root", .path = "p" }, .path = "d", .files = &.{ "d/x.c", "d/y.c" } };
    const file: nv.SourceFile = .{ .package = .{ .cell = "root", .path = "p" }, .path = "f.c" };
    const sel: nv.Select = .{ .branches = &.{.{ .condition = "root//c:c", .value = .{ .dep = &.{ .target = exec, .kind = .exec_dep } } }}, .default = &.{ .source_file = &file } };
    const deep: NodeValue = .{ .list = &.{
        .{ .plugin_dep = &dep_a },
        .{ .dep = &.{ .target = tool, .kind = .toolchain_dep } },
        .{ .tuple = &.{ .{ .transition_dep = &.{ .target = dep_b } }, .{ .source_label = &dep_b } } },
        .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = .{ .dep = &.{ .target = dep_a, .kind = .dep } } }} },
        .{ .one_of = .{ .value = &.{ .source_file = &dir }, .index = 0 } },
        .{ .select = &sel },
        .{ .concat = &.{ .{ .source_file = &file }, .{ .label = &tool } } },
        .{ .dep = &.{ .target = dep_a, .kind = .dep } },
        .{ .dict = &.{.{ .key = .{ .dep = &.{ .target = tool, .kind = .exec_dep } }, .value = .none }} },
        .{ .select = &.{ .branches = &.{.{ .condition = "root//c:d", .value = .{ .plugin_dep = &exec } }}, .default = null } },
        .{ .select_fail = "x" },
        .{ .query = &.{ .text = "deps(//q:q)", .literals = &.{.{ .start = 5, .end = 10, .target = dep_q }} } },
        .none,
    } };
    const given = try a.dupe(?NodeValue, &.{ .{ .string = "n" }, deep, null });
    const node: rule.Node = .{ .label = .{ .cell = "root", .package = "p", .name = "n" }, .text = "root//p:n", .rule = r, .given = given };
    var out: std.Io.Writer.Allocating = .init(a);
    try rule.json.writeTarget(a, &out.writer, &node);
    try expectFailures(out.written(), &node, writeNode);
    try t.expectEqualStrings(
        \\  {
        \\    "buck.type":"other//defs.bzl@root:r",
        \\    "buck.deps":["root//b:b","root//a:a","root//q:q","root//b:b","root//t:run","root//t:cc","root//t:cc","root//a:a","root//t:run"],
        \\    "buck.inputs":["root//p/d/x.c","root//p/d/y.c","root//p/f.c","root//p/f.c"],
        \\    "buck.package":"root//p",
        \\    "name":"n",
        \\    "deep":["root//a:a","root//t:cc",["root//b:b[sub]","root//b:b[sub]"],{"k":"root//a:a"},"root//p/d",{"__type":"selector","entries":{"DEFAULT":"root//p/f.c","root//c:c":"root//t:run"}},{"__type":"concat","items":["root//p/f.c","root//t:cc"]},"root//a:a",{"root//t:cc":null},{"__type":"selector","entries":{"root//c:d":"root//t:run"}},{"__type":"select_fail","message":"x"},"deps(//q:q)",null]
        \\  }
    , out.written());
}

test "json: buck.deps holds a transition dependency once per target and transition" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try handRule(a, "other//defs.bzl", &.{ "name", "x", "y", "z" });
    const tr_one = lv("root//t:one", "root", "t", "one");
    const tr_two = lv("root//t:two", "root", "t", "two");
    const given = try a.dupe(?NodeValue, &.{
        .{ .string = "n" },
        .{ .transition_dep = &.{ .target = dep_a, .transition = tr_one } },
        .{ .transition_dep = &.{ .target = dep_a, .transition = tr_two } },
        .{ .transition_dep = &.{ .target = dep_a, .transition = tr_one } },
    });
    const node: rule.Node = .{ .label = .{ .cell = "root", .package = "p", .name = "n" }, .text = "root//p:n", .rule = r, .given = given };
    var out: std.Io.Writer.Allocating = .init(a);
    try rule.json.writeTarget(a, &out.writer, &node);
    try t.expect(std.mem.indexOf(u8, out.written(), "\"buck.deps\":[\"root//a:a\",\"root//a:a\"],") != null);
}

test "json: buck.deps tells transition objects apart by file and name, an unnamed one by itself, and one naming none is the target alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try handRule(a, "other//defs.bzl", &.{ "name", "w", "x", "y", "z", "v" });
    // Only the file and the name of an object tell it apart: its function, session and module are not read.
    const Transition = attrs.transition.Transition;
    const named: Transition = .{ .path = "root//t.bzl", .name = "one", .impl = .none, .refs = &.{}, .attrs = null, .split = false, .module = undefined, .session = undefined };
    const also_named: Transition = .{ .path = "root//t.bzl", .name = "one", .impl = .none, .refs = &.{}, .attrs = null, .split = false, .module = undefined, .session = undefined };
    const unnamed: Transition = .{ .path = "root//t.bzl", .impl = .none, .refs = &.{}, .attrs = null, .split = false, .module = undefined, .session = undefined };
    const given = try a.dupe(?NodeValue, &.{
        .{ .string = "n" },
        .{ .transition_dep = &.{ .target = dep_a, .object = &named } },
        .{ .transition_dep = &.{ .target = dep_a, .object = &also_named } },
        .{ .transition_dep = &.{ .target = dep_a, .object = &unnamed } },
        .{ .transition_dep = &.{ .target = dep_a } },
        .{ .transition_dep = &.{ .target = dep_a } },
    });
    const node: rule.Node = .{ .label = .{ .cell = "root", .package = "p", .name = "n" }, .text = "root//p:n", .rule = r, .given = given };
    var out: std.Io.Writer.Allocating = .init(a);
    try rule.json.writeTarget(a, &out.writer, &node);
    try t.expect(std.mem.indexOf(u8, out.written(), "\"buck.deps\":[\"root//a:a\",\"root//a:a\",\"root//a:a\"],") != null);
    // Naming each transition allocates: with each allocation refused in turn, the target runs out of memory or is written whole.
    try expectFailures(out.written(), &node, writeNode);
}

test "json: buck.deps holds a configured_dep's target with the plain dependencies, once each, and not its platform" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try handRule(a, "other//defs.bzl", &.{ "name", "x", "y", "z" });
    const given = try a.dupe(?NodeValue, &.{
        .{ .string = "n" },
        .{ .configured_dep = &.{ .target = dep_b, .platform = dep_q } },
        .{ .dep = &.{ .target = dep_a, .kind = .dep } },
        .{ .configured_dep = &.{ .target = dep_a, .platform = dep_q } },
    });
    const node: rule.Node = .{ .label = .{ .cell = "root", .package = "p", .name = "n" }, .text = "root//p:n", .rule = r, .given = given };
    var out: std.Io.Writer.Allocating = .init(a);
    try rule.json.writeTarget(a, &out.writer, &node);
    try expectFailures(out.written(), &node, writeNode);
    try t.expect(std.mem.indexOf(u8, out.written(), "\"buck.deps\":[\"root//b:b\",\"root//a:a\"],") != null);
    try t.expect(std.mem.indexOf(u8, out.written(), "\"x\":[\"root//b:b[sub]\",\"root//q:q\"],") != null);
}

test "json: the target of each macro of an arg is in buck.deps by the macro's kind, and a $(source) file in buck.inputs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try handRule(a, "other//defs.bzl", &.{ "name", "cmd", "plain" });
    const tool = lv("root//t:cc", "root", "t", "cc");
    const run = lv("root//t:run", "root", "t", "run");
    const tc = lv("root//t:tc[x]", "root", "t", "tc");
    const file: nv.SourceFile = .{ .package = .{ .cell = "root", .path = "p" }, .path = "f.c" };
    const cmd = try attrs.macros.Arg.make(a, &.{
        .{ .macro = .{ .what = .{ .location = .{ .target = dep_a, .kind = .dep } } } },
        .{ .literal = " " },
        .{ .macro = .{ .what = .{ .exe = .{ .target = tool, .kind = .exec_dep } } } },
        .{ .macro = .{ .what = .{ .keyed = .{ .name = "flags", .target = run } } } },
        .{ .macro = .{ .what = .{ .location = .{ .target = tc, .kind = .toolchain_dep } } } },
        .{ .macro = .{ .write_to_file = true, .what = .{ .source = &file } } },
        .{ .macro = .{ .what = .{ .unkeyed = "cc" } } },
        .{ .macro = .{ .what = .{ .query = .{ .expansion = .targets, .query = "deps(//q:q)", .literals = &.{.{ .start = 5, .end = 10, .target = dep_q }} } } } },
    });
    const given = try a.dupe(?NodeValue, &.{ .{ .string = "n" }, .{ .arg = cmd }, null });
    const node: rule.Node = .{ .label = .{ .cell = "root", .package = "p", .name = "n" }, .text = "root//p:n", .rule = r, .given = given };
    var out: std.Io.Writer.Allocating = .init(a);
    try rule.json.writeTarget(a, &out.writer, &node);
    try expectFailures(out.written(), &node, writeNode);
    try t.expectEqualStrings(
        \\  {
        \\    "buck.type":"other//defs.bzl@root:r",
        \\    "buck.deps":["root//a:a","root//t:run","root//q:q","root//t:cc","root//t:tc"],
        \\    "buck.inputs":["root//p/f.c"],
        \\    "buck.package":"root//p",
        \\    "name":"n",
        \\    "cmd":"$(location root//a:a) $(exe root//t:cc)$(flags root//t:run)$(location_toolchain root//t:tc[x])$(@src f.c)$(cc)$(query_targets deps(//q:q))"
        \\  }
    , out.written());
}

test "json: targets are joined into Buck2's array, and none is an array with an empty line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.Io.Writer.Allocating = .init(a);
    try rule.json.writeTargets(a, &out.writer, &.{});
    try t.expectEqualStrings("[\n\n]\n", out.written());
    const r = try handRule(a, "root//defs.bzl", &.{"name"});
    const nodes = [_]rule.Node{
        .{ .label = .{ .cell = "root", .package = "p", .name = "b" }, .text = "root//p:b", .rule = r, .given = &.{.{ .string = "b" }} },
        .{ .label = .{ .cell = "root", .package = "p", .name = "a" }, .text = "root//p:a", .rule = r, .given = &.{.{ .string = "a" }} },
    };
    const sorted = try rule.json.sortedByName(a, &nodes);
    try t.expectEqualStrings("a", sorted[0].label.name);
    var two: std.Io.Writer.Allocating = .init(a);
    try rule.json.writeTargets(a, &two.writer, sorted);
    try expectFailures(two.written(), sorted, writeNodes);
    try t.expectEqualStrings(
        \\[
        \\  {
        \\    "buck.type":"root//defs.bzl:r",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//p",
        \\    "name":"a"
        \\  },
        \\  {
        \\    "buck.type":"root//defs.bzl:r",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//p",
        \\    "name":"b"
        \\  }
        \\]
        \\
    , two.written());
}
