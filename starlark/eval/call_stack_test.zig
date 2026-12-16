//! The call stack a host reads (interp.zig, `Eval.calls`; call.zig, `callValue`): each call being run, innermost first, named by what
//! was called, with the module whose code made it; none left once the calls return.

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

const b_stack: eval.value.Builtin = .{ .name = "stack", .call = stackFn };
const b_depth: eval.value.Builtin = .{ .name = "depth", .call = depthFn };
const bound_stack: eval.value.Bound = .{ .receiver = .none, .method = &b_stack };

const extra: eval.resolve.Predeclared = .{
    .names = &.{ "bound_stack", "depth", "stack" },
    .values = &.{ .{ .bound = &bound_stack }, .{ .builtin = &b_depth }, .{ .builtin = &b_stack } },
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

test "a bound method is named by its method, and a value that is no function by its type" {
    try kit.expectRunsWith(
        \\assert_eq(bound_stack(), ["stack in main.star"])
        \\assert_eq(partial(stack)(), ["stack in main.star", "function in main.star"])
    , .{ .extra = extra });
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
