//! The values `select()`, `select_fail()` and `select_incompatible()` make: host values of the interpreter (starlark_eval's `value.Host`),
//! as Buck2's `StarlarkSelector`, `StarlarkSelectFail` and `StarlarkSelectIncompatible` (app/buck2_interpreter_for_build/src/interpreter/
//! selector.rs and app/buck2_interpreter/src/types/select_fail.rs and select_incompatible.rs, at the commit select.zig names).
//!
//! A `Selector` is a `select(d)` (`primary`: the dict itself, not a copy of it, as Buck2 keeps it) or a sum (`sum`: two values, one of
//! them a selector, at least one). Its type is `Select`; it is true, equal only to itself and not hashable. Its `repr` (and `str`) is
//! Buck2's display: `select(` the dict's `repr` `)`, and a sum `<left> + <right>`, each side by its `repr`. `+` with any value on either
//! side makes a sum (starlark-rust asks the left value's `add`, then the right value's `radd`, and a selector has both), and a list's `+=`
//! with a selector on the right is that sum, the list left as it is. Freezing a selector freezes its dict, or both sides of a sum, each sum
//! once (a sum can hold the same selector on both sides).
//!
//! A sum records how many sums it nests (`Sum.depth`): one more than the deeper of its sides. A sum cannot hold itself, so this bounds
//! every walk through sums; `+` refuses a sum nested more than `max_sum_depth` deep (the evaluator's own bound on nesting,
//! `max_nesting`), with `too_deep`. Buck2 has no such bound of its own; its walks are bounded by its native stack.
//!
//! A `select_fail(msg)` (type `SelectFail`) and a `select_incompatible(msg)` (type `SelectIncompatible`) hold their message, and their
//! `repr` is the message as a Starlark string's.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

pub const Selector = union(enum) {
    /// `select(d)`: the dict, every key a string when `select` made it (the dict can change after).
    primary: *eval.value.Dict,
    /// `left + right`.
    sum: Sum,

    pub const Sum = struct {
        left: Value,
        right: Value,
        /// How many sums this one nests, itself counted: one more than the deeper of its sides.
        depth: u32,
        /// Set when the sum is frozen, so a sum met again is not walked again.
        frozen: bool = false,
    };

    /// The selector as a value of the interpreter.
    pub fn toValue(s: *const Selector) Value {
        return .{ .host = .{ .kind = &selector_kind, .ptr = s } };
    }

    /// The selector `v` is, if it is one.
    pub fn fromValue(v: Value) ?*const Selector {
        if (v != .host or v.host.kind != &selector_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// A new selector, made in the evaluation's arena, as a value.
    pub fn new(ev: *Eval, s: Selector) Error!Value {
        const p = try ev.arena.create(Selector);
        p.* = s;
        return p.toValue();
    }

    /// The sum `left + right` as a value, refused with `too_deep` when it would nest more than `max_sum_depth` sums.
    pub fn sumOf(ev: *Eval, left: Value, right: Value) Error!Value {
        const depth = 1 + @max(sumDepth(left), sumDepth(right));
        if (depth > max_sum_depth) return ev.fail(too_deep, &.{});
        return new(ev, .{ .sum = .{ .left = left, .right = right, .depth = depth } });
    }

    /// How many sums `v` nests: its `depth` when it is a sum, else none.
    fn sumDepth(v: Value) u32 {
        const s = fromValue(v) orelse return 0;
        return switch (s.*) {
            .primary => 0,
            .sum => |x| x.depth,
        };
    }
};

/// The most sums one value may nest.
pub const max_sum_depth = eval.value.max_nesting;

/// The refusal of a sum nested more than `max_sum_depth` deep.
pub const too_deep = std.fmt.comptimePrint("select(): more than {d} additions nested in one value", .{max_sum_depth});

/// The type of a selector as a value of the interpreter: `type(select({}))` is `Select`, Buck2's name for it.
pub const selector_kind: eval.value.HostKind = .{ .name = "Select", .repr = writeSelector, .add = add, .freeze = freezeSelector };

fn writeSelector(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const s: *const Selector = @ptrCast(@alignCast(ptr));
    switch (s.*) {
        .primary => |d| {
            try w.writeAll("select(");
            try eval.value.writeRepr(w, .{ .dict = d }, depth + 1);
            try w.writeByte(')');
        },
        // The sides of a sum are written at the sum's depth: the sums a value nests are bounded (`max_sum_depth`), so a long sum is
        // written whole, as Buck2 writes it.
        .sum => |x| {
            try eval.value.writeRepr(w, x.left, depth);
            try w.writeAll(" + ");
            try eval.value.writeRepr(w, x.right, depth);
        },
    }
}

/// `lhs + rhs`, one of them a selector: their sum, whichever side the selector is on (Buck2's `add` and `radd` make the same sum).
fn add(ev: *Eval, lhs: Value, rhs: Value) Error!?Value {
    return try Selector.sumOf(ev, lhs, rhs);
}

fn freezeSelector(ptr: *const anyopaque) void {
    // A selector is made in the evaluation's arena (`Selector.new`) and only its `frozen` flag changes after.
    const s: *Selector = @ptrCast(@alignCast(@constCast(ptr)));
    switch (s.*) {
        .primary => |d| eval.value.freeze(.{ .dict = d }),
        .sum => |*x| {
            if (x.frozen) return;
            x.frozen = true;
            eval.value.freeze(x.left);
            eval.value.freeze(x.right);
        },
    }
}

/// The message of a `select_fail(...)` or a `select_incompatible(...)`.
pub const Message = struct { text: []const u8 };

/// `type(select_fail("m"))` is `SelectFail`; `type(select_incompatible("m"))` is `SelectIncompatible`.
pub const fail_kind: eval.value.HostKind = .{ .name = "SelectFail", .repr = writeMessage };
pub const incompatible_kind: eval.value.HostKind = .{ .name = "SelectIncompatible", .repr = writeMessage };

fn writeMessage(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const m: *const Message = @ptrCast(@alignCast(ptr));
    try eval.value.writeQuoted(w, m.text);
}

/// A new `select_fail(text)` (`kind` is `fail_kind`) or `select_incompatible(text)` (`incompatible_kind`) as a value.
pub fn message(ev: *Eval, kind: *const eval.value.HostKind, text: []const u8) Error!Value {
    const m = try ev.arena.create(Message);
    m.* = .{ .text = text };
    return .{ .host = .{ .kind = kind, .ptr = m } };
}

/// The message `v` holds when it is a value of `kind` (`fail_kind` or `incompatible_kind`), else null.
pub fn messageOf(v: Value, kind: *const eval.value.HostKind) ?[]const u8 {
    if (v != .host or v.host.kind != kind) return null;
    const m: *const Message = @ptrCast(@alignCast(v.host.ptr));
    return m.text;
}

/// Whether `v` is a `select_fail(...)` or a `select_incompatible(...)`, which `select_map` and `select_test` pass over, bare or as a value of a `select(d)`.
pub fn isFailOrIncompatible(v: Value) bool {
    return messageOf(v, &fail_kind) != null or messageOf(v, &incompatible_kind) != null;
}
