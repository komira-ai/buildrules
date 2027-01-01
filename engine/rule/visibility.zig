//! `visibility` and `within_view` (Buck2's `VisibilitySpecification` and `WithinViewSpecification`, app/buck2_node/src/visibility.rs at
//! the commit attrs.zig names), and the two checks Buck2 makes of them, with Buck2's texts.
//!
//! A specification (`Spec`) is every target (`PUBLIC`) or a list of target patterns: `//pkg:name` (one target), `//pkg:` (the targets of
//! one package) and `//pkg/...` (the targets of a directory and of the directories below it, in its cell). A list with `PUBLIC` anywhere
//! is `PUBLIC` (Buck2's `VisibilityWithinViewBuilder`). An empty `visibility` is no target; an empty `within_view` is `PUBLIC`
//! (`build_within_view`). `inherit = True` of `package()` puts a child's list after its parent's, and `PUBLIC` on either side is
//! `PUBLIC` (`extend_with`).
//!
//! - A dependency edge (`checkEdge`, for the part of the engine that resolves a target's dependency to the dependency's node, which
//!   calls it as it makes the edge; no module does yet): the dependency must be in the depender's package, or its `visibility` must
//!   hold the depender (Buck2's `is_visible_to`), else the edge is refused with Buck2's `NotVisibleTo`, which names both targets.
//! - A target's own dependencies (`outsideView`, read by package.zig when the target is declared, as Buck2's `check_within_view` is):
//!   each dependency an attribute the target gave names must be in the target's package, in the attribute's default, or held by the
//!   target's `within_view`. The dependencies are those Buck2's traversal reaches: `dep`, `exec_dep` and `toolchain_dep` values, a
//!   `transition_dep` (the label of its transition, its own or its attribute's `cfg`, first, then its target), a `configured_dep` (its
//!   target, then the target of its platform), the label of a `source`,
//!   a `plugin_dep`, the target of each macro of an `arg` that names one (`$(location t)`, `$(exe t)`, `$(<name> t)`, ...: attrs'
//!   macros.zig), inside lists, tuples, dicts (keys and values), `one_of`, the values of a `select()` (not its keys) and a `+` of them.
//!   A `label` is not a dependency; a `query` is held as text (attrs) and is not read here.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const attrs = @import("attrs");
const NodeValue = attrs.NodeValue;
const AttrType = attrs.AttrType;
const package = @import("package.zig");

/// The text of the pattern that is every target.
pub const public_text = "PUBLIC";

/// A `visibility` or a `within_view`.
pub const Spec = union(enum) {
    public,
    list: []const labels.Pattern,

    /// No target: the `visibility` of a target and a package that give none (Buck2's `VisibilitySpecification::DEFAULT`).
    pub const nothing: Spec = .{ .list = &.{} };

    /// Whether the specification holds the target `l` (Buck2's `matches_target`).
    pub fn matches(s: Spec, l: labels.Label) bool {
        return switch (s) {
            .public => true,
            .list => |ps| for (ps) |p| {
                if (p.matches(l)) break true;
            } else false,
        };
    }

    /// `s`, then `more` (Buck2's `extend_with`): `PUBLIC` when either is.
    pub fn extend(s: Spec, a: Allocator, more: Spec) Allocator.Error!Spec {
        if (s == .public or more == .public) return .public;
        return .{ .list = try std.mem.concat(a, labels.Pattern, &.{ s.list, more.list }) };
    }

    /// The node value of the specification, as a target's `visibility` or `within_view` holds it: `["PUBLIC"]`, or the text of each
    /// pattern (`cell//pkg:name`, `cell//pkg:`, `cell//pkg/...`).
    pub fn value(s: Spec, a: Allocator) Allocator.Error!NodeValue {
        const ps = switch (s) {
            .public => return public_list,
            .list => |ps| ps,
        };
        const out = try a.alloc(NodeValue, ps.len);
        for (out, ps) |*o, p| o.* = .{ .string = try p.text(a) };
        return .{ .list = out };
    }
};

/// `["PUBLIC"]`.
pub const public_list: NodeValue = .{ .list = &.{.{ .string = public_text }} };

/// What a list of patterns is for: an empty `within_view` is `PUBLIC`, an empty `visibility` no target.
pub const Use = enum { visibility, within_view };

/// The specification of the patterns `ps` (`PUBLIC` when `public` was among them), for `use` (Buck2's `build_visibility` and
/// `build_within_view`).
pub fn build(ps: []const labels.Pattern, public: bool, use: Use) Spec {
    if (public or (use == .within_view and ps.len == 0)) return .public;
    return .{ .list = ps };
}

/// Whether the target of the node `dep` may be a dependency of the target `consumer` (Buck2's `is_visible_to`): the same package, or
/// `dep`'s `visibility` holds `consumer`.
pub fn visibleTo(dep: *const package.Node, consumer: labels.Label) bool {
    if (dep.label.packagePath().eql(consumer.packagePath())) return true;
    return dep.visibility.matches(consumer);
}

/// Why an edge was refused.
pub const Refusal = struct {
    message: []const u8 = "",
};

pub const EdgeError = error{ OutOfMemory, NotVisible };

/// The dependency edge from the target of `from` to the target of `to`: refused, with Buck2's text naming both targets, unless
/// `visibleTo(to, from.label)`.
pub fn checkEdge(a: Allocator, from: *const package.Node, to: *const package.Node, refusal: *Refusal) EdgeError!void {
    if (visibleTo(to, from.label)) return;
    refusal.message = try std.fmt.allocPrint(a, "`{s}` is not visible to `{s}` (run `buck2 uquery --output-attribute visibility {s}` to check the visibility)", .{ to.text, from.text, to.text });
    return error.NotVisible;
}

/// A dependency a target's `within_view` does not hold: the attribute that names it and the dependency's target.
pub const Outside = struct {
    attribute: []const u8,
    dep: labels.Label,
};

/// The first dependency, in the order of the rule's attributes and of their values, that a value the node `n` gave names and that
/// `within_view` does not allow (the module comment), or null. Only the values the target gave are read, as Buck2 reads them.
pub fn outsideView(n: *const package.Node, within_view: Spec) ?Outside {
    if (within_view == .public) return null;
    for (n.rule.spec, n.given) |e, g| {
        const v = g orelse continue;
        const allowed: Allowed = .{ .pkg = n.label.packagePath(), .within_view = within_view, .default = e.attr.default, .ty = e.attr.ty };
        if (find(v, e.attr.ty, .{ .refused_by = &allowed })) |dep| return .{ .attribute = e.name, .dep = dep };
    }
    return null;
}

/// Buck2's text of an `Outside` of the node `n` (its `DepNotWithinView`, under the context Buck2 gives it): the dependency's target, and
/// each pattern of `within_view` on a line of its own.
pub fn outsideText(a: Allocator, n: *const package.Node, o: Outside, within_view: Spec) Allocator.Error![]const u8 {
    const dep: labels.Label = .{ .cell = o.dep.cell, .package = o.dep.package, .name = o.dep.name };
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.appendSlice(a, &.{ "checking `within_view` for attribute `", o.attribute, "` of `", n.text, "`: Target's `within_view` attribute does not allow dependency `", try dep.text(a), "`. Allowed dependencies:\n" });
    // `outsideView` finds nothing outside a `PUBLIC` view.
    for (within_view.list) |p| try parts.appendSlice(a, &.{ "  ", try p.text(a), "\n" });
    return std.mem.concat(a, u8, parts.items);
}

/// What a target's `within_view` allows: a dependency of its own package, one the attribute's default names (Buck2's
/// `default_allowed_deps`), or one `within_view` holds.
const Allowed = struct {
    pkg: labels.CellPath,
    within_view: Spec,
    default: ?NodeValue,
    ty: *const AttrType,

    fn allows(x: *const Allowed, dep: labels.Label) bool {
        if (dep.packagePath().eql(x.pkg)) return true;
        if (x.default) |d| if (find(d, x.ty, .{ .same = dep }) != null) return true;
        return x.within_view.matches(dep);
    }
};

/// Which dependencies `find` looks for.
const Hit = union(enum) {
    /// Each one the `Allowed` does not allow.
    refused_by: *const Allowed,
    /// The target of the label, its sub-targets aside.
    same: labels.Label,

    fn hit(x: Hit, dep: labels.Label) bool {
        return switch (x) {
            .refused_by => |allowed| !allowed.allows(dep),
            .same => |l| dep.packagePath().eql(l.packagePath()) and std.mem.eql(u8, dep.name, l.name),
        };
    }
};

/// The first dependency of `v`, a value of the type `ty` (null where it is not known), in the order of Buck2's traversal (the module
/// comment), for which `x.hit` is true, or null. A `transition_dep` names its transition, or the one its type's `cfg` names.
fn find(v: NodeValue, ty: ?*const AttrType, x: Hit) ?labels.Label {
    const t = strip(ty);
    return switch (v) {
        .dep => |d| first(d.target.label, x),
        .transition_dep => |d| {
            const tr: ?labels.Label = if (d.transition) |l| l.label else if (t) |tt| (if (tt.* == .transition_dep) tt.transition_dep.cfg else null) else null;
            if (tr) |l| if (first(l, x)) |dep| return dep;
            return first(d.target.label, x);
        },
        .configured_dep => |d| first(d.target.label, x) orelse first(d.platform.label, x),
        .source_label, .plugin_dep => |l| first(l.label, x),
        .arg => |arg| for (arg.parts) |p| switch (p) {
            .literal => {},
            .macro => |m| if (m.what.dependency()) |d| if (first(d.target.label, x)) |dep| break dep,
        } else null,
        .list => |xs| for (xs) |e| {
            if (find(e, if (t) |tt| (if (tt.* == .list) tt.list else null) else null, x)) |dep| break dep;
        } else null,
        .tuple => |xs| for (xs, 0..) |e, i| {
            if (find(e, if (t) |tt| (if (tt.* == .tuple and i < tt.tuple.len) tt.tuple[i] else null) else null, x)) |dep| break dep;
        } else null,
        .concat => |xs| for (xs) |e| {
            if (find(e, t, x)) |dep| break dep;
        } else null,
        .dict => |es| for (es) |e| {
            const kt: ?*const AttrType = if (t) |tt| (if (tt.* == .dict) tt.dict.key else null) else null;
            const vt: ?*const AttrType = if (t) |tt| (if (tt.* == .dict) tt.dict.value else null) else null;
            if (find(e.key, kt, x) orelse find(e.value, vt, x)) |dep| break dep;
        } else null,
        .one_of => |o| find(o.value.*, if (t) |tt| (if (tt.* == .one_of and o.index < tt.one_of.len) tt.one_of[o.index] else null) else null, x),
        .select => |s| for (s.branches) |b| {
            if (find(b.value, t, x)) |dep| break dep;
        } else if (s.default) |d| find(d.*, t, x) else null,
        else => null,
    };
}

/// `ty` with each `option` around it taken off: a value of `attrs.option(t)` is a value of `t`, or `None`.
fn strip(ty: ?*const AttrType) ?*const AttrType {
    var t = ty orelse return null;
    while (t.* == .option) t = t.option;
    return t;
}

fn first(dep: labels.Label, x: Hit) ?labels.Label {
    return if (x.hit(dep)) dep else null;
}
