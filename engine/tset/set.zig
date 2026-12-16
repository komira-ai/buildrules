//! A transitive set, as Buck2 has it (transitive_set/transitive_set.rs at the commit tset.zig names): one node of a graph, made by one
//! `ctx.actions.tset(Definition, value = ..., children = [...])` call, with its value (none when the call gave none), its children,
//! and, made once when the node is made, the projected value of each projection of its definition and the reduced value of each
//! reduction.
//!
//! A node is the call that made it: two calls are two nodes even with one definition, one value and the same children, so a set
//! that holds both traverses the value twice (Buck2's `test_transitive_set_deduplication`); a node that two sets hold, as a diamond's
//! bottom or a dependency's set that many targets take as a child, is one node, visited once by every traversal (order.zig) and kept
//! once by a store (dag.zig).
//!
//! A set is written `FooSet(value=1, 2 children)` (`FooSet(2 children)` without a value); its type is `TransitiveSet`, and a named
//! definition is a type annotation a set of it matches. It is equal only to itself and is not hashable. Its attributes:
//!
//! | attribute | what |
//! |---|---|
//! | `definition` | its definition |
//! | `value` | its value, or None |
//! | `children` | a new list of its children, in the order given |
//! | `traverse(ordering = "preorder")` | a `TransitiveSetIterator` over the values of the nodes below it that have one, in that order (order.zig) |
//! | `project_as_args(projection, ordering = "preorder")` | its arguments projection `projection` (projection.zig) |
//! | `project_as_json(projection, ordering = "preorder")` | its json projection `projection` |
//! | `reduce(reduction)` | its reduced value `reduction`: the reduction called once, when the node was made, with the list of its children's reduced values and its value (None without one) |
//!
//! Making a node, the refusals, in Buck2's words:
//!
//! | case | message |
//! |---|---|
//! | a definition that is no definition | ``Type of parameter `definition` doesn't match, expected `TransitiveSetDefinition`, actual `int (repr: 1)` `` |
//! | children that are not iterable (None too, as Buck2 has it) | ``Type of parameter `children` doesn't match, expected `typing.Iterable`, actual `int (repr: 1)` `` |
//! | a definition its module has not finished making | ``Transitive set definition used before the module defining it finished loading`` |
//! | a definition no global has named | ``Transitive set was used before being assigned to a top-level variable, e.g. `MySet = transitive_set()` `` |
//! | a child that is no set | ``Transitive set transitive values must be transitive sets, got `1` `` |
//! | a child of another definition | ``Transitive set transitive values must be of the same transitive set type (expected: `TransitiveSetDefinition(BarSet declared in root//pkg/defs.bzl)`, got: `TransitiveSetDefinition(FooSet declared in root//pkg/defs.bzl)`)`` |
//! | a projection or a reduction that fails | ``Error evaluating transitive set projection <name>`` (``reduction``), then the failure under `Caused by:` |
//! | an arguments projection that gives no command-line argument (or a list with one that is not) | ``Expected `Artifact \| ... \| RunInfo`, but got `NoneType (repr: None)` `` |
//! | a json projection that gives a value `write_json` cannot write, at any depth | ``Expected a value `write_json` writes, but got `function (repr: ...)` `` |
//!
//! Each node keeps whether a store can keep it (storable.zig of engine/analysis): its value, projected and reduced values are
//! storable and so is each child. It is set when the node is frozen, with the providers that hold it.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const rule = @import("rule");
const attrs = @import("attrs");
const definition = @import("definition.zig");
const order = @import("order.zig");
const projection = @import("projection.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Definition = definition.Definition;

pub const Set = struct {
    definition: *const Definition,
    /// Who made it: the analysis's owner (its configured label), and its number among the sets that analysis made, from 0.
    owner: []const u8,
    ordinal: u32,
    value: ?Value,
    /// One per projection of the definition; none without a value.
    projections: []const Value,
    /// One per reduction of the definition.
    reductions: []const Value,
    children: []const *const Set,
    frozen: bool = false,
    storable: bool = false,
    /// The walk that freezes a graph without recursion (`freeze`): the set it came down from, the next child it looks at, and whether
    /// it is on the walk's path.
    up: ?*Set = null,
    cursor: usize = 0,
    walking: bool = false,

    pub fn toValue(s: *const Set) Value {
        return .{ .host = .{ .kind = &kind, .ptr = s } };
    }

    /// The set `v` is, or null.
    pub fn fromValue(v: Value) ?*const Set {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// The values of the nodes below `s` that have one, in the order `o`.
    pub fn values(s: *const Set, ev: *Eval, o: order.Ordering) Error![]const Value {
        var out: std.ArrayList(Value) = .empty;
        for (try order.nodes(ev.arena, s, o)) |n| if (n.value) |v| try out.append(ev.arena, v);
        return out.items;
    }

    /// The projected values `index` of the nodes below `s` that have a value, in the order `o`.
    pub fn projected(s: *const Set, ev: *Eval, index: usize, o: order.Ordering) Error![]const Value {
        var out: std.ArrayList(Value) = .empty;
        for (try order.nodes(ev.arena, s, o)) |n| if (n.value != null) try out.append(ev.arena, n.projections[index]);
        return out.items;
    }
};

pub const kind: eval.value.HostKind = .{
    .name = "TransitiveSet",
    .repr = write,
    .freeze = freeze,
    .attr = attr,
    .attr_names = attrNames,
};

fn of(ptr: *const anyopaque) *Set {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

/// `FooSet(value=1, 2 children)`, or `FooSet(2 children)`.
pub fn write(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const s = of(ptr);
    try w.print("{s}(", .{s.definition.name.?});
    if (s.value) |v| {
        try w.writeAll("value=");
        try eval.value.writeRepr(w, v, depth + 1);
        try w.writeAll(", ");
    }
    try w.print("{d} children)", .{s.children.len});
}

/// Freezes the graph below the node, each set after its children, without recursion: a chain of sets is as deep as the targets that
/// made it. The walk goes down to an unfrozen child and back up through `up` once a set's children are all frozen (a set on the
/// walk's path is never a child of a set below it: a set's children are made before it).
fn freeze(ptr: *const anyopaque) void {
    var s = of(ptr);
    if (s.frozen) return;
    s.up = null;
    s.walking = true;
    while (true) {
        if (s.cursor < s.children.len) {
            const c: *Set = @constCast(s.children[s.cursor]);
            s.cursor += 1;
            if (c.frozen or c.walking) continue;
            c.up = s;
            c.walking = true;
            s = c;
            continue;
        }
        s.walking = false;
        finish(s);
        s = s.up orelse return;
    }
}

/// Freezes what `s` holds, its children frozen already, and sets whether a store can keep it.
fn finish(s: *Set) void {
    s.frozen = true;
    var all = true;
    for (s.children) |c| all = all and c.storable;
    if (s.value) |v| eval.value.freeze(v);
    for (s.projections) |v| eval.value.freeze(v);
    for (s.reductions) |v| eval.value.freeze(v);
    if (s.value) |v| all = all and analysis.storable.storable(v, &storable_kinds);
    for (s.projections) |v| all = all and analysis.storable.storable(v, &storable_kinds);
    for (s.reductions) |v| all = all and analysis.storable.storable(v, &storable_kinds);
    s.storable = all;
}

/// The kinds of this module a store can keep (storable.zig of engine/analysis): a named definition, and a set or a projection when the
/// set can be kept. What the job gives an analysis as `storable_kinds`.
pub const storable_kinds = [_]analysis.storable.Kind{
    .{ .kind = &definition.kind, .storable = definitionStorable },
    .{ .kind = &kind, .storable = setStorable },
    .{ .kind = &projection.args_kind, .storable = projection.storable },
    .{ .kind = &projection.json_kind, .storable = projection.storable },
};

/// A named definition is kept by its identity, the file and name a store reads it back by; an unnamed one has none.
fn definitionStorable(v: Value) bool {
    return Definition.fromValue(v).?.name != null;
}

fn setStorable(v: Value) bool {
    return Set.fromValue(v).?.storable;
}

const b_traverse: eval.value.Builtin = .{ .name = "traverse", .call = traverse };
const b_project_as_args: eval.value.Builtin = .{ .name = "project_as_args", .call = projectAsArgs };
const b_project_as_json: eval.value.Builtin = .{ .name = "project_as_json", .call = projectAsJson };
const b_reduce: eval.value.Builtin = .{ .name = "reduce", .call = reduce };

fn attr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const s = of(ptr);
    if (std.mem.eql(u8, name, "definition")) return s.definition.toValue();
    if (std.mem.eql(u8, name, "value")) return s.value orelse .none;
    if (std.mem.eql(u8, name, "children")) {
        const l = try eval.ops.newList(ev, s.children.len);
        for (s.children) |c| l.items.appendAssumeCapacity(c.toValue());
        return .{ .list = l };
    }
    inline for (.{ &b_traverse, &b_project_as_args, &b_project_as_json, &b_reduce }) |m| {
        if (std.mem.eql(u8, name, m.name)) return try analysis.collection.bound(ev, s.toValue(), m);
    }
    return null;
}

fn attrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "children", "definition", "project_as_args", "project_as_json", "reduce", "traverse", "value" };
}

/// The string argument `v` of `param`, or the evaluator's refusal of another type.
fn str(ev: *Eval, param: []const u8, v: Value) Error![]const u8 {
    if (v != .string) return rule.spec.paramType(ev, param, "str", v);
    return v.string;
}

/// The ordering of a call's `ordering` argument: `preorder` when it gave none.
fn ordering(ev: *Eval, v: ?Value) Error!order.Ordering {
    return order.Ordering.parse(ev, try str(ev, "ordering", v orelse return .preorder));
}

fn traverse(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "traverse", args, &.{.{ .name = "ordering", .named_only = true }}, &out);
    const s = Set.fromValue(self.?).?;
    return projection.iterator(ev, s, null, try ordering(ev, out[0]));
}

fn projectAsArgs(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return project(ev, self.?, args, .args);
}

fn projectAsJson(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return project(ev, self.?, args, .json);
}

/// `project_as_args` and `project_as_json`: the projection named, of the kind `k`, then the ordering, or Buck2's refusals.
fn project(ev: *Eval, self: Value, args: Args, k: definition.Kind) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, k.method(), args, &.{ .{ .name = "projection", .required = true, .positional_only = true }, .{ .name = "ordering", .named_only = true } }, &out);
    const s = Set.fromValue(self).?;
    const name = try str(ev, "projection", out[0].?);
    const d = s.definition;
    const index = d.projection(name) orelse {
        var valid: std.ArrayList(u8) = .empty;
        for (d.projections) |p| {
            if (p.kind != k) continue;
            if (valid.items.len != 0) try valid.appendSlice(ev.arena, ", ");
            try valid.appendSlice(ev.arena, p.name);
        }
        return ev.fail("The requested projection `{}` does not exist. Valid projections: {}", &.{ .{ .s = name }, .{ .s = valid.items } });
    };
    const p = d.projections[index];
    if (p.kind != k) {
        return ev.fail("Requested a {} projection, but `{}` is a `{}` projection (and should use `{}` instead)", &.{ .{ .s = k.text() }, .{ .s = name }, .{ .s = p.kind.text() }, .{ .s = p.kind.method() } });
    }
    return projection.make(ev, s, index, try ordering(ev, out[1]));
}

fn reduce(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "reduce", args, &.{.{ .name = "reduction", .required = true, .positional_only = true }}, &out);
    const s = Set.fromValue(self.?).?;
    const name = try str(ev, "reduction", out[0].?);
    for (s.definition.reductions, s.reductions) |r, v| {
        if (std.mem.eql(u8, r.name, name)) return v;
    }
    var valid: std.ArrayList(u8) = .empty;
    for (s.definition.reductions, 0..) |r, i| {
        if (i != 0) try valid.appendSlice(ev.arena, ", ");
        try valid.appendSlice(ev.arena, r.name);
    }
    return ev.fail("The requested reduction `{}` does not exist. Valid reduction: {}", &.{ .{ .s = name }, .{ .s = valid.items } });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Making a node.

/// Who is making nodes: the analysis's owner and how many it made so far.
pub const Maker = struct {
    owner: []const u8,
    made: u32 = 0,
};

/// `ctx.actions.tset(definition, value = ..., children = [...])`, made by `m` (see the file comment for the refusals).
pub fn make(ev: *Eval, m: *Maker, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "tset", args, &.{
        .{ .name = "definition", .required = true, .positional_only = true },
        .{ .name = "value", .named_only = true },
        .{ .name = "children", .named_only = true },
    }, &out);
    const d = Definition.fromValue(out[0].?) orelse return rule.spec.paramType(ev, "definition", "TransitiveSetDefinition", out[0].?);
    if (out[2]) |given| {
        var it = eval.ops.iterator(given) orelse return rule.spec.paramType(ev, "children", "typing.Iterable", given);
        it.end();
    }
    if (!d.frozen) return ev.fail("Transitive set definition used before the module defining it finished loading", &.{});
    if (d.name == null) return ev.fail("Transitive set was used before being assigned to a top-level variable, e.g. `MySet = transitive_set()`", &.{});
    const items: []const Value = if (out[2]) |given| try eval.ops.items(ev, given, null) else &.{};
    const children = try ev.arena.alloc(*const Set, items.len);
    for (items, children) |v, *c| c.* = try child(ev, d, v);
    const s = try ev.arena.create(Set);
    s.* = .{ .definition = d, .owner = m.owner, .ordinal = m.made, .value = out[1], .projections = &.{}, .reductions = &.{}, .children = children };
    m.made += 1;
    if (out[1]) |v| s.projections = try projectAll(ev, d, v);
    s.reductions = try reduceAll(ev, d, s);
    return s.toValue();
}

/// The child `v` of a node of `d`, or Buck2's refusal.
fn child(ev: *Eval, d: *const Definition, v: Value) Error!*const Set {
    const c = Set.fromValue(v) orelse return ev.fail("Transitive set transitive values must be transitive sets, got `{}`", &.{.{ .s = try eval.value.toStr(ev, v) }});
    if (c.definition.same(d)) return c;
    var expected: Writer.Allocating = .init(ev.arena);
    var got: Writer.Allocating = .init(ev.arena);
    d.debug(&expected.writer) catch return ev.oom();
    c.definition.debug(&got.writer) catch return ev.oom();
    return ev.fail("Transitive set transitive values must be of the same transitive set type (expected: `{}`, got: `{}`)", &.{ .{ .s = expected.written() }, .{ .s = got.written() } });
}

/// Each projection of `d` called with `v`, its result checked as its kind wants it.
fn projectAll(ev: *Eval, d: *const Definition, v: Value) Error![]const Value {
    const out = try ev.arena.alloc(Value, d.projections.len);
    for (d.projections, out) |p, *o| {
        o.* = try callWrapped(ev, p.func, &.{v}, "projection", p.name);
        switch (p.kind) {
            .args => try checkArgs(ev, o.*),
            .json => try checkJson(ev, o.*, 0),
        }
    }
    return out;
}

/// Each reduction of `d` for the node `s`: called with the list of its children's reduced values and its value.
fn reduceAll(ev: *Eval, d: *const Definition, s: *const Set) Error![]const Value {
    const out = try ev.arena.alloc(Value, d.reductions.len);
    for (d.reductions, out, 0..) |r, *o, i| {
        const l = try eval.ops.newList(ev, s.children.len);
        for (s.children) |c| l.items.appendAssumeCapacity(c.reductions[i]);
        o.* = try callWrapped(ev, r.func, &.{ .{ .list = l }, s.value orelse .none }, "reduction", r.name);
    }
    return out;
}

/// `f(args...)`; a failure of the program is refused as Buck2 refuses it, ``Error evaluating transitive set <what> <name>``, with the
/// failure under it.
fn callWrapped(ev: *Eval, f: Value, args: []const Value, what: []const u8, name: []const u8) Error!Value {
    return eval.call.callValue(ev, f, .{ .positional = args }) catch |e| {
        if (e != error.Starlark) return e;
        return ev.fail("Error evaluating transitive set {} {}\n\nCaused by:\n    {}", &.{ .{ .s = what }, .{ .s = name }, .{ .s = ev.failure.message } });
    };
}

/// An arguments projection's result: a command-line argument, or a list of them (Buck2's `as_command_line`).
fn checkArgs(ev: *Eval, v: Value) Error!void {
    const xs: []const Value = if (v == .list) v.list.items.items else &.{v};
    for (xs) |x| {
        if (!analysis.typing.isArg(x)) return analysis.builtin.expected(ev, analysis.typing.arg_text, x);
    }
}

/// A json projection's result: a value `write_json` writes, at any depth: plain data, a struct, a namespace or a record of such, an
/// enum value, a command-line argument, or a json projection.
fn checkJson(ev: *Eval, v: Value, depth: usize) Error!void {
    if (depth == eval.value.max_nesting) return ev.fail("a json projection's value nested more than {} deep", &.{.{ .u = eval.value.max_nesting }});
    switch (v) {
        .none, .bool, .int, .float, .string, .enum_value => {},
        .list => |l| for (l.items.items) |x| try checkJson(ev, x, depth + 1),
        .tuple => |t| for (t) |x| try checkJson(ev, x, depth + 1),
        .record => |r| for (r.values) |x| try checkJson(ev, x, depth + 1),
        .structure => |st| for (st.values) |x| try checkJson(ev, x, depth + 1),
        .dict => |d| for (d.map.keys(), d.map.values()) |k, x| {
            try checkJson(ev, k.value, depth + 1);
            try checkJson(ev, x, depth + 1);
        },
        .host => if (!analysis.typing.isArg(v) and v.host.kind != &projection.json_kind) return notJson(ev, v),
        else => return notJson(ev, v),
    }
}

fn notJson(ev: *Eval, v: Value) Error {
    return ev.fail("Expected a value `write_json` writes, but got `{}`", &.{.{ .s = try attrs.coerce.typeError(ev, ev.arena, v) }});
}
