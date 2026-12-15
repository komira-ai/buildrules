//! `cmd_args`, Buck2's command line as a value (app/buck2_build_api/src/interpreter/rule_defs/cmd_args: typ.rs and options.rs, at the
//! commit analysis.zig names): the arguments, the hidden arguments, and the options of how they are written.
//!
//! `cmd_args(*args, hidden, delimiter, format, prepend, quote, ignore_artifacts, experimental_salt_hidden, absolute_prefix,
//! absolute_suffix, parent, relative_to, replace_regex)`: each positional argument a command-line argument (typing.zig, `isArg`) or a
//! list of such, at any depth, flattened; every other parameter named. A value that is neither is refused as Buck2 refuses it: a
//! positional argument by the type of `args` (``Type of parameter `args` doesn't match, expected `tuple[..., ...]`, actual `tuple
//! (repr: (1,))` ``), an element of a list with ``Expected `...`, but got `int (repr: 1)` ``. `format = "{}"` is no format; `quote`
//! is `"shell"` or refused (``Unknown quoting style `x` ``); `parent` and the parent of `relative_to = (origin, n)` fit in 32 bits
//! (``Integer value is too big to fit in u32: -1``). `replace_regex` other than empty is refused: the engine has no regular expressions yet.
//!
//! A `cmd_args` is written `cmd_args("a", "b", hidden=["h"], format="x{}y", quote="shell")`: its arguments, its hidden ones when it
//! has some, then each option set, in Buck2's order. Its type is `cmd_args`. It is equal only to itself and is not hashable, as in
//! Buck2. Its methods: `add(*args)`, which adds arguments as the constructor does and gives the same `cmd_args`; `relative_to(origin,
//! parent = 0)`; and `copy()`, a new `cmd_args` with the same arguments and options. A frozen one refuses `add` and `relative_to`
//! (``Error unpacking value for parameter `this` of type `cmd_args``, caused by ``Immutable``).
//!
//! Not here yet: the attributes `inputs` and `outputs`, which read the artifacts of the modules after this one.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const typing = @import("typing.zig");
const builtin = @import("builtin.zig");
const collection = @import("collection.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Param = eval.args.Param;

/// How a command line is written. Each is set by its parameter of `cmd_args`; null or zero: not set.
pub const Options = struct {
    relative_to: ?Value = null,
    relative_to_parent: u32 = 0,
    absolute_prefix: ?[]const u8 = null,
    absolute_suffix: ?[]const u8 = null,
    parent: u32 = 0,
    ignore_artifacts: bool = false,
    salt_hidden: bool = false,
    delimiter: ?[]const u8 = null,
    format: ?[]const u8 = null,
    prepend: ?[]const u8 = null,
    /// `quote = "shell"`.
    quote: bool = false,
};

/// A command line: its arguments and hidden arguments, each a command-line argument, and its options (null: none set).
pub const CmdArgs = struct {
    items: std.ArrayList(Value) = .empty,
    hidden: std.ArrayList(Value) = .empty,
    options: ?*Options = null,
    frozen: bool = false,

    pub fn toValue(c: *const CmdArgs) Value {
        return .{ .host = .{ .kind = &kind, .ptr = c } };
    }

    /// The command line `v`, a host value, is, or null.
    pub fn fromValue(v: Value) ?*CmdArgs {
        if (v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(@constCast(v.host.ptr)));
    }
};

pub const kind: eval.value.HostKind = .{
    .name = "cmd_args",
    .repr = writeCmdArgs,
    .freeze = freezeCmdArgs,
    .attr = cmdArgsAttr,
    .attr_names = cmdArgsAttrNames,
    .json = cmdArgsJson,
};

fn of(ptr: *const anyopaque) *CmdArgs {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

/// A new `cmd_args` holding what `v` is made of (Buck2's `StarlarkCmdArgs::try_from_value`): `v` itself when it is a command-line
/// argument, each of its elements when it is a list; else the refusal.
pub fn make(ev: *Eval, v: Value) Error!*CmdArgs {
    const c = try ev.arena.create(CmdArgs);
    c.* = .{};
    try add(ev, &c.items, v, 0);
    return c;
}

/// Adds `v` to `to`: a list's elements one by one, at any depth; a command-line argument as one; anything else refused.
fn add(ev: *Eval, to: *std.ArrayList(Value), v: Value, depth: usize) Error!void {
    if (depth == eval.value.max_nesting) return ev.fail("cmd_args: a list nested more than {} deep", &.{.{ .u = eval.value.max_nesting }});
    if (v == .list) {
        for (v.list.items.items) |x| try add(ev, to, x, depth + 1);
        return;
    }
    if (!typing.isArg(v)) return builtin.expected(ev, typing.arg_or_list_text, v);
    try to.append(ev.arena, v);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The constructor.

pub const constructor: eval.value.Builtin = .{ .name = "cmd_args", .call = construct };

const params = [_]Param{
    .{ .name = "hidden", .named_only = true },
    .{ .name = "delimiter", .named_only = true },
    .{ .name = "format", .named_only = true },
    .{ .name = "prepend", .named_only = true },
    .{ .name = "quote", .named_only = true },
    .{ .name = "ignore_artifacts", .named_only = true },
    .{ .name = "experimental_salt_hidden", .named_only = true },
    .{ .name = "absolute_prefix", .named_only = true },
    .{ .name = "absolute_suffix", .named_only = true },
    .{ .name = "parent", .named_only = true },
    .{ .name = "relative_to", .named_only = true },
    .{ .name = "replace_regex", .named_only = true },
};

/// The type of each of `params`, in their order.
const param_types = [params.len]*const eval.types.Type{
    &typing.arg_or_list,
    &typing.str,
    &typing.str,
    &typing.str,
    &typing.str,
    &typing.bool,
    &typing.bool,
    &typing.str,
    &typing.str,
    &typing.int,
    &typing.relative_to,
    &typing.replace_regex,
};

const args_type = "tuple[" ++ typing.arg_or_list_text ++ ", ...]";

fn construct(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [params.len]?Value = undefined;
    try eval.args.bind(ev, "cmd_args", .{ .positional = &.{}, .named = args.named }, &params, &out);
    for (args.positional) |v| {
        if (!typing.arg_or_list.matches(v)) return @import("rule").spec.paramType(ev, "args", args_type, .{ .tuple = args.positional });
    }
    for (params, param_types, out) |p, t, o| {
        if (o) |v| try builtin.checkParam(ev, p.name, t, v);
    }
    const c = try ev.arena.create(CmdArgs);
    c.* = .{};
    var o: Options = .{
        .delimiter = str(out[1]),
        .format = str(out[2]),
        .prepend = str(out[3]),
        .ignore_artifacts = flag(out[5]),
        .salt_hidden = flag(out[6]),
        .absolute_prefix = str(out[7]),
        .absolute_suffix = str(out[8]),
    };
    if (o.format) |f| if (std.mem.eql(u8, f, "{}")) {
        o.format = null;
    };
    if (out[4]) |q| {
        if (!std.mem.eql(u8, q.string, "shell")) return ev.fail("Unknown quoting style `{}`", &.{.{ .s = q.string }});
        o.quote = true;
    }
    if (out[9]) |p| o.parent = try toU32(ev, p);
    if (out[10]) |r| {
        if (r == .tuple) {
            o.relative_to = r.tuple[0];
            o.relative_to_parent = try toU32(ev, r.tuple[1]);
        } else o.relative_to = r;
    }
    if (anySet(o)) {
        c.options = try ev.arena.create(Options);
        c.options.?.* = o;
    }
    if (out[11]) |r| {
        if (r != .list or r.list.items.items.len != 0) return ev.fail("cmd_args: `replace_regex` is not supported yet: the engine has no regular expressions", &.{});
    }
    for (args.positional) |v| try add(ev, &c.items, v, 0);
    if (out[0]) |h| try add(ev, &c.hidden, h, 0);
    return c.toValue();
}

/// Whether an option of `o` is set: Buck2 makes the options only then.
fn anySet(o: Options) bool {
    return o.relative_to != null or o.absolute_prefix != null or o.absolute_suffix != null or o.parent != 0 or o.ignore_artifacts or
        o.salt_hidden or o.delimiter != null or o.format != null or o.prepend != null or o.quote;
}

fn str(v: ?Value) ?[]const u8 {
    return if (v) |x| x.string else null;
}

fn flag(v: ?Value) bool {
    return if (v) |x| x.bool else false;
}

/// `v`, an int, as a `u32`, or Buck2's refusal.
fn toU32(ev: *Eval, v: Value) Error!u32 {
    const n = eval.int.toI64(v.int) orelse -1;
    if (n < 0 or n > std.math.maxInt(u32)) return ev.fail("Integer value is too big to fit in u32: {}", &.{.{ .v = v }});
    return @intCast(n);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// As a value.

/// `cmd_args("a", hidden=["h"], delimiter=",")`: each argument, the hidden ones, then each option set (Buck2's `iter_fields_display`).
fn writeCmdArgs(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const c = of(ptr);
    var sep: Sep = .{ .w = w };
    try w.writeAll("cmd_args(");
    for (c.items.items) |v| {
        try sep.next();
        try eval.value.writeRepr(w, v, depth + 1);
    }
    if (c.hidden.items.len != 0) {
        try sep.next();
        try w.writeAll("hidden=[");
        for (c.hidden.items, 0..) |v, i| {
            if (i != 0) try w.writeAll(", ");
            try eval.value.writeRepr(w, v, depth + 1);
        }
        try w.writeAll("]");
    }
    if (c.options) |o| {
        if (o.relative_to) |r| {
            try sep.next();
            try w.writeAll("relative_to=");
            try eval.value.writeRepr(w, r, depth + 1);
            if (o.relative_to_parent != 0) try sep.int("relative_to_parent", o.relative_to_parent);
        }
        try sep.string("absolute_prefix", o.absolute_prefix);
        try sep.string("absolute_suffix", o.absolute_suffix);
        if (o.parent != 0) try sep.int("parent", o.parent);
        if (o.ignore_artifacts) try sep.word("ignore_artifacts=True");
        if (o.salt_hidden) try sep.word("experimental_salt_hidden=True");
        try sep.string("delimiter", o.delimiter);
        try sep.string("format", o.format);
        try sep.string("prepend", o.prepend);
        if (o.quote) try sep.word("quote=\"shell\"");
    }
    try w.writeAll(")");
}

/// Writes the parts of a `cmd_args`, `", "` between them.
const Sep = struct {
    w: *Writer,
    first: bool = true,

    fn next(s: *Sep) Writer.Error!void {
        if (!s.first) try s.w.writeAll(", ");
        s.first = false;
    }

    fn word(s: *Sep, text: []const u8) Writer.Error!void {
        try s.next();
        try s.w.writeAll(text);
    }

    fn int(s: *Sep, name: []const u8, n: u32) Writer.Error!void {
        try s.next();
        try s.w.print("{s}={d}", .{ name, n });
    }

    fn string(s: *Sep, name: []const u8, v: ?[]const u8) Writer.Error!void {
        const text = v orelse return;
        try s.next();
        try s.w.print("{s}=", .{name});
        try eval.value.writeQuoted(s.w, text);
    }
};

fn freezeCmdArgs(ptr: *const anyopaque) void {
    const c = of(ptr);
    c.frozen = true;
    for (c.items.items) |v| eval.value.freeze(v);
    for (c.hidden.items) |v| eval.value.freeze(v);
    if (c.options) |o| if (o.relative_to) |r| eval.value.freeze(r);
}

const b_add: eval.value.Builtin = .{ .name = "add", .call = addMethod };
const b_copy: eval.value.Builtin = .{ .name = "copy", .call = copyMethod };
const b_relative_to: eval.value.Builtin = .{ .name = "relative_to", .call = relativeToMethod };

fn cmdArgsAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const c = of(ptr).toValue();
    inline for (.{ &b_add, &b_copy, &b_relative_to }) |m| {
        if (std.mem.eql(u8, name, m.name)) return try collection.bound(ev, c, m);
    }
    return null;
}

fn cmdArgsAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "add", "copy", "relative_to" };
}

/// The receiver of a method that changes it, or the refusal of a frozen one.
fn mutable(ev: *Eval, self: ?Value) Error!*CmdArgs {
    const c = CmdArgs.fromValue(self.?).?;
    if (c.frozen) return ev.fail("Error unpacking value for parameter `this` of type `cmd_args\n\nCaused by:\n    Immutable", &.{});
    return c;
}

fn addMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.noNamed(ev, "add");
    const c = try mutable(ev, self);
    for (args.positional) |v| try add(ev, &c.items, v, 0);
    return self.?;
}

fn copyMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "copy", 0, 0);
    const c = CmdArgs.fromValue(self.?).?;
    const n = try ev.arena.create(CmdArgs);
    n.* = .{ .items = try c.items.clone(ev.arena), .hidden = try c.hidden.clone(ev.arena) };
    if (c.options) |o| {
        n.options = try ev.arena.create(Options);
        n.options.?.* = o.*;
    }
    return n.toValue();
}

fn relativeToMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "relative_to", args, &.{ .{ .name = "directory", .required = true, .positional_only = true }, .{ .name = "parent", .named_only = true } }, &out);
    try builtin.checkParam(ev, "directory", &typing.relative_origin, out[0].?);
    if (out[1]) |p| try builtin.checkParam(ev, "parent", &typing.int, p);
    const c = try mutable(ev, self);
    const parent = if (out[1]) |p| try toU32(ev, p) else 0;
    if (c.options == null) {
        c.options = try ev.arena.create(Options);
        c.options.?.* = .{};
    }
    c.options.?.relative_to = out[0].?;
    c.options.?.relative_to_parent = parent;
    return self.?;
}

/// Buck2's serialization: `{"items": [...], "hidden": [...], "options": ...}`, each argument as it is written, the options null when
/// none is set.
fn cmdArgsJson(ev: *Eval, ptr: *const anyopaque) Error!Value {
    const c = of(ptr);
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = &.{ "items", "hidden", "options" }, .values = try ev.arena.dupe(Value, &.{
        try reprs(ev, c.items.items),
        try reprs(ev, c.hidden.items),
        if (c.options) |o| try optionsJson(ev, o) else .none,
    }) };
    return .{ .structure = s };
}

fn reprs(ev: *Eval, vs: []const Value) Error!Value {
    const l = try eval.ops.newList(ev, vs.len);
    for (vs) |v| l.items.appendAssumeCapacity(.{ .string = try eval.value.toRepr(ev, v) });
    return .{ .list = l };
}

fn optionsJson(ev: *Eval, o: *const Options) Error!Value {
    const s = try ev.arena.create(eval.value.Struct);
    const relative: Value = if (o.relative_to) |r| .{ .tuple = try ev.arena.dupe(Value, &.{ .{ .string = try eval.value.toRepr(ev, r) }, Value.of(o.relative_to_parent) }) } else .none;
    s.* = .{
        .names = &.{ "relative_to", "absolute_prefix", "absolute_suffix", "parent", "ignore_artifacts", "salt_hidden", "delimiter", "format", "prepend", "quote", "replacements" },
        .values = try ev.arena.dupe(Value, &.{
            relative,
            opt(o.absolute_prefix),
            opt(o.absolute_suffix),
            Value.of(o.parent),
            .{ .bool = o.ignore_artifacts },
            .{ .bool = o.salt_hidden },
            opt(o.delimiter),
            opt(o.format),
            opt(o.prepend),
            if (o.quote) .{ .string = "Shell" } else .none,
            .{ .tuple = &.{} },
        }),
    };
    return .{ .structure = s };
}

fn opt(v: ?[]const u8) Value {
    return if (v) |s| .{ .string = s } else .none;
}
