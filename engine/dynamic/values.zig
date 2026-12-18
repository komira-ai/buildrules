//! The values a dynamic step reads and gives (Buck2's starlark_artifact_value.rs, app/buck2_dynamic_actions/src/dynamic_value.rs and
//! resolved_dynamic_value.rs, at the commit engine/analysis/analysis.zig names).
//!
//! - `ArtifactValue`: the content of an artifact an earlier action produced, or of a source file, as the executor gave it to the step
//!   (step.zig). Written as its artifact is. `read_string()` gives the content as a string, refused when it is not UTF-8:
//!   ``read_to_string(<path>)`` then, under `Caused by:`, ``stream did not contain valid UTF-8``. `read_json()` gives the JSON it holds as
//!   Buck2 converts serde_json's value: null None, a bool, a string, an array a list, an object a dict; a number an int when it is
//!   an integer that fits in 32 bits, any other a float, and one past a float's range ``JSON number is outside the bounds that
//!   Starlark supports, `<number>` ``. A text that is not JSON is refused ``Error parsing JSON file `<path>` `` then, under `Caused by:`,
//!   the decoder's message. `<path>` is the artifact's path below the project's root (`cell//path` for a source).
//! - `DynamicValue`: what `ctx.actions.dynamic_output_new` gives, the step it registered; written `<dynamic value <n> of <target>>`.
//!   A provider may hold it (storable.zig of engine/analysis: `dynamic.storable_kinds`), and another step reads it through
//!   `dynattrs.dynamic_value()`.
//! - `ResolvedDynamicValue`: what that step's implementation is given: `providers`, the collection the step it names returned; written
//!   `ResolvedDynamicValue<Providers([...])>`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

pub const Pending = @import("registry.zig").Pending;

/// The content of an artifact, as the step reads it.
pub const ArtifactValue = struct {
    artifact: *const analysis.Artifact,
    /// The artifact's path below the project's root (`cell//path` for a source), which the refusals name.
    path: []const u8,
    content: []const u8,

    pub fn toValue(x: *const ArtifactValue) Value {
        return .{ .host = .{ .kind = &artifact_value_kind, .ptr = x } };
    }
};

pub const artifact_value_kind: eval.value.HostKind = .{
    .name = "ArtifactValue",
    .repr = writeArtifactValue,
    .attr = artifactValueAttr,
    .attr_names = artifactValueAttrNames,
};

fn artifactValueOf(ptr: *const anyopaque) *const ArtifactValue {
    return @ptrCast(@alignCast(ptr));
}

fn writeArtifactValue(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    return eval.value.writeRepr(w, artifactValueOf(ptr).artifact.toValue(), depth + 1);
}

const b_read_string: eval.value.Builtin = .{ .name = "read_string", .call = readString };
const b_read_json: eval.value.Builtin = .{ .name = "read_json", .call = readJson };

fn artifactValueAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const method = if (std.mem.eql(u8, name, "read_string")) &b_read_string else if (std.mem.eql(u8, name, "read_json")) &b_read_json else return null;
    const b = try ev.arena.create(eval.value.Bound);
    b.* = .{ .receiver = artifactValueOf(ptr).toValue(), .method = method };
    return .{ .bound = b };
}

fn artifactValueAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "read_json", "read_string" };
}

fn readString(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "read_string", 0, 0);
    const x = artifactValueOf(self.?.host.ptr);
    if (!std.unicode.utf8ValidateSlice(x.content)) {
        return ev.fail("read_to_string({})\n\nCaused by:\n    stream did not contain valid UTF-8", &.{.{ .s = x.path }});
    }
    return .{ .string = x.content };
}

fn readJson(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "read_json", 0, 0);
    const x = artifactValueOf(self.?.host.ptr);
    const decode = eval.json.namespace.field("decode").?;
    const v = eval.call.callValue(ev, decode, .{ .positional = &.{.{ .string = x.content }} }) catch |e| {
        if (e != error.Starlark) return e;
        return ev.fail("Error parsing JSON file `{}`\n\nCaused by:\n    {}", &.{ .{ .s = x.path }, .{ .s = ev.failure.message } });
    };
    return numbers(ev, v);
}

/// `v`, a value `json.decode` made, with each int that does not fit in 32 bits made a float (Buck2's `json_convert`).
fn numbers(ev: *Eval, v: Value) Error!Value {
    switch (v) {
        .int => |i| {
            if (eval.int.toI64(i)) |n| if (std.math.cast(i32, n) != null) return v;
            const f = eval.int.toFloat(i) orelse return ev.fail("JSON number is outside the bounds that Starlark supports, `{}`", &.{.{ .v = v }});
            return .{ .float = f };
        },
        .list => |l| for (l.items.items) |*item| {
            item.* = try numbers(ev, item.*);
        },
        .dict => |d| for (d.map.values()) |*item| {
            item.* = try numbers(ev, item.*);
        },
        else => {},
    }
    return v;
}

/// What `dynamic_output_new` gives: the step it registered.
pub const DynamicValue = struct {
    pending: *Pending,

    pub fn toValue(x: *const DynamicValue) Value {
        return .{ .host = .{ .kind = &dynamic_value_kind, .ptr = x } };
    }

    /// The dynamic value `v` is, or null.
    pub fn fromValue(v: Value) ?*const DynamicValue {
        if (v != .host or v.host.kind != &dynamic_value_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

pub const dynamic_value_kind: eval.value.HostKind = .{ .name = "DynamicValue", .repr = writeDynamicValue };

fn writeDynamicValue(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const x: *const DynamicValue = @ptrCast(@alignCast(ptr));
    return w.print("<dynamic value {d} of {s}>", .{ x.pending.index, x.pending.owner.text });
}

/// What a step reading a `DynamicValue` is given: the providers of the step it names.
pub const Resolved = struct {
    providers: *const analysis.Collection,

    pub fn toValue(x: *const Resolved) Value {
        return .{ .host = .{ .kind = &resolved_kind, .ptr = x } };
    }
};

pub const resolved_kind: eval.value.HostKind = .{ .name = "ResolvedDynamicValue", .repr = writeResolved, .attr = resolvedAttr, .attr_names = resolvedAttrNames };

fn resolvedOf(ptr: *const anyopaque) *const Resolved {
    return @ptrCast(@alignCast(ptr));
}

fn writeResolved(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    try w.writeAll("ResolvedDynamicValue<");
    try eval.value.writeRepr(w, resolvedOf(ptr).providers.toValue(), depth + 1);
    return w.writeAll(">");
}

fn resolvedAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    if (!std.mem.eql(u8, name, "providers")) return null;
    return resolvedOf(ptr).providers.toValue();
}

fn resolvedAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{"providers"};
}
