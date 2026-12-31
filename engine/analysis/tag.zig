//! Artifact tags (Buck2's `ArtifactTag`, `StarlarkTaggedValue` and `StarlarkTaggedCommandLine`, app/buck2_build_api/src/
//! interpreter/rule_defs/artifact_tagging at the commit analysis.zig names).
//!
//! `ctx.actions.artifact_tag()` (engine/actions) makes a tag: a value of the type `ArtifactTag`, written `ArtifactTag(...)`, equal to
//! itself alone, hashable. It has two methods:
//!
//! - `tag.tag_artifacts(x)`: `x` with every artifact it holds tagged, the inputs it reads and the outputs it writes;
//! - `tag.tag_inputs(x)`: `x` with the inputs it reads tagged, its outputs not.
//!
//! Each gives a `TaggedCommandLine` when `x` is a command-line argument (typing.zig, `isArg`), written
//! `StarlarkTaggedCommandLine(TaggedValue(<x>, tagged ArtifactTag(...)))`: a command-line argument itself, rendered as `x`
//! (render.zig). Any other `x` gives a `TaggedValue`, written `TaggedValue(<x>, tagged ArtifactTag(...))`, which `write_json` writes
//! as `x` (engine/actions' json.zig) and a walk of JSON content walks as `x` (cmd_args.zig). A walk of a command line (cmd_args.zig,
//! `walk`) gives each input and each output the tags of the tagged values it was met in: `run(dep_files = ...)` reads them.
//!
//! A store keeps a tag, by its owner and number, and a tagged value whose value it keeps (storable.zig; engine/store's provider format,
//! version 2).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Value = eval.value.Value;
const Args = eval.value.Args;
const typing = @import("typing.zig");

/// One tag: the analysis that made it (its owner's text) and its number there, counted from 0.
pub const Tag = struct {
    owner: []const u8,
    index: u32,
    /// The text that keys it, `<owner>#<index>`.
    id: []const u8,

    pub fn toValue(t: *const Tag) Value {
        return .{ .host = .{ .kind = &kind, .ptr = t } };
    }

    pub fn fromValue(v: Value) ?*const Tag {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// Whether `t` and `u` are one tag.
    pub fn eql(t: *const Tag, u: *const Tag) bool {
        return std.mem.eql(u8, t.id, u.id);
    }
};

/// The tag number `index` of the analysis whose owner is written `owner`, made in `a`.
pub fn make(a: Allocator, owner: []const u8, index: u32) Allocator.Error!Value {
    const t = try a.create(Tag);
    t.* = .{ .owner = owner, .index = index, .id = try std.fmt.allocPrint(a, "{s}#{d}", .{ owner, index }) };
    return t.toValue();
}

const kind: eval.value.HostKind = .{ .name = "ArtifactTag", .repr = writeTag, .attr = attr, .attr_names = attrNames, .key = keyOf };

fn writeTag(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("ArtifactTag(...)");
}

fn keyOf(ptr: *const anyopaque) []const u8 {
    const t: *const Tag = @ptrCast(@alignCast(ptr));
    return t.id;
}

const b_tag_artifacts: eval.value.Builtin = .{ .name = "tag_artifacts", .call = tagArtifacts };
const b_tag_inputs: eval.value.Builtin = .{ .name = "tag_inputs", .call = tagInputs };

fn attr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const method = if (std.mem.eql(u8, name, "tag_artifacts")) &b_tag_artifacts else if (std.mem.eql(u8, name, "tag_inputs")) &b_tag_inputs else return null;
    const b = try ev.arena.create(eval.value.Bound);
    b.* = .{ .receiver = .{ .host = .{ .kind = &kind, .ptr = ptr } }, .method = method };
    return .{ .bound = b };
}

fn attrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "tag_artifacts", "tag_inputs" };
}

fn tagArtifacts(ev: *Eval, this: ?Value, args: Args) Error!Value {
    return tagged(ev, this.?, args, "tag_artifacts", false);
}

fn tagInputs(ev: *Eval, this: ?Value, args: Args) Error!Value {
    return tagged(ev, this.?, args, "tag_inputs", true);
}

fn tagged(ev: *Eval, this: Value, args: Args, name: []const u8, inputs_only: bool) Error!Value {
    try args.count(ev, name, 1, 1);
    const inner = args.positional[0];
    const x = try ev.arena.create(Tagged);
    x.* = .{ .inner = inner, .tag = Tag.fromValue(this).?, .inputs_only = inputs_only };
    return .{ .host = .{ .kind = if (typing.isArg(inner)) &line_kind else &value_kind, .ptr = x } };
}

/// A value with its artifacts tagged (see the file comment).
pub const Tagged = struct {
    inner: Value,
    tag: *const Tag,
    /// Its outputs are not tagged (`tag_inputs`).
    inputs_only: bool,

    /// The tagged value `v` is, a `TaggedValue` or a `TaggedCommandLine`, or null.
    pub fn fromValue(v: Value) ?*const Tagged {
        if (v != .host or (v.host.kind != &line_kind and v.host.kind != &value_kind)) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// The `TaggedCommandLine` `v` is, or null.
    pub fn fromLine(v: Value) ?*const Tagged {
        if (v != .host or v.host.kind != &line_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

const line_kind: eval.value.HostKind = .{ .name = "TaggedCommandLine", .repr = writeLine, .freeze = freezeTagged };
const value_kind: eval.value.HostKind = .{ .name = "TaggedValue", .repr = writeValue, .freeze = freezeTagged };

fn writeLine(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    try w.writeAll("StarlarkTaggedCommandLine(");
    try writeValue(ptr, w, depth);
    return w.writeAll(")");
}

fn writeValue(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const x: *const Tagged = @ptrCast(@alignCast(ptr));
    try w.writeAll("TaggedValue(");
    try eval.value.writeRepr(w, x.inner, depth + 1);
    return w.writeAll(", tagged ArtifactTag(...))");
}

fn freezeTagged(ptr: *const anyopaque) void {
    const x: *const Tagged = @ptrCast(@alignCast(ptr));
    eval.value.freeze(x.inner);
}
