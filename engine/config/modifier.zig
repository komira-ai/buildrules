//! Configuration modifiers: the configuration constructor a repository's root package file sets, called to configure a target and an
//! exec dep, as Buck2 has it at the commit config.zig names (app/buck2_cfg_constructor, app/buck2_node/src/modifiers.rs and
//! cfg_constructor.rs, app/buck2_configured/src/target_platform_resolution.rs and execution.rs), with Buck2's texts.
//!
//! **The constructor.** The root package file of the root cell may call `set_cfg_constructor(stage0, stage1, key, aliases, extra_data)`
//! (engine/rule's package_file.zig). With none, every configuration is left as it is. With one, a target asked for by a command is
//! configured as Buck2's `eval_cfg_constructor` configures it (`targetConfiguration`):
//!
//! 1. a target of a configuration rule is left as it is;
//! 2. a target whose `metadata` has the constructor's `key` is refused, ``Target `<label>` sets `metadata["buck.cfg_modifiers"]` which is
//!    no longer supported. Use the first-class `modifiers` attribute instead.``;
//! 3. the package modifiers are the package value `buck.cfg_modifiers` of the target's package (`set_modifiers`), when a package file
//!    set it; the target modifiers are its `modifiers` attribute, when it is neither `None` nor empty; with neither, and no modifier
//!    of the command line (the engine takes none), the configuration is left as it is;
//! 4. `stage0` is called with `legacy_platform` (the configuration as a `PlatformInfo`, `None` when it is not bound),
//!    `package_modifiers`, `target_modifiers`, `cli_modifiers`, `rule_name` (the name of the target's rule), `aliases`, `extra_data`
//!    and `configuring_exec_dep`, all named. It returns a tuple of the labels of the configuration targets it needs (a list or a tuple
//!    of strings) and a value it passes on;
//! 5. each label is read in the root cell, and must name a target of a configuration rule, else ``Parameter `refs` to post-constraint
//!    analysis function must only contain configuration rules. <label> is not a configuration rule.``;
//! 6. `stage1` is called with `refs`, a dict of each label as `stage0` wrote it to the providers of its target, and `params`, the value
//!    `stage0` passed on. It returns the `PlatformInfo` whose configuration the target takes (transition.zig reads it).
//!
//! A refusal on the way starts with ``Resolving modifiers for target `<label>` `` (``Resolving modifiers for exec dep target `<label>` ``
//! for an exec dep), except that a root package file that fails is refused as ``Error evaluating the package files of `<root cell>//` ``
//! and its error, for every target alike. Soft errors a refused answer reported stay reported. An exec dep, built for the
//! configuration of its target's execution platform, takes the configuration the constructor gives for that one (`execDepConfiguration`), `configuring_exec_dep` true and `cli_modifiers` the platform's constraint
//! values in the order of their settings: a platform's constraints are above every modifier. An execution platform with no constraint is
//! a configuration with no command-line modifier, which step 3 may leave as it is. The constructor runs in the session of the root
//! package file; each answer is kept by what it was given, and the constructor is called once for each.
//!
//! **The modifiers** a constructor is given are those of the package or the target read by Buck2's grammar and written back
//! (`Modifier`), a value of their own that the constructor may change: a string is a modifier, the label of a constraint, read in the
//! root cell and written as `cell//package:name`; a dict whose `_type` is `ModifiersMatch` is a match, its keys modifiers too, written
//! in the order of their text, the first of two keys that name one label kept, then `DEFAULT`, then `_type`. A package's modifiers are a
//! list of `TaggedModifiers` dicts (what the prelude's `set_cfg_modifiers` writes): each its `location`, its `modifiers` and its
//! `rule_name`. What does not fit is kept as it was written, and reported: a string that is not a label as ``Modifier is not a target
//! label: `<text>` ``, anything else as ``Modifier does not fit the modifier grammar: `<JSON>` `` (the value's compact JSON, the keys of
//! each object sorted), each a soft error of the category `cfg_modifier_unresolvable` (`Graph.soft_errors`), in the order the grammar
//! reads them: a package's before a target's.
//!
//! **The natives** of the prelude's modifier files that no other module gives, globals of every file:
//!
//! | native | what it does |
//! |---|---|
//! | `call_stack_frame(n, /)` | the `n`th call being run, innermost first (the call of `call_stack_frame` itself is 0), a struct of `func_name` and `module_path` (the file whose code made the call); `None` past the outermost |
//! | `dedupe(val, /)` | the list of the items of `val` (a list or a tuple), each value once: the same value, not an equal one, is dropped |
//! | `soft_error(category, message, /, *, quiet=None, stack=None)` | fails, as Buck2 outside Meta does: ``Error produced by Starlark: <category>: <message>``. The category must start with `starlark_` (``soft_error originated from starlark should have category starting with `starlark_`, got: `<category>` ``) and be lower snake case (``Invalid category, must be lower_snake_case, got `<category>` ``) |

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const labels = @import("labels");
const rule = @import("rule");
const data = @import("data.zig");
const graph = @import("graph.zig");
const transition = @import("transition.zig");
const Graph = graph.Graph;
const Error = graph.Error;
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const EvalError = eval.interp.Error;
const Args = eval.value.Args;
const CfgConstructor = rule.package_file.CfgConstructor;

/// The category of the soft error of a modifier that does not fit the grammar.
pub const unresolvable = "cfg_modifier_unresolvable";

/// A modifier as Buck2's grammar reads one (`Modifier`).
pub const Modifier = union(enum) {
    none,
    /// A label, written as `cell//package:name`.
    constraint: []const u8,
    /// A string that is not a label, as it was written.
    invalid: []const u8,
    /// A value that fits no form of the grammar, as it was written.
    malformed: Value,
    list: []const Modifier,
    match: Match,
    group: Group,

    pub const Match = struct { entries: []const Entry, default: ?*const Modifier };
    pub const Entry = struct { key: Key, value: Modifier };
    pub const Key = union(enum) { constraint: []const u8, invalid: []const u8 };
    pub const Group = struct { location: Location, rule_name: ?[]const u8, modifiers: *const Modifier };
    pub const Location = union(enum) { target, package: []const u8 };
};

/// Reads modifiers: labels in the root cell.
pub const Parser = struct {
    a: Allocator,
    resolver: *const labels.Resolver,

    /// The label `s` names, as Buck2 writes it, or null when it names none.
    fn label(p: Parser, s: []const u8) Allocator.Error!?[]const u8 {
        var lf: labels.Failure = .{};
        const l = p.resolver.label(p.a, s, .absolute, .{ .cell = p.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return null,
        };
        return try l.text(p.a);
    }

    fn modifierOf(p: Parser, s: []const u8) Allocator.Error!Modifier {
        return if (try p.label(s)) |l| .{ .constraint = l } else .{ .invalid = s };
    }

    /// A target's `modifiers` (Buck2's `parse_list`): `None`, or a list of modifiers.
    pub fn list(p: Parser, v: Value) Allocator.Error!Modifier {
        if (v == .none) return .none;
        const items = itemsOf(v) orelse return .{ .malformed = v };
        const out = try p.a.alloc(Modifier, items.len);
        for (items, out) |x, *o| o.* = try p.modifier(x);
        return .{ .list = out };
    }

    /// A package's modifiers (Buck2's `CfgModifiers::from_package`): a list of groups.
    pub fn package(p: Parser, v: Value) Allocator.Error!Modifier {
        const items = itemsOf(v) orelse return .{ .malformed = v };
        const out = try p.a.alloc(Modifier, items.len);
        for (items, out) |x, *o| o.* = try p.group(x);
        return .{ .list = out };
    }

    fn modifier(p: Parser, v: Value) Allocator.Error!Modifier {
        if (v == .none) return .none;
        if (v == .string) return p.modifierOf(v.string);
        const d = tagged(v, "ModifiersMatch") orelse return .{ .malformed = v };
        const keys = try p.a.alloc([]const u8, d.map.count());
        for (d.map.keys(), keys) |k, *o| o.* = k.value.string;
        std.mem.sort([]const u8, keys, {}, textLess);
        var entries: std.ArrayList(Modifier.Entry) = .empty;
        var default: ?*const Modifier = null;
        next: for (keys) |k| {
            const sub = get(d, k).?;
            if (std.mem.eql(u8, k, "_type")) continue;
            if (std.mem.eql(u8, k, "DEFAULT")) {
                const held = try p.a.create(Modifier);
                held.* = try p.modifier(sub);
                default = held;
                continue;
            }
            const key: Modifier.Key = if (try p.label(k)) |l| .{ .constraint = l } else .{ .invalid = k };
            for (entries.items) |e| if (keyEql(e.key, key)) continue :next;
            try entries.append(p.a, .{ .key = key, .value = try p.modifier(sub) });
        }
        return .{ .match = .{ .entries = entries.items, .default = default } };
    }

    fn group(p: Parser, v: Value) Allocator.Error!Modifier {
        const d = tagged(v, "TaggedModifiers") orelse return .{ .malformed = v };
        const where = get(d, "location") orelse return .{ .malformed = v };
        const location: Modifier.Location = if (tagged(where, "ModifierTargetLocation") != null) .target else if (tagged(where, "ModifierPackageLocation")) |l| blk: {
            const path = get(l, "package_path") orelse return .{ .malformed = v };
            if (path != .string) return .{ .malformed = v };
            break :blk .{ .package = path.string };
        } else return .{ .malformed = v };
        const name: ?[]const u8 = if (get(d, "rule_name")) |n| switch (n) {
            .none => null,
            .string => |s| s,
            else => return .{ .malformed = v },
        } else null;
        const modifiers = try p.a.create(Modifier);
        modifiers.* = try p.list(get(d, "modifiers") orelse return .{ .malformed = v });
        return .{ .group = .{ .location = location, .rule_name = name, .modifiers = modifiers } };
    }
};

fn textLess(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Whether `x` and `y` name one label. Two keys that name none differ: they are two keys of one dict.
fn keyEql(x: Modifier.Key, y: Modifier.Key) bool {
    return x == .constraint and y == .constraint and std.mem.eql(u8, x.constraint, y.constraint);
}

/// The items of a list or a tuple, or null.
fn itemsOf(v: Value) ?[]const Value {
    return switch (v) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => null,
    };
}

/// The dict `v` when each of its keys is a string and its `_type` is `tag`, or null.
fn tagged(v: Value, tag: []const u8) ?*const eval.value.Dict {
    if (v != .dict) return null;
    for (v.dict.map.keys()) |k| if (k.value != .string) return null;
    const t = get(v.dict, "_type") orelse return null;
    if (t != .string or !std.mem.eql(u8, t.string, tag)) return null;
    return v.dict;
}

/// The value of the key `key` of `d`, each of whose keys is a string (`tagged` and `isJson` hold so), or null.
fn get(d: *const eval.value.Dict, key: []const u8) ?Value {
    for (d.map.keys(), d.map.values()) |k, x| {
        if (std.mem.eql(u8, k.value.string, key)) return x;
    }
    return null;
}

/// Whether `m` holds no modifier (Buck2's `is_empty`): `None` or an empty list.
pub fn isEmpty(m: Modifier) bool {
    return switch (m) {
        .none => true,
        .list => |xs| xs.len == 0,
        else => false,
    };
}

/// `m` written as a value of its own (Buck2's `StarlarkRenderer`): a value that did not fit is copied, the keys of each dict in it
/// sorted, as its JSON reads back.
pub fn render(ev: *Eval, m: Modifier) EvalError!Value {
    return switch (m) {
        .none => .none,
        .constraint, .invalid => |s| .{ .string = s },
        .malformed => |v| copy(ev, v),
        .list => |xs| {
            const out = try ev.arena.alloc(Value, xs.len);
            for (xs, out) |x, *o| o.* = try render(ev, x);
            return listOf(ev, out);
        },
        .match => |x| {
            const d = try transition.emptyDict(ev);
            for (x.entries) |e| try d.dict.put(ev, .{ .string = switch (e.key) {
                inline else => |s| s,
            } }, try render(ev, e.value));
            if (x.default) |def| try d.dict.put(ev, .{ .string = "DEFAULT" }, try render(ev, def.*));
            try d.dict.put(ev, .{ .string = "_type" }, .{ .string = "ModifiersMatch" });
            return d;
        },
        .group => |x| {
            const location = try transition.emptyDict(ev);
            switch (x.location) {
                .target => try location.dict.put(ev, .{ .string = "_type" }, .{ .string = "ModifierTargetLocation" }),
                .package => |path| {
                    try location.dict.put(ev, .{ .string = "_type" }, .{ .string = "ModifierPackageLocation" });
                    try location.dict.put(ev, .{ .string = "package_path" }, .{ .string = path });
                },
            }
            const d = try transition.emptyDict(ev);
            try d.dict.put(ev, .{ .string = "_type" }, .{ .string = "TaggedModifiers" });
            try d.dict.put(ev, .{ .string = "location" }, location);
            try d.dict.put(ev, .{ .string = "modifiers" }, try render(ev, x.modifiers.*));
            try d.dict.put(ev, .{ .string = "rule_name" }, if (x.rule_name) |n| .{ .string = n } else .none);
            return d;
        },
    };
}

fn listOf(ev: *Eval, items: []Value) EvalError!Value {
    const l = try ev.arena.create(eval.value.List);
    l.* = .{ .items = .{ .items = items, .capacity = items.len } };
    return .{ .list = l };
}

/// Whether `v` encodes as JSON: `None`, a bool, a number, a string, a list or tuple of such, a dict of strings to such.
fn isJson(v: Value) bool {
    return switch (v) {
        .none, .bool, .int, .float, .string => true,
        .list, .tuple => for (itemsOf(v).?) |x| {
            if (!isJson(x)) break false;
        } else true,
        .dict => |d| for (d.map.keys(), d.map.values()) |k, x| {
            if (k.value != .string or !isJson(x)) break false;
        } else true,
        else => false,
    };
}

/// `v` as its JSON reads back (Buck2's `raw_json`): a list for a tuple, the keys of a dict sorted; a value that does not encode as
/// JSON, the string of its `repr`.
fn copy(ev: *Eval, v: Value) EvalError!Value {
    if (!isJson(v)) return .{ .string = try reprOf(ev.arena, v) };
    return switch (v) {
        .list, .tuple => {
            const items = itemsOf(v).?;
            const out = try ev.arena.alloc(Value, items.len);
            for (items, out) |x, *o| o.* = try copy(ev, x);
            return listOf(ev, out);
        },
        .dict => |d| {
            const keys = try ev.arena.alloc([]const u8, d.map.count());
            for (d.map.keys(), keys) |k, *o| o.* = k.value.string;
            std.mem.sort([]const u8, keys, {}, textLess);
            const out = try transition.emptyDict(ev);
            for (keys) |k| try out.dict.put(ev, .{ .string = k }, try copy(ev, get(d, k).?));
            return out;
        },
        else => v,
    };
}

fn reprOf(a: Allocator, v: Value) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    eval.value.writeRepr(&out.writer, v, 0) catch return error.OutOfMemory;
    return out.written();
}

/// Text built in `a`: a refused allocation is kept and `done` reports it, so that a write has no error of its own to pass on.
const Text = struct {
    a: Allocator,
    out: std.ArrayList(u8) = .empty,
    failed: bool = false,

    fn put(x: *Text, s: []const u8) void {
        x.out.appendSlice(x.a, s) catch {
            x.failed = true;
        };
    }

    fn done(x: *Text) Allocator.Error![]const u8 {
        return if (x.failed) error.OutOfMemory else x.out.items;
    }
};

/// The compact JSON of `v`, the keys of each object sorted (serde_json's `to_string`); a value that does not encode as JSON, the JSON
/// string of its `repr`.
pub fn jsonText(a: Allocator, v: Value) Allocator.Error![]const u8 {
    var x: Text = .{ .a = a };
    writeValue(&x, v);
    return x.done();
}

fn writeValue(x: *Text, v: Value) void {
    if (isJson(v)) return writeJson(x, v);
    writeString(x, reprOf(x.a, v) catch {
        x.failed = true;
        return;
    });
}

fn writeJson(x: *Text, v: Value) void {
    switch (v) {
        .none => x.put("null"),
        .bool => |b| x.put(if (b) "true" else "false"),
        .string => |s| writeString(x, s),
        .list, .tuple => {
            x.put("[");
            for (itemsOf(v).?, 0..) |item, i| {
                if (i != 0) x.put(",");
                writeJson(x, item);
            }
            x.put("]");
        },
        .dict => |d| {
            const keys = x.a.alloc([]const u8, d.map.count()) catch {
                x.failed = true;
                return;
            };
            for (d.map.keys(), keys) |k, *o| o.* = k.value.string;
            std.mem.sort([]const u8, keys, {}, textLess);
            x.put("{");
            for (keys, 0..) |k, i| {
                if (i != 0) x.put(",");
                writeString(x, k);
                x.put(":");
                writeJson(x, get(d, k).?);
            }
            x.put("}");
        },
        // A number: its `repr`.
        else => x.put(reprOf(x.a, v) catch {
            x.failed = true;
            return;
        }),
    }
}

/// `s` as a JSON string, as serde_json escapes it.
fn writeString(x: *Text, s: []const u8) void {
    const hex = "0123456789abcdef";
    x.put("\"");
    for (s) |c| switch (c) {
        '"' => x.put("\\\""),
        '\\' => x.put("\\\\"),
        '\n' => x.put("\\n"),
        '\r' => x.put("\\r"),
        '\t' => x.put("\\t"),
        0x08 => x.put("\\b"),
        0x0c => x.put("\\f"),
        0...0x07, 0x0b, 0x0e...0x1f => x.put(&.{ '\\', 'u', '0', '0', hex[c >> 4], hex[c & 0xf] }),
        else => x.put(&.{c}),
    };
    x.put("\"");
}

/// The JSON of `m` as written back, for the key of an answer: the same modifiers, the same text.
fn keyText(x: *Text, m: Modifier) void {
    switch (m) {
        .none => x.put("null"),
        .constraint, .invalid => |s| writeString(x, s),
        .malformed => |v| writeValue(x, v),
        .list => |xs| {
            x.put("[");
            for (xs, 0..) |item, i| {
                if (i != 0) x.put(",");
                keyText(x, item);
            }
            x.put("]");
        },
        .match => |y| {
            x.put("{");
            for (y.entries) |e| {
                switch (e.key) {
                    inline else => |s| writeString(x, s),
                }
                x.put(":");
                keyText(x, e.value);
                x.put(",");
            }
            if (y.default) |def| {
                x.put("\"DEFAULT\":");
                keyText(x, def.*);
                x.put(",");
            }
            x.put("\"_type\":\"ModifiersMatch\"}");
        },
        .group => |y| {
            x.put("{\"_type\":\"TaggedModifiers\",\"location\":");
            switch (y.location) {
                .target => x.put("{\"_type\":\"ModifierTargetLocation\"}"),
                .package => |path| {
                    x.put("{\"_type\":\"ModifierPackageLocation\",\"package_path\":");
                    writeString(x, path);
                    x.put("}");
                },
            }
            x.put(",\"modifiers\":");
            keyText(x, y.modifiers.*);
            x.put(",\"rule_name\":");
            if (y.rule_name) |n| writeString(x, n) else x.put("null");
            x.put("}");
        },
    }
}

/// Adds the soft error of each part of `m` that does not fit the grammar to `out`, in the order the grammar reads them.
pub fn unresolvableOf(a: Allocator, m: Modifier, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    switch (m) {
        .none, .constraint => {},
        .invalid => |s| try out.append(a, try std.fmt.allocPrint(a, "Modifier is not a target label: `{s}`", .{s})),
        .malformed => |v| try out.append(a, try std.fmt.allocPrint(a, "Modifier does not fit the modifier grammar: `{s}`", .{try jsonText(a, v)})),
        .list => |xs| for (xs) |x| try unresolvableOf(a, x, out),
        .match => |x| {
            for (x.entries) |e| {
                if (e.key == .invalid) try out.append(a, try std.fmt.allocPrint(a, "Modifier is not a target label: `{s}`", .{e.key.invalid}));
                try unresolvableOf(a, e.value, out);
            }
            if (x.default) |def| try unresolvableOf(a, def.*, out);
        },
        .group => |x| try unresolvableOf(a, x.modifiers.*, out),
    }
}

/// The constructor of the repository: what its root package file set, read once; null when it set none.
pub fn constructor(g: *Graph) Error!?*const CfgConstructor {
    if (g.root_files == null) {
        const root: labels.CellPath = .{ .cell = g.o.resolver.root, .path = "" };
        var failure: rule.package.Failure = .{};
        const o = g.o;
        const p = rule.evalPackage(g.a, .{ .gpa = o.gpa, .resolver = o.resolver, .rules = o.rules, .repository = o.repository, .external = o.external, .machine = o.machine, .package = root, .natives = o.natives, .fail_after = o.fail_after, .package_files_only = true, .buck2_config = o.buck2_config }, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.PackageFailed => return g.refuse("Error evaluating the package files of `{s}//`\n{s}", &.{ root.cell, std.mem.trimEnd(u8, failure.rendered, "\n") }),
        };
        const held = g.a.create(rule.Package) catch |e| {
            var dropped = p;
            dropped.deinit();
            return e;
        };
        held.* = p;
        g.root_files = held;
    }
    return g.root_files.?.super.cfg_constructor;
}

/// What the constructor is asked to configure.
const Asked = struct {
    node: *const rule.Node,
    cfg: *const data.Configuration,
    /// The exec dep's execution platform's constraint values, for an exec dep; null for a target a command asked for.
    exec: ?[]const []const u8,
};

/// The configuration of the target `n` a command asked for, given `cfg`, its platform's (the file comment).
pub fn targetConfiguration(g: *Graph, n: *const rule.Node, cfg: *const data.Configuration) Error!*const data.Configuration {
    return configure(g, .{ .node = n, .cfg = cfg, .exec = null });
}

/// The configuration of the exec dep `l`, built for `exec`, its target's execution platform's configuration (the file comment).
pub fn execDepConfiguration(g: *Graph, l: labels.Label, exec: *const data.Configuration) Error!*const data.Configuration {
    const b = switch (exec.*) {
        .bound => |b| b,
        .builtin => return exec,
    };
    const values = try g.a.alloc([]const u8, b.constraints.len);
    for (b.constraints, values) |c, *o| o.* = try c.value.text(g.a);
    const bare: labels.Label = .{ .cell = l.cell, .package = l.package, .name = l.name };
    return configure(g, .{ .node = try g.node(bare), .cfg = exec, .exec = values });
}

fn configure(g: *Graph, asked: Asked) Error!*const data.Configuration {
    const a = g.a;
    const n = asked.node;
    if (n.rule.kind == .configuration) return asked.cfg;
    const c = try constructor(g) orelse return asked.cfg;
    const header = try std.fmt.allocPrint(a, "Resolving modifiers for {s}target `{s}`", .{ if (asked.exec != null) "exec dep " else "", n.text });
    // `metadata` is a dict of strings (attrs' `metadata` type).
    for (n.get("metadata").?.dict) |e| if (std.mem.eql(u8, e.key.string, c.key)) {
        return g.refuse("{s}\nTarget `{s}` sets `metadata[\"buck.cfg_modifiers\"]` which is no longer supported. Use the first-class `modifiers` attribute instead.", &.{ header, n.text });
    };
    const parser: Parser = .{ .a = a, .resolver = g.o.resolver };
    const p = try g.package(n.label.packagePath());
    const package_modifiers: ?Modifier = if (p.super.get(rule.package_file.modifiers_key)) |v| try parser.package(v) else null;
    const ev = c.session.host(c.module) catch |e| return transition.liftError(g, c.session, header, e, "");
    const written = transition.starlark(g, ev, n.get("modifiers").?) catch |e| return transition.liftError(g, c.session, header, e, "");
    const target = try parser.list(written);
    const target_modifiers: ?Modifier = if (isEmpty(target)) null else target;
    const cli = asked.exec orelse &.{};
    if (package_modifiers == null and target_modifiers == null and cli.len == 0) return asked.cfg;
    // The key of the answer: what the constructor is given.
    const key = try keyOf(a, asked, n, package_modifiers, target_modifiers);
    if (g.constructed.get(key)) |known| return known;
    // Buck2 reports what does not fit once per answer, as it computes it.
    if (package_modifiers) |m| try unresolvableOf(a, m, &g.soft_errors);
    if (target_modifiers) |m| try unresolvableOf(a, m, &g.soft_errors);
    const out = try a.create(data.Configuration);
    out.* = try call(g, c, header, asked, n, package_modifiers, target_modifiers);
    try g.constructed.put(a, key, out);
    return out;
}

fn keyOf(a: Allocator, asked: Asked, n: *const rule.Node, package_modifiers: ?Modifier, target_modifiers: ?Modifier) Allocator.Error![]const u8 {
    var x: Text = .{ .a = a };
    for ([_][]const u8{ try asked.cfg.text(a), n.rule.name.?, if (asked.exec != null) "exec" else "target" }) |s| {
        x.put(s);
        x.put("\n");
    }
    for ([_]?Modifier{ package_modifiers, target_modifiers }) |m| {
        if (m) |y| keyText(&x, y) else x.put("-");
        x.put("\n");
    }
    for (asked.exec orelse &.{}) |s| {
        x.put(s);
        x.put("\n");
    }
    return x.done();
}

/// Calls the constructor's two functions (the file comment, steps 4 to 6).
fn call(g: *Graph, c: *const CfgConstructor, header: []const u8, asked: Asked, n: *const rule.Node, package_modifiers: ?Modifier, target_modifiers: ?Modifier) Error!data.Configuration {
    const session = c.session;
    const module = c.module;
    const ev = session.host(module) catch |e| return transition.liftError(g, session, header, e, "");
    const args = stage0Args(g, ev, c, asked, n, package_modifiers, target_modifiers) catch |e| return transition.liftError(g, session, header, e, "");
    const first = session.call(module, session.arena.allocator(), c.stage0, .{ .positional = &.{}, .named = args }) catch |e| return transition.liftError(g, session, header, e, "");
    const pair = if (first == .tuple and first.tuple.len == 2) first.tuple else return refuseValue(g, header, "the `stage0` function of the configuration constructor must return a tuple of a list of strings and a value, not {s}", first);
    const refs = itemsOf(pair[0]) orelse return refuseValue(g, header, "the `stage0` function of the configuration constructor must return a tuple of a list of strings and a value, not {s}", first);
    for (refs) |r| if (r != .string) return refuseValue(g, header, "the `stage0` function of the configuration constructor must return a tuple of a list of strings and a value, not {s}", first);
    const ev2 = session.host(module) catch |e| return transition.liftError(g, session, header, e, "");
    const providers = transition.emptyDict(ev2) catch |e| return transition.liftError(g, session, header, e, "");
    for (refs) |r| {
        var lf: labels.Failure = .{};
        const l = g.o.resolver.label(g.a, r.string, .absolute, .{ .cell = g.o.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return g.refuse("{s}\n{s}", &.{ header, lf.message }),
        };
        const target = g.node(.{ .cell = l.cell, .package = l.package, .name = l.name }) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Refused => g.refuse("{s}\n{s}", &.{ header, g.message }),
        };
        if (target.rule.kind != .configuration) return g.refuse("{s}\nParameter `refs` to post-constraint analysis function must only contain configuration rules. {s} is not a configuration rule.", &.{ header, r.string });
        const value = transition.collection(g, ev2, l) catch |e| return transition.liftError(g, session, header, e, "");
        providers.dict.put(ev2, r, value) catch |e| return transition.liftError(g, session, header, e, "");
    }
    const named = [_]eval.value.Named{ .{ .name = "refs", .value = providers }, .{ .name = "params", .value = pair[1] } };
    const second = session.call(module, session.arena.allocator(), c.stage1, .{ .positional = &.{}, .named = &named }) catch |e| return transition.liftError(g, session, header, e, "");
    if (@import("providers.zig").Instance.of(second, @import("providers.zig").named("PlatformInfo")) == null) {
        return refuseValue(g, header, "the `stage1` function of the configuration constructor must return a `PlatformInfo`, not {s}", second);
    }
    return transition.platformConfiguration(g, header, second);
}

fn stage0Args(g: *Graph, ev: *Eval, c: *const CfgConstructor, asked: Asked, n: *const rule.Node, package_modifiers: ?Modifier, target_modifiers: ?Modifier) EvalError![]const eval.value.Named {
    const legacy: Value = if (asked.cfg.* == .bound) try transition.platformValue(g, ev, asked.cfg) else .none;
    const cli = asked.exec orelse &.{};
    const cli_values = try ev.arena.alloc(Value, cli.len);
    for (cli, cli_values) |s, *o| o.* = .{ .string = s };
    return ev.arena.dupe(eval.value.Named, &.{
        .{ .name = "legacy_platform", .value = legacy },
        .{ .name = "package_modifiers", .value = if (package_modifiers) |m| try render(ev, m) else .none },
        .{ .name = "target_modifiers", .value = if (target_modifiers) |m| try render(ev, m) else .none },
        .{ .name = "cli_modifiers", .value = try listOf(ev, cli_values) },
        .{ .name = "rule_name", .value = .{ .string = n.rule.name.? } },
        .{ .name = "aliases", .value = c.aliases orelse .none },
        .{ .name = "extra_data", .value = c.extra_data orelse .none },
        .{ .name = "configuring_exec_dep", .value = .{ .bool = asked.exec != null } },
    });
}

fn refuseValue(g: *Graph, header: []const u8, comptime fmt: []const u8, v: Value) Error {
    const why = try std.fmt.allocPrint(g.a, fmt, .{try reprOf(g.a, v)});
    return g.refuse("{s}\n{s}", &.{ header, why });
}

// The natives (the file comment).

const b_call_stack_frame: eval.value.Builtin = .{ .name = "call_stack_frame", .call = callStackFrameFn };
const b_dedupe: eval.value.Builtin = .{ .name = "dedupe", .call = dedupeFn };
const b_soft_error: eval.value.Builtin = .{ .name = "soft_error", .call = softErrorFn };

/// The natives of this file, sorted by name.
pub const globals = [_]eval.value.Named{
    .{ .name = "call_stack_frame", .value = .{ .builtin = &b_call_stack_frame } },
    .{ .name = "dedupe", .value = .{ .builtin = &b_dedupe } },
    .{ .name = "soft_error", .value = .{ .builtin = &b_soft_error } },
};

fn callStackFrameFn(ev: *Eval, _: ?Value, args: Args) EvalError!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "call_stack_frame", args, &.{.{ .name = "n", .required = true, .positional_only = true }}, &out);
    const n = out[0].?;
    const want = if (n == .int) eval.int.toI64(n.int) else null;
    if (want == null or want.? < 0) return ev.fail("Type of parameter `n` doesn't match, expected `int` not below 0, actual `{}`", &.{.{ .v = n }});
    var i: i64 = 0;
    var c = ev.calls;
    while (c) |frame| : (c = frame.parent) {
        if (i == want.?) {
            return transition.structOf(ev, try ev.arena.dupe([]const u8, &.{ "func_name", "module_path" }), try ev.arena.dupe(Value, &.{ .{ .string = frame.name() }, .{ .string = frame.site.path } }));
        }
        i += 1;
    }
    return .none;
}

fn dedupeFn(ev: *Eval, _: ?Value, args: Args) EvalError!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "dedupe", args, &.{.{ .name = "val", .required = true, .positional_only = true }}, &out);
    const items = itemsOf(out[0].?) orelse return ev.fail("Type of parameter `val` doesn't match, expected `list | tuple`, actual `{}`", &.{.{ .s = out[0].?.typeName() }});
    var kept: std.ArrayList(Value) = .empty;
    next: for (items) |x| {
        // The same value: the same payload, a pointer for a value on the heap.
        for (kept.items) |k| if (std.meta.eql(k, x)) continue :next;
        try kept.append(ev.arena, x);
    }
    return listOf(ev, kept.items);
}

fn softErrorFn(ev: *Eval, _: ?Value, args: Args) EvalError!Value {
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, "soft_error", args, &.{
        .{ .name = "category", .required = true, .positional_only = true },
        .{ .name = "message", .required = true, .positional_only = true },
        .{ .name = "quiet", .named_only = true },
        .{ .name = "stack", .named_only = true },
    }, &out);
    for ([_][]const u8{ "category", "message" }, out[0..2]) |name, v| {
        if (v.? != .string) return ev.fail("Type of parameter `{}` doesn't match, expected `str`, actual `{}`", &.{ .{ .s = name }, .{ .s = v.?.typeName() } });
    }
    for ([_][]const u8{ "quiet", "stack" }, out[2..4]) |name, v| {
        if (v) |x| if (x != .none and x != .bool) return ev.fail("Type of parameter `{}` doesn't match, expected `None | bool`, actual `{}`", &.{ .{ .s = name }, .{ .s = x.typeName() } });
    }
    const category = out[0].?.string;
    if (!std.mem.startsWith(u8, category, "starlark_")) return ev.fail("soft_error originated from starlark should have category starting with `starlark_`, got: `{}`", &.{.{ .s = category }});
    if (!snakeCase(category)) return ev.fail("Invalid category, must be lower_snake_case, got `{}`", &.{.{ .s = category }});
    return ev.fail("Error produced by Starlark: {}: {}", &.{ .{ .s = category }, .{ .s = out[1].?.string } });
}

/// Whether `s` is lower snake case: lowercase letters, one `_` between two of them.
fn snakeCase(s: []const u8) bool {
    var prev: u8 = '_';
    for (s) |c| {
        switch (c) {
            'a'...'z' => {},
            '_' => if (prev == '_') return false,
            else => return false,
        }
        prev = c;
    }
    return prev != '_';
}
