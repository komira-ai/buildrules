//! The plugin lists of a configured target (Buck2's `PluginLists` and their making in `gather_deps`, app/buck2_core/src/plugins.rs and
//! app/buck2_configured/src/nodes.rs at the commit config.zig names).
//!
//! A target's plugin lists say, for each plugin kind, which targets are its plugins of that kind, each once, in the order first met, and
//! how each came: **direct** (a value of an `attrs.plugin_dep` of the kind the target gave), **propagate** (pulled from a dependency
//! whose attribute pulls and pushes the kind: the target passes it on in turn), or **no_propagate** (pulled from a dependency whose
//! attribute pulls the kind only: the target keeps it). A plugin met twice keeps the strongest of the ways it came, in that order
//! (direct strongest).
//!
//! They are made in Buck2's order: first every plugin dependency of the target's attributes (resolved for its configuration), in the
//! order of the rule's attributes and of their values; then, for each dependency an `attrs.dep` names that pulls plugins (each once, in
//! the order first met), the plugins of each kind in the dependency's own lists that it pulls (the kinds sorted, as Buck2's map sorts
//! them), except those that came to the dependency as no_propagate. A dependency named by two attributes pulls a kind when either does,
//! and pushes it when either does.
//!
//! A plugin dependency whose target's rule is a toolchain rule is refused, ``Plugin dep `<label>` is a toolchain rule`` (Buck2's
//! `check_plugin_deps`). The plugin targets are not configured here: engine/config configures those of the kinds the target's rule
//! uses (`uses_plugins`) as its execution dependencies (configured.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const attrs = @import("attrs");
const rule = @import("rule");
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Error = graph.Error;
const NodeValue = attrs.NodeValue;
const AttrType = attrs.AttrType;
const PluginKind = attrs.types.PluginKind;

/// How a plugin came to a target (Buck2's `PluginListElemKind`); a later value is a stronger one.
pub const How = enum(u8) {
    no_propagate,
    propagate,
    direct,
};

/// One plugin of a kind: its target (unconfigured, no sub-target), the target's node, and how it came.
pub const Entry = struct {
    target: labels.Label,
    node: *const rule.Node,
    how: How,
};

/// The plugins of one kind, each once, in the order first met.
pub const List = struct {
    kind: PluginKind,
    entries: []const Entry,
};

/// The entries of `kind` in `lists`, none when it has none.
pub fn of(lists: []const List, kind: PluginKind) []const Entry {
    for (lists) |l| if (l.kind.eql(kind)) return l.entries;
    return &.{};
}

/// A dependency that pulls plugins: its target and the `attrs.dep` types that name it.
pub const Pulling = struct {
    target: labels.Label,
    types: std.ArrayList(*const AttrType.Dep) = .empty,

    /// Whether the plugins of `kind` are pulled (null: not), and pushed (true) by any of the types.
    pub fn pulls(p: Pulling, kind: PluginKind) ?bool {
        var out: ?bool = null;
        for (p.types.items) |d| if (d.pulls(kind)) |push| {
            out = (out orelse false) or push;
        };
        return out;
    }
};

/// The plugin lists of one target being made (see the file comment).
pub const Gathered = struct {
    lists: std.ArrayList(Building) = .empty,
    /// The dependencies that pull plugins, each once, in the order first met.
    pulling: std.ArrayList(Pulling) = .empty,

    const Building = struct { kind: PluginKind, entries: std.ArrayList(Entry) = .empty };

    /// Adds `plugin` to the plugins of `kind`, or makes it stronger when its target is there.
    pub fn insert(g: *Gathered, a: Allocator, kind: PluginKind, plugin: Entry) Allocator.Error!void {
        const b = for (g.lists.items) |*x| {
            if (x.kind.eql(kind)) break x;
        } else blk: {
            try g.lists.append(a, .{ .kind = kind });
            break :blk &g.lists.items[g.lists.items.len - 1];
        };
        for (b.entries.items) |*e| if (e.target.eql(plugin.target)) {
            if (@intFromEnum(plugin.how) > @intFromEnum(e.how)) e.how = plugin.how;
            return;
        };
        try b.entries.append(a, plugin);
    }

    /// Reads the value `v` of the type `ty` (an attribute's, resolved for the target's configuration, so a value of each type below is
    /// of its kind): each plugin dependency added as direct, each `attrs.dep` that pulls plugins kept in `pulling`. Each plugin
    /// dependency's target is read from `gr`, and refused when its rule is a toolchain rule.
    pub fn walk(g: *Gathered, gr: *Graph, ty: *const AttrType, v: NodeValue) Error!void {
        const a = gr.a;
        switch (ty.*) {
            .option => |inner| if (v != .none) try g.walk(gr, inner, v),
            .plugin_dep => |k| {
                const target = v.plugin_dep.label;
                const n = try gr.node(target);
                if (n.rule.kind == .toolchain) return gr.refuse("Plugin dep `{s}` is a toolchain rule", &.{n.text});
                try g.insert(a, k, .{ .target = target, .node = n, .how = .direct });
            },
            .dep => |*d| if (d.pushes_all or d.pulls_plugins.len != 0 or d.pulls_and_pushes_plugins.len != 0) {
                var target = v.dep.target.label;
                target.sub = &.{};
                const p = for (g.pulling.items) |*x| {
                    if (x.target.eql(target)) break x;
                } else blk: {
                    try g.pulling.append(a, .{ .target = target });
                    break :blk &g.pulling.items[g.pulling.items.len - 1];
                };
                try p.types.append(a, d);
            },
            .list => |inner| for (v.list) |x| try g.walk(gr, inner, x),
            .tuple => |ts| for (ts, v.tuple) |t, x| try g.walk(gr, t, x),
            .dict => |d| for (v.dict) |e| {
                try g.walk(gr, d.key, e.key);
                try g.walk(gr, d.value, e.value);
            },
            .one_of => |alts| try g.walk(gr, alts[v.one_of.index], v.one_of.value.*),
            else => {},
        }
    }

    /// Adds what the dependency `p` pulls from its lists `from` (see the file comment).
    pub fn pull(g: *Gathered, a: Allocator, p: Pulling, from: []const List) Allocator.Error!void {
        for (from) |l| {
            const push = p.pulls(l.kind) orelse continue;
            for (l.entries) |e| {
                if (e.how == .no_propagate) continue;
                try g.insert(a, l.kind, .{ .target = e.target, .node = e.node, .how = if (push) .propagate else .no_propagate });
            }
        }
    }

    /// The lists, their kinds sorted by name, then by file.
    pub fn finish(g: *Gathered, a: Allocator) Allocator.Error![]const List {
        const out = try a.alloc(List, g.lists.items.len);
        for (g.lists.items, out) |b, *o| o.* = .{ .kind = b.kind, .entries = b.entries.items };
        std.mem.sort(List, out, {}, byKind);
        return out;
    }
};

fn byKind(_: void, x: List, y: List) bool {
    return switch (std.mem.order(u8, x.kind.name, y.kind.name)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.lessThan(u8, x.kind.file, y.kind.file),
    };
}
