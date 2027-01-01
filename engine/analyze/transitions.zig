//! The transition a target defines, read from its analysis for engine/config (`config.configured.TransitionTargets`, Buck2's
//! `FetchTransition` of a `TransitionId::Target`, app/buck2_transition/src/transition/calculation_fetch_transition.rs at the commit
//! analysis.zig names): the `TransitionInfo` of the providers the analysis gave, of the sub-target the label names when it names one
//! (`//p:t[99]`: the collection `DefaultInfo.sub_targets` selects, as a dependency on a sub-target reads it), made the transition
//! engine/config applies. Its id is the label; its `impl` and the attributes it reads (`attrs`) are the provider's; it reads no `refs`
//! and is not split. The `impl` is called in the session of the target's package, in which the analysis ran and made it, from the module
//! that defines it (a builtin's, from the module of the target's rule).
//!
//! A host that analyses (aquery's `Project`, the `analyze` command, engine/analyze's test kit) gives engine/config each transition
//! through `Host`: the target, configured for `<unbound>`, analysed after its dependencies as the host analyses any target, then read
//! here. Its analysis failing refuses the graph with the analysis's message and the error it rendered; a sub-target the target does not
//! have is refused with Buck2's words (analysis's `collection.subTarget`) under the line `Error fetching the transition `<label>``.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const labels = @import("labels");
const attrs = @import("attrs");
const config = @import("config");
const analysis = @import("analysis");
const driver = @import("driver.zig");
const Transition = attrs.transition.Transition;
const Node = config.configured.Node;
const Error = config.graph.Error;

/// engine/config's hook over a host that analyses, `Ctx`: its field `graph` names its graph (a `config.Graph`, or a pointer to one) and
/// its field `failure` the `driver.Failure` its analyses fill in; `analyse` is its analysis of a configured target after its dependencies
/// (`error.AnalysisFailed` with that failure saying why).
pub fn Host(comptime Ctx: type, comptime graph: []const u8, comptime failure: []const u8, comptime analyse: fn (ctx: *Ctx, node: *const Node) driver.Error!driver.Result) type {
    return struct {
        /// The hook over `ctx`, which does not move while the graph is used.
        pub fn targets(ctx: *Ctx) config.configured.TransitionTargets {
            return .{ .ctx = ctx, .get = get };
        }

        fn get(ptr: *anyopaque, node: *const Node, sub: []const []const u8) Error!?*const Transition {
            const ctx: *Ctx = @ptrCast(@alignCast(ptr));
            const field = &@field(ctx, graph);
            const g: *config.Graph = if (@TypeOf(field.*) == *config.Graph) field.* else field;
            const r = analyse(ctx, node) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.AnalysisFailed => {
                    const f: driver.Failure = @field(ctx, failure);
                    return g.refuse("{s}\n{s}", &.{ f.message, f.rendered });
                },
            };
            return of(g, node, r.providers, sub);
        }
    };
}

/// The transition the `TransitionInfo` of `providers` (the analysis of `node`; of its sub-target `sub`, when it names one) gives, made
/// in the arena of `g`; null when they hold none (the file comment).
pub fn of(g: *config.Graph, node: *const Node, providers: *const analysis.Collection, sub: []const []const u8) Error!?*const Transition {
    const a = g.a;
    const r = node.node.rule;
    const session = r.host.session;
    const label: labels.Label = .{ .cell = node.label.label.cell, .package = node.label.label.package, .name = node.label.label.name, .sub = try a.dupe([]const u8, sub) };
    var c = providers;
    if (sub.len != 0) {
        const header = try std.fmt.allocPrint(a, "Error fetching the transition `{s}`", .{try label.text(a)});
        const ev = session.host(@constCast(r.module)) catch |e| return config.transition.liftError(g, session, header, e, "");
        c = analysis.collection.subTarget(ev, providers, sub, try node.label.text(a)) catch |e| return config.transition.liftError(g, session, header, e, "");
    }
    const info = c.get(analysis.builtin.named("TransitionInfo")) orelse return null;
    const impl = info.get("impl").?;
    const names: ?[]const []const u8 = switch (info.get("attrs").?) {
        .list => |l| try strings(a, l.items.items),
        .tuple => |xs| try strings(a, xs),
        else => null,
    };
    const tr = try a.create(Transition);
    tr.* = .{
        .path = "",
        .impl = impl,
        .refs = &.{},
        .attrs = names,
        .split = false,
        .module = if (impl == .function) impl.function.module else r.module,
        .session = session,
        .target = label,
    };
    return tr;
}

/// The strings `xs` (the provider's type holds them so), made in `a`.
fn strings(a: Allocator, xs: []const eval.value.Value) Allocator.Error![]const []const u8 {
    const out = try a.alloc([]const u8, xs.len);
    for (xs, out) |x, *o| o.* = try a.dupe(u8, x.string);
    return out;
}
