//! `compare`: the targets Buck2's `buck2 uquery //... --output-all-attributes --json` printed for a checkout against the targets the
//! engine printed the same way for the same checkout (evaluate.zig), as differences of these kinds, each reported on its own:
//!
//! - `package`: a package the engine failed to evaluate, with its error (Buck2's text is how many targets Buck2 printed for it). Its
//!   targets are not compared: each would be missing, and the failure is their cause;
//! - `missing node`: a target Buck2 printed and the engine did not;
//! - `extra node`: a target the engine printed and Buck2 did not;
//! - `attribute`: an attribute of a target both printed whose two values differ, or that only one of them prints (`absent` for the other).
//!
//! The values are compared as JSON values: a string, number, boolean or null by its kind and value; an object by its keys as a set (each
//! side prints them sorted) and the value of each; a list member by member, in order. The members of an attribute declared with
//! `attrs.set` or `attrs.named_set` (`Sets`), which Buck2 documents as a set, are compared in any order: each member of one side is
//! matched by an equal member of the other as often as it occurs; so are the members of each branch of a select (`__type` `selector`)
//! and of each part of a concatenation (`__type` `concat`) such an attribute holds. Nothing else is unordered.
//!
//! A difference names its target (`cell//package:name`; a package, `cell//package`), its attribute, and the text of each side: the
//! compact JSON of the value, `absent` or `present`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Json = std.json.Value;

pub const Kind = enum {
    package,
    missing_node,
    extra_node,
    attribute,

    /// The kind as the report and the page of listed differences write it.
    pub fn word(k: Kind) []const u8 {
        return switch (k) {
            .package => "package",
            .missing_node => "missing node",
            .extra_node => "extra node",
            .attribute => "attribute",
        };
    }

    /// The kind `w` is the word of, or null.
    pub fn of(w: []const u8) ?Kind {
        for (std.enums.values(Kind)) |k| {
            if (std.mem.eql(u8, k.word(), w)) return k;
        }
        return null;
    }
};

pub const Difference = struct {
    kind: Kind,
    /// The target, `cell//package:name`; for a package, `cell//package`.
    node: []const u8,
    /// The attribute; empty for a kind that has none.
    attribute: []const u8 = "",
    /// What Buck2 printed: a value's compact JSON, `present`, `absent`, or for a package how many targets it holds.
    buck2: []const u8,
    /// What the engine printed: a value's compact JSON, `present`, `absent`, or for a package its error.
    engine: []const u8,

    pub fn eql(x: Difference, y: Difference) bool {
        return x.kind == y.kind and std.mem.eql(u8, x.node, y.node) and std.mem.eql(u8, x.attribute, y.attribute) and
            std.mem.eql(u8, x.buck2, y.buck2) and std.mem.eql(u8, x.engine, y.engine);
    }
};

/// The attributes of each target that were declared with `attrs.set` or `attrs.named_set`.
pub const Sets = struct {
    by_node: std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = .empty,

    /// Records `attribute` of `node`; both must outlive the set.
    pub fn add(s: *Sets, a: Allocator, node: []const u8, attribute: []const u8) Allocator.Error!void {
        const slot = try s.by_node.getOrPut(a, node);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        try slot.value_ptr.append(a, attribute);
    }

    pub fn has(s: *const Sets, node: []const u8, attribute: []const u8) bool {
        const names = s.by_node.get(node) orelse return false;
        for (names.items) |n| {
            if (std.mem.eql(u8, n, attribute)) return true;
        }
        return false;
    }
};

/// A package the engine failed to evaluate: `cell//package`, and engine/config's message.
pub const Failed = struct { package: []const u8, message: []const u8 };

/// What the engine gave the checkout: its targets as printed (an object from each label to the object of its attributes), the packages
/// it failed to evaluate, and its set-valued attributes.
pub const Engine = struct {
    nodes: std.json.ObjectMap,
    failed: []const Failed = &.{},
    sets: *const Sets,
};

pub const Result = struct {
    differences: []const Difference,
    /// How many targets Buck2 printed.
    nodes: usize,
};

pub const Error = error{ OutOfMemory, Refused };

/// The differences between `buck2`, the parsed output of Buck2's query, and `engine`, in this order: each failed package, then each
/// target in the order Buck2 printed it (a missing node, or its attributes in Buck2's order and then those only the engine prints), then
/// each extra node in the engine's order. Output that is not an object of objects is refused, `why` saying so. Allocated from `a`.
pub fn compare(a: Allocator, buck2: Json, engine: Engine, why: *[]const u8) Error!Result {
    if (buck2 != .object) return refuse(a, why, &.{"the uquery output is not an object of targets"});
    const theirs = buck2.object;
    var out: std.ArrayList(Difference) = .empty;
    for (engine.failed) |f| {
        var held: usize = 0;
        for (theirs.keys()) |label| held += @intFromBool(std.mem.eql(u8, packageOf(label), f.package));
        try out.append(a, .{ .kind = .package, .node = f.package, .buck2 = try std.fmt.allocPrint(a, "{d} targets", .{held}), .engine = try oneLine(a, f.message) });
    }
    for (theirs.keys(), theirs.values()) |label, attrs| {
        if (attrs != .object) return refuse(a, why, &.{ "the attributes of ", label, " in the uquery output are not an object" });
        const ours = engine.nodes.get(label) orelse {
            if (!failedIn(engine.failed, label)) try out.append(a, .{ .kind = .missing_node, .node = label, .buck2 = "present", .engine = "absent" });
            continue;
        };
        try attributes(a, &out, label, attrs.object, ours.object, engine.sets);
    }
    for (engine.nodes.keys()) |label| {
        if (!theirs.contains(label)) try out.append(a, .{ .kind = .extra_node, .node = label, .buck2 = "absent", .engine = "present" });
    }
    return .{ .differences = out.items, .nodes = theirs.count() };
}

/// `cell//package` of the label `cell//package:name`.
pub fn packageOf(label: []const u8) []const u8 {
    const colon = std.mem.lastIndexOfScalar(u8, label, ':') orelse return label;
    return label[0..colon];
}

fn failedIn(failed: []const Failed, label: []const u8) bool {
    for (failed) |f| {
        if (std.mem.eql(u8, f.package, packageOf(label))) return true;
    }
    return false;
}

/// Appends a difference for each attribute of `label` whose values differ or that one side lacks.
fn attributes(a: Allocator, out: *std.ArrayList(Difference), label: []const u8, theirs: std.json.ObjectMap, ours: std.json.ObjectMap, sets: *const Sets) Allocator.Error!void {
    for (theirs.keys(), theirs.values()) |name, x| {
        const y = ours.get(name) orelse {
            try out.append(a, .{ .kind = .attribute, .node = label, .attribute = name, .buck2 = try text(a, x), .engine = "absent" });
            continue;
        };
        if (!equal(x, y, sets.has(label, name)))
            try out.append(a, .{ .kind = .attribute, .node = label, .attribute = name, .buck2 = try text(a, x), .engine = try text(a, y) });
    }
    for (ours.keys(), ours.values()) |name, y| {
        if (!theirs.contains(name)) try out.append(a, .{ .kind = .attribute, .node = label, .attribute = name, .buck2 = "absent", .engine = try text(a, y) });
    }
}

/// The compact JSON of `v`.
pub fn text(a: Allocator, v: Json) Allocator.Error![]const u8 {
    return std.json.Stringify.valueAlloc(a, v, .{});
}

/// `s` with each line break written as a space.
fn oneLine(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    const out = try a.dupe(u8, s);
    for (out) |*c| {
        if (c.* == '\n') c.* = ' ';
    }
    return out;
}

/// Whether `x` and `y` are the same value (the file comment); `unordered`: the members of a list, at this level, in any order.
pub fn equal(x: Json, y: Json, unordered: bool) bool {
    return switch (x) {
        .null => y == .null,
        .bool => |v| y == .bool and y.bool == v,
        .integer => |v| y == .integer and y.integer == v,
        .float => |v| y == .float and y.float == v,
        .number_string => |v| y == .number_string and std.mem.eql(u8, v, y.number_string),
        .string => |v| y == .string and std.mem.eql(u8, v, y.string),
        .array => |xs| y == .array and sameArray(xs.items, y.array.items, unordered),
        .object => |o| y == .object and sameObject(o, y.object, unordered),
    };
}

fn sameArray(xs: []const Json, ys: []const Json, unordered: bool) bool {
    if (unordered) return sameMembers(xs, ys);
    if (xs.len != ys.len) return false;
    for (xs, ys) |p, q| {
        if (!equal(p, q, false)) return false;
    }
    return true;
}

/// Whether `xs` and `ys` hold the same members as often, in any order: of the same length, and each member of `xs` met as often in
/// both (then no member of `ys` is left over).
fn sameMembers(xs: []const Json, ys: []const Json) bool {
    if (xs.len != ys.len) return false;
    for (xs) |m| {
        if (count(xs, m) != count(ys, m)) return false;
    }
    return true;
}

fn count(list: []const Json, m: Json) usize {
    var n: usize = 0;
    for (list) |x| n += @intFromBool(equal(x, m, false));
    return n;
}

/// What Buck2 writes a select and a concatenation as: `{"__type": "selector", "entries": {...}}`, `{"__type": "concat", "items": [...]}`.
const Special = enum { none, selector, concat };

fn specialOf(o: std.json.ObjectMap) Special {
    const ty = o.get("__type") orelse return .none;
    if (ty != .string) return .none;
    if (std.mem.eql(u8, ty.string, "selector")) return .selector;
    if (std.mem.eql(u8, ty.string, "concat")) return .concat;
    return .none;
}

/// Whether the objects `o` and `p` have the same keys and equal values; with `unordered`, the branches of a select and the parts of a
/// concatenation are each compared in any order.
fn sameObject(o: std.json.ObjectMap, p: std.json.ObjectMap, unordered: bool) bool {
    if (o.count() != p.count()) return false;
    const special: Special = if (unordered) specialOf(o) else .none;
    for (o.keys(), o.values()) |k, v| {
        const w = p.get(k) orelse return false;
        const each = (special == .selector and std.mem.eql(u8, k, "entries")) or (special == .concat and std.mem.eql(u8, k, "items"));
        const same = if (each) equalEach(v, w) else equal(v, w, false);
        if (!same) return false;
    }
    return true;
}

/// Whether `v` and `w` (both the branches of a select, or both the parts of a concatenation) are equal part by part, each part's members
/// in any order.
fn equalEach(v: Json, w: Json) bool {
    switch (v) {
        .object => |o| {
            if (w != .object or w.object.count() != o.count()) return false;
            for (o.keys(), o.values()) |k, x| {
                const y = w.object.get(k) orelse return false;
                if (!equal(x, y, true)) return false;
            }
            return true;
        },
        .array => |xs| {
            if (w != .array or w.array.items.len != xs.items.len) return false;
            for (xs.items, w.array.items) |x, y| {
                if (!equal(x, y, true)) return false;
            }
            return true;
        },
        else => return equal(v, w, false),
    }
}

fn refuse(a: Allocator, why: *[]const u8, parts: []const []const u8) Error {
    why.* = std.mem.concat(a, u8, parts) catch return error.OutOfMemory;
    return error.Refused;
}
