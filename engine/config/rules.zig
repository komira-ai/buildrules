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
//! | `config_setting` | `constraint_values`, `values` | `ConfigurationInfo`: each constraint value (a later one for a setting replaces an earlier), and `values` |
//! | `platform` | `deps`, `constraint_values` | `PlatformInfo(label, configuration)`: each dependency's configuration, then each constraint value, a later one for a setting replacing an earlier |
//! | `configuration_alias` | `actual` | the providers of `actual` |
//! | `execution_platform` | `platform`, `local_enabled`, `remote_enabled` | `ExecutionPlatformInfo(label, configuration of `platform`, executor)` |
//! | `execution_platforms` | `platforms` | `ExecutionPlatformRegistrationInfo`: each `platforms` entry's, or, with `platforms` None, one platform of the target's label with no constraint that runs locally |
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
    config_setting,
    platform,
    configuration_alias,
    execution_platform,
    execution_platforms,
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

/// What the engine computes for a configuration target. A `configuration_alias` has its `actual`'s.
pub const Info = union(enum) {
    /// `ConstraintSettingInfo`: the setting's label.
    constraint_setting: labels.Label,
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
    const target = n.label;
    switch (k) {
        .constraint_setting => return .{ .constraint_setting = target },
        .constraint_value => {
            const s = try depOf(g, n, "constraint_setting") orelse return g.refuse("`{s}` has no `constraint_setting`", &.{n.text});
            return .{ .constraint_value = .{ .setting = try settingOf(g, s), .value = target } };
        },
        .config_setting => {
            const cs = try constraintsOf(g, n, "constraint_values");
            return .{ .config_setting = .{ .constraints = try data.normalize(g.a, cs), .values = try valuesOf(g, n) } };
        },
        .platform => return platformInfo(g, n),
        .configuration_alias => return aliasInfo(g, n),
        .execution_platform => return executionPlatformInfo(g, n),
        .execution_platforms => return executionPlatformsInfo(g, n),
    }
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

/// The setting the target `l` is: `ConstraintSettingInfo`'s label.
fn settingOf(g: *Graph, l: labels.Label) Error!labels.Label {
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
