//! The `tset` module of the build engine (engine/README.md): transitive sets as Buck2 has them at facebook/buck2 commit
//! 5b3b13d3eacefe325bf971369197e33c5f4b3968 (app/buck2_build_api/src/interpreter/rule_defs/transitive_set/): a graph of values each
//! target adds a node to, over the nodes of its dependencies, that a command line or a JSON file reads whole, each node once.
//!
//! - definition.zig: `transitive_set(args_projections, json_projections, reductions)`, the definition of a kind of set;
//! - set.zig: a set, one node, as `ctx.actions.tset(Definition, value = ..., children = [...])` makes it, and its methods;
//! - order.zig: the orders a set is traversed in: `preorder`, `postorder`, `topological`, `bfs` and `dfs`;
//! - projection.zig: a set's projections (`project_as_args`, `project_as_json`) and traversals as values;
//! - dag.zig: the sets a value holds as a graph a store keeps once, each node with its digest.
//!
//! What it gives the analysis (engine/analysis's context.zig, `Inputs`): `natives`, the analysis's natives with `transitive_set` and
//! the type of each value here; `actions`, a `ctx.actions` with `tset`; and `storable_kinds`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const rule = @import("rule");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

pub const definition = @import("definition.zig");
pub const set = @import("set.zig");
pub const order = @import("order.zig");
pub const projection = @import("projection.zig");
pub const dag = @import("dag.zig");

pub const Definition = definition.Definition;
pub const Set = set.Set;
pub const storable_kinds = &set.storable_kinds;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "tset";
}

/// The analysis's natives, with `transitive_set` and the types `TransitiveSet`, `TransitiveSetDefinition`,
/// `TransitiveSetArgsProjection`, `TransitiveSetJsonProjection`, `TransitiveSetIterator` and `TransitiveSetArgsProjectionIterator`
/// (each matches the values of its name).
pub fn natives(a: Allocator) Allocator.Error!rule.package.Natives {
    var n = try analysis.natives(a);
    const added = [_]eval.value.Named{
        .{ .name = "transitive_set", .value = .{ .builtin = &definition.builtin } },
    } ++ types;
    const globals = try a.alloc(eval.value.Named, n.globals.len + added.len);
    @memcpy(globals[0..n.globals.len], n.globals);
    @memcpy(globals[n.globals.len..], &added);
    std.mem.sort(eval.value.Named, globals, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    n.globals = globals;
    return n;
}

const type_names = [_][]const u8{
    "TransitiveSet",
    "TransitiveSetArgsProjection",
    "TransitiveSetArgsProjectionIterator",
    "TransitiveSetDefinition",
    "TransitiveSetIterator",
    "TransitiveSetJsonProjection",
};

const types = blk: {
    var out: [type_names.len]eval.value.Named = undefined;
    for (&out, type_names, 0..) |*o, n, i| {
        const ty: eval.types.Type = .{ .custom = &.{ .name = n, .id = i, .matches = isNamed } };
        o.* = .{ .name = n, .value = .{ .type = &ty } };
    }
    break :blk out;
};

/// Whether `v` is a value of the type `type_names[id]`.
fn isNamed(id: u64, v: Value) bool {
    return analysis.typing.isHost(v, type_names[id]);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// ctx.actions.

/// A `ctx.actions` that is `inner` with `tset`: each attribute `inner` has, and `tset(Definition, value = ..., children = [...])`
/// (set.zig), its sets made by `owner` (the analysis's configured label, as text).
const Actions = struct {
    inner: Value,
    maker: set.Maker,
};

const actions_kind: eval.value.HostKind = .{ .name = "AnalysisActions", .repr = write, .attr = attr, .attr_names = attrNames };

/// `inner`, a `ctx.actions`, with `tset`, for the analysis of `owner`.
pub fn actions(a: Allocator, owner: []const u8, inner: Value) Allocator.Error!Value {
    const x = try a.create(Actions);
    x.* = .{ .inner = inner, .maker = .{ .owner = owner } };
    return .{ .host = .{ .kind = &actions_kind, .ptr = x } };
}

fn of(ptr: *const anyopaque) *Actions {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

fn write(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    return eval.value.writeRepr(w, of(ptr).inner, depth);
}

const b_tset: eval.value.Builtin = .{ .name = "tset", .call = callTset };

fn attr(ev: *Eval, ptr: *const anyopaque, attr_name: []const u8) Error!?Value {
    if (std.mem.eql(u8, attr_name, "tset")) return try analysis.collection.bound(ev, .{ .host = .{ .kind = &actions_kind, .ptr = ptr } }, &b_tset);
    return eval.ops.attr(ev, of(ptr).inner, attr_name);
}

fn attrNames(ev: *Eval, ptr: *const anyopaque) Error![]const []const u8 {
    const inner = of(ptr).inner;
    const names = try eval.ops.attrNames(ev, inner);
    const out = try ev.arena.alloc([]const u8, names.len + 1);
    @memcpy(out[0..names.len], names);
    out[names.len] = "tset";
    std.mem.sort([]const u8, out, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return out;
}

fn callTset(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return set.make(ev, &of(self.?.host.ptr).maker, args);
}
