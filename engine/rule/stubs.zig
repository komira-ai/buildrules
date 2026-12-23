//! The natives of Buck2 that Buck2's prelude names and the engine does not implement yet. Each is a global of every file (or a member of
//! the namespace `__internal__`), so that a file naming one loads; calling it fails with
//! ``` `<name>()` is not implemented by the build engine yet (docs/prelude-stubs.md) ```.
//! docs/prelude-stubs.md lists each with the work that implements it, and engine/check_load's tests hold that table to `all`: a stub a
//! later change implements leaves both.

const std = @import("std");
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// The stubs that are globals, sorted by name.
pub const names = [_][]const u8{
    "TransitionInfo",
    "call_stack",
};

/// The stubs that are members of `__internal__` (Buck2's namespace of its internals), sorted by name.
pub const sub_names = [_][]const u8{
    "sub_packages",
};

/// Every stub as docs/prelude-stubs.md names it: the globals, then `__internal__.<name>` for each member of `__internal__`.
pub const all = blk: {
    var out: [names.len + sub_names.len][]const u8 = undefined;
    for (names, 0..) |n, i| out[i] = n;
    for (sub_names, names.len..) |n, i| out[i] = "__internal__." ++ n;
    break :blk out;
};

/// Each stub as a global, and `__internal__`, sorted by name.
pub const globals = blk: {
    var out: [names.len + 1]eval.value.Named = undefined;
    for (out[0..names.len], names) |*o, n| o.* = .{ .name = n, .value = .{ .builtin = &stub(n) } };
    out[names.len] = .{ .name = "__internal__", .value = .{ .structure = &internal } };
    var sorted = out;
    std.mem.sortUnstable(eval.value.Named, &sorted, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    break :blk sorted;
};

const internal_values = blk: {
    var out: [sub_names.len]Value = undefined;
    for (&out, sub_names) |*o, n| o.* = .{ .builtin = &stub("__internal__." ++ n) };
    break :blk out;
};

var internal: eval.value.Struct = .{ .names = &sub_names, .values = &internal_values, .kind = .namespace };

/// The builtin `name` that fails when called.
fn stub(comptime name: []const u8) eval.value.Builtin {
    return .{ .name = name, .call = struct {
        fn call(ev: *Eval, _: ?Value, _: Args) Error!Value {
            return ev.fail("`{}()` is not implemented by the build engine yet (docs/prelude-stubs.md)", &.{.{ .s = name }});
        }
    }.call };
}
