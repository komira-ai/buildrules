//! A transition object, the value `transition(impl, refs, attrs, split)` makes in a `.bzl` file (Buck2's `Transition` of
//! app/buck2_transition/src/transition/starlark.rs, at the commit config.zig names): its type is `Transition` and its `repr` is
//! `transition`. engine/rule's `transition()` makes one (it checks the arguments); `attrs.transition_dep`, `attrs.split_transition_dep`
//! and `rule(cfg = ...)` take one; engine/config applies it.
//!
//! A transition is named by the first global it is assigned to while the file that made it is evaluated (Buck2's `export_as`: the first
//! export wins, a later assignment does not rename it). Its id is `<file>:<name>`, the file as `cell//path.bzl` (Buck2's
//! `TransitionId::MagicObject`). A use of one that no global names is refused with Buck2's words (`unassigned`).
//!
//! A transition a target defines (the `TransitionInfo` its analysis gives, Buck2's `TransitionId::Target`) is one too, made by the host
//! that analyses it rather than by a file: `target` is that target's label, which is its id, it reads no `refs` and it is not split.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// Buck2's refusal of a transition no global names.
pub const unassigned = "Transition must be assigned to a variable, e.g. `android_cpus = transition(...)`";

/// A target the transition's `impl` reads the providers of, as `refs.<name>`.
pub const Ref = struct {
    name: []const u8,
    label: labels.Label,
};

pub const Transition = struct {
    /// The `.bzl` file that made it, `cell//path.bzl`.
    path: []const u8,
    /// The global it was first assigned to; null until then.
    name: ?[]const u8 = null,
    /// The function the transition calls: `impl(platform = ..., refs = ...)`, and `attrs = ...` when `attrs` is given.
    impl: Value,
    /// In the order `refs` gave them.
    refs: []const Ref,
    /// The attributes of the target the `impl` reads (`attrs.<name>`), each once; null when the transition takes none.
    attrs: ?[]const []const u8,
    /// Whether `impl` returns a dict of configurations, one dependency each (a split transition), rather than one.
    split: bool,
    /// The module whose evaluation made it: an assignment names it only while that module is evaluated; `impl` is called from it.
    module: *const eval.module.Module,
    /// The session that evaluated the module, in which `impl` is called.
    session: *eval.module.Session,
    /// The target whose `TransitionInfo` is the transition (with the sub-target that gives it, if one does); null for one a file made.
    /// Its `impl` is given no `refs`.
    target: ?labels.Label = null,

    pub fn toValue(t: *const Transition) Value {
        return .{ .host = .{ .kind = &kind, .ptr = t } };
    }

    /// The transition `v` is, or null.
    pub fn fromValue(v: Value) ?*const Transition {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// The transition `v` is, named; `unassigned` when no global names it (Buck2's `transition_id()`, called where it is used). Null
    /// when `v` is no transition.
    pub fn named(ev: *Eval, v: Value) Error!?*const Transition {
        const t = fromValue(v) orelse return null;
        if (t.name == null) return ev.fail(unassigned, &.{});
        return t;
    }

    /// Buck2's id of the transition: `<file>:<name>` (it must be named), or the label of the target that defines it.
    pub fn format(t: *const Transition, w: *Writer) Writer.Error!void {
        const l = t.target orelse return w.print("{s}:{s}", .{ t.path, t.name.? });
        try w.print("{s}//{s}:{s}", .{ l.cell, l.package, l.name });
        for (l.sub) |s| try w.print("[{s}]", .{s});
    }
};

/// The type of a transition as a value of the interpreter.
pub const kind: eval.value.HostKind = .{ .name = "Transition", .repr = writeTransition, .export_as = exportTransition };

fn writeTransition(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    try w.writeAll("transition");
}

fn exportTransition(ptr: *const anyopaque, name: []const u8) void {
    const t: *Transition = @ptrCast(@alignCast(@constCast(ptr)));
    if (t.name == null and !t.module.frozen) t.name = name;
}
