//! `cmd_args` as Buck2 has it (app/buck2_build_api/src/interpreter/rule_defs/cmd_args: typ.rs, options.rs, traits.rs and value_as.rs,
//! and provider/builtin/run_info.rs, at the commit analysis.zig names): a mutable list of the arguments of a command, and the options
//! that say how they are written; and `RunInfo`, the provider whose `args` is one.
//!
//! `cmd_args(*args, hidden, delimiter, format, prepend, quote, ignore_artifacts=False, experimental_salt_hidden=False, absolute_prefix,
//! absolute_suffix, parent=0, relative_to, replace_regex=[])` makes one; an option without a default is left out, never `None`, as Buck2's
//! `Option` parameters take it (`None` is refused as a value of the wrong type).
//! Each argument (and each value of `hidden`) is a string, an artifact, an output artifact, a `Label`, a `TargetLabel`, a `CellPath`, a
//! `RunInfo`, another `cmd_args`, or a list of these at any depth, which is added item by item in order. The options:
//!
//! | option | what it does to the arguments written inside it |
//! |---|---|
//! | `format` | each argument is the format with every `{}` replaced by it; a format of `{}` alone is dropped |
//! | `delimiter` | the arguments are joined into one, the delimiter between them |
//! | `prepend` | a separate argument before each one; with a delimiter, written before each part of the joined argument |
//! | `quote = "shell"` | each argument quoted for a Unix shell (render.zig, `shellQuote`); any other style is refused |
//! | `replace_regex` | a `(pattern, replacement)` pair or a list of them, applied to each argument in order, before `format` |
//! | `absolute_prefix`, `absolute_suffix` | written before and after the path of each artifact |
//! | `parent` | each artifact's path is that of its `parent`th directory |
//! | `relative_to` | an artifact or output artifact, or `(artifact, parent)`: each artifact's path is written relative to it (or to its `parent`th directory) |
//! | `ignore_artifacts` | the artifacts are written but are no input of the command, except an output whose path is made from its content, which is needed for its path only |
//! | `hidden` | inputs of the command that are not written |
//! | `experimental_salt_hidden` | the `hidden` values are inputs whose digest only the command needs |
//!
//! The methods: `add(*args)` adds arguments and gives the same `cmd_args`; `relative_to(directory, *, parent=0)` sets that option;
//! `copy()` gives a new `cmd_args` with the same arguments, hidden values and options (the values themselves are shared); the
//! attributes `inputs` (a `CommandLineInputs`: every input, the hidden ones too, with `len()`, and equal to another of the same inputs
//! in any order) and `outputs` (the list of the output artifacts it holds). Once frozen (its module's or its analysis's end), `add`
//! and `relative_to` are refused (``Immutable``). It is written as Buck2 writes it: `cmd_args("a", hidden=["b"], format="-{}")`.
//!
//! What a command reads and writes (`walk`): each artifact is an input once it is bound (an output read before an action binds it is
//! refused with Buck2's words, artifact.zig `input`), each output artifact an output. Rendering the arguments is render.zig.
//!
//! The refusals, in Buck2's words:
//!
//! | case | message |
//! |---|---|
//! | a value that is no argument | ``Expected `<the kinds above>`, but got `<type> (repr: <repr>)` `` |
//! | an unknown quote style | ``Unknown quoting style `<style>` `` |
//! | a negative `parent` | ``Integer value is too big to fit in u32: <n>`` |
//! | `add` or `relative_to` of a frozen `cmd_args` | ``Immutable`` |
//! | a hidden output whose path is made from its content, under `ignore_artifacts` | ``Artifact(s) {"<repr>", ...} are content-based and `hidden` under `ignore_artifacts`: nothing renders them, so nothing would carry their content to the action`` |
//!
//! Buck2's other kinds of arguments (`CellRoot`, `ProjectRoot`, a macro of `attrs.arg()`, a tagged command line, a transitive set's
//! projection, a `write_json` argument) and its `regex()` values are not here: the engine makes none of them yet. The refusal of a
//! value names only the kinds this module takes, and a pattern of `replace_regex` is a string read by the engine's regex module, whose
//! refusal is its own (``regex parse error in `<pattern>`: <why>``).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const regex = @import("regex");
const artifact = @import("artifact.zig");
const label = @import("label.zig");
const provider = @import("provider.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = artifact.Artifact;
const OutputArtifact = artifact.OutputArtifact;

/// The kinds of one argument, as the refusal of another value names them (Buck2's `ValueAsCommandLineLike`, less the kinds the engine
/// does not make): what an action's `env` takes as a value.
pub const arg_text = "Artifact | CellPath | Label | OutputArtifact | RunInfo | TargetLabel | cmd_args | str";

/// The kinds a `cmd_args` takes: one argument or a list (Buck2's `StarlarkCommandLineValueUnpack`).
pub const kinds_text = arg_text ++ " | list";

pub const QuoteStyle = enum { shell };

/// A pair of `replace_regex`: the pattern as written, compiled, and the replacement.
pub const Replacement = struct {
    pattern: []const u8,
    regex: regex.Regex,
    replacement: []const u8,
};

/// `relative_to`: an `Artifact` or an `OutputArtifact`, and how many directories above it.
pub const RelativeTo = struct {
    origin: Value,
    parent: u32,
};

/// The options of a `cmd_args` (Buck2's `CommandLineOptions`).
pub const Options = struct {
    relative_to: ?RelativeTo = null,
    absolute_prefix: ?[]const u8 = null,
    absolute_suffix: ?[]const u8 = null,
    parent: u32 = 0,
    ignore_artifacts: bool = false,
    salt_hidden: bool = false,
    delimiter: ?[]const u8 = null,
    format: ?[]const u8 = null,
    prepend: ?[]const u8 = null,
    quote: ?QuoteStyle = null,
    replacements: []const Replacement = &.{},

    /// Whether writing the arguments inside these options differs from writing them alone (Buck2's `changes_builder`): every option but
    /// `ignore_artifacts` and `experimental_salt_hidden`.
    pub fn changesWriting(o: Options) bool {
        return o.relative_to != null or o.absolute_prefix != null or o.absolute_suffix != null or o.parent != 0 or o.delimiter != null or
            o.format != null or o.prepend != null or o.quote != null or o.replacements.len != 0;
    }
};

/// A `cmd_args`: its arguments, its hidden values (each a value `isArg` takes, never a list), its options (null: none set) and whether
/// it is frozen.
pub const CmdArgs = struct {
    items: std.ArrayList(Value) = .empty,
    hidden: std.ArrayList(Value) = .empty,
    options: ?*Options = null,
    frozen: bool = false,

    pub fn toValue(c: *const CmdArgs) Value {
        return .{ .host = .{ .kind = &kind, .ptr = c } };
    }

    /// The `cmd_args` `v` is, or null.
    pub fn fromValue(v: Value) ?*CmdArgs {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(@constCast(v.host.ptr)));
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// The arguments.

/// The `RunInfo` instance `v` is, or null.
pub fn runInfo(v: Value) ?*const provider.Instance {
    const i = provider.Instance.fromValue(v) orelse return null;
    return if (i.provider == &run_info) i else null;
}

/// Whether `v` is one argument of a `cmd_args` (a list is not: it is the arguments it holds).
pub fn isArg(v: Value) bool {
    if (v == .string) return true;
    if (v != .host) return false;
    const k = v.host.kind;
    if (k == &kind or k == &artifact.kind or k == &artifact.output_kind or k == &label.cell_path_kind) return true;
    if (label.Label.fromValue(v)) |l| return l.form != .configured_target;
    return runInfo(v) != null;
}

/// starlark-rust's refusal of a value that is not one of `want` (`unpack_value_err`): `kinds_text` or `arg_text`.
pub fn notArg(ev: *Eval, v: Value, want: []const u8) Error {
    return ev.fail("Expected `{}`, but got `{}`", &.{ .{ .s = want }, .{ .s = try attrs.coerce.typeError(ev, ev.arena, v) } });
}

/// Appends `v` to `to`: an argument as it is, a list item by item, at any depth; anything else refused.
fn addValue(ev: *Eval, to: *std.ArrayList(Value), v: Value, depth: usize) Error!void {
    if (v == .list) {
        if (depth == eval.value.max_nesting) return ev.fail("cmd_args: a list nested more than {} deep", &.{.{ .u = eval.value.max_nesting }});
        for (v.list.items.items) |x| try addValue(ev, to, x, depth + 1);
        return;
    }
    if (!isArg(v)) return notArg(ev, v, kinds_text);
    try to.append(ev.arena, v);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// cmd_args().

pub const b_cmd_args: eval.value.Builtin = .{ .name = "cmd_args", .call = cmdArgsFn };

const params = [_]eval.args.Param{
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

const P = enum { hidden, delimiter, format, prepend, quote, ignore_artifacts, salt_hidden, absolute_prefix, absolute_suffix, parent, relative_to, replace_regex };

fn cmdArgsFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var given: [params.len]?Value = undefined;
    try eval.args.bind(ev, "cmd_args", .{ .positional = &.{}, .named = args.named }, &params, &given);
    const g = struct {
        fn at(x: *const [params.len]?Value, p: P) ?Value {
            return x[@intFromEnum(p)];
        }
    }.at;
    // The options that are strings or None, and the flags, each checked by one loop.
    const strings = [_]P{ .delimiter, .format, .prepend, .absolute_prefix, .absolute_suffix, .quote };
    var text: [strings.len]?[]const u8 = undefined;
    for (strings, &text) |p, *x| x.* = try optString(ev, params[@intFromEnum(p)].name, g(&given, p));
    const flags = [_]P{ .ignore_artifacts, .salt_hidden };
    var set: [flags.len]bool = undefined;
    for (flags, &set) |p, *x| x.* = try flag(ev, params[@intFromEnum(p)].name, g(&given, p));
    var o: Options = .{
        .delimiter = text[0],
        // Buck2 drops the format that writes an argument as it is.
        .format = if (text[1]) |f| (if (std.mem.eql(u8, f, "{}")) null else f) else null,
        .prepend = text[2],
        .absolute_prefix = text[3],
        .absolute_suffix = text[4],
        .ignore_artifacts = set[0],
        .salt_hidden = set[1],
        .parent = if (g(&given, .parent)) |p| try parentCount(ev, "cmd_args", "parent", p) else 0,
    };
    if (text[5]) |q| o.quote = try quoteStyle(ev, q);
    if (g(&given, .relative_to)) |r| o.relative_to = try relativeTo(ev, r);
    if (g(&given, .replace_regex)) |r| o.replacements = try replacements(ev, r);
    const c = try ev.arena.create(CmdArgs);
    c.* = .{};
    if (o.delimiter != null or o.format != null or o.prepend != null or o.quote != null or o.ignore_artifacts or o.salt_hidden or
        o.absolute_prefix != null or o.absolute_suffix != null or o.parent != 0 or o.relative_to != null or o.replacements.len != 0)
    {
        const kept = try ev.arena.create(Options);
        kept.* = o;
        c.options = kept;
    }
    for (args.positional) |v| try addValue(ev, &c.items, v, 0);
    if (g(&given, .hidden)) |h| try addValue(ev, &c.hidden, h, 0);
    return c.toValue();
}

/// The string of the option `name`, or null when it is not given or None.
fn optString(ev: *Eval, name: []const u8, v: ?Value) Error!?[]const u8 {
    const x = v orelse return null;
    if (x != .string) return eval.args.wrongType(ev, "cmd_args", name, x, "str");
    return x.string;
}

fn flag(ev: *Eval, name: []const u8, v: ?Value) Error!bool {
    const x = v orelse return false;
    if (x != .bool) return eval.args.wrongType(ev, "cmd_args", name, x, "bool");
    return x.bool;
}

/// A count of directories, a `u32` in Buck2: a negative int, or one past 32 bits, is refused with starlark-rust's words.
fn parentCount(ev: *Eval, func: []const u8, name: []const u8, v: Value) Error!u32 {
    if (v != .int) return eval.args.wrongType(ev, func, name, v, "int");
    const n = eval.int.toI64(v.int) orelse -1;
    return std.math.cast(u32, n) orelse ev.fail("Integer value is too big to fit in u32: {}", &.{.{ .v = v }});
}

fn quoteStyle(ev: *Eval, s: []const u8) Error!QuoteStyle {
    if (std.mem.eql(u8, s, "shell")) return .shell;
    return ev.fail("Unknown quoting style `{}`", &.{.{ .s = s }});
}

/// The type of an origin of `relative_to`, as a refusal names it.
const origin_text = "Artifact | OutputArtifact";

/// `relative_to`: an origin, or a tuple of an origin and a count of directories.
fn relativeTo(ev: *Eval, v: Value) Error!RelativeTo {
    if (isOrigin(v)) return .{ .origin = v, .parent = 0 };
    if (v == .tuple and v.tuple.len == 2 and isOrigin(v.tuple[0])) {
        return .{ .origin = v.tuple[0], .parent = try parentCount(ev, "cmd_args", "relative_to", v.tuple[1]) };
    }
    return eval.args.wrongType(ev, "cmd_args", "relative_to", v, origin_text ++ " | (" ++ origin_text ++ ", int)");
}

fn isOrigin(v: Value) bool {
    return Artifact.fromValue(v) != null or OutputArtifact.fromValue(v) != null;
}

const regex_text = "(str, str) | list[(str, str)]";

/// `replace_regex`: one `(pattern, replacement)` tuple or a list of them, each pattern compiled.
fn replacements(ev: *Eval, v: Value) Error![]const Replacement {
    const pairs: []const Value = switch (v) {
        .tuple => &.{v},
        .list => |l| l.items.items,
        else => return eval.args.wrongType(ev, "cmd_args", "replace_regex", v, regex_text),
    };
    const out = try ev.arena.alloc(Replacement, pairs.len);
    for (pairs, out) |p, *r| {
        if (p != .tuple or p.tuple.len != 2 or p.tuple[0] != .string or p.tuple[1] != .string) {
            return eval.args.wrongType(ev, "cmd_args", "replace_regex", v, regex_text);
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

// ---------------------------------------------------------------------------------------------------------------------------------
// The value.

pub const kind: eval.value.HostKind = .{
    .name = "cmd_args",
    .repr = write,
    .freeze = freeze,
    .attr = attr,
    .attr_names = attrNames,
    .json = json,
};

fn of(ptr: *const anyopaque) *CmdArgs {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

/// `cmd_args(<items>, hidden=[<values>], <option>=<value>, ...)`, as Buck2's `Display` writes it.
fn write(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const c = of(ptr);
    try w.writeAll("cmd_args(");
    var first = true;
    for (c.items.items) |v| {
        try separate(w, &first);
        try eval.value.writeRepr(w, v, depth + 1);
    }
    if (c.hidden.items.len != 0) {
        try separate(w, &first);
        try w.writeAll("hidden=[");
        for (c.hidden.items, 0..) |v, i| {
            if (i != 0) try w.writeAll(", ");
            try eval.value.writeRepr(w, v, depth + 1);
        }
        try w.writeAll("]");
    }
    if (c.options) |o| try writeOptions(w, o, &first, depth);
    try w.writeAll(")");
}

fn separate(w: *Writer, first: *bool) Writer.Error!void {
    if (!first.*) try w.writeAll(", ");
    first.* = false;
}

/// The options that are set, in Buck2's order (`iter_fields_display`).
fn writeOptions(w: *Writer, o: *const Options, first: *bool, depth: usize) Writer.Error!void {
    if (o.relative_to) |r| {
        try separate(w, first);
        try w.writeAll("relative_to=");
        try eval.value.writeRepr(w, r.origin, depth + 1);
        if (r.parent != 0) try w.print(", relative_to_parent={d}", .{r.parent});
    }
    try stringOption(w, first, "absolute_prefix", o.absolute_prefix);
    try stringOption(w, first, "absolute_suffix", o.absolute_suffix);
    if (o.parent != 0) {
        try separate(w, first);
        try w.print("parent={d}", .{o.parent});
    }
    if (o.ignore_artifacts) {
        try separate(w, first);
        try w.writeAll("ignore_artifacts=True");
    }
    if (o.salt_hidden) {
        try separate(w, first);
        try w.writeAll("experimental_salt_hidden=True");
    }
    try stringOption(w, first, "delimiter", o.delimiter);
    try stringOption(w, first, "format", o.format);
    try stringOption(w, first, "prepend", o.prepend);
    if (o.quote != null) {
        try separate(w, first);
        try w.writeAll("quote=\"shell\"");
    }
    if (o.replacements.len == 0) return;
    try separate(w, first);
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

fn stringOption(w: *Writer, first: *bool, name: []const u8, v: ?[]const u8) Writer.Error!void {
    const s = v orelse return;
    try separate(w, first);
    try w.print("{s}=", .{name});
    try eval.value.writeQuoted(w, s);
}

fn freeze(ptr: *const anyopaque) void {
    const c = of(ptr);
    if (c.frozen) return;
    c.frozen = true;
    for (c.items.items) |v| eval.value.freeze(v);
    for (c.hidden.items) |v| eval.value.freeze(v);
}

/// What `json.encode` writes for a `cmd_args` (Buck2's `Serialize`): its items and hidden values as their text, and its options, every
/// field of them, or None.
fn json(ev: *Eval, ptr: *const anyopaque) Error!Value {
    const c = of(ptr);
    const options: Value = if (c.options) |o| try optionsJson(ev, o) else .none;
    return structOf(ev, &.{ "items", "hidden", "options" }, &.{ try reprList(ev, c.items.items), try reprList(ev, c.hidden.items), options });
}

fn reprList(ev: *Eval, xs: []const Value) Error!Value {
    const l = try eval.ops.newList(ev, xs.len);
    for (xs) |x| l.items.appendAssumeCapacity(.{ .string = try eval.value.toRepr(ev, x) });
    return .{ .list = l };
}

fn structOf(ev: *Eval, names: []const []const u8, values: []const Value) Error!Value {
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = names, .values = try ev.arena.dupe(Value, values) };
    return .{ .structure = s };
}

fn orNone(s: ?[]const u8) Value {
    return if (s) |x| .{ .string = x } else .none;
}

fn optionsJson(ev: *Eval, o: *const Options) Error!Value {
    const relative: Value = if (o.relative_to) |r| .{ .tuple = try ev.arena.dupe(Value, &.{ .{ .string = try eval.value.toRepr(ev, r.origin) }, Value.of(r.parent) }) } else .none;
    const pairs = try eval.ops.newList(ev, o.replacements.len);
    for (o.replacements) |r| pairs.items.appendAssumeCapacity(.{ .tuple = try ev.arena.dupe(Value, &.{ .{ .string = r.pattern }, .{ .string = r.replacement } }) });
    return structOf(ev, &.{ "relative_to", "absolute_prefix", "absolute_suffix", "parent", "ignore_artifacts", "salt_hidden", "delimiter", "format", "prepend", "quote", "replacements" }, &.{
        relative,
        orNone(o.absolute_prefix),
        orNone(o.absolute_suffix),
        Value.of(o.parent),
        .{ .bool = o.ignore_artifacts },
        .{ .bool = o.salt_hidden },
        orNone(o.delimiter),
        orNone(o.format),
        orNone(o.prepend),
        if (o.quote != null) .{ .string = "Shell" } else .none,
        .{ .list = pairs },
    });
}

const b_add: eval.value.Builtin = .{ .name = "add", .call = add };
const b_relative_to: eval.value.Builtin = .{ .name = "relative_to", .call = relativeToMethod };
const b_copy: eval.value.Builtin = .{ .name = "copy", .call = copy };

fn attr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const c = of(ptr);
    if (std.mem.eql(u8, name, "add")) return try bound(ev, c, &b_add);
    if (std.mem.eql(u8, name, "relative_to")) return try bound(ev, c, &b_relative_to);
    if (std.mem.eql(u8, name, "copy")) return try bound(ev, c, &b_copy);
    if (std.mem.eql(u8, name, "inputs")) return try inputsOf(ev, c.toValue());
    if (std.mem.eql(u8, name, "outputs")) return try outputsOf(ev, c.toValue());
    return null;
}

fn attrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "add", "copy", "inputs", "outputs", "relative_to" };
}

fn bound(ev: *Eval, c: *const CmdArgs, method: *const eval.value.Builtin) Error!Value {
    const b = try ev.arena.create(eval.value.Bound);
    b.* = .{ .receiver = c.toValue(), .method = method };
    return .{ .bound = b };
}

/// The `cmd_args` a method is called on, refused once frozen.
fn mutable(ev: *Eval, self: ?Value) Error!*CmdArgs {
    const c = CmdArgs.fromValue(self.?).?;
    if (c.frozen) return ev.fail("Immutable", &.{});
    return c;
}

fn add(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const c = try mutable(ev, self);
    try args.noNamed(ev, "add");
    for (args.positional) |v| try addValue(ev, &c.items, v, 0);
    return c.toValue();
}

fn relativeToMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const c = try mutable(ev, self);
    const ps = [_]eval.args.Param{ .{ .name = "directory", .required = true, .positional_only = true }, .{ .name = "parent", .named_only = true } };
    var given: [ps.len]?Value = undefined;
    try eval.args.bind(ev, "relative_to", args, &ps, &given);
    const d = given[0].?;
    if (!isOrigin(d)) return eval.args.wrongType(ev, "relative_to", "directory", d, origin_text);
    const parent = if (given[1]) |p| try parentCount(ev, "relative_to", "parent", p) else 0;
    const o = c.options orelse made: {
        const n = try ev.arena.create(Options);
        n.* = .{};
        c.options = n;
        break :made n;
    };
    o.relative_to = .{ .origin = d, .parent = parent };
    return c.toValue();
}

fn copy(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "copy", 0, 0);
    const c = CmdArgs.fromValue(self.?).?;
    const n = try ev.arena.create(CmdArgs);
    n.* = .{};
    try n.items.appendSlice(ev.arena, c.items.items);
    try n.hidden.appendSlice(ev.arena, c.hidden.items);
    if (c.options) |o| {
        const kept = try ev.arena.create(Options);
        kept.* = o.*;
        n.options = kept;
    }
    return n.toValue();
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

/// One input as a walk meets it: the artifact, what the command needs of it, and whether it was met in a `hidden` list.
pub const Met = struct {
    artifact: *const Artifact,
    requires: Requires,
    hidden: bool,
};

/// What a walk collects (`walk`): the inputs and the output artifacts in the order it met them, each once (one artifact met twice is
/// one input: the stronger need, and hidden only when both were).
pub const Collected = struct {
    inputs: std.ArrayList(Met) = .empty,
    outputs: std.ArrayList(*const OutputArtifact) = .empty,

    fn input(c: *Collected, a: Allocator, m: Met) Allocator.Error!void {
        for (c.inputs.items) |*x| {
            if (!std.mem.eql(u8, x.artifact.key, m.artifact.key)) continue;
            if (@intFromEnum(m.requires) < @intFromEnum(x.requires)) x.requires = m.requires;
            x.hidden = x.hidden and m.hidden;
            return;
        }
        try c.inputs.append(a, m);
    }

    fn output(c: *Collected, a: Allocator, o: *const OutputArtifact) Allocator.Error!void {
        for (c.outputs.items) |x| {
            if (std.mem.eql(u8, x.key, o.key)) return;
        }
        try c.outputs.append(a, o);
    }
};

/// A scope the walk is in, innermost first: a `hidden` list (whose inputs are needed for their digest only when it is salted), or the
/// arguments of an `ignore_artifacts` scope, which keeps only the inputs whose path is made from their content (Buck2's
/// `MapProperties` and `PathOnlyVisitor`).
const Scope = struct {
    kind: union(enum) { hidden: bool, path_only: *std.ArrayList([]const u8) },
    up: ?*const Scope,
};

/// Collects into `into` what the argument `v` (any value `isArg` takes) reads and writes. An output read before an action binds it is
/// refused (artifact.zig, `input`); so is a value nested more than `max_nesting` deep.
pub fn walk(ev: *Eval, v: Value, into: *Collected) Error!void {
    return visit(ev, v, null, into, 0);
}

fn visit(ev: *Eval, v: Value, scope: ?*const Scope, into: *Collected, depth: usize) Error!void {
    if (depth == eval.value.max_nesting) return ev.fail("cmd_args: arguments nested more than {} deep", &.{.{ .u = eval.value.max_nesting }});
    if (Artifact.fromValue(v)) |x| return visitInput(ev, x, scope, into);
    if (OutputArtifact.fromValue(v)) |o| {
        var s = scope;
        while (s) |x| : (s = x.up) if (x.kind == .path_only) return;
        return into.output(ev.arena, o);
    }
    if (runInfo(v)) |i| return visit(ev, i.values[0], scope, into, depth + 1);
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
    _ = try artifact.input(ev, x.toValue());
    // A path the command only needs from a hidden list is needed by nothing (Buck2's `SimpleCommandLineArtifactVisitor`).
    if (m.requires == .path and m.hidden) return;
    try into.input(ev.arena, m);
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

/// What `inputs` gives: the inputs of a `cmd_args`, the hidden ones too.
pub const Inputs = struct {
    artifacts: []const *const Artifact,

    pub fn fromValue(v: Value) ?*const Inputs {
        if (v != .host or v.host.kind != &inputs_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

pub const inputs_kind: eval.value.HostKind = .{ .name = "CommandLineInputs", .repr = writeInputs, .len = inputsLen, .equals = inputsEquals };

fn inputsOf(ev: *Eval, v: Value) Error!Value {
    var c: Collected = .{};
    try walk(ev, v, &c);
    return inputsValue(ev, c.inputs.items);
}

/// A `CommandLineInputs` of the inputs `met`.
pub fn inputsValue(ev: *Eval, met: []const Met) Error!Value {
    const xs = try ev.arena.alloc(*const Artifact, met.len);
    for (met, xs) |m, *x| x.* = m.artifact;
    const i = try ev.arena.create(Inputs);
    i.* = .{ .artifacts = xs };
    return .{ .host = .{ .kind = &inputs_kind, .ptr = i } };
}

fn inputsOfPtr(ptr: *const anyopaque) *const Inputs {
    return @ptrCast(@alignCast(ptr));
}

/// `command_line_inputs(<artifact>, ...)`, in the order they were met.
fn writeInputs(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    try w.writeAll("command_line_inputs(");
    for (inputsOfPtr(ptr).artifacts, 0..) |x, i| {
        if (i != 0) try w.writeAll(", ");
        try eval.value.writeRepr(w, x.toValue(), depth + 1);
    }
    try w.writeAll(")");
}

fn inputsLen(_: *Eval, ptr: *const anyopaque) Error!u64 {
    return inputsOfPtr(ptr).artifacts.len;
}

/// Equal to another `CommandLineInputs` of the same artifacts, in any order (each holds an artifact once).
fn inputsEquals(_: *Eval, ptr: *const anyopaque, other: Value) Error!bool {
    const x = inputsOfPtr(ptr).artifacts;
    const y = (Inputs.fromValue(other) orelse return false).artifacts;
    if (x.len != y.len) return false;
    for (x) |a| {
        for (y) |b| {
            if (std.mem.eql(u8, a.key, b.key)) break;
        } else return false;
    }
    return true;
}

fn outputsOf(ev: *Eval, v: Value) Error!Value {
    var c: Collected = .{};
    try walk(ev, v, &c);
    const l = try eval.ops.newList(ev, c.outputs.items.len);
    for (c.outputs.items) |o| l.items.appendAssumeCapacity(o.toValue());
    return .{ .list = l };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// RunInfo.

/// The default of `RunInfo.args`: an empty list, which the call makes a new `cmd_args` of.
var no_args: eval.value.List = .{ .frozen = true };

/// `RunInfo(args = [])`: a builtin provider whose `args`, given by position or by name, is always a new `cmd_args` of what was given
/// (Buck2's `StarlarkCmdArgs::try_from_value`).
pub const run_info: provider.Provider = .{
    .name = "RunInfo",
    .file = "",
    .builtin = true,
    .fields = &.{.{ .name = "args", .ty = &eval.types.any, .default = .{ .list = &no_args }, .coerce = make, .positional = true }},
};

/// A new `cmd_args` of the arguments `v` (an argument or a list of them), refused as `cmd_args()` refuses another value.
pub fn make(ev: *Eval, v: Value) Error!Value {
    const c = try ev.arena.create(CmdArgs);
    c.* = .{};
    try addValue(ev, &c.items, v, 0);
    return c.toValue();
}
