//! The execution groups of a target being configured (configured.zig; engine/analysis/docs/execution-groups.md): which group a
//! dependency of a resolved value is in, read from the attribute's type, and the constraints of each group's execution platform.
//!
//! A rule's groups are numbered: 0 is the default group (`DefaultExecGroup`), `i + 1` the `i`th of the rule's `exec_groups`. A
//! dependency is in the group its `attrs.exec_dep` or `attrs.toolchain_dep` names, the tools of an `attrs.arg` in the arg's; any other
//! dependency, and one with no group, in the default group.
//!
//! The constraints of a group are the keys of the target's `exec_compatible_with`, then those of the rule's `attrs.exec_compatible_with`
//! attribute of that group, when it has one; with such an attribute they are sorted (by cell, package, name) and each kept once, as
//! Buck2 keeps them in a set (`ExecutionPlatformConstraints::for_execution_group`). Without one they are the target's, as written.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const attrs = @import("attrs");
const rule = @import("rule");
const platform = @import("platform.zig");
const resolve = @import("resolve.zig");
const AttrType = attrs.types.AttrType;
const ExecGroupId = attrs.types.ExecGroupId;
const NodeValue = attrs.NodeValue;

/// A named execution group of a configured target, with its execution platform: null when none holds and the group has no dependency.
pub const Group = struct {
    id: ExecGroupId,
    execution: ?*const platform.Execution,
};

/// The number of the group `g` (null: the default group) of the rule `r`; a group the rule declares, as engine/rule holds each.
pub fn index(r: *const rule.Rule, g: ?ExecGroupId) usize {
    const id = g orelse return 0;
    var i: usize = 0;
    while (!r.exec_groups[i].eql(id)) i += 1;
    return i + 1;
}

/// The group a dependency of the type `ty` is in: an exec dep's or a toolchain dep's, an arg's tools'; null for the default group.
pub fn of(ty: *const AttrType) ?ExecGroupId {
    return switch (nonOptional(ty).*) {
        .dep => |d| d.group,
        .arg => |x| x.group,
        else => null,
    };
}

/// The type of each item of a list of the type `ty`; `any` where a value is not of its type's shape.
pub fn item(ty: *const AttrType) *const AttrType {
    return switch (nonOptional(ty).*) {
        .list => |inner| inner,
        else => &any,
    };
}

/// The type of the `i`th element of a tuple of the type `ty`.
pub fn element(ty: *const AttrType, i: usize) *const AttrType {
    return switch (nonOptional(ty).*) {
        .tuple => |ts| ts[i],
        else => &any,
    };
}

/// The type of the keys (`value` false) or the values of a dict of the type `ty`.
pub fn entry(ty: *const AttrType, value: bool) *const AttrType {
    return switch (nonOptional(ty).*) {
        .dict => |d| if (value) d.value else d.key,
        else => &any,
    };
}

/// The type of the alternative `i` of a one_of of the type `ty`.
pub fn choice(ty: *const AttrType, i: u32) *const AttrType {
    return switch (nonOptional(ty).*) {
        .one_of => |alts| alts[i],
        else => &any,
    };
}

const any: AttrType = .any;

fn nonOptional(ty: *const AttrType) *const AttrType {
    var t = ty;
    while (t.* == .option) t = t.option;
    return t;
}

/// The constraints of the group numbered `group` of the target `c` (the file comment).
pub fn constraints(a: Allocator, c: resolve.Configured, group: usize) Allocator.Error![]const labels.Label {
    const r = c.node.rule;
    var keys: std.ArrayList(labels.Label) = .empty;
    for (c.get("exec_compatible_with").?.list) |k| try keys.append(a, k.label.label);
    const own = for (r.spec, c.values) |e, v| {
        const g = e.attr.exec_compatible_with orelse continue;
        const n: ?ExecGroupId = switch (g) {
            .default => null,
            .named => |x| x,
        };
        if (index(r, n) == group) break v;
    } else return keys.items;
    for (own.list) |k| try keys.append(a, k.label.label);
    std.mem.sort(labels.Label, keys.items, {}, lessThan);
    var kept: std.ArrayList(labels.Label) = .empty;
    for (keys.items) |k| {
        for (kept.items) |x| {
            if (x.eql(k)) break;
        } else try kept.append(a, k);
    }
    return kept.items;
}

/// By cell, package and name (`std.mem.sort` is stable: two keys of one target keep their order).
fn lessThan(_: void, x: labels.Label, y: labels.Label) bool {
    for ([_][2][]const u8{ .{ x.cell, y.cell }, .{ x.package, y.package }, .{ x.name, y.name } }) |p| {
        const o = std.mem.order(u8, p[0], p[1]);
        if (o != .eq) return o == .lt;
    }
    return false;
}
