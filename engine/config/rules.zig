//! The configuration rules, computed by the engine: the providers Buck2's prelude gives a target of each (prelude/configurations/defs.bzl
//! and util.bzl, and tests/e2e_util/nano_prelude/cfg_rules.bzl and execution_platforms.bzl, at the commit config.zig names), from the
//! target's attributes. A target is of one of these rules when its rule is named so, wherever the rule is declared (the prelude, a
//! repository's own `.bzl` file): the engine does not run the rule's implementation (it analyses no target yet), it computes what that
//! implementation returns.
//!
//! | rule | attributes read | providers |
//! |---|---|---|
//! | `constraint_setting` | none | `ConstraintSettingInfo(label)` |
//! | `constraint_value` | `constraint_setting` | `ConstraintValueInfo(setting, label)`, and `ConfigurationInfo` of that one constraint |
//! | `constraint`, `exec_platform_marker_constraint` | `values`, `default`, `allow_trivial_constraint`, `aliases` | on the target, `ConstraintSettingInfo(label, default = label[default])`; on each sub-target `[value]` (and `[default]`, and each alias `[alias]`, which is the sub-target of its value), `ConstraintValueInfo(setting, label = label[value])` and `ConfigurationInfo` of that one constraint (prelude/configurations/rules.bzl, `constraint_impl`) |
//! | `config_setting` | `constraint_values`, `values` | `ConfigurationInfo`: each constraint value (a later one for a setting replaces an earlier), and `values` |
//! | `platform` | `deps`, `constraint_values` | `PlatformInfo(label, configuration)`: each dependency's configuration, then each constraint value, a later one for a setting replacing an earlier |
//! | `configuration_alias` | `actual` | the providers of `actual` |
//! | `execution_platform` | `platform`, `local_enabled`, `remote_enabled` | `ExecutionPlatformInfo(label, configuration of `platform`, executor)` |
//! | `execution_platforms` | `platforms` | `ExecutionPlatformRegistrationInfo`: each `platforms` entry's, or, with `platforms` None, one platform of the target's label with no constraint that runs locally |
//! | `none_rule` | none | `ConfigurationInfo` of one constraint, of the setting and the value both the target's label: a select key no platform matches (prelude/none.bzl, `prelude//:none`, which the prelude's toolchain dependencies select on) |
//!
//! A constraint value is read from a label that may name a sub-target (`//os/constraints:os[linux]`), in `constraint_values` of a
//! `config_setting` and of a `platform`, in `actual` of a `configuration_alias` and as a select key; the providers of a label with a
//! sub-target are those of that sub-target. A sub-target a target does not have is refused with Buck2's words
//! (app/buck2_build_api/src/interpreter/rule_defs/provider/collection.rs): ``requested sub target named `<name>` of target `<label>
//! (<unbound>)` is not available. Available subtargets are: `["a", "b"]` ``. A constraint setting with a default (the `constraint` rule's)
//! is set, for a configuration that sets none, to that default (`data.Configuration.has`).
//!
//! The refusals of `constraint_impl`'s `fail()`, with its words: fewer values than the rule needs (one with `allow_trivial_constraint`,
//! else two), the value `DEFAULT`, the value `default` when it is not the default, a value twice, a default that is no value, an alias
//! that is `default` or `DEFAULT`, that is a value, or that names no value.
//!
//! An attribute the rule does not have is read as its default in Buck2's prelude (none, `[]`, `{}`, `True` for `local_enabled`,
//! `False` for `remote_enabled`). An execution platform's configuration is bound to its own label (Buck2's `ExecutionPlatform`). A
//! dependency is read from an `attrs.dep()` or an `attrs.label()`; a `select()` in an attribute of a configuration target is refused,
//! as the target is not configured. Each target's providers are computed once per graph.
//!
//! Refusals, Buck2's words where Buck2 has them (app/buck2_configured/src/configuration.rs):
//!
//! - a `constraint_setting` that is not one: ``Expected `<label>` to be a `constraint_setting()` target, but it had no
//!   `ConstraintSettingInfo` provider.``;
//! - a constraint value that is not one: ``Expected `<label>` to be a `constraint_value()` target, but it had no `ConstraintValueInfo`
//!   provider.``;
//! - a platform that is not one: ``Expected `<label>` to be a `platform()` target, but it had no `PlatformInfo` provider.``;
//! - a select key without `ConfigurationInfo`: ``` `<label>` target doesn't have a `ConfigurationInfo` provider so it can't be selected.
//!   Possible selectable rules are `config_setting` and `constraint_value`.```;
//! - a target that reaches itself through these attributes: `Cycle in configuration targets: a -> b -> a`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const attrs = @import("attrs");
const rule = @import("rule");
const data = @import("data.zig");
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Error = graph.Error;
const Constraint = data.Constraint;
const NodeValue = attrs.NodeValue;

pub const Kind = enum {
    constraint_setting,
    constraint_value,
    constraint,
    exec_platform_marker_constraint,
    config_setting,
    platform,
    configuration_alias,
    execution_platform,
    execution_platforms,
    none_rule,
};

/// The configuration rule `n` is of, by its rule's name; null for any other rule. (A rule that makes a node is named: the package
/// refuses one that is not.)
pub fn kindOf(n: *const rule.Node) ?Kind {
    return std.meta.stringToEnum(Kind, n.rule.name.?);
}

/// A key of a config setting's `values` and the value it must have.
pub const KeyValue = struct { key: []const u8, value: []const u8 };

/// `ConfigurationInfo`: constraints (in Buck2's order, one per setting) and the config keys it requires (sorted by key).
pub const Setting = struct {
    constraints: []const Constraint,
    values: []const KeyValue,

    /// Buck2's `ConfigSettingData::refines`: `s` has more constraints and values than `t`, and each of `t`'s.
    pub fn refines(s: Setting, t: Setting) bool {
        if (s.constraints.len + s.values.len <= t.constraints.len + t.values.len) return false;
        for (t.constraints) |c| {
            for (s.constraints) |d| {
                if (d.setting.eql(c.setting) and d.value.eql(c.value)) break;
            } else return false;
        }
        for (t.values) |kv| {
            for (s.values) |x| {
                if (std.mem.eql(u8, x.key, kv.key) and std.mem.eql(u8, x.value, kv.value)) break;
            } else return false;
        }
        return true;
    }
};

/// `PlatformInfo`: the platform's label text and its configuration.
pub const Platform = struct {
    label: []const u8,
    configuration: data.Configuration,
};

/// `ExecutionPlatformInfo`.
pub const ExecutionPlatform = struct {
    label: labels.Label,
    configuration: data.Configuration,
    local_enabled: bool,
    remote_enabled: bool,
};

/// `ConstraintSettingInfo(label, default)`: the setting's label, and its default value (`label[default]`) when it has one.
pub const SettingInfo = struct {
    label: labels.Label,
    default: ?labels.Label = null,
};

/// What the engine computes for a configuration target. A `configuration_alias` has its `actual`'s.
pub const Info = union(enum) {
    /// `ConstraintSettingInfo`.
    constraint_setting: SettingInfo,
    /// `ConstraintValueInfo` (and `ConfigurationInfo` of the one constraint).
    constraint_value: Constraint,
    /// `ConfigurationInfo`.
    config_setting: Setting,
    platform: Platform,
    execution_platform: ExecutionPlatform,
    /// `ExecutionPlatformRegistrationInfo`.
    execution_platforms: []const ExecutionPlatform,
};

/// The providers of the configuration target `l` (the file comment says how); computed once per graph.
pub fn info(g: *Graph, l: labels.Label) Error!Info {
    for (g.infos.items) |k| if (k.label.eql(l)) return k.info;
    for (g.computing.items, 0..) |c, i| {
        if (!c.eql(l)) continue;
        const texts = try g.a.alloc([]const u8, g.computing.items.len - i + 1);
        for (g.computing.items[i..], texts[0 .. texts.len - 1]) |x, *s| s.* = try x.text(g.a);
        texts[texts.len - 1] = try l.text(g.a);
        return g.refuse("Cycle in configuration targets: {s}", &.{try std.mem.join(g.a, " -> ", texts)});
    }
    try g.computing.append(g.a, l);
    const got = compute(g, l);
    g.computing.items.len -= 1;
    const i = try got;
    try g.infos.append(g.a, .{ .label = l, .info = i });
    return i;
}

fn compute(g: *Graph, l: labels.Label) Error!Info {
    const n = try g.node(l);
    const k = kindOf(n) orelse return g.refuse("`{s}` is a `{s}` target, which has no configuration provider", &.{ n.text, n.rule.name.? });
    if (l.sub.len != 0) return subTarget(g, n, k, l);
    const target = n.label;
    switch (k) {
        .constraint_setting => return .{ .constraint_setting = .{ .label = target } },
        .constraint, .exec_platform_marker_constraint => {
            const d = try declared(g, n);
            return .{ .constraint_setting = .{ .label = target, .default = try withSub(g, target, d.default) } };
        },
        .constraint_value => {
            const s = try depOf(g, n, "constraint_setting") orelse return g.refuse("`{s}` has no `constraint_setting`", &.{n.text});
            const setting = try settingOf(g, s);
            return .{ .constraint_value = .{ .setting = setting.label, .value = target, .default = setting.default } };
        },
        .config_setting => {
            const cs = try constraintsOf(g, n, "constraint_values");
            return .{ .config_setting = .{ .constraints = try data.normalize(g.a, cs), .values = try valuesOf(g, n) } };
        },
        .platform => return platformInfo(g, n),
        .configuration_alias => return aliasInfo(g, n),
        .execution_platform => return executionPlatformInfo(g, n),
        .execution_platforms => return executionPlatformsInfo(g, n),
        .none_rule => {
            const one = try g.a.alloc(Constraint, 1);
            one[0] = .{ .setting = target, .value = target };
            return .{ .config_setting = .{ .constraints = one, .values = &.{} } };
        },
    }
}

/// `label` with the one sub-target `name`.
fn withSub(g: *Graph, label: labels.Label, name: []const u8) Allocator.Error!labels.Label {
    const sub = try g.a.alloc([]const u8, 1);
    sub[0] = name;
    var out = label;
    out.sub = sub;
    return out;
}

/// What a `constraint` target declares (`constraint_impl`, prelude/configurations/rules.bzl), checked: its values, its default value, and
/// its aliases (each an alias name and the value it names).
const Declared = struct {
    values: []const []const u8,
    default: []const u8,
    aliases: []const Alias,

    const Alias = struct { name: []const u8, value: []const u8 };

    /// The value the sub-target `name` stands for: a value, `default`, or an alias; null when the target has no such sub-target.
    fn resolve(d: Declared, name: []const u8) ?[]const u8 {
        if (std.mem.eql(u8, name, "default")) return d.default;
        if (has(d.values, name)) return name;
        for (d.aliases) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
        return null;
    }

    /// The names of the sub-targets, in the order `constraint_impl` makes them: each value, `default` unless it is a value, each alias.
    fn names(d: Declared, a: Allocator) Allocator.Error![]const []const u8 {
        const extra: usize = if (has(d.values, "default")) 0 else 1;
        const out = try a.alloc([]const u8, d.values.len + extra + d.aliases.len);
        @memcpy(out[0..d.values.len], d.values);
        if (extra == 1) out[d.values.len] = "default";
        for (d.aliases, out[d.values.len + extra ..]) |x, *o| o.* = x.name;
        return out;
    }
};

fn has(names: []const []const u8, name: []const u8) bool {
    for (names) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

/// The declarations of the `constraint` target `n`, refused with the text of `constraint_impl`'s `fail()` when they are not valid.
fn declared(g: *Graph, n: *const rule.Node) Error!Declared {
    const values = try stringsOf(g, n, "values");
    const default = try stringOf(g, n, "default");
    const trivial = try boolOf(g, n, "allow_trivial_constraint", false);
    if (values.len < @as(usize, if (trivial) 1 else 2)) {
        if (trivial) return g.refuse("constraint() rule must have at least one value.", &.{});
        return g.refuse(
            "constraint() rule must have at least two values. " ++
                "A single-value constraint has no selectivity: it can't express a choice between alternatives " ++
                "(e.g., 'linux' vs 'macos', 'enabled' vs 'disabled'), which is the whole point of a constraint. " ++
                "If you don't need to select between alternatives, you likely don't need a constraint at all.\n\n" ++
                "Set allow_trivial_constraint = True only if your constraint legitimately has just one value " ++
                "most of the time and may temporarily gain alternatives (e.g., versioned packages " ++
                "that pick up an extra value during an upgrade and drop it once the upgrade lands).",
            &.{},
        );
    }
    for (values, 0..) |v, i| {
        if (std.mem.eql(u8, v, "DEFAULT")) return g.refuse("'DEFAULT' is a reserved keyword and cannot be used as a constraint value. Use a different name to avoid confusion.", &.{});
        if (std.mem.eql(u8, v, "default") and !std.mem.eql(u8, default, "default")) {
            return g.refuse(
                "'default' can be used as a constraint value only when it is also the default value " ++
                    "(i.e. default = \"default\"); otherwise ':{s}[default]' is ambiguous between the value " ++
                    "named 'default' and the default value '{s}'.",
                &.{ n.label.name, default },
            );
        }
        if (has(values[0..i], v)) return g.refuse("Duplicate value '{s}' in constraint()", &.{v});
    }
    if (!has(values, default)) return g.refuse("default value '{s}' must be one of the declared values: {s}", &.{ default, try listText(g, values) });
    const given = try attr(g, n, "aliases") orelse return .{ .values = values, .default = default, .aliases = &.{} };
    const es = switch (given) {
        .dict => |es| es,
        else => return g.refuse("`{s}`: the attribute `aliases` is not a dict of strings", &.{n.text}),
    };
    const aliases = try g.a.alloc(Declared.Alias, es.len);
    for (es, aliases) |e, *out| {
        if (e.key != .string or e.value != .string) return g.refuse("`{s}`: the attribute `aliases` is not a dict of strings", &.{n.text});
        const name = e.key.string;
        const value = e.value.string;
        if (std.mem.eql(u8, name, "default") or std.mem.eql(u8, name, "DEFAULT")) return g.refuse("alias '{s}' is a reserved keyword and cannot be used as a constraint alias.", &.{name});
        if (has(values, name)) return g.refuse("alias '{s}' conflicts with a declared constraint value.", &.{name});
        if (!has(values, value)) return g.refuse("alias '{s}' targets value '{s}' which is not declared in values: {s}", &.{ name, value, try listText(g, values) });
        out.* = .{ .name = name, .value = value };
    }
    return .{ .values = values, .default = default, .aliases = aliases };
}

/// Starlark's text of a list of strings: `["a", "b"]`.
fn listText(g: *Graph, items: []const []const u8) Allocator.Error![]const u8 {
    // `[`, `]`, and for each item its quotes and the `, ` before each but the first.
    var len: usize = 2;
    for (items) |x| len += x.len + 4;
    const out = try g.a.alloc(u8, len - @as(usize, @min(items.len, 1)) * 2);
    var at: usize = 1;
    out[0] = '[';
    for (items, 0..) |x, i| {
        if (i != 0) {
            @memcpy(out[at..][0..2], ", ");
            at += 2;
        }
        out[at] = '"';
        @memcpy(out[at + 1 ..][0..x.len], x);
        out[at + 1 + x.len] = '"';
        at += x.len + 2;
    }
    out[at] = ']';
    return out;
}

/// The providers of the sub-target `l.sub` of the target `n` (of rule kind `k`): a `constraint` has one per value, `default` and alias, each
/// the providers of its value; a target of another rule has none.
fn subTarget(g: *Graph, n: *const rule.Node, k: Kind, l: labels.Label) Error!Info {
    switch (k) {
        .constraint, .exec_platform_marker_constraint => {},
        else => return noSubTarget(g, l, l.sub[0], &.{}),
    }
    const d = try declared(g, n);
    const value = d.resolve(l.sub[0]) orelse return noSubTarget(g, l, l.sub[0], try d.names(g.a));
    // The sub-target of a value has no sub-target of its own (`DefaultInfo()` with none).
    if (l.sub.len > 1) return noSubTarget(g, l, l.sub[1], &.{});
    return .{ .constraint_value = .{
        .setting = n.label,
        .value = try withSub(g, n.label, value),
        .default = try withSub(g, n.label, d.default),
    } };
}

/// Buck2's refusal of a sub-target `name` that the target `l` does not have; `available` are the names it has.
fn noSubTarget(g: *Graph, l: labels.Label, name: []const u8, available: []const []const u8) Error {
    var target = l;
    target.sub = &.{};
    return g.refuse(
        "requested sub target named `{s}` of target `{s} (<unbound>)` is not available. Available subtargets are: `{s}`",
        &.{ name, try target.text(g.a), try listText(g, available) },
    );
}

/// The string list attribute `name`, refused when the rule has none or it is not a list of strings.
fn stringsOf(g: *Graph, n: *const rule.Node, name: []const u8) Error![]const []const u8 {
    const v = try attr(g, n, name) orelse return g.refuse("`{s}` has no `{s}`", &.{ n.text, name });
    const xs = switch (v) {
        .list => |xs| xs,
        else => return g.refuse("`{s}`: the attribute `{s}` is not a list of strings", &.{ n.text, name }),
    };
    const out = try g.a.alloc([]const u8, xs.len);
    for (out, xs) |*o, x| {
        if (x != .string) return g.refuse("`{s}`: the attribute `{s}` is not a list of strings", &.{ n.text, name });
        o.* = x.string;
    }
    return out;
}

/// The string attribute `name`, refused when the rule has none or it is not a string.
fn stringOf(g: *Graph, n: *const rule.Node, name: []const u8) Error![]const u8 {
    const v = try attr(g, n, name) orelse return g.refuse("`{s}` has no `{s}`", &.{ n.text, name });
    return switch (v) {
        .string => |s| s,
        else => g.refuse("`{s}`: the attribute `{s}` is not a string", &.{ n.text, name }),
    };
}

/// `PlatformInfo` of the `platform` target `n`: its deps' constraints, then its own, a later one for a setting winning.
fn platformInfo(g: *Graph, n: *const rule.Node) Error!Info {
    var all: std.ArrayList(Constraint) = .empty;
    for (try depsOf(g, n, "deps")) |d| {
        const p = try platformOf(g, d);
        try all.appendSlice(g.a, p.configuration.bound.constraints);
    }
    try all.appendSlice(g.a, try constraintsOf(g, n, "constraint_values"));
    if (data.check(n.text)) |why| return g.refuse("`{s}`: {s}", &.{ n.text, why });
    return .{ .platform = .{ .label = n.text, .configuration = try data.Configuration.of(g.a, n.text, all.items) } };
}

/// The providers of the `configuration_alias` target `n`: its `actual`'s.
fn aliasInfo(g: *Graph, n: *const rule.Node) Error!Info {
    const actual = try depOf(g, n, "actual") orelse return g.refuse("`{s}` has no `actual`", &.{n.text});
    return info(g, actual);
}

/// `ExecutionPlatformInfo` of the `execution_platform` target `n`.
fn executionPlatformInfo(g: *Graph, n: *const rule.Node) Error!Info {
    const p = try depOf(g, n, "platform") orelse return g.refuse("`{s}` has no `platform`", &.{n.text});
    return .{ .execution_platform = .{
        .label = n.label,
        .configuration = try data.Configuration.of(g.a, n.text, (try platformOf(g, p)).configuration.bound.constraints),
        .local_enabled = try boolOf(g, n, "local_enabled", true),
        .remote_enabled = try boolOf(g, n, "remote_enabled", false),
    } };
}

/// `ExecutionPlatformRegistrationInfo` of the `execution_platforms` target `n`: its `platforms`, or, with none, itself as the one
/// execution platform, with no constraint.
fn executionPlatformsInfo(g: *Graph, n: *const rule.Node) Error!Info {
    // No `platforms` (the attribute, or its value): the target is its own one execution platform. `depsOf` has refused a select in it.
    const ds = try depsOf(g, n, "platforms");
    if (ds.len == 0 and isNone(n.get("platforms"))) {
        const one = try g.a.alloc(ExecutionPlatform, 1);
        one[0] = .{ .label = n.label, .configuration = try data.Configuration.of(g.a, n.text, &.{}), .local_enabled = true, .remote_enabled = false };
        return .{ .execution_platforms = one };
    }
    const out = try g.a.alloc(ExecutionPlatform, ds.len);
    for (out, ds) |*o, d| o.* = switch (try info(g, d)) {
        .execution_platform => |e| e,
        else => return g.refuse("Expected `{s}` to be an `execution_platform()` target, but it had no `ExecutionPlatformInfo` provider.", &.{try d.text(g.a)}),
    };
    return .{ .execution_platforms = out };
}

/// The setting the target `l` is: its `ConstraintSettingInfo`.
fn settingOf(g: *Graph, l: labels.Label) Error!SettingInfo {
    return switch (try info(g, l)) {
        .constraint_setting => |s| s,
        else => g.refuse("Expected `{s}` to be a `constraint_setting()` target, but it had no `ConstraintSettingInfo` provider.", &.{try l.text(g.a)}),
    };
}

/// The platform the target `l` is: `PlatformInfo`.
pub fn platformOf(g: *Graph, l: labels.Label) Error!Platform {
    return switch (try info(g, l)) {
        .platform => |p| p,
        else => g.refuse("Expected `{s}` to be a `platform()` target, but it had no `PlatformInfo` provider.", &.{try l.text(g.a)}),
    };
}

/// The `ConfigurationInfo` of the select key `l`.
pub fn keyOf(g: *Graph, l: labels.Label) Error!Setting {
    switch (try info(g, l)) {
        .config_setting => |s| return s,
        .constraint_value => |c| {
            const one = try g.a.alloc(Constraint, 1);
            one[0] = c;
            return .{ .constraints = one, .values = &.{} };
        },
        else => {},
    }
    return g.refuse("`{s}` target doesn't have a `ConfigurationInfo` provider so it can't be selected. Possible selectable rules are `config_setting` and `constraint_value`.", &.{try l.text(g.a)});
}

/// The constraint each label of the list attribute `name` is, in order.
fn constraintsOf(g: *Graph, n: *const rule.Node, name: []const u8) Error![]const Constraint {
    const ds = try depsOf(g, n, name);
    const out = try g.a.alloc(Constraint, ds.len);
    for (out, ds) |*o, d| o.* = switch (try info(g, d)) {
        .constraint_value => |c| c,
        else => return g.refuse("Expected `{s}` to be a `constraint_value()` target, but it had no `ConstraintValueInfo` provider.", &.{try d.text(g.a)}),
    };
    return out;
}

/// The value of the attribute `name` of `n`, null when its rule has none; a `select()` in it is refused.
fn attr(g: *Graph, n: *const rule.Node, name: []const u8) Error!?NodeValue {
    const v = n.get(name) orelse return null;
    if (holdsSelect(v)) return g.refuse("`{s}`: the attribute `{s}` of a configuration target cannot hold a `select()`", &.{ n.text, name });
    return v;
}

fn holdsSelect(v: NodeValue) bool {
    return switch (v) {
        .select, .concat, .select_fail, .select_incompatible => true,
        .list, .tuple => |xs| for (xs) |x| {
            if (holdsSelect(x)) break true;
        } else false,
        .dict => |es| for (es) |e| {
            if (holdsSelect(e.value)) break true;
        } else false,
        .one_of => |o| holdsSelect(o.value.*),
        else => false,
    };
}

/// The label a dependency value (`attrs.dep()` or `attrs.label()`) names, or null when `v` is not one.
fn labelOf(v: NodeValue) ?labels.Label {
    return switch (v) {
        .dep => |d| d.target.label,
        .label => |l| l.label,
        else => null,
    };
}

/// Whether `v` is absent or None.
fn isNone(v: ?NodeValue) bool {
    const x = v orelse return true;
    return switch (x) {
        .none => true,
        else => false,
    };
}

/// The label the attribute `name` names: null when the rule has no such attribute or it is None.
fn depOf(g: *Graph, n: *const rule.Node, name: []const u8) Error!?labels.Label {
    const v = try attr(g, n, name) orelse return null;
    if (isNone(v)) return null;
    return labelOf(v) orelse g.refuse("`{s}`: the attribute `{s}` is not a dependency", &.{ n.text, name });
}

/// The labels the list attribute `name` names; none when the rule has no such attribute or it is None.
fn depsOf(g: *Graph, n: *const rule.Node, name: []const u8) Error![]const labels.Label {
    const v = try attr(g, n, name) orelse return &.{};
    const xs = switch (v) {
        .none => return &.{},
        .list, .tuple => |xs| xs,
        else => return g.refuse("`{s}`: the attribute `{s}` is not a list of dependencies", &.{ n.text, name }),
    };
    const out = try g.a.alloc(labels.Label, xs.len);
    for (out, xs) |*o, x| o.* = labelOf(x) orelse return g.refuse("`{s}`: the attribute `{s}` is not a list of dependencies", &.{ n.text, name });
    return out;
}

/// The bool attribute `name`, or `default` when the rule has none.
fn boolOf(g: *Graph, n: *const rule.Node, name: []const u8, default: bool) Error!bool {
    const v = try attr(g, n, name) orelse return default;
    return switch (v) {
        .bool => |b| b,
        else => g.refuse("`{s}`: the attribute `{s}` is not a bool", &.{ n.text, name }),
    };
}

/// A config setting's `values`: each key and value a string, sorted by key (a dict's keys are distinct).
fn valuesOf(g: *Graph, n: *const rule.Node) Error![]const KeyValue {
    const v = try attr(g, n, "values") orelse return &.{};
    const es = switch (v) {
        .dict => |es| es,
        else => return g.refuse("`{s}`: the attribute `values` is not a dict of strings", &.{n.text}),
    };
    const out = try g.a.alloc(KeyValue, es.len);
    for (es, out) |e, *o| {
        if (e.key != .string or e.value != .string) return g.refuse("`{s}`: the attribute `values` is not a dict of strings", &.{n.text});
        o.* = .{ .key = e.key.string, .value = e.value.string };
    }
    std.mem.sort(KeyValue, out, {}, keyLess);
    return out;
}

fn keyLess(_: void, x: KeyValue, y: KeyValue) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}
