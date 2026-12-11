//! What the tests of the module share: a program evaluated in a session of the interpreter, in the bzl dialect, with the universe, the
//! `attrs` namespace (namespace.zig) and these predeclared:
//!
//! - `assert_eq(got, want)`: fails with `assert_eq: got <repr>, want <repr>` unless `got == want`;
//! - `coerced(attr, value)`: Buck2's text of `value` coerced to the attribute's type (coerce.zig, `coerce`), or the refusal's text as
//!   the error;
//! - `canonical(attr, value)`: the same, its canonical text;
//! - `each_refused(attr, value)`: what `target` gives, or its refusal's text, after coercing once for each allocation in the
//!   coercion's arena with that allocation refused;
//! - `target(attr, value)`: Buck2's text of a target's value for the attribute `x` (`coerceAttribute`), or the refusal's text as the
//!   error.
//!
//! Each program is run again once for each allocation it makes, with that allocation refused (`sweep`, the interpreter's budget
//! `fail_after`): each such run must stop with `error: out of memory`, or end as the program did, and free what it allocated. So every
//! allocation of this module is shown to stop the evaluation cleanly.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const syntax = @import("starlark_syntax");
const attrs = @import("attrs.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
pub const Error = eval.interp.Error;
const t = std.testing;

const b_assert_eq: eval.value.Builtin = .{ .name = "assert_eq", .call = assertEq };
const b_canonical: eval.value.Builtin = .{ .name = "canonical", .call = canonicalFn };
const b_coerced: eval.value.Builtin = .{ .name = "coerced", .call = coercedFn };
const b_each_refused: eval.value.Builtin = .{ .name = "each_refused", .call = eachRefused };
const b_target: eval.value.Builtin = .{ .name = "target", .call = targetFn };

/// The names the kit predeclares besides the universe, sorted.
const extra: eval.resolve.Predeclared = .{
    .names = &.{ "assert_eq", "attrs", "canonical", "coerced", "each_refused", "target" },
    .values = &.{
        .{ .builtin = &b_assert_eq },
        attrs.namespace.predeclared.values[0],
        .{ .builtin = &b_canonical },
        .{ .builtin = &b_coerced },
        .{ .builtin = &b_each_refused },
        .{ .builtin = &b_target },
    },
};

fn assertEq(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "assert_eq", 2, 2);
    if (try eval.value.equals(ev, args.positional[0], args.positional[1])) return .none;
    return ev.fail("assert_eq: got {}, want {}", &.{ .{ .v = args.positional[0] }, .{ .v = args.positional[1] } });
}

/// `each_refused(attr, value)`: a target's value for the attribute `x` (`coerceAttribute`) coerced again once for each allocation the
/// coercion makes in its own arena, with that allocation refused: each such coercion must stop with out of memory, which the call that
/// coerced reports as the interpreter's (`attrs.raise`). Gives Buck2's text of the value, or the text of its refusal.
fn eachRefused(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "each_refused", 2, 2);
    const attr = attrs.Attr.fromValue(args.positional[0]) orelse return ev.fail("each_refused: not an attribute", &.{});
    var k: usize = 0;
    while (true) : (k += 1) {
        betweenRuns();
        var failing = std.testing.FailingAllocator.init(ev.arena, .{ .fail_index = k });
        var ctx: attrs.coerce.Ctx = .{ .ev = ev, .arena = failing.allocator() };
        const got = attrs.coerce.coerceAttribute(&ctx, attr, "x", args.positional[1]);
        if (failing.has_induced_failure) {
            if (got) |_| return ev.fail("each_refused: allocation {} refused, the coercion ended", &.{.{ .u = k }}) else |e| {
                if (e != error.OutOfMemory) return ev.fail("each_refused: allocation {} refused, got {}", &.{ .{ .u = k }, .{ .s = @errorName(e) } });
            }
            if (attrs.raise(&ctx, error.OutOfMemory) != error.OutOfMemory) return ev.fail("each_refused: not raised as out of memory", &.{});
            continue;
        }
        ctx.arena = ev.arena;
        const v = got catch |e| {
            if (e != error.Coerce) return attrs.raise(&ctx, e);
            return .{ .string = try ctx.text() };
        };
        var out: Writer.Allocating = .init(ev.arena);
        v.writeDisplay(&out.writer) catch return ev.oom();
        return .{ .string = out.written() };
    }
}

const How = enum { display, canonical, target };

fn coercedFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return coerceWith(ev, args, .display);
}

fn canonicalFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return coerceWith(ev, args, .canonical);
}

fn targetFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return coerceWith(ev, args, .target);
}

fn coerceWith(ev: *Eval, args: Args, how: How) Error!Value {
    try args.count(ev, "coerced", 2, 2);
    const attr = attrs.Attr.fromValue(args.positional[0]) orelse return ev.fail("coerced: not an attribute", &.{});
    var ctx: attrs.coerce.Ctx = .{ .ev = ev, .arena = ev.arena };
    const got = switch (how) {
        .target => attrs.coerce.coerceAttribute(&ctx, attr, "x", args.positional[1]),
        else => attrs.coerce.coerce(&ctx, attr.ty, args.positional[1]),
    } catch |e| return attrs.raise(&ctx, e);
    var out: Writer.Allocating = .init(ev.arena);
    (if (how == .canonical) got.writeCanonical(&out.writer) else got.writeDisplay(&out.writer)) catch return ev.oom();
    return .{ .string = out.written() };
}

/// How one evaluation ended: its error (null when it evaluated), the failure's message, and whether an allocation was refused.
pub const Ran = struct {
    err: ?Error,
    message: []const u8,
    rendered: []const u8,
    /// What `print` printed.
    out: []const u8,
    induced: bool,
};

/// Evaluates `src` (the file `main.bzl`) once, with `fail_after` allocations made before one is refused (null: none is).
pub fn runOnce(a: Allocator, src: []const u8, fail_after: ?usize) !Ran {
    const p = try eval.builtins.merge(a, eval.builtins.universe, extra);
    var out: Writer.Allocating = .init(a);
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .kinds = .all(.{ .dialect = syntax.dialect.Dialect.bzl, .predeclared = p }), .out = &out.writer });
    defer session.deinit();
    session.budget.fail_after = fail_after;
    var rendered: Writer.Allocating = .init(a);
    var err: ?Error = null;
    var message: []const u8 = "";
    if (session.run(.{ .path = "main.bzl", .text = src })) |_| {} else |e| {
        err = e;
        try session.render(&rendered.writer, e);
        if (e == error.Starlark) message = try a.dupe(u8, session.failure().message);
    }
    betweenRuns();
    return .{ .err = err, .message = message, .rendered = rendered.written(), .out = out.written(), .induced = session.budget.exhausted };
}

/// The coverage runner's step between evaluations, and between the coercions of `each_refused` (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`); nothing under zig's
/// own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// Evaluates `src`, then again with its first allocation refused, its second, and on until a run makes all of them: each such run stops
/// with out of memory, or ends as the first did.
pub fn run(a: Allocator, src: []const u8) !Ran {
    const full = try runOnce(a, src, null);
    var k: usize = 0;
    while (true) : (k += 1) {
        const r = try runOnce(a, src, k);
        if (r.induced and r.err != null and r.err.? == error.OutOfMemory) {
            try t.expectEqualStrings("error: out of memory\n", r.rendered);
            continue;
        }
        try t.expectEqual(full.err, r.err);
        try t.expectEqualStrings(full.rendered, r.rendered);
        try t.expectEqualStrings(full.out, r.out);
        if (!r.induced) break;
    }
    return full;
}

/// `src` evaluates with no error.
pub fn expectRuns(src: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try run(arena.allocator(), src);
    if (r.err != null) {
        std.debug.print("the program failed:\n{s}", .{r.rendered});
        return error.TestUnexpectedResult;
    }
}

/// `src` fails with the Starlark error `message`, exactly.
pub fn expectError(src: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try run(arena.allocator(), src);
    if (r.err == null or r.err.? != error.Starlark) {
        std.debug.print("want the error {s}, the program ended with {?}:\n{s}", .{ message, r.err, r.rendered });
        return error.TestUnexpectedResult;
    }
    try t.expectEqualStrings(message, r.message);
}
