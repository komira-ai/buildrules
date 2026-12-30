//! A value of `attrs.arg` as an analysis reads it (Buck2's `ResolvedStringWithMacros`, app/buck2_build_api/src/interpreter/rule_defs/
//! resolved_macro.rs, and the resolution of each macro, app/buck2_analysis/src/attrs/resolve/attr_type/arg.rs and analysis/env.rs, at
//! the commit analysis.zig names): each macro of the configured value (attrs' macros.zig) resolved from the providers of the target it
//! names, when `ctx` is made.
//!
//! **The resolution** of each macro (`resolve`), its refusal under the context ``Error resolving `<the macro, configured>`.`` and
//! Buck2's `Caused by:`:
//!
//! | macro | resolved to | refused |
//! |---|---|---|
//! | `$(location t)`, `$(location_exec t)`, `$(location_toolchain t)` | `t`'s `DefaultInfo` (of its sub-target, when the label names one) | as a dependency is (context.zig) |
//! | `$(exe t)`, `$(exe_target t)` | `t`'s `RunInfo` | ``Expected a RunInfo provider from target `<t>`.`` |
//! | `$(source path)` | the source artifact of the file or directory | never |
//! | `$(<name>)` | the value `name` has in the `unkeyed_variables` of the `TemplatePlaceholderInfo` of the first dependency of the target that gives one, in the order of its dependencies | ``There was no mapping for <name>.`` |
//! | `$(<name> t)`, `$(<name> t arg)` | `t`'s `TemplatePlaceholderInfo`'s `keyed_variables[name]`; when that is a dict, its value for `arg` (`DEFAULT` when there is none) | ``Macro `<name>` it not builtin, target `<t>` must provide `TemplatePlaceholderInfo` to resolve it``; ``There was no mapping for <name> in the TemplatePlaceholderInfo for <t>.``; ``The mapping for <name> in the TemplatePlaceholderInfo for <t> was not a dictionary (required because requested arg `<arg>`).``; ``The mapping for <name> in the TemplatePlaceholderInfo for <t> had no mapping for arg `<arg>`.`` |
//! | `$(query_targets q)`, `$(query_outputs q)`, `$(query_targets_and_outputs [sep] q)` | the result of `q` (`Deps.query`: the configured target of each result, with its providers, in result order; Buck2's `AnalysisQueryResult`), each result's unconfigured label, and for the outputs and the targets-and-outputs the `default_outputs` of its `DefaultInfo` | the refusal of the query, or that the analysis is given no queries (context.zig, `Queries`) |
//!
//! **The value** (`Resolved`), of type `ResolvedStringWithMacros`, is one command-line argument (typing.zig): rendered (render.zig), its
//! parts make one argument, joined with nothing between them: a literal as it is; a location the path of each default output of the
//! `DefaultInfo`, separated by a space; a source its path; `$(query_targets q)` the unconfigured label of each result, separated by a
//! space; `$(query_outputs q)` the path of each default output of each result, separated by a space (a result with none gives nothing);
//! `$(query_targets_and_outputs [sep] q)` the label of each result and one of its outputs, one after the other and each pair for each
//! output, all separated by `sep` (a space when none is given: Buck2's `ResolvedQueryMacro::add_to_arg`); any other macro the arguments
//! of its value joined by a space. A macro of a
//! `$(@...)` is written `@` and the path of a file its value is written to, which this rendering has none of: it is refused with Buck2's
//! ``Command line args in this position do not support write-to-file macros``. What it reads (cmd_args.zig, `walk`): for a location
//! each default output and what `other_outputs` reads, for a source its artifact, for a query the outputs it gives, for any other macro
//! what its value reads.
//!
//! It is written as Buck2 writes it: `"` and its parts and `"`: a literal as it is, `@` before a macro written to a file, a location
//! `$(location <repr of its first default output>)` (`$(location ...)` with none), a source `$(source <cell>//<package>/<path>)`, a
//! query `$(query_targets ...)`, `$(query_outputs ...)` or `$(query_targets_and_outputs ...)` (Buck2's `Display` of a resolved query
//! macro, which writes neither the query nor its result), any other macro the repr of its value (a string in quotes). It is equal to another of equal parts (a location or another macro of the same value, a source
//! of the same file), and to a string when it is that one literal (Buck2's `downcast_str`): `"-O2" in flags` holds for an arg `"-O2"`
//! (the evaluator asks the element of a list, starlark-rust's `is_in`). Its one method, `startswith(prefix)`, is true when its first
//! part is a literal that starts with `prefix`. It is not hashable and not written to JSON, as in Buck2. A store keeps it, as Buck2's
//! does, when what its macros resolved to is storable (storable.zig): as the list of its parts (engine/store/docs/provider-format.md).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const labels = @import("labels");
const artifact = @import("artifact.zig");
const builtin = @import("builtin.zig");
const collection = @import("collection.zig");
const provider = @import("provider.zig");
const typing = @import("typing.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Arg = attrs.macros.Arg;
const Macro = attrs.macros.Macro;
const Instance = provider.Instance;

/// A value of `attrs.arg` resolved: its parts, each literal as it is and each macro with what it resolved to.
pub const Resolved = struct {
    parts: []const Part,
    /// Buck2's `anon_target_compatible`: whether an anon target may be given it (engine/anon); from the attribute's type.
    anon_target_compatible: bool = false,

    pub fn toValue(r: *const Resolved) Value {
        return .{ .host = .{ .kind = &kind, .ptr = r } };
    }

    pub fn fromValue(v: Value) ?*const Resolved {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// The text of the value when it is one literal (Buck2's `downcast_str`), else null.
    pub fn literal(r: *const Resolved) ?[]const u8 {
        if (r.parts.len != 1) return null;
        return switch (r.parts[0]) {
            .literal => |s| s,
            .macro => null,
        };
    }
};

pub const Part = union(enum) {
    literal: []const u8,
    macro: Resolution,
};

/// A macro resolved: the configured macro, and what it resolved to.
pub const Resolution = struct {
    macro: Macro,
    value: union(enum) {
        /// The `DefaultInfo` of the target of a location.
        location: *const Instance,
        /// The source artifact of a `$(source ...)`.
        source: Value,
        /// A command-line argument: a `RunInfo` or a placeholder's value.
        arg: Value,
        /// The result of a query macro.
        query: *const QueryValue,
    },

    fn eql(x: Resolution, y: Resolution) bool {
        if (x.macro.write_to_file != y.macro.write_to_file) return false;
        if (std.meta.activeTag(x.value) != std.meta.activeTag(y.value)) return false;
        return switch (x.value) {
            .location => |i| i == y.value.location,
            .source => |a| std.mem.eql(u8, artifact.Artifact.fromValue(a).?.key, artifact.Artifact.fromValue(y.value.source).?.key),
            .arg => |v| same(v, y.value.arg),
            .query => |q| q.eql(y.value.query.*),
        };
    }
};

/// What a query macro resolved to (Buck2's `ResolvedQueryMacro`): the result targets, as unconfigured labels, in result order, and for
/// each its default outputs (artifacts), which a `query_targets` has none of.
pub const QueryValue = struct {
    expansion: attrs.macros.Expansion,
    /// What `query_targets_and_outputs` puts between its items (a space when the macro names none).
    separator: []const u8,
    targets: []const []const u8,
    outputs: []const []const Value,

    /// The outputs of a target are its collection's, so equal targets give equal outputs: they are not compared.
    fn eql(x: QueryValue, y: QueryValue) bool {
        if (x.expansion != y.expansion or !std.mem.eql(u8, x.separator, y.separator) or x.targets.len != y.targets.len) return false;
        for (x.targets, y.targets) |s, t| {
            if (!std.mem.eql(u8, s, t)) return false;
        }
        return true;
    }
};

/// Whether `x` and `y` are one value: one host value, or equal strings.
fn same(x: Value, y: Value) bool {
    if (x == .string) return y == .string and std.mem.eql(u8, x.string, y.string);
    return x == .host and y == .host and x.host.kind == y.host.kind and x.host.ptr == y.host.ptr;
}

pub const kind: eval.value.HostKind = .{
    .name = "ResolvedStringWithMacros",
    .repr = write,
    .freeze = freeze,
    .attr = attr,
    .attr_names = attrNames,
    .equals = equals,
};

fn of(ptr: *const anyopaque) *const Resolved {
    return @ptrCast(@alignCast(ptr));
}

/// `"<parts>"` (the module comment).
fn write(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    try w.writeByte('"');
    for (of(ptr).parts) |p| switch (p) {
        .literal => |s| try w.writeAll(s),
        .macro => |m| {
            if (m.macro.write_to_file) try w.writeByte('@');
            switch (m.value) {
                .location => |i| {
                    const outs = i.get("default_outputs").?.list.items.items;
                    if (outs.len == 0) try w.writeAll("$(location ...)") else {
                        try w.writeAll("$(location ");
                        try eval.value.writeRepr(w, outs[0], depth + 1);
                        try w.writeByte(')');
                    }
                },
                .source => {
                    const s = m.macro.what.source;
                    try w.print("$(source {s}//{s}/{s})", .{ s.package.cell, s.package.path, s.path });
                },
                .arg => |v| try eval.value.writeRepr(w, v, depth + 1),
                .query => |q| try w.print("$({s} ...)", .{q.expansion.word()}),
            }
        },
    };
    try w.writeByte('"');
}

fn freeze(ptr: *const anyopaque) void {
    for (of(ptr).parts) |p| switch (p) {
        .literal => {},
        .macro => |m| switch (m.value) {
            .location => |i| eval.value.freeze(i.toValue()),
            .source, .arg => |v| eval.value.freeze(v),
            .query => |q| for (q.outputs) |os| for (os) |v| eval.value.freeze(v),
        },
    };
}

/// Equal to a `ResolvedStringWithMacros` of equal parts, and to the string of its one literal.
fn equals(_: *Eval, ptr: *const anyopaque, other: Value) Error!bool {
    const r = of(ptr);
    if (other == .string) return if (r.literal()) |s| std.mem.eql(u8, s, other.string) else false;
    const o = Resolved.fromValue(other) orelse return false;
    if (r.parts.len != o.parts.len) return false;
    for (r.parts, o.parts) |p, q| {
        if (std.meta.activeTag(p) != std.meta.activeTag(q)) return false;
        const e = switch (p) {
            .literal => |s| std.mem.eql(u8, s, q.literal),
            .macro => |m| m.eql(q.macro),
        };
        if (!e) return false;
    }
    return true;
}

const b_startswith: eval.value.Builtin = .{ .name = "startswith", .call = startswith };

fn attr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    if (!std.mem.eql(u8, name, "startswith")) return null;
    return try collection.bound(ev, of(ptr).toValue(), &b_startswith);
}

fn attrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{"startswith"};
}

/// `startswith(prefix)`: whether the first part is a literal that starts with `prefix`.
fn startswith(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "startswith", args, &.{.{ .name = "prefix", .required = true, .positional_only = true }}, &out);
    try builtin.checkParam(ev, "prefix", &typing.str, out[0].?);
    // A value has a part: the parser gives the empty string one empty literal.
    const r = Resolved.fromValue(self.?).?;
    return .{ .bool = switch (r.parts[0]) {
        .literal => |s| std.mem.startsWith(u8, s, out[0].?.string),
        .macro => false,
    } };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The resolution.

/// Where a resolution reads the providers of the target's dependencies (context.zig gives it).
pub const Deps = struct {
    ctx: *const anyopaque,
    /// The collection of the configured target `t` of a macro of the kind `kind` (with its sub-target's selection), or a refusal.
    get: *const fn (ctx: *const anyopaque, ev: *Eval, t: attrs.macros.Target) Error!*const collection.Collection,
    /// The collection of each dependency of the target, in the order of its dependencies.
    all: *const fn (ctx: *const anyopaque, ev: *Eval) Error![]const *const collection.Collection,
    /// The result of the query `q` of the target: each result's configured label and providers, in result order, or a refusal.
    query: *const fn (ctx: *const anyopaque, ev: *Eval, q: *const attrs.node_value.Query) Error![]const QueryResult,
    /// Whether the attribute it is of is an `attrs.arg(anon_target_compatible = True)`, which `Resolved` keeps.
    anon_target_compatible: bool = false,
};

/// One target of a query's result, with the providers the analysis was given for it.
pub const QueryResult = struct {
    label: labels.ConfiguredLabel,
    collection: *const collection.Collection,
};

/// The value `arg`, configured, resolved (the module comment).
pub fn resolve(ev: *Eval, arg: *const Arg, deps: Deps) Error!Value {
    const parts = try ev.arena.alloc(Part, arg.parts.len);
    for (arg.parts, parts) |p, *o| o.* = switch (p) {
        .literal => |s| .{ .literal = s },
        .macro => |m| .{ .macro = resolveMacro(ev, m, deps) catch |e| {
            if (e != error.Starlark) return e;
            var shown: Writer.Allocating = .init(ev.arena);
            p.writeDisplay(&shown.writer) catch return ev.oom();
            return ev.fail("Error resolving `{}`.\n\nCaused by:\n    {}", &.{ .{ .s = shown.written() }, .{ .s = ev.failure.message } });
        } },
    };
    const r = try ev.arena.create(Resolved);
    r.* = .{ .parts = parts, .anon_target_compatible = deps.anon_target_compatible };
    return r.toValue();
}

fn resolveMacro(ev: *Eval, m: Macro, deps: Deps) Error!Resolution {
    return .{ .macro = m, .value = switch (m.what) {
        .location => |t| .{ .location = (try deps.get(deps.ctx, ev, t)).get(builtin.named("DefaultInfo")).? },
        .exe => |t| .{ .arg = ((try deps.get(deps.ctx, ev, t)).get(builtin.named("RunInfo")) orelse
            return ev.fail("Expected a RunInfo provider from target `{}`.", &.{.{ .s = t.target.text }})).toValue() },
        .source => |s| .{ .source = try artifact.source(ev.arena, s.*) },
        .unkeyed => |name| .{ .arg = try unkeyed(ev, name, deps) },
        .keyed => |k| .{ .arg = try keyed(ev, k, deps) },
        .query => |q| .{ .query = try resolveQuery(ev, q, deps) },
    } };
}

/// The result of the query macro `q`: the unconfigured label of each target (Buck2 writes `target.unconfigured()`), and for an
/// expansion with outputs each one's `default_outputs`.
fn resolveQuery(ev: *Eval, q: attrs.macros.Query, deps: Deps) Error!*const QueryValue {
    const query = try ev.arena.create(attrs.node_value.Query);
    query.* = .{ .text = q.query, .literals = q.literals };
    const results = try deps.query(deps.ctx, ev, query);
    const targets = try ev.arena.alloc([]const u8, results.len);
    const outs = try ev.arena.alloc([]const Value, results.len);
    for (results, targets, outs) |r, *t, *o| {
        t.* = try r.label.label.text(ev.arena);
        o.* = if (q.expansion == .targets) &.{} else r.collection.get(builtin.named("DefaultInfo")).?.get("default_outputs").?.list.items.items;
    }
    const v = try ev.arena.create(QueryValue);
    v.* = .{ .expansion = q.expansion, .separator = q.separator orelse " ", .targets = targets, .outputs = outs };
    return v;
}

/// The value of `name` in the `unkeyed_variables` of the first dependency's `TemplatePlaceholderInfo` that has it.
fn unkeyed(ev: *Eval, name: []const u8, deps: Deps) Error!Value {
    for (try deps.all(deps.ctx, ev)) |c| {
        const info = c.get(builtin.named("TemplatePlaceholderInfo")) orelse continue;
        if (lookup(info.get("unkeyed_variables").?, name)) |v| return v;
    }
    return ev.fail("There was no mapping for {}.", &.{.{ .s = name }});
}

/// The value of the keyed placeholder `k` in its target's `TemplatePlaceholderInfo`.
fn keyed(ev: *Eval, k: attrs.macros.Keyed, deps: Deps) Error!Value {
    const t = k.target.text;
    const c = try deps.get(deps.ctx, ev, .{ .target = k.target, .kind = .dep });
    const info = c.get(builtin.named("TemplatePlaceholderInfo")) orelse
        return ev.fail("Macro `{}` it not builtin, target `{}` must provide `TemplatePlaceholderInfo` to resolve it", &.{ .{ .s = k.name }, .{ .s = t } });
    const v = lookup(info.get("keyed_variables").?, k.name) orelse
        return ev.fail("There was no mapping for {} in the TemplatePlaceholderInfo for {}.", &.{ .{ .s = k.name }, .{ .s = t } });
    if (v != .dict) {
        const arg = k.arg orelse return v;
        return ev.fail("The mapping for {} in the TemplatePlaceholderInfo for {} was not a dictionary (required because requested arg `{}`).", &.{ .{ .s = k.name }, .{ .s = t }, .{ .s = arg } });
    }
    const arg = k.arg orelse "DEFAULT";
    return lookup(v, arg) orelse
        return ev.fail("The mapping for {} in the TemplatePlaceholderInfo for {} had no mapping for arg `{}`.", &.{ .{ .s = k.name }, .{ .s = t }, .{ .s = arg } });
}

/// The value of the string key `key` of the dict `d` (a field of a `TemplatePlaceholderInfo`: its keys are strings), or null.
fn lookup(d: Value, key: []const u8) ?Value {
    for (d.dict.map.keys(), d.dict.map.values()) |k, v| {
        if (std.mem.eql(u8, k.value.string, key)) return v;
    }
    return null;
}
