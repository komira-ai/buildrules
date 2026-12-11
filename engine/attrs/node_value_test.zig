//! The node value (node_value.zig) and the text of an attribute type (types.zig), made directly rather than coerced: every kind, the
//! `select()` slot included, written as Buck2's display and as the canonical text; equality and hash; the canonical text telling every two
//! unequal values apart; and each text written into a writer too short for it, which must fail rather than write part of it as if it were
//! all.

const std = @import("std");
const t = std.testing;
const Writer = std.Io.Writer;
const node_value = @import("node_value.zig");
const NodeValue = node_value.NodeValue;
const types = @import("types.zig");
const AttrType = types.AttrType;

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
};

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
};

const Typed = struct { ty: AttrType, default: ?NodeValue };

fn typeText(x: Typed, w: *Writer) Writer.Error!void {
    return x.ty.writeWithDefault(w, x.default);
}

test "each attribute type's text with and without its default, and into each shorter writer" {
    for (types_samples) |s| try expectEachLength(s.text, Typed{ .ty = s.ty, .default = s.default }, typeText);
}
