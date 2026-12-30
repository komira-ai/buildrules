//! `cmd_args`, Buck2's command line as a value (app/buck2_build_api/src/interpreter/rule_defs/cmd_args: typ.rs and options.rs, at the
//! commit analysis.zig names): the arguments, the hidden arguments, and the options of how they are written.
//!
//! `cmd_args(*args, hidden, delimiter, format, prepend, quote, ignore_artifacts, experimental_salt_hidden, absolute_prefix,
//! absolute_suffix, parent, relative_to, replace_regex)`: each positional argument a command-line argument (typing.zig, `isArg`) or a
//! list of such, at any depth, flattened; every other parameter named. A value that is neither is refused as Buck2 refuses it: a
//! positional argument by the type of `args` (``Type of parameter `args` doesn't match, expected `tuple[..., ...]`, actual `tuple
//! (repr: (1,))` ``), an element of a list with ``Expected `...`, but got `int (repr: 1)` ``. `format = "{}"` is no format; `quote`
//! is `"shell"` or refused (``Unknown quoting style `x` ``); `parent` and the parent of `relative_to = (origin, n)` fit in 32 bits
//! (``Integer value is too big to fit in u32: -1``). `replace_regex` is a `(pattern, replacement)` pair or a list of them, each
//! pattern a string read by engine/regex when the `cmd_args` is made (``regex parse error in `<pattern>`: <why>``), or a `regex()` value
//! (engine/rule's load_natives.zig), read when it was made.
//!
//! A `cmd_args` is written `cmd_args("a", "b", hidden=["h"], format="x{}y", quote="shell")`: its arguments, its hidden ones when it
//! has some, then each option set, in Buck2's order. Its type is `cmd_args`. It is equal only to itself and is not hashable, as in
//! Buck2. Its methods: `add(*args)`, which adds arguments as the constructor does and gives the same `cmd_args`; `relative_to(origin,
//! parent = 0)`; and `copy()`, a new `cmd_args` with the same arguments and options. A frozen one refuses `add` and `relative_to`
//! (``Error unpacking value for parameter `this` of type `cmd_args``, caused by ``Immutable``).
//!
//! Its attributes `inputs` and `outputs` say what a command made of it reads and writes (`walk`): `inputs` a `CommandLineInputs`, every
//! input once, the hidden ones too, with a length, equal to another of the same inputs in any order, written
//! `command_line_inputs(<artifact>, ...)`; `outputs` the list of its output artifacts, each once. An artifact is an input once it is
//! bound: an output read before an action binds it is refused with Buck2's words (artifact.zig, `input`). Under `ignore_artifacts`
//! only an output whose path is made from its content stays an input, needed for its path only, and its outputs are none; a hidden one
//! of those is refused (``Artifact(s) {"<repr>", ...} are content-based and `hidden` under `ignore_artifacts`: nothing renders them,
//! so nothing would carry their content to the action``). Under `experimental_salt_hidden` the hidden values are inputs needed for
//! their digest only. Lists and `cmd_args` nested past the evaluator's limit (`max_nesting`) are refused, not followed; the walk of what
//! a command reads says so in Buck2's words first (``Recursion limit exceeded: cmd_args: arguments nested more than 1000 deep``).
//!
//! A transitive set's arguments projection (`TransitiveSetArgsProjection`, engine/tset) is an argument too (`Projection`): it stands for
//! the projected value of each node its traversal visits, in that order, each a command-line argument or a list of them. A command made
//! of it reads what each of those reads; it writes none of their outputs (Buck2 visits a projection as one group of inputs). In
//! `inputs` it is that one group, written as the projection is and counted once, as Buck2 counts it, whatever the set holds; under
//! `ignore_artifacts` the group is kept only when one of its inputs would be.
//!
//! Rendering a command line (its argument list, environment, inputs and outputs) is render.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const regex = @import("regex");
const artifact = @import("artifact.zig");
const provider = @import("provider.zig");
const typing = @import("typing.zig");
const builtin = @import("builtin.zig");
const collection = @import("collection.zig");
const macros = @import("macros.zig");
const tag = @import("tag.zig");
const Tag = tag.Tag;
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Param = eval.args.Param;
const Artifact = artifact.Artifact;
const OutputArtifact = artifact.OutputArtifact;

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
    /// `replace_regex`, in order.
    replacements: []const Replacement = &.{},

    /// Whether writing the arguments inside these options differs from writing them alone (Buck2's `changes_builder`): every option but
    /// `ignore_artifacts` and `experimental_salt_hidden`.
    pub fn changesWriting(o: Options) bool {
        return o.relative_to != null or o.absolute_prefix != null or o.absolute_suffix != null or o.parent != 0 or o.delimiter != null or
            o.format != null or o.prepend != null or o.quote or o.replacements.len != 0;
    }
};

/// A pair of `replace_regex`: the pattern as written, compiled, and the replacement.
pub const Replacement = struct {
    pattern: []const u8,
    regex: regex.Regex,
    replacement: []const u8,
};

/// A transitive set's arguments projection, as a command line reads it: the host value of the type `TransitiveSetArgsProjection` that
/// engine/tset makes points at one of these.
pub const Projection = struct {
    /// The set and the index of its projection: two projections of one set and index are one group of inputs.
    set: *const anyopaque,
    index: usize,
    /// The projected value of each node the projection's traversal visits, in its order: each a command-line argument or a list of
    /// them, as engine/tset checked when it made the node.
    values: *const fn (p: *const Projection, ev: *Eval) Error![]const Value,

    /// The projection `v` is, or null.
    pub fn fromValue(v: Value) ?*const Projection {
        if (!typing.isHost(v, "TransitiveSetArgsProjection")) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// The json projection `v` is (a `TransitiveSetJsonProjection`, whose value points at one of these too: its values are JSON
    /// content), or null.
    pub fn fromJsonValue(v: Value) ?*const Projection {
        if (!typing.isHost(v, "TransitiveSetJsonProjection")) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// The command-line arguments the projection stands for, in order: each projected value, a list's elements one by one.
    pub fn args(p: *const Projection, ev: *Eval) Error![]const Value {
        var out: std.ArrayList(Value) = .empty;
        for (try p.values(p, ev)) |v| {
            if (v == .list) try out.appendSlice(ev.arena, v.list.items.items) else try out.append(ev.arena, v);
        }
        return out.items;
    }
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

/// `cmd_args`: called, it makes one; in a type annotation, the type of its values (Buck2's `cmd_args` is both).
pub const constructor: eval.value.Builtin = .{ .name = "cmd_args", .call = construct, .as_type = &@import("typing.zig").cmd_args };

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
    if (out[11]) |r| o.replacements = try replacements(ev, r);
    if (anySet(o)) {
        const kept = try ev.arena.create(Options);
        kept.* = o;
        c.options = kept;
    }
    for (args.positional) |v| try add(ev, &c.items, v, 0);
    if (out[0]) |h| try add(ev, &c.hidden, h, 0);
    return c.toValue();
}

/// Whether an option of `o` is set: Buck2 makes the options only then.
fn anySet(o: Options) bool {
    return o.relative_to != null or o.absolute_prefix != null or o.absolute_suffix != null or o.parent != 0 or o.ignore_artifacts or
        o.salt_hidden or o.delimiter != null or o.format != null or o.prepend != null or o.quote or o.replacements.len != 0;
}

/// `replace_regex`, a pair or a list of pairs (its type checked), each pattern compiled.
fn replacements(ev: *Eval, v: Value) Error![]const Replacement {
    const pairs: []const Value = if (v == .tuple) &.{v} else v.list.items.items;
    const out = try ev.arena.alloc(Replacement, pairs.len);
    for (pairs, out) |p, *r| {
        // A `regex()` value is compiled already; a string is compiled now.
        if (@import("rule").load_natives.regexOf(p.tuple[0])) |c| {
            r.* = .{ .pattern = c.pattern, .regex = c.re, .replacement = p.tuple[1].string };
            continue;
        }
        const pattern = p.tuple[0].string;
        var why: []const u8 = "";
        const re = regex.compile(ev.arena, pattern, &why) catch |e| switch (e) {
            error.OutOfMemory => return ev.oom(),
            error.InvalidRegex => return ev.fail("regex parse error in `{}`: {}", &.{ .{ .s = pattern }, .{ .s = why } }),
        };
        r.* = .{ .pattern = pattern, .regex = re, .replacement = p.tuple[1].string };
    }
    return out;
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
        if (o.replacements.len != 0) {
            try sep.next();
            try w.writeAll("replacements=[");
            for (o.replacements, 0..) |r, i| {
                if (i != 0) try w.writeAll(", ");
                try w.writeAll("(");
                try eval.value.writeQuoted(w, r.pattern);
                try w.writeAll(", ");
                try eval.value.writeQuoted(w, r.replacement);
                try w.writeAll(")");
            }
            try w.writeAll("]");
        }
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
    if (std.mem.eql(u8, name, "inputs")) return try inputsOf(ev, of(ptr));
    if (std.mem.eql(u8, name, "outputs")) return try outputsOf(ev, of(ptr));
    return null;
}

fn cmdArgsAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "add", "copy", "inputs", "outputs", "relative_to" };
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
            try replacementsJson(ev, o.replacements),
        }),
    };
    return .{ .structure = s };
}

/// The pairs of `replace_regex`, each `(pattern, replacement)`.
fn replacementsJson(ev: *Eval, rs: []const Replacement) Error!Value {
    const l = try eval.ops.newList(ev, rs.len);
    for (rs) |r| l.items.appendAssumeCapacity(.{ .tuple = try ev.arena.dupe(Value, &.{ .{ .string = r.pattern }, .{ .string = r.replacement } }) });
    return .{ .list = l };
}

fn opt(v: ?[]const u8) Value {
    return if (v) |s| .{ .string = s } else .none;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What a command reads and writes.

/// What a command needs of an input (Buck2's `Requires`), the strongest first.
pub const Requires = enum {
    /// Its contents: built and present where the command runs.
    contents,
    /// Its digest only: built, never present (a hidden value under `experimental_salt_hidden`).
    digest,
    /// Its path only: built, since its path is made from its content, never present (under `ignore_artifacts`).
    path,
};

/// One input as a walk meets it: the artifact, what the command needs of it, whether it was met in a `hidden` list, and the tags of
/// the tagged values it was met in (tag.zig), each once.
pub const Met = struct {
    artifact: *const Artifact,
    requires: Requires,
    hidden: bool,
    tags: []const *const Tag = &.{},
};

/// What a walk collects (`walk`): the inputs and the output artifacts in the order it met them, each once (one artifact met twice is
/// one input: the stronger need, hidden only when both were, and the tags of both). A transitive set's projection is walked through,
/// each of its inputs collected, or, when `groups` is set, kept as one group there, once (`inputs`). Each output has the tags of the
/// `tag_artifacts` values it was met in, each once (`output_tags`, one entry for each of `outputs`).
pub const Collected = struct {
    inputs: std.ArrayList(Met) = .empty,
    outputs: std.ArrayList(*const OutputArtifact) = .empty,
    output_tags: std.ArrayList([]const *const Tag) = .empty,
    groups: ?*std.ArrayList(Value) = null,
    /// The tags of a run's dep files: the first input met with two of them at once is noted in `clash` (Buck2's
    /// `RunCommandArtifactVisitor`).
    watch: []const *const Tag = &.{},
    clash: ?Clash = null,
    /// An output not bound yet is passed over, unless its path is made from its content (Buck2's `CommandLineInputVisitor` of
    /// `ctx.actions.write` and `write_json`, which needs only the paths of what it writes, and a content-based path only once its
    /// action is registered); else it is refused.
    lenient: bool = false,

    fn input(c: *Collected, a: Allocator, m: Met) Allocator.Error!void {
        for (c.inputs.items) |*x| {
            if (!std.mem.eql(u8, x.artifact.key, m.artifact.key)) continue;
            if (@intFromEnum(m.requires) < @intFromEnum(x.requires)) x.requires = m.requires;
            x.hidden = x.hidden and m.hidden;
            x.tags = try unionOf(a, x.tags, m.tags);
            return;
        }
        try c.inputs.append(a, m);
    }

    fn group(c: *Collected, a: Allocator, v: Value) Allocator.Error!void {
        const p = Projection.fromValue(v).?;
        for (c.groups.?.items) |x| {
            const q = Projection.fromValue(x).?;
            if (q.set == p.set and q.index == p.index) return;
        }
        try c.groups.?.append(a, v);
    }

    fn output(c: *Collected, a: Allocator, o: *const OutputArtifact, tags: []const *const Tag) Allocator.Error!void {
        for (c.outputs.items, c.output_tags.items) |x, *t| {
            if (std.mem.eql(u8, x.key, o.key)) {
                t.* = try unionOf(a, t.*, tags);
                return;
            }
        }
        try c.outputs.append(a, o);
        try c.output_tags.append(a, tags);
    }
};

/// An input met with two tags of `Collected.watch` at once: the input, and the first two of those, innermost first.
pub const Clash = struct { artifact: *const Artifact, tags: [2]*const Tag };

/// The clash of the input `x` met in `scope`: the first two tags of `watch` its tagged values give it, innermost first, one tag met
/// twice counted twice (Buck2's `TaggedVisitor` adds each level's tag); null when fewer than two.
fn clashOf(x: *const Artifact, scope: ?*const Scope, watch: []const *const Tag) ?Clash {
    var seen: [2]*const Tag = undefined;
    var n: usize = 0;
    var s = scope;
    while (s) |sc| : (s = sc.up) switch (sc.kind) {
        .tag => |t| for (watch) |w| if (w.eql(t.tag)) {
            seen[n] = t.tag;
            n += 1;
            if (n == 2) return .{ .artifact = x, .tags = seen };
            break;
        },
        else => {},
    };
    return null;
}

/// The tags of `xs` and then those of `ys` not among them, each once.
fn unionOf(a: Allocator, xs: []const *const Tag, ys: []const *const Tag) Allocator.Error![]const *const Tag {
    var out: std.ArrayList(*const Tag) = .empty;
    for ([_][]const *const Tag{ xs, ys }) |list| for (list) |t| {
        for (out.items) |u| {
            if (u.eql(t)) break;
        } else try out.append(a, t);
    };
    if (out.items.len == xs.len) return xs;
    return out.items;
}

/// The tags of the scopes `scope` is in, from the innermost out, each once: of every tagged value, or, with `outputs`, of those that
/// tag outputs too (`tag_artifacts`).
fn tagsOf(a: Allocator, scope: ?*const Scope, outputs: bool) Allocator.Error![]const *const Tag {
    var out: []const *const Tag = &.{};
    var s = scope;
    while (s) |x| : (s = x.up) switch (x.kind) {
        .tag => |t| if (!outputs or !t.inputs_only) {
            out = try unionOf(a, out, &.{t.tag});
        },
        else => {},
    };
    return out;
}

/// A scope the walk is in, innermost first: a `hidden` list (whose inputs are needed for their digest only when it is salted), the
/// arguments of an `ignore_artifacts` scope, which keeps only the inputs whose path is made from their content (Buck2's
/// `MapProperties` and `PathOnlyVisitor`), a transitive set's projection, whose outputs are not the command's, or a tagged value
/// (tag.zig), whose tag each input and output met in it has.
const Scope = struct {
    kind: union(enum) { hidden: bool, path_only: *std.ArrayList([]const u8), projection, tag: *const tag.Tagged },
    up: ?*const Scope,
};

/// Collects into `into` what the argument `v` (any value `isArg` takes) reads and writes. An output read before an action binds it is
/// refused (artifact.zig, `input`); so is a value nested more than `max_nesting` deep.
pub fn walk(ev: *Eval, v: Value, into: *Collected) Error!void {
    return visit(ev, v, null, into, 0);
}

fn visit(ev: *Eval, v: Value, scope: ?*const Scope, into: *Collected, depth: usize) Error!void {
    // Buck2's words lead: its visit of what a command line reads stops at its recursion limit (a `cmd_args` that holds itself in
    // `hidden` is the case of tests/core/build/actions test_artifact_cycle).
    if (depth == eval.value.max_nesting) return ev.fail("Recursion limit exceeded: cmd_args: arguments nested more than {} deep", &.{.{ .u = eval.value.max_nesting }});
    if (Artifact.fromValue(v)) |x| {
        try visitInput(ev, x, scope, into);
        // What the artifact carries is read with it (Buck2's `StarlarkDeclaredArtifact::visit_artifacts`).
        for (x.associated) |y| try visitInput(ev, y, scope, into);
        return;
    }
    if (JsonArgs.fromValue(v)) |j| {
        try visit(ev, j.artifact, scope, into, depth + 1);
        return visitJson(ev, j.content, scope, into, depth + 1);
    }
    if (OutputArtifact.fromValue(v)) |o| {
        var s = scope;
        while (s) |x| : (s = x.up) if (x.kind != .hidden and x.kind != .tag) return;
        return into.output(ev.arena, o, try tagsOf(ev.arena, scope, true));
    }
    if (runInfo(v)) |r| return visit(ev, r, scope, into, depth + 1);
    if (v != .host) return;
    if (Projection.fromValue(v)) |p| return visitProjection(ev, v, p, scope, into, depth);
    if (tag.Tagged.fromLine(v)) |t| {
        const inner: Scope = .{ .kind = .{ .tag = t }, .up = scope };
        return visit(ev, t.inner, &inner, into, depth + 1);
    }
    if (macros.Resolved.fromValue(v)) |r| {
        // A location reads its target's default and other outputs; a source its artifact; a query the outputs it gives; any other macro what its value reads.
        for (r.parts) |p| switch (p) {
            .literal => {},
            .macro => |m| switch (m.value) {
                .location => |i| for ([_][]const u8{ "default_outputs", "other_outputs" }) |f| {
                    for (i.get(f).?.list.items.items) |x| try visit(ev, x, scope, into, depth + 1);
                },
                .source, .arg => |x| try visit(ev, x, scope, into, depth + 1),
                .query => |q| for (q.outputs) |os| for (os) |x| try visit(ev, x, scope, into, depth + 1),
            },
        };
        return;
    }
    const c = CmdArgs.fromValue(v) orelse return;
    const o: Options = if (c.options) |x| x.* else .{};
    if (!o.ignore_artifacts) {
        for (c.items.items) |x| try visit(ev, x, scope, into, depth + 1);
        const hidden: Scope = .{ .kind = .{ .hidden = o.salt_hidden }, .up = scope };
        for (c.hidden.items) |x| try visit(ev, x, &hidden, into, depth + 1);
        return;
    }
    var rejected: std.ArrayList([]const u8) = .empty;
    const path_only: Scope = .{ .kind = .{ .path_only = &rejected }, .up = scope };
    for (c.items.items) |x| try visit(ev, x, &path_only, into, depth + 1);
    if (!o.salt_hidden) {
        const hidden: Scope = .{ .kind = .{ .hidden = false }, .up = &path_only };
        for (c.hidden.items) |x| try visit(ev, x, &hidden, into, depth + 1);
    }
    if (rejected.items.len != 0) {
        return ev.fail("Artifact(s) {} are content-based and `hidden` under `ignore_artifacts`: nothing renders them, so nothing would carry their content to the action", &.{.{ .s = try setText(ev.arena, rejected.items) }});
    }
    if (o.salt_hidden) {
        const hidden: Scope = .{ .kind = .{ .hidden = true }, .up = scope };
        for (c.hidden.items) |x| try visit(ev, x, &hidden, into, depth + 1);
    }
}

/// The command-line arguments the JSON content `v` holds, at any depth, visited in `scope` (Buck2's `visit_json_artifacts`): the elements
/// of a list or a tuple, the keys and values of a dict, the fields of a struct, a record or a provider instance, the values of a
/// transitive set's json projection; an artifact, an output artifact or a command line as an argument. A value `write_json` does not write is refused (``Expected `<typing.json_text>`, but got
/// `<value>` ``): the content may have changed since `write_json` took it.
fn visitJson(ev: *Eval, v: Value, scope: ?*const Scope, into: *Collected, depth: usize) Error!void {
    if (depth == eval.value.max_nesting) return ev.fail("cmd_args: arguments nested more than {} deep", &.{.{ .u = eval.value.max_nesting }});
    if (!typing.isJson(v)) return builtin.expected(ev, typing.json_text, v);
    switch (v) {
        .none, .bool, .int, .string, .enum_value => return,
        .list => |l| for (l.items.items) |x| try visitJson(ev, x, scope, into, depth + 1),
        .tuple => |xs| for (xs) |x| try visitJson(ev, x, scope, into, depth + 1),
        .dict => |d| for (d.map.keys(), d.map.values()) |k, x| {
            try visitJson(ev, k.value, scope, into, depth + 1);
            try visitJson(ev, x, scope, into, depth + 1);
        },
        .structure => |s| for (s.values) |x| try visitJson(ev, x, scope, into, depth + 1),
        .record => |r| for (r.values) |x| try visitJson(ev, x, scope, into, depth + 1),
        .host => {
            if (tag.Tagged.fromValue(v)) |t| {
                const inner: Scope = .{ .kind = .{ .tag = t }, .up = scope };
                return visitJson(ev, t.inner, &inner, into, depth + 1);
            }
            if (typing.isArg(v)) return visit(ev, v, scope, into, depth + 1);
            if (Projection.fromJsonValue(v)) |p| {
                const inner: Scope = .{ .kind = .projection, .up = scope };
                for (try p.values(p, ev)) |x| try visitJson(ev, x, &inner, into, depth + 1);
                return;
            }
            for (provider.Instance.fromValue(v).?.values) |x| try visitJson(ev, x, scope, into, depth + 1);
        },
        // `typing.isJson` took no other.
        else => unreachable,
    }
}

/// Collects into `into` what the JSON content `v` reads (`visitJson`).
pub fn walkJson(ev: *Eval, v: Value, into: *Collected) Error!void {
    return visitJson(ev, v, null, into, 0);
}

/// The input `x` met in `scope`: what each scope from the innermost out makes of it, then, unless a scope dropped it, the check that it
/// is bound and its record.
fn visitInput(ev: *Eval, x: *const Artifact, scope: ?*const Scope, into: *Collected) Error!void {
    var m: Met = .{ .artifact = x, .requires = .contents, .hidden = false };
    var s = scope;
    while (s) |sc| : (s = sc.up) switch (sc.kind) {
        .hidden => |salted| {
            m.hidden = true;
            if (salted) m.requires = .digest;
        },
        .projection, .tag => {},
        .path_only => |rejected| {
            // Only an output whose path is made from its content is needed for its path.
            const o = x.output() orelse return;
            if (!o.content_based) return;
            if (m.hidden) {
                const text = try eval.value.toRepr(ev, x.toValue());
                for (rejected.items) |r| {
                    if (std.mem.eql(u8, r, text)) return;
                }
                return rejected.append(ev.arena, text);
            }
            m.requires = .path;
        },
    };
    if (into.lenient) if (x.output()) |o| if (!o.bound() and !o.content_based) return;
    _ = try artifact.input(ev, x.toValue());
    // A path the command only needs from a hidden list is needed by nothing (Buck2's `SimpleCommandLineArtifactVisitor`).
    if (m.requires == .path and m.hidden) return;
    m.tags = try tagsOf(ev.arena, scope, false);
    if (into.clash == null) into.clash = clashOf(x, scope, into.watch);
    try into.input(ev.arena, m);
}

/// The projection `p` (the value `v`) met in `scope`: each argument it stands for walked, or, when `into` keeps groups, the projection
/// kept as one group if one of those arguments would give `into` an input.
fn visitProjection(ev: *Eval, v: Value, p: *const Projection, scope: ?*const Scope, into: *Collected, depth: usize) Error!void {
    const inner: Scope = .{ .kind = .projection, .up = scope };
    var probe: Collected = .{};
    const to = if (into.groups == null) into else &probe;
    for (try p.args(ev)) |x| try visit(ev, x, &inner, to, depth + 1);
    if (to == &probe and probe.inputs.items.len != 0) try into.group(ev.arena, v);
}

/// The strings `xs` (at least one) as Rust's `Debug` writes a set of them: `{"a", "b"}`, a `"` or `\\` in one escaped with a `\\`.
fn setText(a: Allocator, xs: []const []const u8) Allocator.Error![]const u8 {
    var n: usize = 2 + 2 * (xs.len - 1);
    for (xs) |x| n += x.len + 2 + escapes(x);
    const out = try a.alloc(u8, n);
    var k: usize = 0;
    for (xs, 0..) |x, i| {
        const lead = if (i == 0) "{\"" else ", \"";
        @memcpy(out[k..][0..lead.len], lead);
        k += lead.len;
        for (x) |ch| {
            const escaped = escapes(&.{ch});
            out[k] = '\\';
            k += escaped;
            out[k] = ch;
            k += 1;
        }
        out[k] = '"';
        k += 1;
    }
    out[k] = '}';
    return out;
}

/// How many bytes of `x` Rust's `Debug` escapes with a `\\`.
fn escapes(x: []const u8) usize {
    var n: usize = 0;
    for (x) |ch| n += @intFromBool(ch == '"') + @intFromBool(ch == '\\');
    return n;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// inputs and outputs.

/// What `inputs` gives: the inputs of a `cmd_args`, the hidden ones too, and each transitive set projection in it as one group.
pub const Inputs = struct {
    artifacts: []const *const Artifact,
    groups: []const Value = &.{},

    pub fn fromValue(v: Value) ?*const Inputs {
        if (v != .host or v.host.kind != &inputs_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

pub const inputs_kind: eval.value.HostKind = .{ .name = "CommandLineInputs", .repr = writeInputs, .len = inputsLen, .equals = inputsEquals };

fn inputsOf(ev: *Eval, x: *const CmdArgs) Error!Value {
    var groups: std.ArrayList(Value) = .empty;
    var c: Collected = .{ .groups = &groups };
    try walk(ev, x.toValue(), &c);
    return inputsValue(ev, c.inputs.items, groups.items);
}

/// A `CommandLineInputs` of the inputs `met` and the projections `groups`.
pub fn inputsValue(ev: *Eval, met: []const Met, groups: []const Value) Error!Value {
    const xs = try ev.arena.alloc(*const Artifact, met.len);
    for (met, xs) |m, *x| x.* = m.artifact;
    const i = try ev.arena.create(Inputs);
    i.* = .{ .artifacts = xs, .groups = groups };
    return .{ .host = .{ .kind = &inputs_kind, .ptr = i } };
}

fn inputsOfPtr(ptr: *const anyopaque) *const Inputs {
    return @ptrCast(@alignCast(ptr));
}

/// `command_line_inputs(<artifact>, ..., <projection>, ...)`: the artifacts in the order they were met, then the projections.
fn writeInputs(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const in = inputsOfPtr(ptr);
    try w.writeAll("command_line_inputs(");
    for (in.artifacts, 0..) |x, i| {
        if (i != 0) try w.writeAll(", ");
        try eval.value.writeRepr(w, x.toValue(), depth + 1);
    }
    for (in.groups, 0..) |g, i| {
        if (i + in.artifacts.len != 0) try w.writeAll(", ");
        try eval.value.writeRepr(w, g, depth + 1);
    }
    try w.writeAll(")");
}

fn inputsLen(_: *Eval, ptr: *const anyopaque) Error!u64 {
    const in = inputsOfPtr(ptr);
    return in.artifacts.len + in.groups.len;
}

/// Equal to another `CommandLineInputs` of the same artifacts and the same groups, in any order (each holds an artifact and a group
/// once).
fn inputsEquals(_: *Eval, ptr: *const anyopaque, other: Value) Error!bool {
    const x = inputsOfPtr(ptr);
    const y = Inputs.fromValue(other) orelse return false;
    if (x.artifacts.len != y.artifacts.len or x.groups.len != y.groups.len) return false;
    for (x.artifacts) |a| {
        for (y.artifacts) |b| {
            if (std.mem.eql(u8, a.key, b.key)) break;
        } else return false;
    }
    for (x.groups) |g| {
        const p = Projection.fromValue(g).?;
        for (y.groups) |h| {
            const q = Projection.fromValue(h).?;
            if (p.set == q.set and p.index == q.index) break;
        } else return false;
    }
    return true;
}

fn outputsOf(ev: *Eval, x: *const CmdArgs) Error!Value {
    var c: Collected = .{};
    try walk(ev, x.toValue(), &c);
    const l = try eval.ops.newList(ev, c.outputs.items.len);
    for (c.outputs.items) |o| l.items.appendAssumeCapacity(o.toValue());
    return .{ .list = l };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// WriteJsonCliArgs.

/// What `ctx.actions.write_json(..., with_inputs = True)` gives (Buck2's `StarlarkWriteJsonCommandLineArg`): a command-line argument of
/// type `WriteJsonCliArgs`, written `<WriteJsonCliArgs>`, whose text in a command line is the path of the JSON file (`artifact`), and
/// which reads that file and every argument its JSON content holds (`visitJson`), as that content is when the command is rendered.
pub const JsonArgs = struct {
    artifact: Value,
    content: Value,

    pub fn fromValue(v: Value) ?*const JsonArgs {
        if (v != .host or v.host.kind != &json_args_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

pub const json_args_kind: eval.value.HostKind = .{ .name = "WriteJsonCliArgs", .repr = writeJsonArgs, .freeze = freezeJsonArgs };

/// The `WriteJsonCliArgs` of the JSON file `artifact` (an `Artifact`) written from `content`, made in `a`.
pub fn jsonArgs(a: Allocator, artifact_value: Value, content: Value) Allocator.Error!Value {
    const j = try a.create(JsonArgs);
    j.* = .{ .artifact = artifact_value, .content = content };
    return .{ .host = .{ .kind = &json_args_kind, .ptr = j } };
}

fn writeJsonArgs(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("<WriteJsonCliArgs>");
}

fn freezeJsonArgs(ptr: *const anyopaque) void {
    const j: *const JsonArgs = @ptrCast(@alignCast(ptr));
    eval.value.freeze(j.content);
}

/// The `args` of a `RunInfo` instance `v` (a `cmd_args`), or null when `v` is none.
pub fn runInfo(v: Value) ?Value {
    if (!typing.isHost(v, "RunInfo")) return null;
    return provider.Instance.fromValue(v).?.values[0];
}
