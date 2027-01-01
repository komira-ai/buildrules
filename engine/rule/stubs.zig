//! The natives of Buck2 that Buck2's prelude names and the engine does not implement yet. Each is a global of every file, so that a file
//! naming one loads; calling it fails with
//! ``` `<name>()` is not implemented by the build engine yet (docs/prelude-stubs.md) ```.
//! docs/prelude-stubs.md lists each with the work that implements it, and engine/check_load's tests hold that table to `all`: a stub a
//! later change implements leaves both.

const std = @import("std");
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// The stubs that are globals, sorted by name: none, now that the engine implements every native of Buck2 the prelude names.
pub const names = [_][]const u8{};

/// Every stub as docs/prelude-stubs.md names it.
pub const all = names;

/// Each stub as a global, sorted by name.
pub const globals = blk: {
    var out: [names.len]eval.value.Named = undefined;
    for (&out, names) |*o, n| o.* = .{ .name = n, .value = .{ .builtin = &stub(n) } };
    break :blk out;
};

/// The builtin `name` that fails when called: each stub of `names` is one (a test makes one while `names` is empty).
pub fn stub(comptime name: []const u8) eval.value.Builtin {
    return .{ .name = name, .call = struct {
        fn call(ev: *Eval, _: ?Value, _: Args) Error!Value {
            return ev.fail("`{}()` is not implemented by the build engine yet (docs/prelude-stubs.md)", &.{.{ .s = name }});
        }
    }.call };
}
