//! `transition()`, the global of a `.bzl` file that makes a transition object (engine/attrs's transition.zig), as Buck2 has it at the
//! commit engine/config's config.zig names (`register_transition_function` in app/buck2_transition/src/transition/starlark.rs), with
//! Buck2's texts.
//!
//! `transition(*, impl, refs, attrs=None, split=False)`. Once its arguments are bound and of their types (`refs` a dict of `str` to
//! `str`, `attrs` a list or a tuple of `str`, `split` a `bool`), it checks, in Buck2's order:
//!
//! 1. each value of `refs`, a label read in the cell of the `.bzl` file (as `attrs.dep`'s default is);
//! 2. that it runs while a `.bzl` file is evaluated: ``` `transition` can only be declared in .bzl files ```;
//! 3. that `attrs` names no attribute twice: `Non-unique list of attrs`;
//! 4. the signature of `impl` (Buck2's `validate_transition_impl`), under the context ``` `impl` function signature is incorrect ```:
//!    a function written in Starlark (whose parameters can all be named: the dialect refuses `/`) must take `platform` and `refs`
//!    by name, and `attrs` when `attrs` is given, and need no other argument; the annotation of each of those parameters must admit a `PlatformInfo` (`platform`) or a struct (`refs`, `attrs`),
//!    and its return annotation a `PlatformInfo`, or, for a split transition, a dict of `str` to `PlatformInfo`. starlark-rust
//!    compares the types; this module tries each annotation on a value of the type (a `PlatformInfo` the host makes, `Natives.platform`,
//!    an empty struct, a dict of one key), which admits what the comparison admits for the types the annotations can name. A builtin
//!    is taken as it is. The cause, after the context and `: `, is the engine's own words.
//!
//! A transition no global names is refused once the package is evaluated (package.zig), and where it is used (attrs's transition.zig).

const std = @import("std");
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Transition = attrs.transition.Transition;
const package = @import("package.zig");
const spec = @import("spec.zig");

const context = "`impl` function signature is incorrect";

/// `transition(...)`, bound to the evaluation of the package (its receiver).
pub fn transitionFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const host = package.Host.of(self);
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, "transition", args, &.{
        .{ .name = "impl", .required = true, .named_only = true },
        .{ .name = "refs", .required = true, .named_only = true },
        .{ .name = "attrs", .named_only = true },
        .{ .name = "split", .named_only = true },
    }, &out);
    const impl = out[0].?;
    if (!spec.callable(impl)) return spec.paramType(ev, "impl", "typing.Callable", impl);
    const refs = out[1].?;
    if (!stringDict(refs)) return spec.paramType(ev, "refs", "dict[str, str]", refs);
    var names: ?[]const []const u8 = null;
    if (out[2]) |a| if (a != .none) {
        names = try strings(ev, a) orelse return spec.paramType(ev, "attrs", "list[str] | tuple[str, ...]", a);
    };
    const split = if (out[3]) |s| (if (s == .bool) s.bool else return spec.paramType(ev, "split", "bool", s)) else false;

    var where: attrs.Labels = .{ .resolver = host.resolver, .cell = ev.module.at.cell };
    var ctx: attrs.coerce.Ctx = .{ .ev = ev, .arena = ev.arena, .labels = &where };
    const made = try ev.arena.alloc(attrs.transition.Ref, refs.dict.map.count());
    for (refs.dict.map.keys(), refs.dict.map.values(), made) |k, v, *r| {
        const l = attrs.deps.parse(&ctx, v.string) catch |e| return attrs.raise(&ctx, e);
        r.* = .{ .name = k.value.string, .label = l.label };
    }
    if (host.context(ev) != .bzl) return ev.fail("`transition` can only be declared in .bzl files", &.{});
    if (names) |ns| for (ns, 0..) |n, i| for (ns[0..i]) |m| {
        if (std.mem.eql(u8, n, m)) return ev.fail("Non-unique list of attrs", &.{});
    };
    try validate(ev, host, impl, names != null, split);
    const t = try ev.arena.create(Transition);
    t.* = .{
        .path = try ev.arena.dupe(u8, ev.session.stack.items[ev.session.stack.items.len - 1]),
        .impl = impl,
        .refs = made,
        .attrs = names,
        .split = split,
        .module = package.running(ev),
        .session = ev.session,
    };
    try host.transitions.append(host.a, t);
    return t.toValue();
}

/// Whether `v` is a dict of `str` to `str`.
fn stringDict(v: Value) bool {
    if (v != .dict) return false;
    for (v.dict.map.keys(), v.dict.map.values()) |k, x| if (k.value != .string or x != .string) return false;
    return true;
}

/// The strings of the list or tuple `v`, or null when it is not one of strings.
fn strings(ev: *Eval, v: Value) Error!?[]const []const u8 {
    const items: []const Value = switch (v) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => return null,
    };
    const out = try ev.arena.alloc([]const u8, items.len);
    for (items, out) |x, *o| o.* = if (x == .string) x.string else return null;
    return out;
}

/// Buck2's `validate_transition_impl` (the module comment, 4).
fn validate(ev: *Eval, host: *package.Host, impl: Value, with_attrs: bool, split: bool) Error!void {
    if (impl != .function) return;
    const f = impl.function;
    const code = f.code;
    const platform = if (host.natives.platform) |p| try p(ev) else null;
    const empty = try ev.arena.create(eval.value.Struct);
    empty.* = .{ .names = &.{}, .values = &.{} };
    const given = [_]struct { name: []const u8, sample: ?Value }{
        .{ .name = "platform", .sample = platform },
        .{ .name = "refs", .sample = .{ .structure = empty } },
        .{ .name = "attrs", .sample = .{ .structure = empty } },
    };
    const bound = try ev.arena.alloc(bool, code.named.len);
    @memset(bound, false);
    for (given[0 .. @as(usize, 2) + @intFromBool(with_attrs)]) |g| {
        const i = for (code.named, 0..) |p, i| {
            if (!isStar(code, i) and std.mem.eql(u8, p.name.text, g.name)) break i;
        } else (code.kwargs orelse return ev.fail(context ++ ": the function takes no parameter `{}`", &.{.{ .s = g.name }}));
        bound[i] = true;
        const ty = f.param_types[i] orelse continue;
        const sample = g.sample orelse continue;
        if (!ty.matches(sample)) return ev.fail(context ++ ": the parameter `{}` is annotated `{}`, which does not admit the value it is given, of type `{}`", &.{ .{ .s = g.name }, .{ .s = try typeText(ev, ty) }, .{ .t = sample } });
    }
    for (code.named, f.defaults, bound, 0..) |p, d, b, i| {
        if (!b and d == null and !isStar(code, i)) return ev.fail(context ++ ": the parameter `{}` is given no argument", &.{.{ .s = p.name.text }});
    }
    const ret = f.return_type orelse return;
    const result = platform orelse return;
    var want = result;
    if (split) {
        const d = try ev.arena.create(eval.value.Dict);
        d.* = .{};
        try d.put(ev, .{ .string = "split" }, result);
        want = .{ .dict = d };
    }
    if (!ret.matches(want)) return ev.fail(context ++ ": the return annotation is `{}`, and the function must return {}", &.{ .{ .s = try typeText(ev, ret) }, .{ .s = if (split) "a dict of `str` to `PlatformInfo`" else "a `PlatformInfo`" } });
}

/// Whether the named parameter `i` is `*args` or `**kwargs`.
fn isStar(code: *const eval.interp.Code, i: usize) bool {
    return (if (code.args) |x| x == i else false) or (if (code.kwargs) |x| x == i else false);
}

fn typeText(ev: *Eval, t: *const eval.types.Type) Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(ev.arena);
    t.format(&out.writer) catch return ev.oom();
    return out.written();
}
