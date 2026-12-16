//! The value of `attrs.arg` (Buck2's `StringWithMacros`, app/buck2_node/src/attrs/attr_type/arg.rs and arg/parser.rs, and its coercion,
//! app/buck2_interpreter_for_build/src/attrs/coerce/attr_type/arg.rs, at facebook/buck2 commit 5b3b13d3eacefe325bf971369197e33c5f4b3968,
//! the commit of the buck2 release of tools/buck2): the string read into its parts, each a literal or a macro, with Buck2's texts.
//!
//! **The parser** (`parse`, Buck2's `parse_macros`). A macro starts at a `$(` preceded by an even number of `$`, counting back to the
//! last byte that is not one (so `$$(x)` is the text `$$(x)` and `$$$(x)` the text `$$` and a macro), and not by a `\`: `\$(` starts an escaped
//! section, whose `\` is dropped and which runs to its matching `)`, the parentheses in it counted. In a macro, an `@` before the type
//! writes the macro's value to a file (`write_to_file`); the type is one or more of `[a-zA-Z0-9_-]`, ended by whitespace (Unicode's) or
//! `)`; then its arguments, separated by ASCII whitespace, until the `)`. An argument in `'...'` or `"..."` runs to the first matching
//! quote that no `\` escapes; any other runs to whitespace or a `)`, past both while it has more `(` than `)` (`deps(:t, 1)` is one
//! argument, `deps(:t)x` two). A `\` in an argument escapes the character after it, which is kept, the `\` dropped. A string that does
//! not parse is refused with Buck2's text: `E:<why>`, then `    V:` and up to 60 bytes of the string, starting 15 before where it failed,
//! then `    M:` and a `^` under each byte from there, each line ended by a newline; the cuts are moved back to the start of a UTF-8
//! character. The reasons: ``Unfinished quoted arg, expected a `"` `` (or `'`), `Unfinished non-quoted arg`, `Unfinished macro
//! invocation`, `Invalid character in macro type, expected [a-zA-Z0-9_]`, ``Unfinished macro type, expected a ' ' or ')'`` and `Macro
//! type was missing`.
//!
//! **The macros** (`coerce`, Buck2's `coerce_item` of `ArgAttrType`), by type and number of arguments, the first that applies:
//!
//! | macro | value | its dependency |
//! |---|---|---|
//! | `location t` or `location-platform t` (one argument) | `location` | `t`, a `dep` |
//! | `location_exec t` | `location` | `t`, an `exec_dep` |
//! | `location_toolchain t` | `location` | `t`, a `toolchain_dep` |
//! | `exe t` | `exe` | `t`, an `exec_dep` |
//! | `exe_target t` | `exe` | `t`, a `dep` |
//! | `source path` | `source` | the file or directory of the package |
//! | `query_targets q`, `query_outputs q`, `query_targets_and_outputs [sep] q` | `query` (kept as written: its evaluation comes with the query in analysis) | none yet |
//! | `name` (no argument) | `unkeyed`, a user's placeholder a dependency's `TemplatePlaceholderInfo` names | none |
//! | `name t` or `name t arg`, `name` not `classpath_abi`, `maven_coords`, `output` or `query_paths` | `keyed`, looked up in `t`'s `TemplatePlaceholderInfo` | `t`, a `dep` |
//!
//! Anything else is refused: ``Unrecognized macro `<name>` (with <n> args). If this is shell command substitution rather than a buck
//! macro, escape it as `\$(<name> ...)` ``. A macro taking one target with another number of arguments is refused with ``Expected a
//! single target label argument. Got `[<arg>, ...]` ``, `source` with ``Expected a single path argument. Got `<arg>, ...` ``, a query
//! with ``Incorrect number of args to macro `<type>` (had <n> args)``. A label is read as an `attrs.dep` reads one (deps.zig, `parse`),
//! a path as an `attrs.source` path with directories allowed (deps.zig, `sourcePath`).
//!
//! **The value** (`Arg`): its parts, and Buck2's text of it (its `Display`): each literal as it is, each macro `$(<@><macro>)` with the
//! macro written `location <label>`, `location_exec <label>`, `location_toolchain <label>`, `exe <label>`, `exe_target <label>`,
//! `src <path>`, `<query type>[ '<sep>'] <query>`, `<name>` or `<name> <label>[ <arg>]`, each label in full (`root//pkg:t`, and once
//! configured `root//pkg:t (<cfg>)`). A string with no macro is one literal; `concat` joins the parts of its values, each kept apart, as
//! Buck2's `concat` does. Two values are equal when their parts are; the canonical text (`writeCanonical`) is `arg(<part>, ...)`, a
//! literal in Starlark's quotes and a macro by its kind and fields, so that two values are written alike only when they are equal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const types = @import("types.zig");
const node_value = @import("node_value.zig");
const coerce_ = @import("coerce.zig");
const deps = @import("deps.zig");
const LabelValue = node_value.LabelValue;
const SourceFile = node_value.SourceFile;
const Ctx = coerce_.Ctx;
const Error = coerce_.Error;

/// A value of `attrs.arg`: its parts in order, and Buck2's text of it.
pub const Arg = struct {
    parts: []const Part,
    /// Buck2's text of the value (the module comment), with no quotes.
    text: []const u8,

    /// The value of `parts`, its text made from them.
    pub fn make(a: Allocator, parts: []const Part) Allocator.Error!*const Arg {
        var out: Writer.Allocating = .init(a);
        for (parts) |p| p.writeDisplay(&out.writer) catch return error.OutOfMemory;
        const arg = try a.create(Arg);
        arg.* = .{ .parts = parts, .text = out.written() };
        return arg;
    }

    /// The values `xs` joined: their parts in order (Buck2's `StringWithMacros::concat`).
    pub fn concat(a: Allocator, xs: []const *const Arg) Allocator.Error!*const Arg {
        var parts: std.ArrayList(Part) = .empty;
        for (xs) |x| try parts.appendSlice(a, x.parts);
        return make(a, parts.items);
    }

    /// The text of the value when it is one literal (Buck2's `downcast_str`), else null.
    pub fn literal(arg: *const Arg) ?[]const u8 {
        if (arg.parts.len != 1) return null;
        return switch (arg.parts[0]) {
            .literal => |s| s,
            .macro => null,
        };
    }

    pub fn eql(x: *const Arg, y: *const Arg) bool {
        if (x.parts.len != y.parts.len) return false;
        for (x.parts, y.parts) |p, q| if (!p.eql(q)) return false;
        return true;
    }

    /// The canonical text (the module comment).
    pub fn writeCanonical(arg: *const Arg, w: *Writer) Writer.Error!void {
        try w.writeAll("arg(");
        for (arg.parts, 0..) |p, i| {
            if (i != 0) try w.writeAll(", ");
            try p.writeCanonical(w);
        }
        try w.writeByte(')');
    }
};

/// A part of a value: a literal, or a macro.
pub const Part = union(enum) {
    literal: []const u8,
    macro: Macro,

    pub fn eql(p: Part, q: Part) bool {
        if (std.meta.activeTag(p) != std.meta.activeTag(q)) return false;
        return switch (p) {
            .literal => |s| std.mem.eql(u8, s, q.literal),
            .macro => |m| m.eql(q.macro),
        };
    }

    /// Buck2's text of the part: a literal as it is, a macro `$(<@><macro>)`.
    pub fn writeDisplay(p: Part, w: *Writer) Writer.Error!void {
        switch (p) {
            .literal => |s| try w.writeAll(s),
            .macro => |m| {
                try w.writeAll(if (m.write_to_file) "$(@" else "$(");
                try m.what.writeDisplay(w);
                try w.writeByte(')');
            },
        }
    }

    fn writeCanonical(p: Part, w: *Writer) Writer.Error!void {
        switch (p) {
            .literal => |s| try eval.value.writeQuoted(w, s),
            .macro => |m| {
                if (m.write_to_file) try w.writeAll("write_to_file(");
                try m.what.writeCanonical(w);
                if (m.write_to_file) try w.writeByte(')');
            },
        }
    }
};

/// A macro: what it names, and whether its value is written to a file (`$(@...)`).
pub const Macro = struct {
    write_to_file: bool = false,
    what: What,

    fn eql(m: Macro, n: Macro) bool {
        return m.write_to_file == n.write_to_file and m.what.eql(n.what);
    }
};

/// A target a macro names, and the kind of dependency it is.
pub const Target = struct {
    target: LabelValue,
    kind: types.DepKind,
};

/// A user's placeholder with a target: `$(<name> <target>)` or `$(<name> <target> <arg>)`.
pub const Keyed = struct {
    name: []const u8,
    target: LabelValue,
    arg: ?[]const u8 = null,
};

/// What a query macro expands to.
pub const Expansion = enum {
    targets,
    outputs,
    targets_and_outputs,

    pub fn word(e: Expansion) []const u8 {
        return switch (e) {
            .targets => "query_targets",
            .outputs => "query_outputs",
            .targets_and_outputs => "query_targets_and_outputs",
        };
    }
};

/// A query macro: what it expands to, the separator of `query_targets_and_outputs` (null: a space), and the query as written.
pub const Query = struct {
    expansion: Expansion,
    separator: ?[]const u8 = null,
    query: []const u8,
};

/// What a macro names (the module comment's table).
pub const What = union(enum) {
    /// `$(location t)`, `$(location_exec t)`, `$(location_toolchain t)`: the outputs of `t`'s `DefaultInfo`.
    location: Target,
    /// `$(exe t)` (an `exec_dep`) and `$(exe_target t)` (a `dep`): `t`'s `RunInfo`.
    exe: Target,
    /// `$(source path)`: a file or directory of the package.
    source: *const SourceFile,
    query: Query,
    /// `$(<name>)`: the value a dependency's `TemplatePlaceholderInfo` gives `name` in `unkeyed_variables`.
    unkeyed: []const u8,
    keyed: Keyed,

    /// The target the macro names and the kind of dependency it is, or null for a macro that names none.
    pub fn dependency(w: What) ?Target {
        return switch (w) {
            .location, .exe => |x| x,
            .keyed => |k| .{ .target = k.target, .kind = .dep },
            .source, .query, .unkeyed => null,
        };
    }

    /// The macro with `l` the target it names (one `dependency` gives); configured, `l` holds the configured label's text.
    pub fn withTarget(w: What, l: LabelValue) What {
        return switch (w) {
            .location => |x| .{ .location = .{ .target = l, .kind = x.kind } },
            .exe => |x| .{ .exe = .{ .target = l, .kind = x.kind } },
            .keyed => |k| .{ .keyed = .{ .name = k.name, .target = l, .arg = k.arg } },
            .source, .query, .unkeyed => w,
        };
    }

    fn eql(x: What, y: What) bool {
        if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
        return switch (x) {
            .location => |t| t.kind == y.location.kind and t.target.eql(y.location.target),
            .exe => |t| t.kind == y.exe.kind and t.target.eql(y.exe.target),
            .source => |s| std.mem.eql(u8, s.path, y.source.path) and s.package.eql(y.source.package),
            .query => |q| q.expansion == y.query.expansion and optionalEql(q.separator, y.query.separator) and std.mem.eql(u8, q.query, y.query.query),
            .unkeyed => |n| std.mem.eql(u8, n, y.unkeyed),
            .keyed => |k| std.mem.eql(u8, k.name, y.keyed.name) and k.target.eql(y.keyed.target) and optionalEql(k.arg, y.keyed.arg),
        };
    }

    /// Buck2's text of the macro, without its `$(` and `)` (Buck2's `Display` of `MacroBase`).
    pub fn writeDisplay(x: What, w: *Writer) Writer.Error!void {
        switch (x) {
            .location => |t| try w.print("{s} {s}", .{ switch (t.kind) {
                .dep => "location",
                .exec_dep => "location_exec",
                .toolchain_dep => "location_toolchain",
            }, t.target.text }),
            .exe => |t| try w.print("{s} {s}", .{ if (t.kind == .exec_dep) "exe" else "exe_target", t.target.text }),
            .source => |s| try w.print("src {s}", .{s.path}),
            .query => |q| {
                try w.writeAll(q.expansion.word());
                if (q.expansion == .targets_and_outputs) if (q.separator) |s| try w.print(" '{s}'", .{s});
                try w.print(" {s}", .{q.query});
            },
            .unkeyed => |n| try w.writeAll(n),
            .keyed => |k| {
                try w.print("{s} {s}", .{ k.name, k.target.text });
                if (k.arg) |arg| try w.print(" {s}", .{arg});
            },
        }
    }

    fn writeCanonical(x: What, w: *Writer) Writer.Error!void {
        switch (x) {
            .location, .exe => |t| {
                try w.print("{s}({s}, ", .{ @tagName(x), t.kind.word() });
                try eval.value.writeQuoted(w, t.target.text);
                try w.writeByte(')');
            },
            .source => |s| {
                try w.writeAll("source(");
                try eval.value.writeQuoted(w, s.package.cell);
                try w.writeAll(", ");
                try eval.value.writeQuoted(w, s.package.path);
                try w.writeAll(", ");
                try eval.value.writeQuoted(w, s.path);
                try w.writeByte(')');
            },
            .query => |q| {
                try w.print("query({s}, ", .{q.expansion.word()});
                try writeOptional(w, q.separator);
                try w.writeAll(", ");
                try eval.value.writeQuoted(w, q.query);
                try w.writeByte(')');
            },
            .unkeyed => |n| {
                try w.writeAll("unkeyed(");
                try eval.value.writeQuoted(w, n);
                try w.writeByte(')');
            },
            .keyed => |k| {
                try w.writeAll("keyed(");
                try eval.value.writeQuoted(w, k.name);
                try w.writeAll(", ");
                try eval.value.writeQuoted(w, k.target.text);
                try w.writeAll(", ");
                try writeOptional(w, k.arg);
                try w.writeByte(')');
            },
        }
    }
};

fn optionalEql(a: ?[]const u8, b: ?[]const u8) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return std.mem.eql(u8, x, y);
}

fn writeOptional(w: *Writer, s: ?[]const u8) Writer.Error!void {
    if (s) |x| try eval.value.writeQuoted(w, x) else try w.writeAll("None");
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The coercion.

/// The macros Buck2 names and does not implement: never read as a user's keyed placeholder (Buck2's `UNIMPLEMENTED_MACROS`).
const unimplemented = [_][]const u8{ "classpath_abi", "maven_coords", "output", "query_paths" };

/// The value of `attrs.arg` the string `s` is (the module comment), its labels read where `ctx` reads them; or the refusal.
pub fn coerce(ctx: *Ctx, s: []const u8) Error!*const Arg {
    var why: []const u8 = "";
    const items = parse(ctx.arena, s, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unparsed => return ctx.fail("{}", &.{.{ .s = why }}),
    };
    const parts = try ctx.arena.alloc(Part, items.len);
    for (items, parts) |item, *p| p.* = switch (item) {
        .literal => |l| .{ .literal = l },
        .macro => |m| .{ .macro = .{ .write_to_file = m.write_to_file, .what = try what(ctx, m.name, m.args) } },
    };
    return Arg.make(ctx.arena, parts);
}

/// The macro `name` with `args` (the module comment's table, in its order).
fn what(ctx: *Ctx, name: []const u8, args: []const []const u8) Error!What {
    if ((is(name, "location") or is(name, "location-platform")) and args.len == 1) return .{ .location = try target(ctx, args, .dep) };
    if (is(name, "location_exec")) return .{ .location = try target(ctx, args, .exec_dep) };
    if (is(name, "location_toolchain")) return .{ .location = try target(ctx, args, .toolchain_dep) };
    if (is(name, "exe")) return .{ .exe = try target(ctx, args, .exec_dep) };
    if (is(name, "exe_target")) return .{ .exe = try target(ctx, args, .dep) };
    if (is(name, "source")) {
        if (args.len != 1) return ctx.fail("Expected a single path argument. Got `{}`", &.{.{ .s = try std.mem.join(ctx.arena, ", ", args) }});
        const v = try deps.sourcePath(ctx, args[0], true);
        return .{ .source = v.source_file };
    }
    for (std.enums.values(Expansion)) |e| {
        if (is(name, e.word())) {
            if (args.len == 0 or args.len > 2) return ctx.fail("Incorrect number of args to macro `{}` (had {} args)", &.{ .{ .s = name }, .{ .u = args.len } });
            return .{ .query = .{ .expansion = e, .separator = if (args.len == 2 and e == .targets_and_outputs) args[0] else null, .query = args[args.len - 1] } };
        }
    }
    if (args.len == 0) return .{ .unkeyed = name };
    const known = for (unimplemented) |u| {
        if (is(name, u)) break true;
    } else false;
    if (args.len > 2 or known) {
        return ctx.fail("Unrecognized macro `{}` (with {} args). If this is shell command substitution rather than a buck macro, escape it as `\\$({} ...)`", &.{ .{ .s = name }, .{ .u = args.len }, .{ .s = name } });
    }
    return .{ .keyed = .{ .name = name, .target = try deps.parse(ctx, args[0]), .arg = if (args.len == 2) args[1] else null } };
}

/// The one target of `args`, a dependency of `kind`.
fn target(ctx: *Ctx, args: []const []const u8, kind: types.DepKind) Error!Target {
    if (args.len != 1) return ctx.fail("Expected a single target label argument. Got `[{}]`", &.{.{ .s = try std.mem.join(ctx.arena, ", ", args) }});
    return .{ .target = try deps.parse(ctx, args[0]), .kind = kind };
}

fn is(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The parser.

/// An item of a parsed string: a literal, or a macro as written.
pub const Item = union(enum) {
    literal: []const u8,
    macro: Parsed,
};

/// A macro as written: `$(<@><name> <arg> ...)`, each argument unquoted and unescaped.
pub const Parsed = struct {
    write_to_file: bool,
    name: []const u8,
    args: []const []const u8,
};

pub const ParseError = error{ OutOfMemory, Unparsed };

/// Why a string does not parse.
const Fault = enum {
    unfinished_double_quoted,
    unfinished_single_quoted,
    unfinished_unquoted,
    unfinished_macro,
    invalid_type_char,
    unfinished_type,
    missing_type,

    fn text(f: Fault) []const u8 {
        return switch (f) {
            .unfinished_double_quoted => "Unfinished quoted arg, expected a `\"`",
            .unfinished_single_quoted => "Unfinished quoted arg, expected a `'`",
            .unfinished_unquoted => "Unfinished non-quoted arg",
            .unfinished_macro => "Unfinished macro invocation",
            .invalid_type_char => "Invalid character in macro type, expected [a-zA-Z0-9_]",
            .unfinished_type => "Unfinished macro type, expected a ' ' or ')'",
            .missing_type => "Macro type was missing",
        };
    }
};

/// A fault and the offset of `input` where it was found.
const Failed = struct { fault: Fault, at: usize };

/// The items of `input` (the module comment), each slice either of `input` or of `a`; or `error.Unparsed`, with `why` Buck2's text.
pub fn parse(a: Allocator, input: []const u8, why: *[]const u8) ParseError![]const Item {
    var p: Parser = .{ .a = a, .input = input };
    return p.read() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unparsed => {
            why.* = try faultText(a, input, p.failed);
            return error.Unparsed;
        },
    };
}

/// Buck2's text of the fault `f` of `input`: the reason, the window of the input, and a `^` under each byte from the fault on.
fn faultText(a: Allocator, input: []const u8, f: Failed) Allocator.Error![]const u8 {
    const start = floorChar(input, f.at -| 15);
    const end = floorChar(input, @min(input.len, start + 60));
    const pointer = f.at - start;
    const carets = (end - start) -| pointer;
    var out: Writer.Allocating = .init(a);
    const w = &out.writer;
    w.print("E:{s}\n    V:{s}\n    M:", .{ f.fault.text(), input[start..end] }) catch return error.OutOfMemory;
    w.splatByteAll(' ', pointer) catch return error.OutOfMemory;
    w.splatByteAll('^', carets) catch return error.OutOfMemory;
    w.writeByte('\n') catch return error.OutOfMemory;
    return out.written();
}

/// The greatest offset at most `i` that starts a UTF-8 character of `s` (or is its end): Rust's `floor_char_boundary`.
fn floorChar(s: []const u8, i: usize) usize {
    var k = i;
    while (k > 0 and k < s.len and s[k] & 0xC0 == 0x80) k -= 1;
    return k;
}

const Parser = struct {
    a: Allocator,
    input: []const u8,
    failed: Failed = .{ .fault = .unfinished_macro, .at = 0 },

    fn fail(p: *Parser, fault: Fault, at: usize) ParseError {
        p.failed = .{ .fault = fault, .at = at };
        return error.Unparsed;
    }

    /// Buck2's `read`: a string with no macro is one literal (the empty one too); else its literals and macros, in order.
    fn read(p: *Parser) ParseError![]const Item {
        var items: std.ArrayList(Item) = .empty;
        var at: usize = 0;
        while (true) {
            const lit = try p.literal(at);
            if (lit.text) |s| try items.append(p.a, .{ .literal = s });
            at = lit.end;
            if (at == p.input.len) break;
            const m = try p.macro(at);
            try items.append(p.a, .{ .macro = m.parsed });
            at = m.end;
            if (at == p.input.len) break;
        }
        if (items.items.len == 0) try items.append(p.a, .{ .literal = "" });
        return items.items;
    }

    const Literal = struct { text: ?[]const u8, end: usize };

    /// The literal from `start` up to the next macro (or the end), and where it ends: a `\` before each `$(` that starts an escaped
    /// section dropped (Buck2's `read_literal_opt`). null when it is empty.
    fn literal(p: *Parser, start: usize) Allocator.Error!Literal {
        const s = p.input;
        const State = union(enum) { searching, escaped, dollar, escaped_dollar, escaped_macro: usize };
        var state: State = .searching;
        var drop: std.ArrayList(usize) = .empty;
        var i = start;
        const end = while (i < s.len) : (i += 1) {
            const c = s[i];
            state = switch (state) {
                .searching => if (c == '\\') .escaped else if (c == '$') .dollar else .searching,
                .escaped => if (c == '$') .escaped_dollar else .searching,
                .dollar => if (c == '\\') .escaped else if (c == '(') break i - 1 else .searching,
                .escaped_dollar => if (c == '\\') .escaped else if (c == '(') blk: {
                    try drop.append(p.a, i - 2);
                    break :blk .{ .escaped_macro = 1 };
                } else .searching,
                .escaped_macro => |n| if (c == ')') (if (n == 1) .searching else State{ .escaped_macro = n - 1 }) else if (c == '(') State{ .escaped_macro = n + 1 } else state,
            };
        } else s.len;
        if (end == start) return .{ .text = null, .end = end };
        if (drop.items.len == 0) return .{ .text = s[start..end], .end = end };
        var out: std.ArrayList(u8) = .empty;
        var from = start;
        for (drop.items) |d| {
            try out.appendSlice(p.a, s[from..d]);
            from = d + 1;
        }
        try out.appendSlice(p.a, s[from..end]);
        return .{ .text = out.items, .end = end };
    }

    const Read = struct { parsed: Parsed, end: usize };

    /// The macro at `start` (a `$(`) and where it ends (Buck2's `read_macro`).
    fn macro(p: *Parser, start: usize) ParseError!Read {
        const s = p.input;
        var at = start + 2;
        const write_to_file = at < s.len and s[at] == '@';
        if (write_to_file) at += 1;
        const name_end = try p.macroType(at);
        const name = s[at..name_end];
        at = asciiSpace(s, name_end);
        var args: std.ArrayList([]const u8) = .empty;
        while (at < s.len) {
            if (s[at] == ')') return .{ .parsed = .{ .write_to_file = write_to_file, .name = name, .args = args.items }, .end = at + 1 };
            const arg = try p.argument(at);
            try args.append(p.a, arg.text);
            at = asciiSpace(s, arg.end);
        }
        return p.fail(.unfinished_macro, start);
    }

    /// The end of the macro type at `start`: whitespace or a `)` ends it, and each byte before must be `[a-zA-Z0-9_-]` (Buck2's
    /// `read_macro_type`).
    fn macroType(p: *Parser, start: usize) ParseError!usize {
        const s = p.input;
        var i = start;
        while (i < s.len) {
            if (s[i] == ')') break;
            const n = unicodeSpace(s[i..]);
            if (n != 0) break;
            i += 1;
        } else return p.fail(.unfinished_type, start);
        if (i == start) return p.fail(.missing_type, start);
        for (s[start..i], start..) |c, k| {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return p.fail(.invalid_type_char, k);
        }
        return i;
    }

    const Argument = struct { text: []const u8, end: usize };

    /// The argument at `start` and where it ends (Buck2's `read_macro_arg`).
    fn argument(p: *Parser, start: usize) ParseError!Argument {
        const s = p.input;
        const c = s[start];
        if (c == '\'' or c == '"') {
            const from = start + 1;
            var escapes = false;
            var i = from;
            while (i < s.len) : (i += 1) {
                if (s[i] == c) return .{ .text = try p.unescaped(s[from..i], escapes), .end = i + 1 };
                if (s[i] == '\\') {
                    escapes = true;
                    i += 1;
                }
            }
            return p.fail(if (c == '"') .unfinished_double_quoted else .unfinished_single_quoted, from);
        }
        var escapes = false;
        var open: usize = 0;
        var i = start;
        while (i < s.len) : (i += 1) {
            switch (s[i]) {
                ')' => if (open == 0) break else {
                    open -= 1;
                },
                '(' => open += 1,
                '\\' => {
                    escapes = true;
                    i += 1;
                },
                else => if (isAsciiSpace(s[i]) and open == 0) break,
            }
        } else return p.fail(.unfinished_unquoted, start);
        return .{ .text = try p.unescaped(s[start..i], escapes), .end = i };
    }

    /// `s` with each `\` dropped and the byte after it kept (Buck2's `unescape`); `s` itself when it holds none.
    fn unescaped(p: *Parser, s: []const u8, escapes: bool) Allocator.Error![]const u8 {
        if (!escapes) return s;
        var out: std.ArrayList(u8) = .empty;
        var escaped = false;
        for (s) |c| {
            if (escaped) {
                try out.append(p.a, c);
                escaped = false;
            } else if (c == '\\') {
                escaped = true;
            } else try out.append(p.a, c);
        }
        return out.items;
    }
};

/// Rust's `is_ascii_whitespace`: space, tab, newline, form feed, carriage return.
fn isAsciiSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == 0x0C or c == '\r';
}

/// The offset of `s` past the ASCII whitespace at `start`.
fn asciiSpace(s: []const u8, start: usize) usize {
    var i = start;
    while (i < s.len and isAsciiSpace(s[i])) i += 1;
    return i;
}

/// The length of the whitespace character (Rust's `char::is_whitespace`, Unicode's White_Space) `s` starts with, or 0.
fn unicodeSpace(s: []const u8) usize {
    const c = s[0];
    if (c < 0x80) return @intFromBool((c >= 0x09 and c <= 0x0D) or c == ' ');
    const n = std.unicode.utf8ByteSequenceLength(c) catch return 0;
    if (n > s.len) return 0;
    const cp = std.unicode.utf8Decode(s[0..n]) catch return 0;
    return switch (cp) {
        0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 => n,
        else => 0,
    };
}
