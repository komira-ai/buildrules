//! Whether a value can be kept in a store: the flag each provider instance and each collection carries, which the provider store
//! format reads. A value is storable when it is plain data (None, a bool, a number, a string, a range, an enum value, and a list,
//! tuple, dict, set, struct or record of storable values), a label, an artifact, an output artifact or a resolved promise artifact
//! (artifact.zig), a provider instance whose fields are storable, a collection or a dependency whose providers are, a `cmd_args` whose
//! arguments and options are, the inputs of one, a `WriteJsonCliArgs` whose content is (cmd_args.zig), a `ResolvedStringWithMacros`
//! (an `attrs.arg` value, macros.zig) whose macros resolved to values that are, a `ValidationSpec` whose result is, a
//! `CommandExecutorConfig` whose fields are, a `RequiredTestLocalResource`, an artifact tag, a value a tag tagged when the value is
//! (tag.zig: a `TaggedValue` or a `TaggedCommandLine`), the project root, a cell root (label.zig), or a host value of a kind the caller
//! names (`Kind`: the
//! transitive sets of the modules after this one), when that kind's own test says so. A definition is storable too, kept by its module
//! and name (engine/store/docs/provider-format.md, "function"): a function made by a `def` at the top level of a module that the
//! module's global of its name holds (`topLevel`), and a rule (a package names every rule it makes). Any other function (a `lambda`,
//! a `def` inside another function, a builtin, a bound method, a `partial`), a type, a record or enum type, a namespace (`json`, which
//! holds builtins), a provider type and any other host value are not. A value nested past `max_nesting` (a list that holds itself) is
//! not, nor an artifact whose associated artifacts, each a level below the one it is associated with, are (`within`).
//!
//! The flag is computed when a collection is made from what an analysis returned, after the analysis froze it: no later change can
//! make a stored value hold a lambda or a closure.

const std = @import("std");
const eval = @import("starlark_eval");
const provider = @import("provider.zig");
const collection = @import("collection.zig");
const label = @import("label.zig");
const artifact = @import("artifact.zig");
const cmd_args = @import("cmd_args.zig");
const build_info = @import("build_info.zig");
const test_info = @import("test_info.zig");
const config_info = @import("config_info.zig");
const macros = @import("macros.zig");
const tag = @import("tag.zig");
const rule = @import("rule");
const Value = eval.value.Value;

/// A kind of host value a module after this one makes that a store can keep, and whether one value of it is (null: every one is).
pub const Kind = struct {
    kind: *const eval.value.HostKind,
    storable: ?*const fn (v: Value) bool = null,
};

/// Sets the flag of `c` and of each provider instance it holds, at any depth; `others`: the kinds of host values that are storable
/// besides labels, artifacts, instances, collections and dependencies.
pub fn mark(c: *collection.Collection, others: []const Kind) void {
    var all = true;
    for (c.providers) |i| all = instance(i, others, 0) and all;
    c.storable = all;
}

/// Whether `v` is storable; sets the flag of each provider instance in it.
pub fn storable(v: Value, others: []const Kind) bool {
    return at(v, others, 0);
}

fn at(v: Value, others: []const Kind, depth: usize) bool {
    if (depth == eval.value.max_nesting) return false;
    return switch (v) {
        .none, .bool, .int, .float, .string, .range, .enum_value => true,
        .tuple => |t| every(t, others, depth),
        .list => |l| every(l.items.items, others, depth),
        .dict => |d| {
            // Both visited, so that each instance in the values has its flag.
            const k = keys(d.map.keys(), others, depth);
            return every(d.map.values(), others, depth) and k;
        },
        .set => |s| keys(s.map.keys(), others, depth),
        .structure => |s| s.kind == .structure and every(s.values, others, depth),
        .record => |r| every(r.values, others, depth),
        .host => |h| host(v, h, others, depth),
        .function => |f| topLevel(f),
        .builtin, .bound, .partial, .type, .record_type, .field, .enum_type => false,
    };
}

/// Whether `f` was made by a `def` inside a function: its frame is a call's (whose parent is the frame the function was defined
/// in), or none when it reads no variable of the function around it. A `def` at the top level of a module has the module's top frame,
/// which has no parent.
pub fn nested(f: *const eval.value.Function) bool {
    const frame = f.env orelse return true;
    return frame.parent != null;
}

/// Whether `f` is kept by reference: made by a `def` at the top level of its module (a `lambda` is named `lambda`, which no global
/// can be), and held by the global of its name there, which a reader of the store finds it by.
pub fn topLevel(f: *const eval.value.Function) bool {
    if (nested(f)) return false;
    const m = f.module;
    for (m.resolution.globals, m.slots) |n, slot| {
        if (!std.mem.eql(u8, n, f.name)) continue;
        // The global a def ran is assigned when the def runs, so it holds a value: this function, or what was assigned to it after.
        return switch (slot.?) {
            .function => |g| g == f,
            else => false,
        };
    }
    return false;
}

fn host(v: Value, h: eval.value.Host, others: []const Kind, depth: usize) bool {
    if (provider.Instance.fromValue(v)) |i| return instance(i, others, depth);
    if (collection.Collection.fromValue(v)) |c| {
        var all = true;
        for (c.providers) |i| all = instance(i, others, depth + 1) and all;
        return all;
    }
    if (collection.Dependency.fromValue(v)) |d| return d.collection.storable;
    if (label.Label.fromValue(v) != null or h.kind == &label.cell_path_kind or h.kind == &test_info.resource_kind) return true;
    // A store keeps a promise artifact as the artifact it resolved to: the analysis that made it resolves it before it is done. A promise
    // artifact is told by its base, not its kind: `kind` and `promise_kind` are alike, and an optimised build may give them one address.
    if (artifact.Artifact.fromValue(v)) |x| return switch (x.base) {
        .promise => |p| p.promise.resolved != null,
        else => within(x, depth),
    };
    if (artifact.OutputArtifact.fromValue(v)) |x| return within(x.artifact, depth);
    if (cmd_args.Inputs.fromValue(v)) |x| {
        // Kept as a list of its artifacts and a list of its groups: each artifact two levels below it.
        var all = every(x.groups, others, depth + 1);
        for (x.artifacts) |y| all = within(y, depth + 2) and all;
        return all;
    }
    if (cmd_args.CmdArgs.fromValue(v)) |c| {
        const relative = if (c.options) |o| if (o.relative_to) |r| at(r, others, depth + 1) else true else true;
        const items = every(c.items.items, others, depth);
        const hidden = every(c.hidden.items, others, depth);
        return relative and items and hidden;
    }
    if (cmd_args.JsonArgs.fromValue(v)) |j| {
        const content = at(j.content, others, depth + 1);
        return at(j.artifact, others, depth + 1) and content;
    }
    if (macros.Resolved.fromValue(v)) |r| return resolved(r, others, depth);
    // A tag is kept by its owner and number, which name it; a tagged value with its tag, its value a level below it.
    if (tag.Tag.fromValue(v) != null) return true;
    if (tag.Tagged.fromValue(v)) |x| return at(x.inner, others, depth + 1);
    // The project root and a cell root are kept by what names them.
    if (label.isProjectRoot(v) or label.CellRoot.fromValue(v) != null) return true;
    if (h.kind == &build_info.validation_spec_kind) return at(build_info.ValidationSpec.of(v).result, others, depth + 1);
    if (h.kind == &config_info.executor_kind) return every(@as(*const eval.value.Struct, @ptrCast(@alignCast(h.ptr))).values, others, depth);
    // A rule is kept by its file and the global that named it: a package that made a rule no global named is refused
    // (engine/rule's package.zig), so every rule a value holds is named.
    if (h.kind == &rule.spec.kind) return true;
    for (others) |k| {
        if (h.kind == k.kind) return if (k.storable) |f| f(v) else true;
    }
    return false;
}

/// Whether the `ResolvedStringWithMacros` `r`, at `depth`, is storable: what each of its macros resolved to is. A store keeps it as a
/// list of its parts, each macro a struct of what it resolved to (engine/store/docs/provider-format.md, tag 27): a location's
/// `DefaultInfo`, a source's artifact and an argument's value three levels below `r`, each output of a query six.
/// Refused when the list of a query's outputs, five levels below `r`, would be as deep as a store reads, whatever the parts are: the
/// store refuses it at the same depth (provider_values.zig), and no level below `r` is skipped by the checks of `at`.
fn resolved(r: *const macros.Resolved, others: []const Kind, depth: usize) bool {
    if (depth + 5 >= eval.value.max_nesting) return false;
    var all = true;
    for (r.parts) |p| switch (p) {
        .literal => {},
        .macro => |m| all = switch (m.value) {
            .location => |i| every(i.values, others, depth + 3),
            .source, .arg => |x| at(x, others, depth + 3),
            // Every output is visited (each an artifact: storable unless its associated artifacts nest too deep).
            .query => |q| blk: {
                var refused: usize = 0;
                for (q.outputs) |os| refused += @intFromBool(!every(os, others, depth + 5));
                break :blk refused == 0;
            },
        } and all,
    };
    return all;
}

fn instance(i: *provider.Instance, others: []const Kind, depth: usize) bool {
    i.storable = every(i.values, others, depth);
    return i.storable;
}

fn every(xs: []const Value, others: []const Kind, depth: usize) bool {
    var all = true;
    // Every value is visited, so that each instance in it has its flag.
    for (xs) |x| all = at(x, others, depth + 1) and all;
    return all;
}

fn keys(ks: []const eval.value.Key, others: []const Kind, depth: usize) bool {
    var all = true;
    for (ks) |k| all = at(k.value, others, depth + 1) and all;
    return all;
}

/// Whether the artifact `x`, at `depth`, and its associated artifacts, each a level below the one it is associated with, are nested
/// less than `max_nesting` deep: a store reads no deeper (engine/store/provider_format.zig).
pub fn within(x: *const artifact.Artifact, depth: usize) bool {
    if (depth == eval.value.max_nesting) return false;
    var all = true;
    for (x.associated) |y| all = within(y, depth + 1) and all;
    return all;
}
