//! The outputs one analysis declares (Buck2's `AnalysisRegistry::declare_output` and `ActionsRegistry::claim_output_path` and
//! `finalize`: app/buck2_build_api/src/analysis/registry.rs and actions/registry.rs, at the commit analysis.zig names), and the
//! `ctx.actions` an analysis has when its caller gives none, whose one attribute is `declare_output`.
//!
//! `ctx.actions.declare_output(name, dir = False, has_content_based_path = None)`, or `declare_output(prefix, name, ...)`, declares the
//! output `name`, below the directory `prefix` when one is given, and gives its artifact (artifact.zig): `short_path` is `name`, the
//! output's path below the target's output directory is `prefix/name`, and `dir = True` declares a directory. `name` and `prefix` are
//! paths that out_path.zig checks, as Buck2 does. Each path is claimed once in the analysis: a path declared again, a path below one
//! declared, and a path above one declared are refused. Once the implementation returned, every declared output must be bound
//! (`finish`). The refusals, in Buck2's words:
//!
//! | case | message |
//! |---|---|
//! | an empty `name` | ``Can't declare an artifact with an empty filename component`` |
//! | a path declared again | ``Multiple artifacts and/or metadata files are declared at the same output location `<path>` declared at `<where the first was>`.`` |
//! | a path above or below one declared | ``Multiple artifacts and/or metadata files are declared at conflicting output locations. Output path `<path>` conflicts with the following output paths: ["<other path> declared at <where>", ...].``, the others in the order of a walk by name |
//! | an output not bound at the end | ``Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?`` then ``\n  Artifact: (<owner>)/<path>`` |
//!
//! **A dynamic step's outputs** (engine/dynamic; Buck2's `AnalysisRegistry::new_from_owner_and_deferred` and `declare_dynamic_output`):
//! the analysis of the dynamic step number `n` of a target has outputs of its own (`initStep`), under an owner whose `dynamic` is `n`.
//! It first declares again each output of the target that is bound to the step (`redeclare`): the same path, type and place of
//! declaration, not bound, so that one of the step's actions binds it. Each output the step's callback declares is below the directory
//! `__dynamic_<n>__` of the target's output directory, a part its `short_path` hides: two steps, and a step and the target, may declare
//! one name. A path the target itself declares below `__dynamic_<n>__` is not refused here (docs/output-paths.md).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const artifact = @import("artifact.zig");
const out_path = @import("out_path.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// The outputs one analysis declared, in the order it declared them, and its owner.
pub const Outputs = struct {
    owner: artifact.Owner,
    declared: std.ArrayList(*artifact.Output) = .empty,
    /// The directory below the target's output directory that each declared path is in, hidden from its `short_path`: empty for the
    /// target's analysis, `__dynamic_<n>__` for its dynamic step `n`.
    under: []const u8 = "",

    /// The outputs of the analysis of the target `target` (its sub-target is dropped), made in `a`.
    pub fn init(a: Allocator, target: labels.ConfiguredLabel) Allocator.Error!Outputs {
        var l = target;
        l.label.sub = &.{};
        return .{ .owner = .{ .label = l, .text = try l.text(a) } };
    }

    /// The outputs of the analysis of the dynamic step number `step` of the target `target` (see the file comment), made in `a`.
    pub fn initStep(a: Allocator, target: labels.ConfiguredLabel, step: u32) Allocator.Error!Outputs {
        var o = try init(a, target);
        o.owner.dynamic = step;
        o.under = try std.fmt.allocPrint(a, "__dynamic_{d}__", .{step});
        return o;
    }

    /// Declares again, in a step's outputs, the output `was` of its target that is bound to the step, and gives its artifact: its path,
    /// type, `has_content_based_path` and place of declaration are `was`'s, it is not bound, and its owner is the step's.
    pub fn redeclare(o: *Outputs, ev: *Eval, was: *const artifact.Output) Error!Value {
        try o.claim(ev, was.path);
        const out = try ev.arena.create(artifact.Output);
        out.* = .{
            .owner = &o.owner,
            .path = was.path,
            .hidden = was.hidden,
            .dir = was.dir,
            .file = was.file,
            .content_based = was.content_based,
            .declared_at = was.declared_at,
        };
        try o.declared.append(ev.arena, out);
        return artifact.declared(ev.arena, out);
    }

    /// Declares the output `name`, below `prefix` when it is not null, a directory when `dir`, and gives its artifact (see the file
    /// comment for the refusals).
    pub fn declare(o: *Outputs, ev: *Eval, prefix: ?[]const u8, name: []const u8, dir: bool, content_based: bool) Error!Value {
        if (name.len == 0) return ev.fail("Can't declare an artifact with an empty filename component", &.{});
        try out_path.check(ev, name);
        if (prefix) |p| try out_path.check(ev, p);
        const path = try out_path.join(ev.arena, o.under, try out_path.join(ev.arena, prefix orelse "", name));
        try o.claim(ev, path);
        const out = try ev.arena.create(artifact.Output);
        out.* = .{
            .owner = &o.owner,
            .path = path,
            .hidden = out_path.parts(o.under) + out_path.parts(prefix orelse ""),
            .dir = dir,
            .content_based = content_based,
            .declared_at = try out_path.callSite(ev),
        };
        try o.declared.append(ev.arena, out);
        return artifact.declared(ev.arena, out);
    }

    /// Refuses `path` when an output declared before it is at it, above it or below it.
    fn claim(o: *const Outputs, ev: *Eval, path: []const u8) Error!void {
        var below: std.ArrayList(*const artifact.Output) = .empty;
        for (o.declared.items) |d| {
            if (std.mem.eql(u8, d.path, path)) {
                return ev.fail("Multiple artifacts and/or metadata files are declared at the same output location `{}` declared at `{}`.", &.{ .{ .s = path }, .{ .s = d.declared_at } });
            }
            if (out_path.above(d.path, path)) return conflicts(ev, path, &.{d});
            if (out_path.above(path, d.path)) try below.append(ev.arena, d);
        }
        if (below.items.len == 0) return;
        std.mem.sort(*const artifact.Output, below.items, {}, byPath);
        return conflicts(ev, path, below.items);
    }

    /// Fails the analysis when an output it declared is not bound (Buck2's `ensure_bound`, the first in the order of declaration);
    /// else marks it done.
    pub fn finish(o: *Outputs, ev: *Eval) Error!void {
        for (o.declared.items) |d| {
            if (d.bound()) continue;
            return ev.fail("Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: ({})/{}", &.{ .{ .s = o.owner.text }, .{ .s = d.path } });
        }
        o.owner.done = true;
    }
};

fn byPath(_: void, x: *const artifact.Output, y: *const artifact.Output) bool {
    return out_path.lessThan({}, x.path, y.path);
}

/// Buck2's `ConflictingOutputPaths`: `path` and the outputs `others` it conflicts with, each written as a Rust string list writes it.
fn conflicts(ev: *Eval, path: []const u8, others: []const *const artifact.Output) Error {
    var list: Writer.Allocating = .init(ev.arena);
    writeList(&list.writer, others) catch return ev.oom();
    return ev.fail("Multiple artifacts and/or metadata files are declared at conflicting output locations. Output path `{}` conflicts with the following output paths: {}.", &.{ .{ .s = path }, .{ .s = list.written() } });
}

/// The outputs `others` as Rust writes a list of strings, each `<path> declared at <site>`.
pub fn writeList(w: *Writer, others: []const *const artifact.Output) Writer.Error!void {
    try w.writeAll("[");
    for (others, 0..) |d, i| {
        if (i != 0) try w.writeAll(", ");
        try w.writeAll("\"");
        try writeEscaped(w, d.path);
        try w.writeAll(" declared at ");
        try writeEscaped(w, d.declared_at);
        try w.writeAll("\"");
    }
    try w.writeAll("]");
}

/// `s` as it is inside a Rust string's debug text (`char::escape_debug`): `"` and `\` after a `\`, a tab, newline, carriage return
/// and NUL as `\t`, `\n`, `\r`, `\0`, any other ASCII control character as `\u{<hex>}`. A character past ASCII is written as it is.
fn writeEscaped(w: *Writer, s: []const u8) Writer.Error!void {
    for (s) |c| switch (c) {
        '"', '\\' => try w.print("\\{c}", .{c}),
        '\t' => try w.writeAll("\\t"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        0 => try w.writeAll("\\0"),
        1...8, 11, 12, 14...31, 127 => try w.print("\\u{{{x}}}", .{c}),
        else => try w.writeByte(c),
    };
}

/// `ctx.actions.declare_output(prefix, filename = None, /, *, dir = False, has_content_based_path = None)` of the outputs `o`: Buck2
/// takes one positional argument as the name, two as the prefix and the name.
pub fn declareOutput(ev: *Eval, o: *Outputs, args: Args) Error!Value {
    const params = [_]eval.args.Param{
        .{ .name = "prefix", .required = true, .positional_only = true },
        .{ .name = "filename", .positional_only = true },
        .{ .name = "dir", .named_only = true },
        .{ .name = "has_content_based_path", .named_only = true },
    };
    var given: [params.len]?Value = undefined;
    try eval.args.bind(ev, "declare_output", args, &params, &given);
    const first = given[0].?;
    if (first != .string) return eval.args.wrongType(ev, "declare_output", "prefix", first, "str");
    const second: ?[]const u8 = if (given[1]) |v| switch (v) {
        .none => null,
        .string => |s| s,
        else => return eval.args.wrongType(ev, "declare_output", "filename", v, "None | str"),
    } else null;
    const dir = given[2] orelse Value{ .bool = false };
    if (dir != .bool) return eval.args.wrongType(ev, "declare_output", "dir", dir, "bool");
    const content_based = if (given[3]) |v| switch (v) {
        .none => true,
        .bool => |b| b,
        else => return eval.args.wrongType(ev, "declare_output", "has_content_based_path", v, "None | bool"),
    } else true;
    if (second) |name| return o.declare(ev, first.string, name, dir.bool, content_based);
    return o.declare(ev, null, first.string, dir.bool, content_based);
}

/// The `ctx.actions` of an analysis whose caller gives none: `declare_output` into `o`, written `<ctx.actions>`.
const Handle = struct {
    shown: []const u8 = "<ctx.actions>",
    outputs: *Outputs,
};

const handle_kind: eval.value.HostKind = .{ .name = "AnalysisActions", .repr = writeHandle, .attr = handleAttr, .attr_names = handleAttrNames };

/// The `ctx.actions` that declares into `o`.
pub fn handle(a: Allocator, o: *Outputs) Allocator.Error!Value {
    const h = try a.create(Handle);
    h.* = .{ .outputs = o };
    return .{ .host = .{ .kind = &handle_kind, .ptr = h } };
}

fn handleOf(ptr: *const anyopaque) *const Handle {
    return @ptrCast(@alignCast(ptr));
}

fn writeHandle(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll(handleOf(ptr).shown);
}

const b_declare_output: eval.value.Builtin = .{ .name = "declare_output", .call = callDeclareOutput };

fn handleAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    if (!std.mem.eql(u8, name, "declare_output")) return null;
    const b = try ev.arena.create(eval.value.Bound);
    b.* = .{ .receiver = .{ .host = .{ .kind = &handle_kind, .ptr = ptr } }, .method = &b_declare_output };
    return .{ .bound = b };
}

fn handleAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{"declare_output"};
}

fn callDeclareOutput(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return declareOutput(ev, handleOf(self.?.host.ptr).outputs, args);
}
