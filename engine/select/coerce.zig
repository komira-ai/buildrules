//! The coercion of a `select()` to an attribute's type (Buck2's `CoercedAttr::coerce` for a `StarlarkSelector`, in
//! app/buck2_interpreter_for_build/src/attrs/coerce/coerced_attr.rs at the commit select.zig names), with Buck2's texts. It is the
//! `selector` (`attrs.coerce.Selector`) of a coercion: engine/attrs's `coerce` asks it first about every value it meets, so a select is
//! read as the value of an attribute, and inside a list, a tuple or the value of a dict, at any depth; not inside an `attrs.any`.
//!
//! - An attribute that is not configurable (`Ctx.configurable`) refuses a selector: `select() cannot be used in non-configurable
//!   attribute`.
//! - `select(d)`: each key of `d` in its order, which must be a string (``select() condition was not a string, got `<repr>`.``; `select`
//!   refuses one, but the dict can change after), then its value: `None` when the coercion was given a default (the attribute's own,
//!   when the select is a target's value for it, or the select it is a branch of was given one) is that default; any other value is
//!   coerced to the attribute's type, with the same default, its refusal as it is (Buck2 names the value, `Error coercing <repr>`, and
//!   not the key); a `select_fail(msg)` or a `select_incompatible(msg)` that the type refuses is that message (`NodeValue.select_fail`,
//!   `.select_incompatible`). The key `DEFAULT` is the default branch; any other key is the label of a configuration setting, parsed
//!   where the value is read (engine/attrs's deps.zig: `:linux` in a build file is a target of its package; a sub-target is kept) after
//!   its value. Two keys that name the same label are refused, ``duplicate key `<label>` in `select()` ``: the first key with a later
//!   duplicate, for 32 keys or fewer, else the first key that repeats an earlier one, as Buck2 looks for them.
//! - A sum (`a + b`, either side a selector): refused unless the type takes an addition (`any`, `arg`, `dict`, `list`, `string`; an
//!   `option` whose inner type does; a `one_of` one of whose alternatives does), ``addition not supported for this attribute type
//!   `<type>`, got `<repr of a> + <repr of b>`.``; else `a`, then `b`, coerced with no default, the values of each side that is itself a
//!   sum spliced in, into one `concat` (no item of which is a `concat`). Whether the items fit together (a list and a dict) is read
//!   when the value is configured (engine/config).
//!
//! A selector nested in itself (a dict holding a select of itself) is coerced only as deep as the evaluator's calls may nest: past it,
//! `Starlark call stack overflow`. Each `select(d)` entered counts as one call; a sum does not, as the sums a value nests are bounded
//! when `+` makes them (value.zig).

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const Value = eval.value.Value;
const Ctx = attrs.coerce.Ctx;
const Error = attrs.coerce.Error;
const AttrType = attrs.AttrType;
const NodeValue = attrs.NodeValue;
const Select = attrs.node_value.Select;
const value = @import("value.zig");
const Selector = value.Selector;
const functions = @import("functions.zig");

/// The selector of a coercion that reads `select()` (`attrs.coerce.Ctx.selector`, `attrs.Env.selector`).
pub const selector: attrs.coerce.Selector = .{ .coerce = coerceSelector };

fn coerceSelector(ctx: *Ctx, ty: *const AttrType, v: Value, default: ?NodeValue) Error!?NodeValue {
    const s = Selector.fromValue(v) orelse return null;
    if (!ctx.configurable) return ctx.fail("select() cannot be used in non-configurable attribute", &.{});
    return switch (s.*) {
        .primary => |d| {
            try functions.enter(ctx.ev);
            defer ctx.ev.depth -= 1;
            return try primary(ctx, ty, d, default);
        },
        .sum => |x| try sum(ctx, ty, x),
    };
}

fn primary(ctx: *Ctx, ty: *const AttrType, d: *const eval.value.Dict, default: ?NodeValue) Error!NodeValue {
    var branches: std.ArrayList(Select.Branch) = .empty;
    var otherwise: ?*const NodeValue = null;
    for (d.map.keys(), d.map.values()) |k, x| {
        if (k.value != .string) return ctx.fail("select() condition was not a string, got `{}`.", &.{.{ .v = k.value }});
        const key = k.value.string;
        const got = try branch(ctx, ty, x, default);
        if (std.mem.eql(u8, key, "DEFAULT")) {
            const held = try ctx.arena.create(NodeValue);
            held.* = got;
            otherwise = held;
        } else {
            const label = try attrs.deps.parse(ctx, key);
            try branches.append(ctx.arena, .{ .condition = label.text, .value = got });
        }
    }
    if (duplicate(branches.items)) |key| return ctx.fail("duplicate key `{}` in `select()`", &.{.{ .s = key }});
    const out = try ctx.arena.create(Select);
    out.* = .{ .branches = branches.items, .default = otherwise };
    return .{ .select = out };
}

/// The value of one branch (the file comment says how).
fn branch(ctx: *Ctx, ty: *const AttrType, x: Value, default: ?NodeValue) Error!NodeValue {
    if (default) |dv| if (x == .none) return dv;
    return attrs.coerce.coerceWithDefault(ctx, ty, x, default) catch |e| {
        if (e != error.Coerce) return e;
        if (value.messageOf(x, &value.fail_kind)) |m| return .{ .select_fail = try ctx.arena.dupe(u8, m) };
        if (value.messageOf(x, &value.incompatible_kind)) |m| return .{ .select_incompatible = try ctx.arena.dupe(u8, m) };
        return e;
    };
}

/// The condition Buck2 names when two conditions are the same label: for 32 or fewer, the first that a later one repeats (Buck2 compares
/// each pair); for more, the first that repeats an earlier one (Buck2 keeps a set of those it has seen). null: no two are the same.
fn duplicate(branches: []const Select.Branch) ?[]const u8 {
    if (branches.len <= 32) {
        for (branches, 0..) |b, i| for (branches[i + 1 ..]) |c| {
            if (std.mem.eql(u8, b.condition, c.condition)) return b.condition;
        };
        return null;
    }
    for (branches, 0..) |b, j| for (branches[0..j]) |c| {
        if (std.mem.eql(u8, b.condition, c.condition)) return b.condition;
    };
    return null;
}

fn sum(ctx: *Ctx, ty: *const AttrType, x: Selector.Sum) Error!NodeValue {
    if (!supportsConcat(ty)) {
        var shown: Writer.Allocating = .init(ctx.arena);
        ty.format(&shown.writer) catch return error.OutOfMemory;
        const left = try eval.value.toRepr(ctx.ev, x.left);
        const right = try eval.value.toRepr(ctx.ev, x.right);
        return ctx.fail("addition not supported for this attribute type `{}`, got `{} + {}`.", &.{ .{ .s = shown.written() }, .{ .s = left }, .{ .s = right } });
    }
    var items: std.ArrayList(NodeValue) = .empty;
    for ([_]Value{ x.left, x.right }) |side| switch (try attrs.coerce.coerceWithDefault(ctx, ty, side, null)) {
        .concat => |xs| try items.appendSlice(ctx.arena, xs),
        else => |n| try items.append(ctx.arena, n),
    };
    return .{ .concat = items.items };
}

/// Whether a value of `ty` may be a sum (Buck2's `AttrType::supports_concat`).
pub fn supportsConcat(ty: *const AttrType) bool {
    return switch (ty.*) {
        .any, .arg, .dict, .list, .string => true,
        .option => |inner| supportsConcat(inner),
        .one_of => |alternatives| for (alternatives) |a| {
            if (supportsConcat(a)) break true;
        } else false,
        .bool, .int, .tuple, .enumeration, .dep, .transition_dep, .configured_dep, .source, .label, .query, .plugin_dep => false,
    };
}
