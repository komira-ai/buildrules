//! `dynattrs`, the attribute types of `dynamic_actions` (Buck2's app/buck2_dynamic_actions/src/attrs.rs and attrs_starlark.rs, at the
//! commit engine/analysis/analysis.zig names), and the values a call of a `DynamicActionCallable` coerces its arguments to.
//!
//! | constructor | the argument it takes | what the implementation is given |
//! |---|---|---|
//! | `dynattrs.output()` | an `OutputArtifact` of an output of the analysis that runs | the `OutputArtifact` of the output, which the step's actions must bind |
//! | `dynattrs.artifact_value()` | an `Artifact`, a source or a bound output | its `ArtifactValue`: the content of the file (values.zig) |
//! | `dynattrs.dynamic_value()` | a `DynamicValue` (what `dynamic_output_new` gives) | its `ResolvedDynamicValue`: the providers that step returned |
//! | `dynattrs.value(ty)` | a value of the type `ty` | the value |
//! | `dynattrs.list(t)` | a list of `t`s | a list of what each is given |
//! | `dynattrs.tuple(t, ...)` | a tuple, one element of each `t` | a tuple |
//! | `dynattrs.dict(k, t)` | a dict of keys of the type `k` and values of `t` | a dict |
//! | `dynattrs.option(t)` | None or a `t` | None or what the `t` is given |
//!
//! Each is a `DynamicAttrType`, written as it was made (`dynattrs.list(dynattrs.value(str))`). The refusals of an argument, in Buck2's
//! words: ``Expecting a value of type `<ty>`, got: <repr>``, ``Expecting a key of type `<k>`, got: <repr>``, ``Expecting a tuple of
//! length <n>, got: <m>``, and, for a value of another kind, ``Expected value of type `<kind>`, got value of type `<type>` ``; an output
//! is checked as the output of an action is (engine/analysis/artifact.zig, `outputCheck`) and an artifact as the input of one (`input`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const values = @import("values.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Type = eval.types.Type;
const Artifact = analysis.Artifact;

/// A `DynamicAttrType`.
pub const AttrType = union(enum) {
    output,
    artifact_value,
    dynamic_value,
    value: *const Type,
    list: *const AttrType,
    tuple: []const *const AttrType,
    option: *const AttrType,
    dict: struct { key: *const Type, value: *const AttrType },

    pub fn toValue(t: *const AttrType) Value {
        return .{ .host = .{ .kind = &kind, .ptr = t } };
    }

    /// The attribute type `v` is, or null.
    pub fn fromValue(v: Value) ?*const AttrType {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// Buck2's display: the call that made it.
    pub fn format(t: AttrType, w: *Writer) Writer.Error!void {
        switch (t) {
            .output => try w.writeAll("dynattrs.output()"),
            .artifact_value => try w.writeAll("dynattrs.artifact_value()"),
            .dynamic_value => try w.writeAll("dynattrs.dynamic_value()"),
            .value => |ty| try w.print("dynattrs.value({f})", .{ty.*}),
            .list => |x| try w.print("dynattrs.list({f})", .{x.*}),
            .tuple => |xs| {
                try w.writeAll("dynattrs.tuple(");
                for (xs, 0..) |x, i| try w.print("{s}{f}", .{ if (i == 0) "" else ", ", x.* });
                try w.writeAll(")");
            },
            .option => |x| try w.print("dynattrs.option({f})", .{x.*}),
            .dict => |d| try w.print("dynattrs.dict({f}, {f})", .{ d.key.*, d.value.* }),
        }
    }
};

pub const kind: eval.value.HostKind = .{ .name = "DynamicAttrType", .repr = writeType };

fn writeType(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const t: *const AttrType = @ptrCast(@alignCast(ptr));
    return t.format(w);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// dynattrs.

const b_output: eval.value.Builtin = .{ .name = "output", .call = output };
const b_artifact_value: eval.value.Builtin = .{ .name = "artifact_value", .call = artifactValue };
const b_dynamic_value: eval.value.Builtin = .{ .name = "dynamic_value", .call = dynamicValue };
const b_value: eval.value.Builtin = .{ .name = "value", .call = valueOf };
const b_list: eval.value.Builtin = .{ .name = "list", .call = list };
const b_dict: eval.value.Builtin = .{ .name = "dict", .call = dict };
const b_tuple: eval.value.Builtin = .{ .name = "tuple", .call = tuple };
const b_option: eval.value.Builtin = .{ .name = "option", .call = option };

/// The `dynattrs` namespace, its members in the order Buck2 registers them.
pub var namespace: eval.value.Struct = .{
    .names = &.{ "output", "artifact_value", "dynamic_value", "value", "list", "dict", "tuple", "option" },
    .values = &.{
        .{ .builtin = &b_output },
        .{ .builtin = &b_artifact_value },
        .{ .builtin = &b_dynamic_value },
        .{ .builtin = &b_value },
        .{ .builtin = &b_list },
        .{ .builtin = &b_dict },
        .{ .builtin = &b_tuple },
        .{ .builtin = &b_option },
    },
    .kind = .namespace,
};

fn make(ev: *Eval, t: AttrType) Error!Value {
    const x = try ev.arena.create(AttrType);
    x.* = t;
    return x.toValue();
}

fn output(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "output", 0, 0);
    return make(ev, .output);
}

fn artifactValue(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "artifact_value", 0, 0);
    return make(ev, .artifact_value);
}

fn dynamicValue(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "dynamic_value", 0, 0);
    return make(ev, .dynamic_value);
}

/// The positional arguments `names` of the builtin `func`, each required.
fn positional(ev: *Eval, func: []const u8, args: Args, comptime names: []const []const u8) Error![names.len]Value {
    var params: [names.len]eval.args.Param = undefined;
    inline for (names, &params) |n, *p| p.* = .{ .name = n, .required = true, .positional_only = true };
    var given: [names.len]?Value = undefined;
    try eval.args.bind(ev, func, args, &params, &given);
    var out: [names.len]Value = undefined;
    for (given, &out) |g, *o| o.* = g.?;
    return out;
}

/// The attribute type the argument `v` of the parameter `param` of `func` is, or the refusal of another value.
fn attrType(ev: *Eval, func: []const u8, param: []const u8, v: Value) Error!*const AttrType {
    return AttrType.fromValue(v) orelse eval.args.wrongType(ev, func, param, v, "DynamicAttrType");
}

fn valueOf(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const given = try positional(ev, "value", args, &.{"ty"});
    return make(ev, .{ .value = try eval.types.fromValue(ev, given[0]) });
}

fn list(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const given = try positional(ev, "list", args, &.{"ty"});
    return make(ev, .{ .list = try attrType(ev, "list", "ty", given[0]) });
}

fn dict(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const given = try positional(ev, "dict", args, &.{ "key", "value" });
    const key = try eval.types.fromValue(ev, given[0]);
    return make(ev, .{ .dict = .{ .key = key, .value = try attrType(ev, "dict", "value", given[1]) } });
}

fn tuple(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.noNamed(ev, "tuple");
    const items = try ev.arena.alloc(*const AttrType, args.positional.len);
    for (args.positional, items) |v, *t| t.* = try attrType(ev, "tuple", "args", v);
    return make(ev, .{ .tuple = items });
}

fn option(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const given = try positional(ev, "option", args, &.{"ty"});
    return make(ev, .{ .option = try attrType(ev, "option", "ty", given[0]) });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The values.

/// What an argument of a `DynamicActionCallable` is coerced to (Buck2's `DynamicAttrValue`).
/// Refuses `x` as an output a step binds: what `bindOutput` refuses (`outputCheck`), and a projection of an output, which a step
/// cannot bind apart from the output it is below (the step's analysis declares whole outputs again).
pub fn wholeOutput(ev: *Eval, x: *const analysis.Artifact) Error!void {
    try analysis.artifact.outputCheck(ev, x);
    if (x.projected.len != 0) return ev.fail("a dynamic step's output must be a whole output, not the projection `{}` of one", &.{.{ .v = x.toValue() }});
}

pub const AttrValue = union(enum) {
    /// The declared output of the analysis that runs.
    output: *const Artifact,
    /// The artifact whose content the step reads.
    artifact_value: *const Artifact,
    /// The step whose providers the step reads.
    dynamic_value: *values.Pending,
    value: Value,
    list: []const AttrValue,
    tuple: []const AttrValue,
    dict: []const Entry,
    option: ?*const AttrValue,

    pub const Entry = struct { key: Value, value: AttrValue };
};

/// Buck2's refusal of a value that is not of the kind `want`.
fn expected(ev: *Eval, want: []const u8, v: Value) Error {
    return ev.fail("Expected value of type `{}`, got value of type `{}`", &.{ .{ .s = want }, .{ .t = v } });
}

/// The value of the attribute type `t` that `v` is (Buck2's `DynamicAttrType::coerce`; see the file comment for the refusals).
pub fn coerce(ev: *Eval, t: *const AttrType, v: Value) Error!AttrValue {
    switch (t.*) {
        .output => {
            const o = analysis.OutputArtifact.fromValue(v) orelse return expected(ev, "OutputArtifact", v);
            try wholeOutput(ev, o.artifact);
            return .{ .output = o.artifact };
        },
        .artifact_value => {
            if (analysis.Artifact.fromValue(v) == null) return expected(ev, "Artifact", v);
            return .{ .artifact_value = (try analysis.artifact.input(ev, v)).? };
        },
        .dynamic_value => {
            const d = values.DynamicValue.fromValue(v) orelse return expected(ev, "DynamicValue", v);
            return .{ .dynamic_value = d.pending };
        },
        .value => |ty| {
            if (!ty.matches(v)) return ev.fail("Expecting a value of type `{}`, got: {}", &.{ .{ .s = try typeText(ev, ty) }, .{ .v = v } });
            return .{ .value = v };
        },
        .list => |x| {
            if (v != .list) return expected(ev, "list", v);
            const items = v.list.items.items;
            const out = try ev.arena.alloc(AttrValue, items.len);
            for (items, out) |item, *o| o.* = try coerce(ev, x, item);
            return .{ .list = out };
        },
        .dict => |d| {
            if (v != .dict) return expected(ev, "dict", v);
            const map = v.dict.map;
            const out = try ev.arena.alloc(AttrValue.Entry, map.count());
            for (map.keys(), map.values(), out) |k, x, *o| {
                if (!d.key.matches(k.value)) return ev.fail("Expecting a key of type `{}`, got: {}", &.{ .{ .s = try typeText(ev, d.key) }, .{ .v = k.value } });
                o.* = .{ .key = k.value, .value = try coerce(ev, d.value, x) };
            }
            return .{ .dict = out };
        },
        .tuple => |xs| {
            if (v != .tuple) return expected(ev, "tuple", v);
            if (v.tuple.len != xs.len) return ev.fail("Expecting a tuple of length {}, got: {}", &.{ .{ .u = xs.len }, .{ .u = v.tuple.len } });
            const out = try ev.arena.alloc(AttrValue, xs.len);
            for (v.tuple, xs, out) |item, x, *o| o.* = try coerce(ev, x, item);
            return .{ .tuple = out };
        },
        .option => |x| {
            if (v == .none) return .{ .option = null };
            const one = try ev.arena.create(AttrValue);
            one.* = try coerce(ev, x, v);
            return .{ .option = one };
        },
    }
}

fn typeText(ev: *Eval, t: *const Type) Error![]const u8 {
    var out: Writer.Allocating = .init(ev.arena);
    t.format(&out.writer) catch return ev.oom();
    return out.written();
}

/// Calls `f(ctx, x)` for each value in `xs`, at any depth, the outer one before those it holds (Buck2's `for_each_node`).
pub fn walk(xs: []const AttrValue, ctx: anytype, comptime f: fn (@TypeOf(ctx), AttrValue) Error!void) Error!void {
    for (xs) |x| {
        try f(ctx, x);
        switch (x) {
            .output, .artifact_value, .dynamic_value, .value => {},
            .list, .tuple => |ys| try walk(ys, ctx, f),
            .dict => |es| for (es) |e| try walk(&.{e.value}, ctx, f),
            .option => |o| if (o) |y| try walk(&.{y.*}, ctx, f),
        }
    }
}
