//! The canonical form of a target's actions, the one `buildrules audit-actions` prints and compares: Buck2's listing of a target (engine/aquery's
//! listing.zig, as the script of bxl.zig writes it) and the engine's action records of the same target, each made into the same shape.
//!
//! An action is one line, a JSON object with its fields in this order:
//!
//! | field | what |
//! |---|---|
//! | `target` | the target whose actions these are, without its configuration |
//! | `category` | the action's category |
//! | `identifier` | its identifier, empty when it has none |
//! | `argv` | of a run: its command line as Buck2's aquery writes it, `[exe, arg, ...]`; null for any other kind |
//! | `contents` | of a write: the bytes it writes; null for any other kind |
//! | `inputs` | every output of each action whose output it reads (hidden inputs too), sorted, each once |
//! | `outputs` | its outputs, sorted, each once |
//!
//! ```
//! {"target":"root//pkg:t","category":"cc","identifier":"t.o","argv":"[cc, -c, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]","contents":null,"inputs":["$OUT(root//pkg:h)/h.h"],"outputs":["$OUT(root//pkg:t)/t.o"]}
//! ```
//!
//! **Paths.** Every output path, in `argv`, in `contents`, in `identifier`, in `inputs` and in `outputs`, is written `$OUT(<cell>//<pkg>:<name>)/<path>`
//! whatever the layout of the side it comes from (listing.zig's `normalize` and `resolveRelative`, as the fixture comparison of engine/aquery
//! makes them): the spelling of the two layouts is made one, never left out. A source path is the path below the project's root on both sides.
//!
//! **Inputs.** Buck2's aquery knows the inputs of an action by the actions that produce them (its deps of an action), not by their paths,
//! and it has no action for a source file: an action's `inputs` are the outputs of the actions it reads from, on both sides
//! (engine/aquery's `Project.inputOutputs`). A source an action reads shows in its `argv` when its command line names it.
//!
//! **Order.** The order of the words of `argv` is compared as it is: a command line whose flags are in another order is another command line.
//! `inputs` and `outputs` are sets, sorted. The actions of a target are sorted by their first output, then by category and identifier:
//! Buck2 lists them in an order of its own, not the order the rule registered them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aquery = @import("aquery");
const listing = aquery.listing;
const record = @import("actions").record;

/// One action in the canonical form (the file comment).
pub const Action = struct {
    category: []const u8,
    identifier: []const u8,
    argv: ?[]const u8 = null,
    contents: ?[]const u8 = null,
    inputs: []const []const u8 = &.{},
    outputs: []const []const u8 = &.{},

    /// What the comparison matches an action by: its first output, empty when it has none.
    pub fn key(x: Action) []const u8 {
        return if (x.outputs.len == 0) "" else x.outputs[0];
    }
};

/// One target's actions in the canonical form, or the first line of the error its analysis failed with.
pub const Target = struct {
    /// Without its configuration: `cell//pkg:name`.
    label: []const u8,
    failed: ?[]const u8 = null,
    actions: []const Action = &.{},
};

/// Buck2's listing of one target (listing.zig's `parse`) in the canonical form. An output is its owner's (the action's `owner`, else the
/// target's) `$OUT(...)` and its short path; an input, its owner's and its short path, or, when it has no owner (an anon target's output,
/// whose path the script prints whole), that path normalised as a word of a command line is (engine/aquery's `listing.normalize`).
pub fn fromBuck2(a: Allocator, t: listing.Target) Allocator.Error!Target {
    const label = listing.unconfigured(t.label);
    if (t.failed) |why| return .{ .label = label, .failed = why };
    const dir = (try listing.targetDir(a, t.label, .buck2)) orelse "";
    const xs = try listing.comparable(a, t.actions, dir);
    const out = try a.alloc(Action, xs.len);
    for (xs, out) |x, *y| {
        const owner = listing.unconfigured(if (x.owner.len == 0) t.label else x.owner);
        const outputs = try a.alloc([]const u8, x.outputs.len);
        for (x.outputs, outputs) |o, *p| p.* = try outPath(a, owner, o);
        const inputs = try a.alloc([]const u8, x.inputs.len);
        for (x.inputs, inputs) |i, *p| p.* = if (i.owner.len == 0) try listing.normalize(a, i.path) else try outPath(a, listing.unconfigured(i.owner), i.path);
        y.* = try action(a, x, inputs, outputs);
    }
    sortActions(out);
    return .{ .label = label, .actions = out };
}

/// The engine's records of one target (engine/aquery's `Analysed`) in the canonical form; `inputs` holds, for each record, the outputs of
/// the actions it reads from (engine/aquery's `Project.inputOutputs`), paths below the project's root.
pub fn fromEngine(a: Allocator, configured: []const u8, records: []const record.Record, inputs: []const []const []const u8) Allocator.Error!Target {
    const dir = (try listing.targetDir(a, configured, .engine)) orelse "";
    const xs = try listing.comparable(a, try listing.fromRecords(a, records), dir);
    const out = try a.alloc(Action, xs.len);
    for (xs, records, inputs, out) |x, r, ins, *y| {
        const outputs = try a.alloc([]const u8, r.outputs.len);
        for (r.outputs, outputs) |o, *p| p.* = try listing.normalize(a, o.path);
        const read = try a.alloc([]const u8, ins.len);
        for (ins, read) |i, *p| p.* = try listing.normalize(a, i);
        y.* = try action(a, x, read, outputs);
    }
    sortActions(out);
    return .{ .label = listing.unconfigured(configured), .actions = out };
}

/// `$OUT(<owner>)/<path>`.
fn outPath(a: Allocator, owner: []const u8, path: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ "$OUT(", owner, ")/", path });
}

/// The canonical action of `x` (its attributes made comparable), with `inputs` and `outputs` sorted and each once.
fn action(a: Allocator, x: listing.Action, inputs: [][]const u8, outputs: [][]const u8) Allocator.Error!Action {
    return .{
        .category = x.get("category") orelse "",
        .identifier = x.get("identifier") orelse "",
        .argv = x.get("cmd"),
        .contents = x.get("contents"),
        .inputs = try sortedSet(a, inputs),
        .outputs = try sortedSet(a, outputs),
    };
}

/// `xs` sorted, each once.
fn sortedSet(a: Allocator, xs: [][]const u8) Allocator.Error![]const []const u8 {
    std.mem.sort([]const u8, xs, {}, lessText);
    var out: std.ArrayList([]const u8) = try .initCapacity(a, xs.len);
    for (xs) |x| {
        if (out.items.len != 0 and std.mem.eql(u8, out.items[out.items.len - 1], x)) continue;
        out.appendAssumeCapacity(x);
    }
    return out.items;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// Sorts a target's actions by their first output, then category, then identifier (the file comment).
fn sortActions(xs: []Action) void {
    std.sort.insertion(Action, xs, {}, lessAction);
}

fn lessAction(_: void, x: Action, y: Action) bool {
    for ([_][2][]const u8{ .{ x.key(), y.key() }, .{ x.category, y.category }, .{ x.identifier, y.identifier } }) |p| {
        switch (std.mem.order(u8, p[0], p[1])) {
            .lt => return true,
            .gt => return false,
            .eq => {},
        }
    }
    return false;
}

/// Writes each action of `t` as its line (the file comment); a target whose analysis failed has none.
pub fn write(w: *std.Io.Writer, t: Target) std.Io.Writer.Error!void {
    for (t.actions) |x| {
        var s: std.json.Stringify = .{ .writer = w };
        try s.beginObject();
        try field(&s, "target", t.label);
        try field(&s, "category", x.category);
        try field(&s, "identifier", x.identifier);
        try field(&s, "argv", x.argv);
        try field(&s, "contents", x.contents);
        try field(&s, "inputs", x.inputs);
        try field(&s, "outputs", x.outputs);
        try s.endObject();
        try w.writeByte('\n');
    }
}

fn field(s: *std.json.Stringify, name: []const u8, value: anytype) std.Io.Writer.Error!void {
    try s.objectField(name);
    try s.write(value);
}
