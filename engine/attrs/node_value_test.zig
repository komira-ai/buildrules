//! The node value (node_value.zig) and the text of an attribute type (types.zig), made directly rather than coerced: every kind, the
//! `select()` slot included, written as Buck2's display and as the canonical text; equality and hash; the canonical text telling every two
//! unequal values apart; and each text written into a writer too short for it, which must fail rather than write part of it as if it were
//! all.

const std = @import("std");
const t = std.testing;
const Writer = std.Io.Writer;
const node_value = @import("node_value.zig");
const macros = @import("macros.zig");
const NodeValue = node_value.NodeValue;
const types = @import("types.zig");
const AttrType = types.AttrType;
const labels = @import("labels");

fn labelValue(comptime package: []const u8, comptime name: []const u8) node_value.LabelValue {
    return .{ .label = .{ .cell = "root", .package = package, .name = name }, .text = "root//" ++ package ++ ":" ++ name };
}

const lv_a = labelValue("foo", "a");
const lv_b = labelValue("foo", "b");
const run_info: types.ProviderId = .{ .name = "RunInfo" };
const foo_info: types.ProviderId = .{ .name = "FooInfo", .file = "root//p/defs.bzl" };
const dep_a: node_value.Dep = .{ .target = lv_a, .kind = .dep };
const exec_dep_a: node_value.Dep = .{ .target = lv_a, .kind = .exec_dep };
const dep_a_providers: node_value.Dep = .{ .target = lv_a, .kind = .dep, .providers = &.{ run_info, foo_info } };
const transition_a: node_value.TransitionDep = .{ .target = lv_a };
const transition_a_b: node_value.TransitionDep = .{ .target = lv_a, .transition = lv_b, .providers = &.{run_info} };
const arg_quote: macros.Arg = .{ .parts = &.{.{ .literal = "a\"b" }}, .text = "a\"b" };
const arg_exe: macros.Arg = .{ .parts = &.{ .{ .macro = .{ .what = .{ .exe = .{ .target = lv_a, .kind = .exec_dep } } } }, .{ .literal = " -c" } }, .text = "$(exe root//foo:a) -c" };
const arg_x: macros.Arg = .{ .parts = &.{.{ .literal = "x" }}, .text = "x" };
/// One macro of each kind, in the forms each writes differently.
const every_macro = [_]macros.Part{
    .{ .macro = .{ .what = .{ .location = .{ .target = lv_a, .kind = .dep } } } },
    .{ .literal = " " },
    .{ .macro = .{ .what = .{ .location = .{ .target = lv_a, .kind = .exec_dep } } } },
    .{ .macro = .{ .what = .{ .location = .{ .target = lv_a, .kind = .toolchain_dep } } } },
    .{ .macro = .{ .what = .{ .exe = .{ .target = lv_a, .kind = .exec_dep } } } },
    .{ .macro = .{ .what = .{ .exe = .{ .target = lv_a, .kind = .dep } } } },
    .{ .macro = .{ .write_to_file = true, .what = .{ .source = &source_a } } },
    .{ .macro = .{ .what = .{ .query = .{ .expansion = .targets, .query = "q" } } } },
    .{ .macro = .{ .what = .{ .query = .{ .expansion = .targets_and_outputs, .separator = ",", .query = "q" } } } },
    .{ .macro = .{ .what = .{ .unkeyed = "cc" } } },
    .{ .macro = .{ .what = .{ .keyed = .{ .name = "f", .target = lv_a } } } },
    .{ .macro = .{ .what = .{ .keyed = .{ .name = "f", .target = lv_a, .arg = "x" } } } },
};
const every_macro_text = "$(location root//foo:a) $(location_exec root//foo:a)$(location_toolchain root//foo:a)$(exe root//foo:a)" ++
    "$(exe_target root//foo:a)$(@src a.c)$(query_targets q)$(query_targets_and_outputs ',' q)$(cc)$(f root//foo:a)$(f root//foo:a x)";
const arg_every: macros.Arg = .{ .parts = &every_macro, .text = every_macro_text };
const source_a: node_value.SourceFile = .{ .package = .{ .cell = "root", .path = "foo" }, .path = "a.c" };
const source_dir_d: node_value.SourceFile = .{ .package = .{ .cell = "root", .path = "" }, .path = "d", .files = &.{ "d/x", "d/y" } };
const source_dir_e: node_value.SourceFile = .{ .package = .{ .cell = "root", .path = "foo" }, .path = "e", .files = &.{} };

const one: NodeValue = .{ .int = 1 };
const two: NodeValue = .{ .string = "two" };
const branches = [_]node_value.Select.Branch{ .{ .condition = "//c:a", .value = one }, .{ .condition = "//c:b", .value = two } };
const select_both: node_value.Select = .{ .branches = &branches, .default = &one };
const select_no_default: node_value.Select = .{ .branches = branches[0..1], .default = null };
const select_default_only: node_value.Select = .{ .branches = &.{}, .default = &two };
const select_other_default: node_value.Select = .{ .branches = &branches, .default = &two };
const select_other_condition: node_value.Select = .{ .branches = &.{.{ .condition = "//c:z", .value = one }}, .default = null };
const select_condition_named_default: node_value.Select = .{ .branches = &.{.{ .condition = "DEFAULT", .value = two }}, .default = null };

/// Every kind, each value unequal to every other, with its display and its canonical text.
const samples = [_]struct { v: NodeValue, display: []const u8, canonical: []const u8 }{
    .{ .v = .none, .display = "None", .canonical = "None" },
    .{ .v = .{ .bool = true }, .display = "True", .canonical = "True" },
    .{ .v = .{ .bool = false }, .display = "False", .canonical = "False" },
    .{ .v = .{ .int = -42 }, .display = "-42", .canonical = "-42" },
    .{ .v = .{ .string = "a\"b" }, .display = "\"a\"b\"", .canonical = "\"a\\\"b\"" },
    .{ .v = .{ .enum_variant = "a\"b" }, .display = "\"a\"b\"", .canonical = "enum(\"a\\\"b\")" },
    .{ .v = .{ .list = &.{} }, .display = "[]", .canonical = "[]" },
    .{ .v = .{ .list = &.{ one, two } }, .display = "[1, \"two\"]", .canonical = "[1, \"two\"]" },
    .{ .v = .{ .tuple = &.{} }, .display = "()", .canonical = "()" },
    .{ .v = .{ .tuple = &.{one} }, .display = "(1)", .canonical = "(1,)" },
    .{ .v = .{ .tuple = &.{ one, two } }, .display = "(1, \"two\")", .canonical = "(1, \"two\")" },
    .{ .v = .{ .dict = &.{} }, .display = "{}", .canonical = "{}" },
    .{ .v = .{ .dict = &.{ .{ .key = two, .value = one }, .{ .key = one, .value = .none } } }, .display = "{\"two\": 1, 1: None}", .canonical = "{\"two\": 1, 1: None}" },
    .{ .v = .{ .dict = &.{.{ .key = two, .value = two }} }, .display = "{\"two\": \"two\"}", .canonical = "{\"two\": \"two\"}" },
    .{ .v = .{ .one_of = .{ .value = &one, .index = 0 } }, .display = "1", .canonical = "one_of(0, 1)" },
    .{ .v = .{ .one_of = .{ .value = &one, .index = 1 } }, .display = "1", .canonical = "one_of(1, 1)" },
    .{ .v = .{ .select = &select_both }, .display = "select({\"//c:a\": 1, \"//c:b\": \"two\", \"DEFAULT\": 1})", .canonical = "select({\"//c:a\": 1, \"//c:b\": \"two\", DEFAULT: 1})" },
    .{ .v = .{ .select = &select_no_default }, .display = "select({\"//c:a\": 1})", .canonical = "select({\"//c:a\": 1})" },
    .{ .v = .{ .select = &select_default_only }, .display = "select({\"DEFAULT\": \"two\"})", .canonical = "select({DEFAULT: \"two\"})" },
    .{ .v = .{ .select = &select_other_default }, .display = "select({\"//c:a\": 1, \"//c:b\": \"two\", \"DEFAULT\": \"two\"})", .canonical = "select({\"//c:a\": 1, \"//c:b\": \"two\", DEFAULT: \"two\"})" },
    .{ .v = .{ .select = &select_other_condition }, .display = "select({\"//c:z\": 1})", .canonical = "select({\"//c:z\": 1})" },
    .{ .v = .{ .concat = &.{ .{ .list = &.{one} }, .{ .select = &select_no_default } } }, .display = "[1]+select({\"//c:a\": 1})", .canonical = "concat([1], select({\"//c:a\": 1}))" },
    .{ .v = .{ .select = &select_condition_named_default }, .display = "select({\"DEFAULT\": \"two\"})", .canonical = "select({\"DEFAULT\": \"two\"})" },
    .{ .v = .{ .concat = &.{.{ .list = &.{one} }} }, .display = "[1]", .canonical = "concat([1])" },
    .{ .v = .{ .concat = &.{} }, .display = "", .canonical = "concat()" },
    .{ .v = .{ .select_fail = "no \"way\"" }, .display = "select_fail(\"no \"way\"\")", .canonical = "select_fail(\"no \\\"way\\\"\")" },
    .{ .v = .{ .select_incompatible = "off" }, .display = "select_incompatible(\"off\")", .canonical = "select_incompatible(\"off\")" },
    .{ .v = .{ .dep = &dep_a }, .display = "\"root//foo:a\"", .canonical = "dep(\"root//foo:a\")" },
    .{ .v = .{ .dep = &exec_dep_a }, .display = "\"root//foo:a\"", .canonical = "exec_dep(\"root//foo:a\")" },
    .{ .v = .{ .dep = &dep_a_providers }, .display = "\"root//foo:a\"", .canonical = "dep(\"root//foo:a\", providers = [(\"\", \"RunInfo\"), (\"root//p/defs.bzl\", \"FooInfo\")])" },
    .{ .v = .{ .transition_dep = &transition_a }, .display = "root//foo:a", .canonical = "transition_dep(\"root//foo:a\", None)" },
    .{ .v = .{ .transition_dep = &transition_a_b }, .display = "root//foo:a", .canonical = "transition_dep(\"root//foo:a\", \"root//foo:b\", providers = [(\"\", \"RunInfo\")])" },
    .{ .v = .{ .label = &lv_a }, .display = "\"root//foo:a\"", .canonical = "label(\"root//foo:a\")" },
    .{ .v = .{ .label = &lv_b }, .display = "\"root//foo:b\"", .canonical = "label(\"root//foo:b\")" },
    .{ .v = .{ .source_label = &lv_a }, .display = "\"root//foo:a\"", .canonical = "source_label(\"root//foo:a\")" },
    .{ .v = .{ .plugin_dep = &lv_a }, .display = "\"root//foo:a\"", .canonical = "plugin_dep(\"root//foo:a\")" },
    .{ .v = .{ .source_file = &source_a }, .display = "\"root//foo/a.c\"", .canonical = "source(\"root\", \"foo\", \"a.c\")" },
    .{ .v = .{ .source_file = &source_dir_d }, .display = "\"root///d\"", .canonical = "source_dir(\"root\", \"\", \"d\", [\"d/x\", \"d/y\"])" },
    .{ .v = .{ .source_file = &source_dir_e }, .display = "\"root//foo/e\"", .canonical = "source_dir(\"root\", \"foo\", \"e\", [])" },
    .{ .v = .{ .arg = &arg_quote }, .display = "\"a\"b\"", .canonical = "arg(\"a\\\"b\")" },
    .{ .v = .{ .arg = &arg_exe }, .display = "\"$(exe root//foo:a) -c\"", .canonical = "arg(exe(exec_dep, \"root//foo:a\"), \" -c\")" },
    .{ .v = .{ .arg = &arg_every }, .display = "\"" ++ every_macro_text ++ "\"", .canonical = "arg(location(dep, \"root//foo:a\"), \" \", " ++
        "location(exec_dep, \"root//foo:a\"), location(toolchain_dep, \"root//foo:a\"), exe(exec_dep, \"root//foo:a\"), exe(dep, \"root//foo:a\"), " ++
        "write_to_file(source(\"root\", \"foo\", \"a.c\")), query(query_targets, None, \"q\"), query(query_targets_and_outputs, \",\", \"q\"), " ++
        "unkeyed(\"cc\"), keyed(\"f\", \"root//foo:a\", None), keyed(\"f\", \"root//foo:a\", \"x\"))" },
    .{ .v = .{ .query = &.{ .text = "q" } }, .display = "\"q\"", .canonical = "query(\"q\")" },
};

fn displayParts(parts: []const macros.Part, w: *Writer) Writer.Error!void {
    for (parts) |p| try p.writeDisplay(w);
}

test "the parts of an arg written as Buck2's text, and into each shorter writer" {
    try expectEachLength(every_macro_text, @as([]const macros.Part, &every_macro), displayParts);
}

test "an arg's text is Buck2's text of each part, made whole or refused as out of memory at each allocation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = k });
        const head: macros.Arg = .{ .parts = every_macro[0..6], .text = "" };
        const tail: macros.Arg = .{ .parts = every_macro[6..], .text = "" };
        const got = macros.Arg.concat(failing.allocator(), &.{ &head, &tail }) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        try t.expectEqualStrings(every_macro_text, got.text);
        try t.expect(got.eql(&arg_every));
        break;
    }
}

/// Writes with `write` into an unlimited writer, then into a writer of each shorter length: the first gives `want`, each other fails.
fn expectEachLength(want: []const u8, ctx: anytype, comptime write: fn (@TypeOf(ctx), *Writer) Writer.Error!void) !void {
    var full: Writer.Allocating = .init(t.allocator);
    defer full.deinit();
    try write(ctx, &full.writer);
    try t.expectEqualStrings(want, full.written());
    const buf = try t.allocator.alloc(u8, want.len);
    defer t.allocator.free(buf);
    for (0..want.len) |n| {
        var w = Writer.fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, write(ctx, &w));
    }
}

fn display(v: NodeValue, w: *Writer) Writer.Error!void {
    return v.writeDisplay(w);
}

fn canonical(v: NodeValue, w: *Writer) Writer.Error!void {
    return v.writeCanonical(w);
}

test "each kind of node value written as Buck2's display and as the canonical text, and into each shorter writer" {
    for (samples) |s| {
        try expectEachLength(s.display, s.v, display);
        try expectEachLength(s.canonical, s.v, canonical);
    }
}

test "every two different node values are unequal and have different canonical texts; each is equal to itself and hashes alike" {
    for (samples, 0..) |p, i| {
        try t.expect(p.v.eql(p.v));
        try t.expectEqual(p.v.hash(), p.v.hash());
        for (samples[i + 1 ..]) |q| {
            try t.expect(!p.v.eql(q.v));
            try t.expect(!q.v.eql(p.v));
            try t.expect(!std.mem.eql(u8, p.canonical, q.canonical));
        }
    }
}

test "a query's equality and hash read its text and its literals, and so does a query macro's" {
    const lit_a: node_value.QueryLiteral = .{ .start = 0, .end = 11, .target = lv_a };
    const x: NodeValue = .{ .query = &.{ .text = "root//foo:a", .literals = &.{lit_a} } };
    const same_as_x: NodeValue = .{ .query = &.{ .text = "root//foo:a", .literals = &.{lit_a} } };
    try t.expect(x.eql(same_as_x));
    try t.expectEqual(x.hash(), same_as_x.hash());
    const unlisted: NodeValue = .{ .query = &.{ .text = "root//foo:a" } };
    const other_text: NodeValue = .{ .query = &.{ .text = "root//foo:b", .literals = &.{lit_a} } };
    const other_start: NodeValue = .{ .query = &.{ .text = "root//foo:a", .literals = &.{.{ .start = 1, .end = 11, .target = lv_a }} } };
    const other_end: NodeValue = .{ .query = &.{ .text = "root//foo:a", .literals = &.{.{ .start = 0, .end = 10, .target = lv_a }} } };
    const other_target: NodeValue = .{ .query = &.{ .text = "root//foo:a", .literals = &.{.{ .start = 0, .end = 11, .target = lv_b }} } };
    const twice: NodeValue = .{ .query = &.{ .text = "root//foo:a", .literals = &.{ lit_a, lit_a } } };
    for ([_]NodeValue{ unlisted, other_text, other_start, other_end, other_target, twice }) |y| {
        try t.expect(!x.eql(y));
        try t.expect(!y.eql(x));
    }
    const m: macros.Part = .{ .macro = .{ .what = .{ .query = .{ .expansion = .targets, .query = "root//foo:a", .literals = &.{lit_a} } } } };
    const same_as_m: macros.Part = .{ .macro = .{ .what = .{ .query = .{ .expansion = .targets, .query = "root//foo:a", .literals = &.{lit_a} } } } };
    const n: macros.Part = .{ .macro = .{ .what = .{ .query = .{ .expansion = .targets, .query = "root//foo:a" } } } };
    const o: macros.Part = .{ .macro = .{ .what = .{ .query = .{ .expansion = .targets, .query = "root//foo:a", .literals = &.{.{ .start = 0, .end = 11, .target = lv_b }} } } } };
    try t.expect(m.eql(same_as_m));
    try t.expect(!m.eql(n));
    try t.expect(!m.eql(o));
}

test "values made apart from the same parts are equal and hash alike" {
    const a = [_]NodeValue{ .{ .string = "x" }, .{ .int = 3 } };
    var b_items: [2]NodeValue = undefined;
    const x = try t.allocator.dupe(u8, "x");
    defer t.allocator.free(x);
    b_items = .{ .{ .string = x }, .{ .int = 3 } };
    const left: NodeValue = .{ .list = &a };
    const right: NodeValue = .{ .list = &b_items };
    try t.expect(left.eql(right));
    try t.expectEqual(left.hash(), right.hash());
    const held: NodeValue = .{ .list = &a };
    const m = try t.allocator.dupe(u8, "m");
    defer t.allocator.free(m);
    const tw = try t.allocator.dupe(u8, "two");
    defer t.allocator.free(tw);
    const pairs = [_][2]NodeValue{
        .{ .{ .one_of = .{ .value = &held, .index = 2 } }, .{ .one_of = .{ .value = &right, .index = 2 } } },
        .{ .{ .select = &select_both }, .{ .select = &.{ .branches = &.{ .{ .condition = "//c:a", .value = one }, .{ .condition = "//c:b", .value = .{ .string = tw } } }, .default = &one } } },
        .{ .{ .select_fail = "m" }, .{ .select_fail = m } },
        .{ .{ .select_incompatible = "m" }, .{ .select_incompatible = m } },
        .{ .{ .enum_variant = "m" }, .{ .enum_variant = m } },
        .{ .{ .dict = &.{.{ .key = one, .value = two }} }, .{ .dict = &.{.{ .key = .{ .int = 1 }, .value = .{ .string = tw } }} } },
    };
    for (pairs) |p| {
        try t.expect(p[0].eql(p[1]));
        try t.expectEqual(p[0].hash(), p[1].hash());
    }
}

test "a dict's entries in another order make another value" {
    const ab: NodeValue = .{ .dict = &.{ .{ .key = one, .value = two }, .{ .key = two, .value = one } } };
    const ba: NodeValue = .{ .dict = &.{ .{ .key = two, .value = one }, .{ .key = one, .value = two } } };
    try t.expect(!ab.eql(ba));
    try t.expect(ab.hash() != ba.hash());
}

test "a node value differing in one part only is unequal: a list's item, a dict's key or value, a select's default" {
    try t.expect(!NodeValue.eql(.{ .list = &.{one} }, .{ .list = &.{two} }));
    try t.expect(!NodeValue.eql(.{ .list = &.{one} }, .{ .list = &.{ one, one } }));
    try t.expect(!NodeValue.eql(.{ .dict = &.{.{ .key = one, .value = one }} }, .{ .dict = &.{.{ .key = two, .value = one }} }));
    try t.expect(!NodeValue.eql(.{ .dict = &.{.{ .key = one, .value = one }} }, .{ .dict = &.{.{ .key = one, .value = two }} }));
    try t.expect(!NodeValue.eql(.{ .select = &select_no_default }, .{ .select = &.{ .branches = branches[0..1], .default = &one } }));
    try t.expect(!NodeValue.eql(.{ .select = &.{ .branches = branches[0..1], .default = &one } }, .{ .select = &select_no_default }));
    try t.expect(!NodeValue.eql(.{ .select = &.{ .branches = branches[1..2], .default = null } }, .{ .select = &.{ .branches = &.{.{ .condition = "//c:b", .value = one }}, .default = null } }));
}

test "the parts of a dependency value: a file is not a directory at the same path, a directory's files are compared one by one" {
    const pkg: labels.CellPath = .{ .cell = "root", .path = "foo" };
    const file: NodeValue = .{ .source_file = &.{ .package = pkg, .path = "d" } };
    const dir: NodeValue = .{ .source_file = &.{ .package = pkg, .path = "d", .files = &.{"d/x"} } };
    const dir_more: NodeValue = .{ .source_file = &.{ .package = pkg, .path = "d", .files = &.{ "d/x", "d/y" } } };
    const dir_other: NodeValue = .{ .source_file = &.{ .package = pkg, .path = "d", .files = &.{"d/z"} } };
    const dir_again: NodeValue = .{ .source_file = &.{ .package = .{ .cell = "root", .path = "foo" }, .path = "d", .files = &.{"d/x"} } };
    const other_package: NodeValue = .{ .source_file = &.{ .package = .{ .cell = "root", .path = "bar" }, .path = "d" } };
    try t.expect(!file.eql(dir));
    try t.expect(!dir.eql(file));
    try t.expect(!dir.eql(dir_more));
    try t.expect(!dir.eql(dir_other));
    try t.expect(!file.eql(other_package));
    try t.expect(dir.eql(dir_again));
    try t.expectEqual(dir.hash(), dir_again.hash());
    try t.expect(dir.hash() != file.hash());
    const default_info: types.ProviderId = .{ .name = "DefaultInfo" };
    const with_run: NodeValue = .{ .dep = &.{ .target = lv_a, .kind = .dep, .providers = &.{run_info} } };
    const with_default: NodeValue = .{ .dep = &.{ .target = lv_a, .kind = .dep, .providers = &.{default_info} } };
    const with_run_elsewhere: NodeValue = .{ .dep = &.{ .target = lv_a, .kind = .dep, .providers = &.{.{ .name = "RunInfo", .file = "root//x.bzl" }} } };
    try t.expect(!with_run.eql(with_default));
    try t.expect(!with_run.eql(with_run_elsewhere));
    const to_a: NodeValue = .{ .transition_dep = &.{ .target = lv_a, .transition = lv_a } };
    const to_b: NodeValue = .{ .transition_dep = &.{ .target = lv_a, .transition = lv_b } };
    const to_b_again: NodeValue = .{ .transition_dep = &.{ .target = labelValue("foo", "a"), .transition = labelValue("foo", "b") } };
    try t.expect(!to_a.eql(to_b));
    try t.expect(to_b.eql(to_b_again));
    try t.expectEqual(to_b.hash(), to_b_again.hash());
}

const int_type: AttrType = .int;
const string_type: AttrType = .string;
const types_samples = [_]struct { ty: AttrType, default: ?NodeValue, text: []const u8 }{
    .{ .ty = .any, .default = null, .text = "attrs.any()" },
    .{ .ty = .bool, .default = .{ .bool = true }, .text = "attrs.bool(default=True)" },
    .{ .ty = .{ .list = &int_type }, .default = .{ .list = &.{one} }, .text = "attrs.list(attrs.int(), default=[1])" },
    .{ .ty = .{ .dict = .{ .key = &string_type, .value = &int_type, .sorted = true } }, .default = .{ .dict = &.{} }, .text = "attrs.dict(attrs.string(), attrs.int(), sorted=True, default={})" },
    .{ .ty = .{ .tuple = &.{ &int_type, &string_type } }, .default = null, .text = "attrs.tuple(attrs.int(), attrs.string())" },
    .{ .ty = .{ .one_of = &.{ &int_type, &string_type } }, .default = one, .text = "attrs.one_of(attrs.int(), attrs.string(), default=1)" },
    .{ .ty = .{ .option = &string_type }, .default = .none, .text = "attrs.option(attrs.string(), default=None)" },
    .{ .ty = .{ .enumeration = &.{ "a", "b" } }, .default = .{ .enum_variant = "b" }, .text = "attrs.enum([\"a\",\"b\"], default=\"b\")" },
    .{ .ty = .{ .enumeration = &.{ "\"\\", "\n\r\t", "\x00\x01\x7f" } }, .default = null, .text = "attrs.enum([\"\\\"\\\\\",\"\\n\\r\\t\",\"\\0\\u{1}\\u{7f}\"])" },
    .{ .ty = .{ .dep = .{ .kind = .toolchain_dep } }, .default = .{ .dep = &exec_dep_a }, .text = "attrs.dep(default=\"root//foo:a\")" },
    .{ .ty = .{ .transition_dep = .{ .cfg = lv_b.label } }, .default = .{ .transition_dep = &transition_a }, .text = "attrs.transition_dep(default=root//foo:a)" },
    .{ .ty = .{ .source = .{ .allow_directory = true } }, .default = null, .text = "attrs.source()" },
    .{ .ty = .label, .default = .{ .label = &lv_a }, .text = "attrs.label(default=\"root//foo:a\")" },
    .{ .ty = .{ .arg = .{} }, .default = .{ .arg = &arg_x }, .text = "attrs.arg(default=\"x\")" },
    .{ .ty = .query, .default = null, .text = "attrs.query()" },
    .{ .ty = .{ .plugin_dep = .{ .name = "K" } }, .default = null, .text = "attrs.plugin_dep()" },
};

const Typed = struct { ty: AttrType, default: ?NodeValue };

fn typeText(x: Typed, w: *Writer) Writer.Error!void {
    return x.ty.writeWithDefault(w, x.default);
}

test "each attribute type's text with and without its default, and into each shorter writer" {
    for (types_samples) |s| try expectEachLength(s.text, Typed{ .ty = s.ty, .default = s.default }, typeText);
}

test "mayReturnNone: None, or a select one of whose values or whose default may be None; never a concat or any other kind" {
    const none: NodeValue = .none;
    const none_branch: node_value.Select = .{ .branches = &.{ .{ .condition = "//c:a", .value = one }, .{ .condition = "//c:b", .value = none } }, .default = &one };
    const none_default: node_value.Select = .{ .branches = branches[0..1], .default = &none };
    const nested: node_value.Select = .{ .branches = &.{.{ .condition = "//c:a", .value = .{ .select = &none_default } }}, .default = null };
    try t.expect(none.mayReturnNone());
    try t.expect((NodeValue{ .select = &none_branch }).mayReturnNone());
    try t.expect((NodeValue{ .select = &none_default }).mayReturnNone());
    try t.expect((NodeValue{ .select = &nested }).mayReturnNone());
    try t.expect(!(NodeValue{ .select = &select_both }).mayReturnNone());
    try t.expect(!(NodeValue{ .select = &select_no_default }).mayReturnNone());
    try t.expect(!(NodeValue{ .select = &select_default_only }).mayReturnNone());
    try t.expect(!(NodeValue{ .concat = &.{ none, .{ .select = &none_default } } }).mayReturnNone());
    try t.expect(!(NodeValue{ .list = &.{none} }).mayReturnNone());
    try t.expect(!one.mayReturnNone());
}
