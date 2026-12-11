//! A value of a type the host defines (value.zig, `Host`): its type name and `repr` are its kind's, it is true, equal only to itself, not
//! hashable (starlark-rust's `Value of type ... is not hashable`), has no attribute and no ordering, and a module holding it freezes and
//! is loaded as any other.

const std = @import("std");
const kit = @import("testkit.zig");
const eval = kit.eval;
const Value = eval.value.Value;
const Writer = std.Io.Writer;

const Thing = struct { label: []const u8 };

fn writeThing(ptr: *const anyopaque, w: *Writer) Writer.Error!void {
    const thing: *const Thing = @ptrCast(@alignCast(ptr));
    try w.print("thing({s})", .{thing.label});
}

const kind: eval.value.HostKind = .{ .name = "Thing", .repr = writeThing };
const one: Thing = .{ .label = "one" };
const two: Thing = .{ .label = "two" };

/// `a` and `b`: two values of the host's type.
const extra: eval.resolve.Predeclared = .{
    .names = &.{ "a", "b" },
    .values = &.{ .{ .host = .{ .kind = &kind, .ptr = &one } }, .{ .host = .{ .kind = &kind, .ptr = &two } } },
};

fn runs(src: []const u8) !void {
    try kit.expectRunsWith(src, .{ .extra = extra });
}

fn refused(src: []const u8, message: []const u8) !void {
    try kit.expectErrorWith(src, message, .{ .extra = extra });
}

test "a host value's type, repr and str are its kind's, and it is true" {
    try runs(
        \\assert_eq(type(a), "Thing")
        \\assert_eq(repr(a), "thing(one)")
        \\assert_eq(str(b), "thing(two)")
        \\assert_eq(repr([a, (b,)]), "[thing(one), (thing(two),)]")
        \\assert_eq(bool(a), True)
        \\assert_eq("x" if a else "y", "x")
    );
}

test "a host value is equal only to itself" {
    try runs(
        \\assert_eq(a == a, True)
        \\assert_eq(a == b, False)
        \\assert_eq(a != b, True)
        \\assert_eq(a == "thing(one)", False)
        \\assert_eq([a, b] == [a, b], True)
        \\assert_eq(a in [b, a], True)
    );
}

test "a host value is not hashable, alone or in a tuple" {
    try refused("{a: 1}", "Value of type `Thing` is not hashable");
    try refused("set([(1, b)])", "Value of type `Thing` is not hashable");
}

test "a host value has no attribute and no ordering" {
    try refused("a.label", "Object of type `Thing` has no attribute `label`");
    try runs(
        \\assert_eq(dir(a), [])
        \\assert_eq(hasattr(a, "label"), False)
        \\assert_eq(getattr(a, "label", 3), 3)
    );
    try refused("a < b", "Thing < Thing not implemented");
}

test "a module holding a host value freezes, and a loader gets the same value" {
    try kit.expectRunsWith(
        \\load("lib.star", "held")
        \\assert_eq(held, [a])
        \\assert_eq(held[0] == a, True)
    , .{ .extra = extra, .modules = &.{.{ "lib.star", "held = [a]" }} });
}
