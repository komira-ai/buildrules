//! A target configured for a configuration: each `select()` of its attributes resolved, each sum concatenated (Buck2's
//! `CoercedAttrRef::configure`, `select_view` and `ConfiguredAttr::concat`, app/buck2_node/src/attrs/coerced/configure.rs, select.rs and
//! configured_attr.rs at the commit config.zig names).
//!
//! **A select.** A key matches the configuration when the configuration has each constraint of the key's `ConfigurationInfo` and each
//! of its `values` is the value of that config key of RULES.toml. Of the keys that match, the one that refines every other wins (a key
//! refines another when it has more constraints and values and has each of the other's: `rules.Setting.refines`), wherever it is in
//! the dict. When none refines all the others, the keys no other refines are kept; if their values are all equal the first is taken,
//! else ``Both select keys `<a>` and `<b>` match the configuration, but neither is more specific and they have different values``
//! (`a` the first kept, `b` the first kept with another value). No key matching, the `DEFAULT` branch is taken; with no `DEFAULT`:
//! ``None of <n> conditions matched configuration `<cfg>` and no default was set:`` and one line `  <key>` per key, in order.
//!
//! A branch taken that is `select_fail(msg)` fails, `select resolved to select_fail(): <msg>`; one that is `select_incompatible(msg)`
//! makes the target incompatible with the configuration (`Outcome.incompatible`, holding `msg`).
//!
//! **Compatibility.** A configured target is incompatible with its configuration (`Incompatible.unsatisfied`) when a key of its
//! `target_compatible_with` does not match the configuration (the first that does not is the one named), or when its `compatible_with`
//! has keys and none matches (its first key is named) (Buck2's `check_compatible`); a key is matched as a select key is.
//!
//! **A sum** (`concat`): each item resolved; the first decides. Items of an `attrs.one_of` must all be of one alternative (``Cannot
//! concatenate values coerced/configured to different oneof variants: `<t1>` and `<t2>` ``), concatenated as that alternative. Lists
//! are joined, dicts merged (``got same key in both sides of dictionary concat (key `<k>`)``; a sorted dict's entries sorted by key's
//! text), strings joined, and the parts of args joined, each part kept apart (Buck2's `StringWithMacros::concat`). A first item of
//! another kind is refused, ``addition not supported for this attribute type `<v>` ``; a later item of another kind than the first,
//! ``addition not supported for these attribute type `<list|dict|string|arg>` and value `<v>` ``.
//!
//! **A config key of `values`.** The key is the name of a key RULES.toml declares in `[config]` (a key it does not declare is refused
//! with its line, as `read_config` refuses one); its value matches the string when it is that string, `true`/`false` for a bool, the
//! decimal digits of an int. A list key is refused: a `values` entry compares one string.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const attrs = @import("attrs");
const rule = @import("rule");
const rules_toml = @import("rules_toml");
const data = @import("data.zig");
const rules = @import("rules.zig");
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Error = graph.Error;
const NodeValue = attrs.NodeValue;
const AttrType = attrs.AttrType;
const Select = attrs.node_value.Select;

/// A value resolved for a configuration, or the message of the `select_incompatible` it took.
pub const Outcome = union(enum) {
    value: NodeValue,
    incompatible: []const u8,
};

/// A target configured: its configured label, its node, and the value of each attribute of its rule, in the rule's order.
pub const Configured = struct {
    label: labels.ConfiguredLabel,
    node: *const rule.Node,
    values: []const NodeValue,

    /// The configured value of the attribute `name`, or null when the rule has none.
    pub fn get(c: Configured, name: []const u8) ?NodeValue {
        return c.values[c.node.rule.index(name) orelse return null];
    }
};

/// Why a target is incompatible with a configuration: the message of the `select_incompatible` it took, or the key of its
/// `target_compatible_with` or `compatible_with` that is not satisfied.
pub const Incompatible = union(enum) {
    select: []const u8,
    unsatisfied: labels.Label,
};

/// The target `n` configured for `cfg` (which `g`'s arena, or longer, holds), or why it is incompatible with `cfg`.
pub fn configure(g: *Graph, n: *const rule.Node, cfg: *const data.Configuration) Error!union(enum) { configured: Configured, incompatible: Incompatible } {
    const values = try g.a.alloc(NodeValue, n.rule.spec.len);
    for (n.rule.spec, values, 0..) |e, *v, i| {
        switch (try resolve(g, cfg, e.attr.ty, n.value(i))) {
            .value => |x| v.* = x,
            .incompatible => |m| return .{ .incompatible = .{ .select = m } },
        }
    }
    const c: Configured = .{ .label = data.configured(n.label, cfg), .node = n, .values = values };
    if (try unsatisfied(g, cfg, c)) |k| return .{ .incompatible = .{ .unsatisfied = k } };
    return .{ .configured = c };
}

/// Buck2's compatibility of a configured target (`check_compatible`): the first key of `target_compatible_with` that does not match
/// `cfg`; else, when `compatible_with` has keys and none matches, its first; else null.
fn unsatisfied(g: *Graph, cfg: *const data.Configuration, c: Configured) Error!?labels.Label {
    for (c.get("target_compatible_with").?.list) |k| {
        if (!try matches(g, cfg, try rules.keyOf(g, keyLabel(k)))) return keyLabel(k);
    }
    const any = c.get("compatible_with").?.list;
    for (any) |k| {
        if (try matches(g, cfg, try rules.keyOf(g, keyLabel(k)))) return null;
    }
    return if (any.len == 0) null else keyLabel(any[0]);
}

/// The label of an element of `target_compatible_with` or `compatible_with` (a list of `attrs.label()`).
fn keyLabel(v: NodeValue) labels.Label {
    return v.label.label;
}

/// `v`, a value of the type `ty`, resolved for `cfg` (the file comment says how).
pub fn resolve(g: *Graph, cfg: *const data.Configuration, ty: *const AttrType, v: NodeValue) Error!Outcome {
    switch (v) {
        .select => |s| {
            const taken = try pick(g, cfg, s) orelse return g.refuse("{s}", &.{try noMatch(g, cfg, s)});
            return resolve(g, cfg, ty, taken);
        },
        .select_fail => |m| return g.refuse("select resolved to select_fail(): {s}", &.{m}),
        .select_incompatible => |m| return .{ .incompatible = m },
        .concat => |items| {
            const out = try g.a.alloc(NodeValue, items.len);
            for (items, out) |x, *o| switch (try resolve(g, cfg, ty, x)) {
                .value => |y| o.* = y,
                .incompatible => |m| return .{ .incompatible = m },
            };
            return .{ .value = try concat(g, ty, out) };
        },
        .list, .tuple => |xs| {
            const inner = switch (nonOptional(ty).*) {
                .list => |t| t,
                .tuple => |ts| return tuple(g, cfg, ts, v),
                else => ty,
            };
            const out = try g.a.alloc(NodeValue, xs.len);
            for (xs, out) |x, *o| switch (try resolve(g, cfg, inner, x)) {
                .value => |y| o.* = y,
                .incompatible => |m| return .{ .incompatible = m },
            };
            return .{ .value = if (v == .list) .{ .list = out } else .{ .tuple = out } };
        },
        .dict => |es| {
            const vt = switch (nonOptional(ty).*) {
                .dict => |d| d.value,
                else => ty,
            };
            const out = try g.a.alloc(attrs.node_value.Entry, es.len);
            for (es, out) |e, *o| switch (try resolve(g, cfg, vt, e.value)) {
                .value => |y| o.* = .{ .key = e.key, .value = y },
                .incompatible => |m| return .{ .incompatible = m },
            };
            return .{ .value = .{ .dict = out } };
        },
        .one_of => |x| {
            // A value of an alternative comes from an `attrs.one_of` type, which has that alternative.
            return switch (try resolve(g, cfg, nonOptional(ty).one_of[x.index], x.value.*)) {
                .value => |y| .{ .value = try oneOf(g, y, x.index) },
                .incompatible => |m| .{ .incompatible = m },
            };
        },
        else => return .{ .value = v },
    }
}

fn tuple(g: *Graph, cfg: *const data.Configuration, ts: []const *const AttrType, v: NodeValue) Error!Outcome {
    const xs = v.tuple;
    const out = try g.a.alloc(NodeValue, xs.len);
    // A tuple's value has one element per element type.
    for (xs, out, ts) |x, *o, t| switch (try resolve(g, cfg, t, x)) {
        .value => |y| o.* = y,
        .incompatible => |m| return .{ .incompatible = m },
    };
    return .{ .value = .{ .tuple = out } };
}

fn oneOf(g: *Graph, v: NodeValue, index: u32) Allocator.Error!NodeValue {
    const held = try g.a.create(NodeValue);
    held.* = v;
    return .{ .one_of = .{ .value = held, .index = index } };
}

/// `ty` without its `attrs.option` (a value of an option holds no trace of it).
fn nonOptional(ty: *const AttrType) *const AttrType {
    var t = ty;
    while (t.* == .option) t = t.option;
    return t;
}

/// The value of the branch of `s` that `cfg` takes, or null when no key matches and there is no `DEFAULT`.
fn pick(g: *Graph, cfg: *const data.Configuration, s: *const Select) Error!?NodeValue {
    const Match = struct { key: []const u8, setting: rules.Setting, value: NodeValue };
    var matched: std.ArrayList(Match) = .empty;
    for (s.branches) |b| {
        const setting = try rules.keyOf(g, try conditionLabel(g, b.condition));
        if (try matches(g, cfg, setting)) try matched.append(g.a, .{ .key = b.condition, .setting = setting, .value = b.value });
    }
    if (matched.items.len == 0) return if (s.default) |d| d.* else null;
    // Buck2's `select_view`: the one that refines each other, if there is one.
    var best = matched.items[0];
    for (matched.items[1..]) |m| {
        if (m.setting.refines(best.setting)) {
            best = m;
        } else if (!best.setting.refines(m.setting)) {
            return try slow(g, matched.items);
        }
    }
    return best.value;
}

/// Buck2's `select_view_slow`: the keys no other refines; one value if they agree, else refused.
fn slow(g: *Graph, matched: anytype) Error!NodeValue {
    const M = @TypeOf(matched[0]);
    var kept: std.ArrayList(M) = .empty;
    for (matched) |m| {
        var refined = false;
        for (kept.items) |k| {
            if (k.setting.refines(m.setting)) refined = true;
        }
        if (refined) continue;
        var i: usize = 0;
        while (i < kept.items.len) {
            if (m.setting.refines(kept.items[i].setting)) {
                _ = kept.orderedRemove(i);
            } else i += 1;
        }
        try kept.append(g.a, m);
    }
    const first = kept.items[0];
    for (kept.items[1..]) |k| {
        if (!k.value.eql(first.value)) {
            return g.refuse("Both select keys `{s}` and `{s}` match the configuration, but neither is more specific and they have different values", &.{ first.key, k.key });
        }
    }
    return first.value;
}

fn noMatch(g: *Graph, cfg: *const data.Configuration, s: *const Select) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(g.a);
    const w = &out.writer;
    w.print("None of {d} conditions matched configuration `{s}` and no default was set:", .{ s.branches.len, try cfg.text(g.a) }) catch return error.OutOfMemory;
    for (s.branches) |b| w.print("\n  {s}", .{b.condition}) catch return error.OutOfMemory;
    return out.written();
}

/// The label of a select key, as engine/select keeps it: its canonical text, which engine/select made from a label of this resolver, so
/// the one error left is running out of memory.
fn conditionLabel(g: *Graph, text: []const u8) Error!labels.Label {
    var lf: labels.Failure = .{};
    return g.o.resolver.label(g.a, text, .absolute, .{ .cell = g.o.resolver.root }, &lf) catch return error.OutOfMemory;
}

/// Whether `cfg` has each constraint of `setting` and each of its config keys has its value.
pub fn matches(g: *Graph, cfg: *const data.Configuration, setting: rules.Setting) Error!bool {
    if (!cfg.has(setting.constraints)) return false;
    for (setting.values) |kv| {
        if (!try configHas(g, kv)) return false;
    }
    return true;
}

fn configHas(g: *Graph, kv: rules.KeyValue) Error!bool {
    var refusal: rules_toml.Refusal = .{};
    const value = g.o.rules.readConfig(g.a, kv.key, .{ .file = g.o.rules.file, .line = 0 }, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return g.refuse("config_setting `values`: {s}", &.{refusal.message}),
    };
    return switch (value) {
        .string => |s| std.mem.eql(u8, s, kv.value),
        .bool => |b| std.mem.eql(u8, if (b) "true" else "false", kv.value),
        .int => |i| std.mem.eql(u8, try std.fmt.allocPrint(g.a, "{d}", .{i}), kv.value),
        .list => g.refuse("config_setting `values`: the config key `{s}` is a list, and a value compares one string", &.{kv.key}),
    };
}

/// The items of a sum, each resolved, as one value (the file comment says how).
fn concat(g: *Graph, ty: *const AttrType, items: []const NodeValue) Error!NodeValue {
    if (items.len == 0) return .{ .list = &.{} };
    const t = nonOptional(ty);
    if (items[0] == .one_of) {
        const index = items[0].one_of.index;
        const inner = try g.a.alloc(NodeValue, items.len);
        // Each item of a sum of a `one_of` attribute is a value of one of its alternatives.
        for (items, inner) |x, *o| {
            if (x.one_of.index != index) {
                return g.refuse("Cannot concatenate values coerced/configured to different oneof variants: `{s}` and `{s}`", &.{ try alternative(g, t, index), try alternative(g, t, x.one_of.index) });
            }
            o.* = x.one_of.value.*;
        }
        return oneOf(g, try concat(g, t.one_of[index], inner), index);
    }
    const class: []const u8 = switch (items[0]) {
        .list => "list",
        .dict => "dict",
        .string => "string",
        .arg => "arg",
        else => return g.refuse("addition not supported for this attribute type `{s}`", &.{try display(g, items[0])}),
    };
    for (items[1..]) |x| {
        if (std.meta.activeTag(x) != std.meta.activeTag(items[0])) {
            return g.refuse("addition not supported for these attribute type `{s}` and value `{s}`", &.{ class, try display(g, x) });
        }
    }
    switch (items[0]) {
        .list => {
            var out: std.ArrayList(NodeValue) = .empty;
            for (items) |x| try out.appendSlice(g.a, x.list);
            return .{ .list = out.items };
        },
        .dict => {
            var out: std.ArrayList(attrs.node_value.Entry) = .empty;
            for (items) |x| for (x.dict) |e| {
                for (out.items) |o| {
                    if (o.key.eql(e.key)) return g.refuse("got same key in both sides of dictionary concat (key `{s}`)", &.{try display(g, e.key)});
                }
                try out.append(g.a, e);
            };
            if (t.* == .dict and t.dict.sorted) try sortByKeyText(g, out.items);
            return .{ .dict = out.items };
        },
        .arg => {
            // The parts of each, in order (attrs' macros.zig, `Arg.concat`).
            const args = try g.a.alloc(*const attrs.macros.Arg, items.len);
            for (items, args) |x, *o| o.* = x.arg;
            return .{ .arg = try attrs.macros.Arg.concat(g.a, args) };
        },
        // The kind left is `.string`: `class` above refused every other.
        else => {
            var out: std.ArrayList(u8) = .empty;
            for (items) |x| try out.appendSlice(g.a, x.string);
            return .{ .string = out.items };
        },
    }
}

fn sortByKeyText(g: *Graph, es: []attrs.node_value.Entry) Allocator.Error!void {
    const Keyed = struct {
        text: []const u8,
        e: attrs.node_value.Entry,
        fn less(_: void, x: @This(), y: @This()) bool {
            return std.mem.lessThan(u8, x.text, y.text);
        }
    };
    const keyed = try g.a.alloc(Keyed, es.len);
    for (keyed, es) |*k, e| k.* = .{ .text = try display(g, e.key), .e = e };
    std.mem.sort(Keyed, keyed, {}, Keyed.less);
    for (es, keyed) |*e, k| e.* = k.e;
}

/// Buck2's display of a value (`as_display_no_ctx`).
fn display(g: *Graph, v: NodeValue) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(g.a);
    v.writeDisplay(&out.writer) catch return error.OutOfMemory;
    return out.written();
}

/// The type of the alternative `index` of the `one_of` type `t`, as Buck2 writes a type.
fn alternative(g: *Graph, t: *const AttrType, index: u32) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(g.a);
    t.one_of[index].format(&out.writer) catch return error.OutOfMemory;
    return out.written();
}
