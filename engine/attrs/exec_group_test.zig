//! Execution groups (exec_group.zig) and the attributes that name one: `exec_group()` and `DefaultExecGroup`, the `exec_group` of
//! `attrs.exec_dep`, `attrs.toolchain_dep` and `attrs.arg`, `attrs.exec_compatible_with`, the marks a container takes from what it holds,
//! and the tools an `attrs.arg` with no group names (`firstUngroupedTool`).

const std = @import("std");
const kit = @import("kit_test.zig");
const attrs = @import("attrs.zig");
const t = std.testing;
const AttrType = attrs.AttrType;
const NodeValue = attrs.NodeValue;

test "exec_group: a group takes the name of the first global it is assigned to, and is written, typed and compared as Buck2's is" {
    try kit.expectRuns(
        \\Link = exec_group()
        \\Alias = Link
        \\Other = exec_group()
        \\assert_eq(repr(Link), "<execution_group Link>")
        \\assert_eq(repr(Alias), "<execution_group Link>")
        \\assert_eq(repr(Other), "<execution_group Other>")
        \\assert_eq(type(Link), "ExecGroup")
        \\assert_eq(repr(exec_group()), "<execution_group <unbound>>")
        \\assert_eq(Link == Link, True)
        \\assert_eq(Link == Alias, True)
        \\assert_eq(Link == Other, False)
        \\assert_eq(repr(DefaultExecGroup), "<execution_group DefaultExecGroup>")
        \\assert_eq(type(DefaultExecGroup), "ExecGroup")
        \\assert_eq(DefaultExecGroup == DefaultExecGroup, True)
        \\assert_eq(DefaultExecGroup == Link, False)
        \\# A global the default group is assigned to does not rename it.
        \\Renamed = DefaultExecGroup
        \\assert_eq(repr(Renamed), "<execution_group DefaultExecGroup>")
    );
}

test "exec_group: the call takes no argument" {
    try kit.expectError("exec_group(1)", "exec_group: got 1 arguments, want at most 0");
    try kit.expectError("exec_group(x = 1)", "exec_group: unexpected keyword argument \"x\"");
}

test "exec_group: a group assigned to DefaultExecGroup, or to no global, is refused where it is read" {
    const reserved = "`DefaultExecGroup` names the built-in default execution group and cannot be assigned an `exec_group()`";
    const unbound = "Execution group has not yet been assigned to a global";
    try kit.expectError("DefaultExecGroup = exec_group()\nattrs.exec_dep(exec_group = DefaultExecGroup)", reserved);
    try kit.expectError("DefaultExecGroup = exec_group()\nattrs.toolchain_dep(exec_group = DefaultExecGroup)", reserved);
    try kit.expectError("DefaultExecGroup = exec_group()\nattrs.arg(exec_group = DefaultExecGroup)", reserved);
    try kit.expectError("DefaultExecGroup = exec_group()\nattrs.exec_compatible_with(exec_group = DefaultExecGroup)", reserved);
    // The refusal stays when the group is also assigned to another global.
    try kit.expectError("DefaultExecGroup = exec_group()\nOther = DefaultExecGroup\nattrs.exec_dep(exec_group = Other)", reserved);
    try kit.expectError("attrs.exec_dep(exec_group = exec_group())", unbound);
    try kit.expectError("attrs.toolchain_dep(exec_group = exec_group())", unbound);
    try kit.expectError("attrs.arg(exec_group = exec_group())", unbound);
    try kit.expectError("attrs.exec_compatible_with(exec_group = exec_group())", unbound);
}

test "exec_group: attrs.exec_dep, attrs.toolchain_dep and attrs.arg in a group have the type they have without one, and the group in it" {
    try kit.expectRuns(
        \\Link = exec_group()
        \\assert_eq(repr(attrs.exec_dep(exec_group = Link, default = "//tools:t")), 'attrs.dep(default="root//tools:t")')
        \\assert_eq(repr(attrs.toolchain_dep(exec_group = Link, default = "//tools:t")), 'attrs.dep(default="root//tools:t")')
        \\assert_eq(repr(attrs.arg(exec_group = Link)), "attrs.arg()")
        \\assert_eq(group(attrs.exec_dep(exec_group = Link)), "Link")
        \\assert_eq(group(attrs.toolchain_dep(exec_group = Link)), "Link")
        \\assert_eq(group(attrs.arg(exec_group = Link)), "Link")
        \\# No group, None, and DefaultExecGroup are the default group: none is in the type.
        \\assert_eq(group(attrs.exec_dep()), None)
        \\assert_eq(group(attrs.exec_dep(exec_group = None)), None)
        \\assert_eq(group(attrs.exec_dep(exec_group = DefaultExecGroup)), None)
        \\assert_eq(group(attrs.toolchain_dep(exec_group = DefaultExecGroup)), None)
        \\assert_eq(group(attrs.arg(exec_group = DefaultExecGroup)), None)
        \\assert_eq(coerced(attrs.exec_dep(exec_group = Link), ":a"), '"root//foo:a"')
        \\assert_eq(coerced(attrs.toolchain_dep(exec_group = DefaultExecGroup), ":a"), '"root//foo:a"')
        \\assert_eq(coerced(attrs.arg(exec_group = Link), "-x $(location :a)"), '"-x $(location root//foo:a)"')
    );
}

test "exec_group: each attribute records how its dependencies and args name their group, and a container takes what it holds" {
    try kit.expectRuns(
        \\Link = exec_group()
        \\assert_eq(marks(attrs.string()), 0)
        \\assert_eq(marks(attrs.exec_dep()), 1)
        \\assert_eq(marks(attrs.toolchain_dep()), 2)
        \\assert_eq(marks(attrs.arg()), 4)
        \\assert_eq(marks(attrs.arg(exec_group = DefaultExecGroup)), 8)
        \\assert_eq(marks(attrs.exec_dep(exec_group = None)), 1)
        \\assert_eq(marks(attrs.exec_dep(exec_group = Link)), 0)
        \\assert_eq(marks(attrs.exec_dep(exec_group = DefaultExecGroup)), 0)
        \\assert_eq(marks(attrs.toolchain_dep(exec_group = Link)), 0)
        \\assert_eq(marks(attrs.toolchain_dep(exec_group = DefaultExecGroup)), 0)
        \\assert_eq(marks(attrs.arg(exec_group = Link)), 0)
        \\assert_eq(marks(attrs.dep()), 0)
        \\assert_eq(marks(attrs.list(attrs.exec_dep())), 1)
        \\assert_eq(marks(attrs.set(attrs.toolchain_dep())), 2)
        \\assert_eq(marks(attrs.named_set(attrs.arg())), 4)
        \\assert_eq(marks(attrs.option(attrs.arg(exec_group = DefaultExecGroup), default = None)), 8)
        \\assert_eq(marks(attrs.versioned(attrs.arg())), 4)
        \\assert_eq(marks(attrs.dict(attrs.string(), attrs.arg())), 4)
        \\assert_eq(marks(attrs.dict(attrs.exec_dep(), attrs.arg())), 5)
        \\assert_eq(marks(attrs.tuple(attrs.exec_dep(), attrs.toolchain_dep())), 3)
        \\assert_eq(marks(attrs.one_of(attrs.arg(), attrs.arg(exec_group = DefaultExecGroup))), 12)
        \\assert_eq(marks(attrs.list(attrs.dict(attrs.string(), attrs.exec_dep(exec_group = Link)))), 0)
        \\assert_eq(marks(attrs.default_only(attrs.exec_dep(default = "//foo:a"))), 1)
    );
}

test "exec_group: the type of a container shows the named groups its dependencies and args are in" {
    try kit.expectRuns(
        \\Link = exec_group()
        \\assert_eq(group(attrs.exec_dep(exec_group = Link)), "Link")
        \\assert_eq(repr(attrs.list(attrs.exec_dep(exec_group = Link))), "attrs.list(attrs.dep())")
    );
}

test "exec_group: a value that is not a group, for exec_group of a dependency or an arg, is refused as a parameter of the wrong type" {
    const want = "Type of parameter `exec_group` doesn't match, expected `ExecGroup | None`, actual ";
    try kit.expectError("attrs.exec_dep(exec_group = \"g\")", want ++ "`string (repr: \"g\")`");
    try kit.expectError("attrs.toolchain_dep(exec_group = 1)", want ++ "`int (repr: 1)`");
    try kit.expectError("attrs.arg(exec_group = False)", want ++ "`bool (repr: False)`");
    // The parameters are checked in order: the group, then the providers' elements; the unbound group, after them.
    try kit.expectError("attrs.exec_dep(providers = [1], exec_group = \"g\")", want ++ "`string (repr: \"g\")`");
    try kit.expectError("attrs.exec_dep(providers = 1, exec_group = \"g\")", "Type of parameter `providers` doesn't match, expected `list | tuple`, actual `int (repr: 1)`");
    try kit.expectError("attrs.exec_dep(providers = [1], exec_group = exec_group())", "Type of parameter `providers` doesn't match");
    try kit.expectError("attrs.exec_dep(doc = 1, exec_group = \"g\")", "Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectError("attrs.arg(doc = 1, exec_group = \"g\")", "Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectError("attrs.arg(anon_target_compatible = 1, exec_group = \"g\")", "Type of parameter `anon_target_compatible` doesn't match, expected `bool`, actual `int (repr: 1)`");
}

test "exec_group: attrs.exec_compatible_with takes the group it constrains, holds a list of labels, and is its group's" {
    try kit.expectRuns(
        \\Link = exec_group()
        \\a = attrs.exec_compatible_with(exec_group = Link, default = ["//foo:a"], doc = "d")
        \\assert_eq(repr(attrs.exec_compatible_with(exec_group = Link)), "attrs.list(attrs.label())")
        \\assert_eq(compat(a), "Link")
        \\assert_eq(compat(attrs.exec_compatible_with(exec_group = DefaultExecGroup)), "DefaultExecGroup")
        \\assert_eq(compat(attrs.list(attrs.label())), None)
        \\assert_eq(marks(a), 0)
        \\assert_eq(coerced(a, [":b", "//c:d"]), "[\"root//foo:b\", \"root//c:d\"]")
    );
}

test "exec_group: attrs.exec_compatible_with is refused without a group, with a value that is no group, and with a default that is not labels, in that order" {
    try kit.expectError("attrs.exec_compatible_with()", "attrs.exec_compatible_with: missing argument for exec_group");
    try kit.expectError("attrs.exec_compatible_with(DefaultExecGroup)", "attrs.exec_compatible_with: got 1 arguments, want at most 0");
    try kit.expectError("attrs.exec_compatible_with(exec_group = None)", "Type of parameter `exec_group` doesn't match, expected `ExecGroup`, actual `NoneType (repr: None)`");
    try kit.expectError("attrs.exec_compatible_with(exec_group = \"g\", doc = 1)", "Type of parameter `exec_group` doesn't match, expected `ExecGroup`, actual `string (repr: \"g\")`");
    try kit.expectError("attrs.exec_compatible_with(exec_group = DefaultExecGroup, doc = 1)", "Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)`");
    // The default is coerced before the group is read.
    try kit.expectError("attrs.exec_compatible_with(exec_group = exec_group(), default = [1])", "Error coercing attribute default: Error coercing [1]: Error coercing 1: Expected `str`, but got `int (repr: 1)`");
}

test "exec_group: an attrs.exec_compatible_with is neither put inside another attribute nor wrapped by attrs.default_only" {
    const nested = "`attrs.exec_compatible_with()` cannot be used in nested attributes";
    const ec = "attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = [])";
    try kit.expectError("attrs.list(" ++ ec ++ ")", nested);
    try kit.expectError("attrs.set(" ++ ec ++ ")", nested);
    try kit.expectError("attrs.named_set(" ++ ec ++ ")", nested);
    try kit.expectError("attrs.option(" ++ ec ++ ")", nested);
    try kit.expectError("attrs.dict(attrs.string(), " ++ ec ++ ")", nested);
    try kit.expectError("attrs.dict(" ++ ec ++ ", attrs.string())", nested);
    try kit.expectError("attrs.tuple(attrs.int(), " ++ ec ++ ")", nested);
    try kit.expectError("attrs.one_of(attrs.int(), " ++ ec ++ ")", nested);
    try kit.expectError("attrs.versioned(" ++ ec ++ ")", nested);
    try kit.expectError("attrs.default_only(" ++ ec ++ ")", "`attrs.default_only()` cannot wrap `attrs.exec_compatible_with()`");
    // An attribute with no default is refused for it first.
    try kit.expectError("attrs.default_only(attrs.exec_compatible_with(exec_group = DefaultExecGroup))", "`attrs.default_only` argument must have a default");
}

test "exec_group: attrs.default_only keeps the marks of the attribute it wraps" {
    try kit.expectRuns(
        \\assert_eq(marks(attrs.default_only(attrs.arg(default = "x"))), 4)
        \\assert_eq(marks(attrs.default_only(attrs.arg(default = "x", exec_group = DefaultExecGroup))), 8)
    );
}

test "exec_group: the first macro that names a tool in an attrs.arg with no group is found in a coerced value, in the order the value is read" {
    try kit.expectRuns(
        \\Link = exec_group()
        \\assert_eq(tool(attrs.arg(), "-O2"), None)
        \\assert_eq(tool(attrs.arg(), "$(exe :t)"), "exe root//foo:t")
        \\assert_eq(tool(attrs.arg(), "$(location_exec :t)"), "location_exec root//foo:t")
        \\assert_eq(tool(attrs.arg(), "$(location_toolchain :t)"), "location_toolchain root//foo:t")
        \\assert_eq(tool(attrs.arg(), "-x $(location :a) $(exe_target :b) $(source a.c) $(exe :t) $(location_exec :u)"), "exe root//foo:t")
        \\assert_eq(tool(attrs.arg(), "$(location :a) $(exe_target :b) $(source a.c) $(query_targets deps(:a))"), None)
        \\assert_eq(tool(attrs.arg(exec_group = DefaultExecGroup), "$(exe :t)"), None)
        \\assert_eq(tool(attrs.arg(exec_group = Link), "$(exe :t)"), None)
        \\assert_eq(tool(attrs.list(attrs.arg()), ["-x", "$(exe :t)"]), "exe root//foo:t")
        \\assert_eq(tool(attrs.list(attrs.arg()), ["-x"]), None)
        \\assert_eq(tool(attrs.option(attrs.arg(), default = None), None), None)
        \\assert_eq(tool(attrs.option(attrs.arg(), default = None), "$(exe :t)"), "exe root//foo:t")
        \\assert_eq(tool(attrs.dict(attrs.string(), attrs.arg()), {"a": "-x", "b": "$(exe :t)"}), "exe root//foo:t")
        \\assert_eq(tool(attrs.dict(attrs.arg(), attrs.string()), {"$(exe :t)": "v"}), "exe root//foo:t")
        \\assert_eq(tool(attrs.dict(attrs.string(), attrs.string()), {"a": "$(exe :t)"}), None)
        \\assert_eq(tool(attrs.tuple(attrs.string(), attrs.arg()), ("a", "$(exe :t)")), "exe root//foo:t")
        \\assert_eq(tool(attrs.one_of(attrs.int(), attrs.arg()), "$(exe :t)"), "exe root//foo:t")
        \\assert_eq(tool(attrs.one_of(attrs.arg(), attrs.int()), 1), None)
        \\assert_eq(tool(attrs.int(), 1), None)
    );
}

// The values a `select()` makes (`.select`, `.concat`) and the values that do not match their type, which no program of the kit makes.

const arg_ty: AttrType = .{ .arg = .{} };
const grouped_ty: AttrType = .{ .arg = .{ .ungrouped = false } };
const list_ty: AttrType = .{ .list = &arg_ty };
const tuple_ty: AttrType = .{ .tuple = &.{&arg_ty} };
const dict_ty: AttrType = .{ .dict = .{ .key = &arg_ty, .value = &arg_ty, .sorted = false } };
const one_of_ty: AttrType = .{ .one_of = &.{ &arg_ty, &arg_ty } };
const option_ty: AttrType = .{ .option = &arg_ty };
const string_ty: AttrType = .string;

fn macroArg(a: std.mem.Allocator, what: attrs.macros.What) !NodeValue {
    const parts = try a.dupe(attrs.macros.Part, &.{ .{ .literal = "-x" }, .{ .macro = .{ .what = what } } });
    return .{ .arg = try attrs.macros.Arg.make(a, parts) };
}

// Only the text of the label is read.
const target: attrs.node_value.LabelValue = .{ .label = undefined, .text = "root//foo:t" };

test "firstUngroupedTool: the branches of a select and the parts of a concat are read in order, the default last" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = try macroArg(a, .{ .location = .{ .target = target, .kind = .dep } });
    const exe = try macroArg(a, .{ .exe = .{ .target = target, .kind = .exec_dep } });
    const exe_target = try macroArg(a, .{ .exe = .{ .target = target, .kind = .dep } });
    const location_exec = try macroArg(a, .{ .location = .{ .target = target, .kind = .exec_dep } });
    const first = &arg_ty;

    const branches = try a.dupe(attrs.node_value.Select.Branch, &.{ .{ .condition = "root//c:a", .value = plain }, .{ .condition = "root//c:b", .value = exe } });
    const in_branch: NodeValue = .{ .select = &.{ .branches = branches, .default = null } };
    try t.expectEqualStrings("exe root//foo:t", (try attrs.exec_group.firstUngroupedTool(a, first, in_branch)).?);

    const in_default: NodeValue = .{ .select = &.{ .branches = branches[0..1], .default = &location_exec } };
    try t.expectEqualStrings("location_exec root//foo:t", (try attrs.exec_group.firstUngroupedTool(a, first, in_default)).?);

    const nowhere: NodeValue = .{ .select = &.{ .branches = branches[0..1], .default = null } };
    try t.expect(try attrs.exec_group.firstUngroupedTool(a, first, nowhere) == null);

    const concat: NodeValue = .{ .concat = &.{ plain, exe_target, exe, location_exec } };
    try t.expectEqualStrings("exe root//foo:t", (try attrs.exec_group.firstUngroupedTool(a, first, concat)).?);
    const concat_none: NodeValue = .{ .concat = &.{ plain, exe_target } };
    try t.expect(try attrs.exec_group.firstUngroupedTool(a, first, concat_none) == null);

    // A select of lists, under an option.
    const lists: NodeValue = .{ .select = &.{ .branches = &.{.{ .condition = "root//c:a", .value = .{ .list = &.{exe} } }}, .default = null } };
    const option_of_list: AttrType = .{ .option = &list_ty };
    try t.expectEqualStrings("exe root//foo:t", (try attrs.exec_group.firstUngroupedTool(a, &option_of_list, lists)).?);

    // An arg that names its group is not read.
    try t.expect(try attrs.exec_group.firstUngroupedTool(a, &grouped_ty, exe) == null);
}

test "firstUngroupedTool: a value that is not of its type's shape holds no tool" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const exe = try macroArg(a, .{ .exe = .{ .target = target, .kind = .exec_dep } });
    const some: NodeValue = .{ .list = &.{exe} };
    const pair: NodeValue = .{ .tuple = &.{exe} };
    const entries: NodeValue = .{ .dict = &.{.{ .key = exe, .value = exe }} };
    const chosen: NodeValue = .{ .one_of = .{ .value = &exe, .index = 0 } };
    // Each value under a type that is not its own.
    for ([_]*const AttrType{ &string_ty, &arg_ty }) |ty| {
        try t.expect(try attrs.exec_group.firstUngroupedTool(a, ty, some) == null);
        try t.expect(try attrs.exec_group.firstUngroupedTool(a, ty, pair) == null);
        try t.expect(try attrs.exec_group.firstUngroupedTool(a, ty, entries) == null);
        try t.expect(try attrs.exec_group.firstUngroupedTool(a, ty, chosen) == null);
    }
    try t.expect(try attrs.exec_group.firstUngroupedTool(a, &string_ty, exe) == null);
    try t.expect(try attrs.exec_group.firstUngroupedTool(a, &list_ty, .none) == null);
    // Each value under its own type.
    try t.expectEqualStrings("exe root//foo:t", (try attrs.exec_group.firstUngroupedTool(a, &list_ty, some)).?);
    try t.expectEqualStrings("exe root//foo:t", (try attrs.exec_group.firstUngroupedTool(a, &tuple_ty, pair)).?);
    try t.expectEqualStrings("exe root//foo:t", (try attrs.exec_group.firstUngroupedTool(a, &dict_ty, entries)).?);
    try t.expectEqualStrings("exe root//foo:t", (try attrs.exec_group.firstUngroupedTool(a, &one_of_ty, chosen)).?);
    try t.expect(try attrs.exec_group.firstUngroupedTool(a, &option_ty, .none) == null);
}

test "firstUngroupedTool: an allocation refused while the macro is written stops it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const exe = try macroArg(arena.allocator(), .{ .exe = .{ .target = target, .kind = .exec_dep } });
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, attrs.exec_group.firstUngroupedTool(failing.allocator(), &arg_ty, exe));
}

test "the types name the groups of the dependencies and args they hold, and whether one is in the default group" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const link: attrs.types.ExecGroupId = .{ .name = "Link", .cell = "root", .path = "defs.bzl" };
    const other: attrs.types.ExecGroupId = .{ .name = "Other", .cell = "root", .path = "defs.bzl" };
    const in_link: AttrType = .{ .dep = .{ .kind = .exec_dep, .group = link } };
    const in_other: AttrType = .{ .arg = .{ .group = other, .ungrouped = false } };
    const in_none: AttrType = .{ .dep = .{ .kind = .toolchain_dep } };
    const plain: AttrType = .{ .dep = .{ .kind = .dep } };
    const pair_ty: AttrType = .{ .tuple = &.{ &in_link, &in_other } };
    const either_ty: AttrType = .{ .one_of = &.{ &string_ty, &in_none } };
    const map_ty: AttrType = .{ .dict = .{ .key = &in_none, .value = &in_link, .sorted = false } };
    const key_ty: AttrType = .{ .dict = .{ .key = &string_ty, .value = &in_none, .sorted = false } };
    const some_ty: AttrType = .{ .list = &in_none };
    const opt_ty: AttrType = .{ .option = &in_none };
    const nested: AttrType = .{ .list = &pair_ty };

    var found: std.ArrayList(attrs.types.ExecGroupId) = .empty;
    try nested.namedGroups(a, &found);
    try t.expectEqual(@as(usize, 2), found.items.len);
    try t.expect(found.items[0].eql(link) and found.items[1].eql(other));
    found.clearRetainingCapacity();
    try map_ty.namedGroups(a, &found);
    try t.expectEqual(@as(usize, 1), found.items.len);
    try either_ty.namedGroups(a, &found);
    try plain.namedGroups(a, &found);
    try string_ty.namedGroups(a, &found);
    try t.expectEqual(@as(usize, 1), found.items.len);
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var empty: std.ArrayList(attrs.types.ExecGroupId) = .empty;
    try t.expectError(error.OutOfMemory, in_link.namedGroups(failing.allocator(), &empty));
    try t.expectError(error.OutOfMemory, in_other.namedGroups(failing.allocator(), &empty));

    try t.expect(in_none.usesDefaultGroup());
    try t.expect(!in_link.usesDefaultGroup());
    try t.expect(!plain.usesDefaultGroup());
    try t.expect(!string_ty.usesDefaultGroup());
    try t.expect(!in_other.usesDefaultGroup());
    try t.expect(some_ty.usesDefaultGroup());
    try t.expect(opt_ty.usesDefaultGroup());
    try t.expect(map_ty.usesDefaultGroup());
    try t.expect(key_ty.usesDefaultGroup());
    try t.expect(either_ty.usesDefaultGroup());
    try t.expect(!pair_ty.usesDefaultGroup());
    const tuple_with: AttrType = .{ .tuple = &.{ &string_ty, &in_none } };
    try t.expect(tuple_with.usesDefaultGroup());
}

test "groups are the same group when the name and the file are" {
    const link: attrs.types.ExecGroupId = .{ .name = "Link", .cell = "root", .path = "defs.bzl" };
    try t.expect(link.eql(link));
    try t.expect(!link.eql(.{ .name = "Other", .cell = "root", .path = "defs.bzl" }));
    try t.expect(!link.eql(.{ .name = "Link", .cell = "other", .path = "defs.bzl" }));
    try t.expect(!link.eql(.{ .name = "Link", .cell = "root", .path = "x.bzl" }));
    const named: attrs.types.GroupRef = .{ .named = link };
    const default_ref: attrs.types.GroupRef = .default;
    try t.expect(named.eql(named));
    try t.expect(!named.eql(default_ref));
    try t.expect(!default_ref.eql(named));
    try t.expect(default_ref.eql(default_ref));
    try t.expect(!named.eql(.{ .named = .{ .name = "Other", .cell = "root", .path = "defs.bzl" } }));
    try t.expectEqualStrings("Link", named.text());
    try t.expectEqualStrings("DefaultExecGroup", default_ref.text());
}

test "ref: a value that is not a group names none, and is not read" {
    try t.expect(try attrs.exec_group.ref(undefined, .none) == null);
    try t.expect(try attrs.exec_group.ref(undefined, .{ .string = "g" }) == null);
}

test "firstUngroupedTool: an allocation refused while the tool inside a select's branch, a concat's part or a tuple's item is written stops it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const exe = try macroArg(a, .{ .exe = .{ .target = target, .kind = .exec_dep } });
    const branches = try a.dupe(attrs.node_value.Select.Branch, &.{.{ .condition = "root//c:a", .value = exe }});
    const in_select: NodeValue = .{ .select = &.{ .branches = branches, .default = null } };
    const in_default: NodeValue = .{ .select = &.{ .branches = &.{}, .default = &exe } };
    const in_concat: NodeValue = .{ .concat = &.{exe} };
    const in_tuple: NodeValue = .{ .tuple = &.{exe} };
    const in_list: NodeValue = .{ .list = &.{exe} };
    const in_dict_key: NodeValue = .{ .dict = &.{.{ .key = exe, .value = .none }} };
    const in_dict_value: NodeValue = .{ .dict = &.{.{ .key = .none, .value = exe }} };
    const cases = [_]struct { ty: *const AttrType, v: NodeValue }{
        .{ .ty = &arg_ty, .v = in_select },
        .{ .ty = &arg_ty, .v = in_default },
        .{ .ty = &arg_ty, .v = in_concat },
        .{ .ty = &tuple_ty, .v = in_tuple },
        .{ .ty = &list_ty, .v = in_list },
        .{ .ty = &dict_ty, .v = in_dict_key },
        .{ .ty = &dict_ty, .v = in_dict_value },
    };
    for (cases) |c| {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
        try t.expectError(error.OutOfMemory, attrs.exec_group.firstUngroupedTool(failing.allocator(), c.ty, c.v));
    }
}

test "namedGroups: an allocation refused at a group stops the walk wherever the group stands, and an arg with no group adds none" {
    const link: attrs.types.ExecGroupId = .{ .name = "Link", .cell = "root", .path = "defs.bzl" };
    const in_link: AttrType = .{ .dep = .{ .kind = .exec_dep, .group = link } };
    const in_list: AttrType = .{ .list = &in_link };
    const in_option: AttrType = .{ .option = &in_link };
    const as_key: AttrType = .{ .dict = .{ .key = &in_link, .value = &string_ty, .sorted = false } };
    const as_value: AttrType = .{ .dict = .{ .key = &string_ty, .value = &in_link, .sorted = false } };
    const in_tuple: AttrType = .{ .tuple = &.{&in_link} };
    const in_one_of: AttrType = .{ .one_of = &.{ &string_ty, &in_link } };
    for ([_]AttrType{ in_list, in_option, as_key, as_value, in_tuple, in_one_of }) |ty| {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
        var out: std.ArrayList(attrs.types.ExecGroupId) = .empty;
        try t.expectError(error.OutOfMemory, ty.namedGroups(failing.allocator(), &out));
    }
    var none: std.ArrayList(attrs.types.ExecGroupId) = .empty;
    try arg_ty.namedGroups(t.allocator, &none);
    try t.expectEqual(@as(usize, 0), none.items.len);
}
