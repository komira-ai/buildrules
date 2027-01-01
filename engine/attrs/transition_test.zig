//! Transition objects (transition.zig) in the attributes that take one: `attrs.transition_dep(cfg = ...)` and
//! `attrs.split_transition_dep(cfg = ...)`, the object kept in the type and in each value, a transition no global names refused where it
//! is used, and a global naming one: the first it is assigned to while its file is evaluated.

const std = @import("std");
const kit = @import("kit_test.zig");
const attrs = @import("attrs.zig");
const eval = @import("starlark_eval");
const t = std.testing;
const Transition = attrs.transition.Transition;

test "transition: a transition object is the cfg of attrs.transition_dep and attrs.split_transition_dep, its type and repr Buck2's" {
    try kit.expectRuns(
        \\assert_eq(type(TO), "Transition")
        \\assert_eq(repr(TO), "transition")
        \\assert_eq(repr(attrs.transition_dep(cfg = TO)), "attrs.transition_dep()")
        \\assert_eq(repr(attrs.transition_dep(cfg = TO, default = "//foo:a")), "attrs.transition_dep(default=root//foo:a)")
        \\assert_eq(repr(attrs.split_transition_dep(cfg = SPLIT)), "attrs.split_transition_dep()")
        \\assert_eq(repr(attrs.split_transition_dep(cfg = SPLIT, providers = [RunInfo], default = "//foo:b", doc = "d")), "attrs.split_transition_dep(default=root//foo:b)")
        \\assert_eq(coerced(attrs.transition_dep(cfg = TO), ":a"), "root//foo:a")
        \\assert_eq(coerced(attrs.split_transition_dep(cfg = SPLIT), ":a"), "root//foo:a")
        \\assert_eq(canonical(attrs.split_transition_dep(cfg = SPLIT), ":a"), 'transition_dep("root//foo:a", None)')
        \\# The object is the attribute's: values of two attributes of different transitions are equal.
        \\assert_eq(same(attrs.transition_dep(cfg = TO), ":a", attrs.split_transition_dep(cfg = SPLIT), ":a"), True)
    );
}

test "transition: a cfg that is no transition object, a label for a split one, and a transition no global names are refused" {
    try kit.expectError("attrs.transition_dep(cfg = 1)", "cfg parameter is not a transition object: 1");
    try kit.expectError("attrs.split_transition_dep(cfg = \"//c:t\")", "Type of parameter `cfg` doesn't match, expected `Transition`, actual `string (repr: \"//c:t\")`");
    try kit.expectError("attrs.split_transition_dep(cfg = None)", "Type of parameter `cfg` doesn't match, expected `Transition`, actual `NoneType (repr: None)`");
    try kit.expectError("attrs.split_transition_dep(cfg = 1)", "Type of parameter `cfg` doesn't match, expected `Transition`, actual `int (repr: 1)`");
    try kit.expectError("attrs.split_transition_dep()", "attrs.split_transition_dep: missing argument for cfg");
    try kit.expectError("attrs.transition_dep(cfg = unassigned)", "Transition must be assigned to a variable, e.g. `android_cpus = transition(...)`");
    try kit.expectError("attrs.split_transition_dep(cfg = unassigned)", "Transition must be assigned to a variable, e.g. `android_cpus = transition(...)`");
}

test "transition: the type of an attribute with a transition object names it, and shows whether it is split" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]struct { tr: *const Transition, split: bool }{ .{ .tr = &kit.to_transition, .split = false }, .{ .tr = &kit.split_transition, .split = true } }) |c| {
        const ty: attrs.AttrType = .{ .transition_dep = .{ .transition = c.tr, .split = c.split } };
        try t.expect(ty.transition_dep.named());
        var out: std.Io.Writer.Allocating = .init(arena.allocator());
        try ty.format(&out.writer);
        try t.expectEqualStrings(if (c.split) "attrs.split_transition_dep()" else "attrs.transition_dep()", out.written());
    }
    const none: attrs.AttrType = .{ .transition_dep = .{} };
    try t.expect(!none.transition_dep.named());
}

test "transition: a global names a transition once, while the module that made it is evaluated; its id is its file and name" {
    var m: eval.module.Module = undefined;
    m.frozen = false;
    var tr: Transition = .{ .path = "root//tr.bzl", .impl = .none, .refs = &.{}, .attrs = null, .split = false, .module = &m, .session = undefined };
    const export_as = attrs.transition.kind.export_as.?;
    try t.expectEqual(@as(?*const Transition, &tr), Transition.fromValue(tr.toValue()));
    try t.expectEqual(@as(?*const Transition, null), Transition.fromValue(.none));
    export_as(&tr, "first");
    export_as(&tr, "second");
    try t.expectEqualStrings("first", tr.name.?);
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try w.print("{f}", .{&tr});
    try t.expectEqualStrings("root//tr.bzl:first", w.buffered());
    // Once the module is frozen (a module that loads it assigns it), no global names it.
    var loaded: Transition = .{ .path = "root//tr.bzl", .impl = .none, .refs = &.{}, .attrs = null, .split = false, .module = &m, .session = undefined };
    m.frozen = true;
    export_as(&loaded, "again");
    try t.expectEqual(@as(?[]const u8, null), loaded.name);
}

test "transition: its id is written whole into a writer that holds it, and refused by each writer that holds less" {
    const want = "root//tr.bzl:TO";
    var buf: [want.len]u8 = undefined;
    for (0..want.len) |n| {
        var w: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, kit.to_transition.format(&w));
    }
    var w: std.Io.Writer = .fixed(&buf);
    try kit.to_transition.format(&w);
    try t.expectEqualStrings(want, w.buffered());
}

test "transition: the id of a transition a target defines is the target's label, with its sub-targets, whatever its file and name" {
    const sub = [_][]const u8{ "a", "b" };
    const tr: Transition = .{ .path = "", .impl = .none, .refs = &.{}, .attrs = null, .split = false, .module = undefined, .session = undefined, .target = .{ .cell = "root", .package = "pkg", .name = "t", .sub = &sub } };
    const want = "root//pkg:t[a][b]";
    var buf: [want.len]u8 = undefined;
    for (0..want.len) |n| {
        var w: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, tr.format(&w));
    }
    var w: std.Io.Writer = .fixed(&buf);
    try w.print("{f}", .{&tr});
    try t.expectEqualStrings(want, w.buffered());
}
