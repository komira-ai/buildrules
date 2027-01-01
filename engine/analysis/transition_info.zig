//! `TransitionInfo`, the builtin provider a target gives to define a transition (Buck2's app/buck2_transition/src/transition/provider.rs,
//! at the commit analysis.zig names). A target that gives one (`prelude//transitions:utils.bzl`'s `modify_constraints_transition`) is a
//! transition: a rule's `incoming_transition`, an `attrs.transition_dep(cfg = "<label>")` and the pair `(dep, "<label>")` of an
//! `attrs.transition_dep()` name it, and engine/config applies what its `impl` returns (engine/analyze's transitions.zig reads it).
//!
//! | provider | parameters (default) | fields, in order |
//! |---|---|---|
//! | `TransitionInfo` | `impl: typing.Callable["*, platform: PlatformInfo, attrs: struct(..) = ...", PlatformInfo]`, `attrs: None \| list[str] \| tuple[str, ...] = None` | the same |
//!
//! Both parameters are named only. `impl` is called with `platform`, and with `attrs` when `attrs` names the attributes of the target it
//! transitions that it reads; it is given no `refs` and it returns one `PlatformInfo` (no split). A value that is not callable is refused
//! with the type's text, ``Type of parameter `impl` doesn't match, expected `typing.Callable[...]`, actual `int (repr: 1)` ``.
//!
//! A callable is checked as starlark-rust checks that its type can be the expected one (`StarlarkCallableChecked`, whose check asks
//! only whether the two types intersect): a function written in Starlark is refused when its return annotation does not admit a
//! `PlatformInfo`, or the annotation of its parameter `platform` (or `attrs`) does not admit a `PlatformInfo` (a struct); its other
//! parameters are not read, so `def _impl(takes, three, args)` is taken, as Buck2 takes it (test_constructor_validation.rs). The
//! annotations are tried on a `PlatformInfo` of no constraint and an empty struct. The refusal:
//!
//!     Error unpacking value for parameter `impl` of type `<type>
//!
//!     Caused by:
//!         Callable of type `function` does not match the expected signature `<type>`
//!
//! in starlark-rust's words (its context leaves the first backtick open); starlark-rust writes the function's own type where the engine
//! writes `function`, as engine/tset's refusals of a projection do. A builtin and a lambda are taken as they are.

const std = @import("std");
const eval = @import("starlark_eval");
const builtin = @import("builtin.zig");
const typing = @import("typing.zig");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Spec = builtin.Spec;
const t = typing;

pub const providers = [_]*const Spec{&transition_info};

pub const transition_info: Spec = .{
    .name = "TransitionInfo",
    .params = &.{
        .{ .name = "impl", .ty = &t.transition_impl, .default = .required },
        .{ .name = "attrs", .ty = &t.noneOrListOrTuple(&t.str) },
    },
    .fields = &.{ "impl", "attrs" },
    .make = makeTransitionInfo,
};

/// The text of the type of `impl`.
const impl_type = t.transition_impl.custom.name;

/// The fields are the arguments, once `impl`'s signature is checked (the file comment).
fn makeTransitionInfo(ev: *Eval, args: []const Value) Error![]const Value {
    if (!try fits(ev, args[0])) return ev.fail("Error unpacking value for parameter `impl` of type `{}\n\nCaused by:\n    Callable of type `function` does not match the expected signature `{}`", &.{ .{ .s = impl_type }, .{ .s = impl_type } });
    return args;
}

/// Whether the callable `impl` can be a transition's function (the file comment).
fn fits(ev: *Eval, impl: Value) Error!bool {
    if (impl != .function) return true;
    const f = impl.function;
    const platform = try platformSample(ev);
    const empty = try ev.arena.create(eval.value.Struct);
    empty.* = .{ .names = &.{}, .values = &.{} };
    const given = [_]struct { name: []const u8, sample: Value }{
        .{ .name = "platform", .sample = platform },
        .{ .name = "attrs", .sample = .{ .structure = empty } },
    };
    for (given) |g| {
        for (f.code.named, 0..) |p, i| {
            if (isStar(f.code, i) or !std.mem.eql(u8, p.name.text, g.name)) continue;
            if (f.param_types[i]) |x| if (!x.matches(g.sample)) return false;
        }
    }
    const ret = f.return_type orelse return true;
    return ret.matches(platform);
}

/// Whether the named parameter `i` is `*args` or `**kwargs`.
fn isStar(code: *const eval.interp.Code, i: usize) bool {
    return (if (code.args) |x| x == i else false) or (if (code.kwargs) |x| x == i else false);
}

/// The builtin providers a sample is made of, looked up when the file is compiled.
const configuration_info = builtin.named("ConfigurationInfo");
const platform_info = builtin.named("PlatformInfo");

/// A `PlatformInfo` of no constraint, as this module makes one.
fn platformSample(ev: *Eval) Error!Value {
    var dicts: [3]Value = undefined;
    for (&dicts) |*d| d.* = .{ .dict = try eval.ops.newDict(ev) };
    const configuration = try builtin.instance(ev, configuration_info, try ev.arena.dupe(Value, &dicts));
    return builtin.instance(ev, platform_info, try ev.arena.dupe(Value, &.{ .{ .string = "<sample>" }, configuration }));
}
