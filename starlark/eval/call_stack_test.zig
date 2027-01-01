//! The call stack a host reads (interp.zig, `Eval.calls`; call.zig, `callValue`): each call being run, innermost first, named by what
//! was called, with the module whose code made it and the call expression there (none for a call a builtin made); none left once the
//! calls return.

const std = @import("std");
const kit = @import("testkit.zig");
const eval = kit.eval;
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// `stack()`: each call being run, innermost first, as `name in module`: the call of `stack` itself first.
fn stackFn(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "stack", 0, 0);
    var items: std.ArrayList(Value) = .empty;
    var c = ev.calls;
    while (c) |call| : (c = call.parent) {
        const text = std.fmt.allocPrint(ev.arena, "{s} in {s}", .{ call.name(), call.site.path }) catch return ev.oom();
        items.append(ev.arena, .{ .string = text }) catch return ev.oom();
    }
    const l = try ev.arena.create(eval.value.List);
    l.* = .{ .items = items };
    return .{ .list = l };
}

/// `depth()`: how many calls are being run, the call of `depth` itself counted.
fn depthFn(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "depth", 0, 0);
    var n: i64 = 0;
    var c = ev.calls;
    while (c) |call| : (c = call.parent) n += 1;
    return Value.of(n);
}

/// `sites()`: the call expression of each call being run, innermost first, as the text of its module it spans; `None` for a call a
/// builtin made.
fn sitesFn(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "sites", 0, 0);
    var items: std.ArrayList(Value) = .empty;
    var c = ev.calls;
    while (c) |call| : (c = call.parent) {
        const v: Value = if (call.span) |s| .{ .string = call.site.src[s.begin..s.end] } else .none;
        items.append(ev.arena, v) catch return ev.oom();
    }
    const l = try ev.arena.create(eval.value.List);
    l.* = .{ .items = items };
    return .{ .list = l };
}

const b_stack: eval.value.Builtin = .{ .name = "stack", .call = stackFn };
const b_sites: eval.value.Builtin = .{ .name = "sites", .call = sitesFn };
const b_depth: eval.value.Builtin = .{ .name = "depth", .call = depthFn };
const bound_stack: eval.value.Bound = .{ .receiver = .none, .method = &b_stack };

const extra: eval.resolve.Predeclared = .{
    .names = &.{ "bound_stack", "depth", "sites", "stack" },
    .values = &.{ .{ .bound = &bound_stack }, .{ .builtin = &b_depth }, .{ .builtin = &b_sites }, .{ .builtin = &b_stack } },
};

test "each call being run is a frame, innermost first, at the module whose code made it" {
    try kit.expectRunsWith(
        \\load("lib.star", "outer")
        \\def here():
        \\    return stack()
        \\assert_eq(here(), ["stack in main.star", "here in main.star"])
        \\assert_eq(outer(here), ["stack in main.star", "here in lib.star", "outer in main.star"])
        \\assert_eq(stack(), ["stack in main.star"])
    , .{ .extra = extra, .modules = &.{.{ "lib.star", "def outer(f):\n    return f()\n" }} });
}

test "a bound method is named by its method, and a partial as Buck2 names it" {
    try kit.expectRunsWith(
        \\assert_eq(bound_stack(), ["stack in main.star"])
        \\assert_eq(partial(stack)(), ["stack in main.star", "partial in main.star"])
    , .{ .extra = extra });
}

test "each frame holds the call expression that made it, in the module of its code; a call a builtin made holds none" {
    try kit.expectRunsWith(
        \\load("lib.star", "outer")
        \\def here():
        \\    return sites()
        \\assert_eq(here(), ["sites()", "here()"])
        \\assert_eq(outer(here), ["sites()", "f()", "outer(here)"])
        \\assert_eq(partial(sites)(), [None, "partial(sites)()"])
        \\assert_eq(list(map(lambda _: sites(), [1])), [["sites()", None, "map(lambda _: sites(), [1])"]])
        \\assert_eq(here(
        \\), ["sites()", "here(\n)"])
    , .{ .extra = extra, .modules = &.{.{ "lib.star", "def outer(f):\n    return f()\n" }} });
}

test "a call that returned leaves no frame" {
    try kit.expectRunsWith(
        \\def f():
        \\    return depth()
        \\assert_eq(f(), 2)
        \\assert_eq(depth(), 1)
        \\assert_eq([depth() for _ in range(2)], [1, 1])
    , .{ .extra = extra });
}

test "a frame whose callee is no function, a builtin or a partial is named by the callee's type" {
    // Only the callee is read: no site is needed.
    const c: eval.interp.Call = .{ .callee = .none, .site = undefined, .span = null, .parent = null };
    try std.testing.expectEqualStrings("NoneType", c.name());
}
