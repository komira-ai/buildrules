//! The kit of the evaluator's tests: a program evaluated in a session (module.zig) over the testing allocator, in the bzl dialect, with
//! the universe and two assertions predeclared:
//!
//! - `assert_eq(got, want)`: fails with `assert_eq: got <repr>, want <repr>` unless `got == want`;
//! - `assert_fails(f, message)`: calls `f()` and fails unless it fails with exactly `message`.
//!
//! Every program a test runs is also run once for each allocation it makes, with that allocation refused as the machine refuses one
//! (`sweep`, with the budget's `fail_after`): each such run must stop with `error: out of memory`, or end as the program did when the
//! refusal was recovered from, and free everything it allocated; so every allocation of the evaluator, wherever it is, is shown to stop
//! the evaluation cleanly. The runs end with the first that makes all its allocations.

const std = @import("std");
const Allocator = std.mem.Allocator;
pub const eval = @import("starlark_eval");
const syntax = @import("starlark_syntax");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const t = std.testing;

pub const Dialect = syntax.dialect.Dialect;

pub const Options = struct {
    dialect: Dialect = Dialect.bzl,
    limits: eval.interp.Limits = .{},
    /// The files the loader has: each its place (as `loader.Path` writes it, `cell//path`) and its text. None: the session has no loader.
    modules: ?[]const [2][]const u8 = null,
    /// Places the loader names otherwise: each a place a module string resolves to and the place the loader gives for it (`File.at`).
    places: []const [2][]const u8 = &.{},
    /// The kind of each type of file; null: `dialect` and the kit's predeclared names for every type.
    kinds: ?eval.loader.Kinds = null,
    /// The type of `main.star`.
    file_type: eval.loader.FileType = .bzl,
    /// The allocator under the session (the testing allocator when null).
    backing: ?Allocator = null,
    /// Whether to run the sweep too.
    sweep: bool = true,
    /// The allocations to make before one is refused (heap.zig, `Budget.fail_after`); null: none is.
    fail_after: ?usize = null,
    /// More predeclared names (sorted, none of the universe's or the assertions').
    extra: eval.resolve.Predeclared = .{ .names = &.{}, .values = &.{} },
};

/// How one evaluation ended: its error (null when it evaluated), the error as `render` writes it, the failure's message, what `print`
/// printed, the places the loader was asked for (in order), the `load` edges the session recorded (`Session.loads`, each the place of the
/// loading module and of the loaded one), the steps it took and the budget it ended with.
pub const Ran = struct {
    err: ?Error,
    read: []const []const u8,
    rendered: []const u8,
    message: []const u8,
    out: []const u8,
    loads: []const [2][]const u8,
    steps: u64,
    refused: ?usize,
    /// Whether the countdown of `fail_after` ran out: an allocation was refused.
    induced: bool,
};

const b_assert_eq: eval.value.Builtin = .{ .name = "assert_eq", .call = assertEq };
const b_assert_fails: eval.value.Builtin = .{ .name = "assert_fails", .call = assertFails };

/// The universe, the two assertions and `more`.
pub fn predeclared(a: Allocator, more: eval.resolve.Predeclared) Allocator.Error!eval.resolve.Predeclared {
    const asserts: eval.resolve.Predeclared = .{
        .names = &.{ "assert_eq", "assert_fails" },
        .values = &.{ .{ .builtin = &b_assert_eq }, .{ .builtin = &b_assert_fails } },
    };
    return eval.builtins.merge(a, try eval.builtins.merge(a, eval.builtins.universe, asserts), more);
}

fn assertEq(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "assert_eq", 2, 2);
    if (try eval.value.equals(ev, args.positional[0], args.positional[1])) return .none;
    return ev.fail("assert_eq: got {}, want {}", &.{ .{ .v = args.positional[0] }, .{ .v = args.positional[1] } });
}

fn assertFails(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "assert_fails", 2, 2);
    const want = args.positional[1].string;
    _ = eval.call.callValue(ev, args.positional[0], .{ .positional = &.{} }) catch |e| {
        if (e != error.Starlark) return e;
        const got = ev.failure.message;
        if (std.mem.eql(u8, got, want)) return .none;
        return ev.fail("assert_fails: got the error {}, want {}", &.{ .{ .v = .{ .string = got } }, .{ .v = .{ .string = want } } });
    };
    return ev.fail("assert_fails: no error, want {}", &.{.{ .v = .{ .string = want } }});
}

/// The same kind, `d` and `p`, for every type of file.
pub fn kindsOf(d: Dialect, p: eval.resolve.Predeclared) eval.loader.Kinds {
    return .all(.{ .dialect = d, .predeclared = p });
}

/// The bzl dialect and `p` for every type of file.
pub fn bzlKinds(p: eval.resolve.Predeclared) eval.loader.Kinds {
    return kindsOf(Dialect.bzl, p);
}

/// The fake loader: a table of files, and the record of every place it was asked for.
const Modules = struct {
    list: []const [2][]const u8,
    places: []const [2][]const u8,
    arena: Allocator,
    read: std.ArrayList([]const u8) = .empty,

    fn readFile(ctx: *anyopaque, arena: Allocator, path: eval.loader.Path) Allocator.Error!?eval.loader.File {
        const self: *Modules = @ptrCast(@alignCast(ctx));
        var key: []const u8 = try std.fmt.allocPrint(arena, "{f}", .{path});
        try self.read.append(self.arena, try self.arena.dupe(u8, key));
        var at: ?eval.loader.Path = null;
        for (self.places) |p| {
            if (!std.mem.eql(u8, p[0], key)) continue;
            const slashes = std.mem.indexOf(u8, p[1], "//").?;
            at = .{ .cell = p[1][0..slashes], .path = p[1][slashes + 2 ..] };
            key = p[1];
        }
        for (self.list) |m| if (std.mem.eql(u8, m[0], key)) return .{ .text = m[1], .at = at };
        return null;
    }
};

/// Evaluates `src` (the file `main.star`) once. What it returns lives in `a`.
pub fn runOnce(a: Allocator, src: []const u8, o: Options) !Ran {
    const p = try predeclared(a, o.extra);
    var modules: Modules = .{ .list = o.modules orelse &.{}, .places = o.places, .arena = a };
    var out: std.Io.Writer.Allocating = .init(a);
    var session: eval.module.Session = undefined;
    session.init(o.backing orelse t.allocator, .{
        .kinds = o.kinds orelse kindsOf(o.dialect, p),
        .limits = o.limits,
        .loader = if (o.modules != null) .{ .ctx = &modules, .read = Modules.readFile } else null,
        .out = &out.writer,
    });
    defer session.deinit();
    session.budget.fail_after = o.fail_after;
    var rendered: std.Io.Writer.Allocating = .init(a);
    var err: ?Error = null;
    var message: []const u8 = "";
    if (session.run(.{ .path = "main.star", .text = src, .file_type = o.file_type })) |_| {} else |e| {
        err = e;
        try session.render(&rendered.writer, e);
        if (e == error.Starlark) message = try a.dupe(u8, session.failure().message);
    }
    const loads = try a.alloc([2][]const u8, session.loads.items.len);
    for (loads, session.loads.items) |*edge, l| edge.* = .{ try a.dupe(u8, l.from), try a.dupe(u8, l.to) };
    betweenRuns();
    return .{ .err = err, .read = modules.read.items, .rendered = rendered.written(), .message = message, .out = out.written(), .loads = loads, .steps = session.ev.steps, .refused = session.budget.refused, .induced = session.budget.exhausted };
}

/// Evaluates `src`, and (unless `o.sweep` is false) sweeps it, refusing each of its allocations in turn; returns the run with none refused.
pub fn run(a: Allocator, src: []const u8, o: Options) !Ran {
    const full = try runOnce(a, src, o);
    if (o.sweep) try sweep(a, src, o, full);
    return full;
}

/// The coverage runner's step between tests (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`), after each evaluation: a
/// block that runs once in each of the hundreds of runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// Runs `src` with its first allocation refused, then its second, and on until a run makes all of them. A run stops with out of memory,
/// or ends as `full` did. Under the coverage runner given `--sweep-share` (rules/coverage/tools/zig_cov_runner.zig, `sweepShare`), only its
/// share of the runs (`sweepShare`).
pub fn sweep(a: Allocator, src: []const u8, o: Options, full: Ran) !void {
    _ = try sweepShare(a, src, o, full, runnerShare());
}

/// The share of a sweep's runs this program makes: the coverage runner's, asked through `@import("root")` behind `@hasDecl`; every run under
/// zig's own runner, which has no such function.
fn runnerShare() Share {
    const root = @import("root");
    if (@hasDecl(root, "sweepShare")) {
        const s = root.sweepShare();
        return .{ .first = s.k - 1, .stride = s.n };
    }
    return .{};
}

/// The runs of a sweep one program makes: those at `first`, `first + stride`, `first + 2 * stride` ... (the k-th of n shares is `first` k - 1 and
/// `stride` n). `stride` is 1 or more.
pub const Share = struct { first: usize = 0, stride: usize = 1 };

/// `sweep`, making the runs of `share` alone, and how many it made. A run with fewer allocations refused than the program makes is stopped
/// (or recovers and ends as `full` did); the first run of the share that is refused none ends it. The runs are the same whatever the share,
/// since a run is the program's own up to its refusal, so the shares 1/n ... n/n together make every run of the whole sweep once, and each
/// makes one run past it (the run that ends it, which refuses nothing and is the program's own run again).
pub fn sweepShare(a: Allocator, src: []const u8, o: Options, full: Ran, share: Share) !usize {
    std.debug.assert(share.stride != 0);
    var k: usize = share.first;
    var runs: usize = 0;
    while (true) : (k += share.stride) {
        var failing = o;
        failing.fail_after = k;
        const r = try runOnce(a, src, failing);
        runs += 1;
        if (r.induced and is(r.err, error.OutOfMemory)) {
            try t.expectEqualStrings("error: out of memory\n", r.rendered);
            continue;
        }
        // Not stopped: no allocation was refused, or the one refused was recovered from (the standard library's hash map, which fails to
        // grow for a key that is already there, updates the key in the room it has). Either way the run ends as the program does.
        try t.expectEqual(full.err, r.err);
        try t.expectEqualStrings(full.rendered, r.rendered);
        try t.expectEqualStrings(full.out, r.out);
        if (!r.induced) return runs;
    }
}

/// `src` evaluates with no error.
pub fn expectRuns(src: []const u8) !void {
    return expectRunsWith(src, .{});
}

pub fn expectRunsWith(src: []const u8, o: Options) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try run(arena.allocator(), src, o);
    if (r.err != null) {
        std.debug.print("the program failed:\n{s}", .{r.rendered});
        return error.TestUnexpectedResult;
    }
}

/// `src` fails with the error `message` (a Starlark error, its message exactly).
pub fn expectError(src: []const u8, message: []const u8) !void {
    return expectErrorWith(src, message, .{});
}

pub fn expectErrorWith(src: []const u8, message: []const u8, o: Options) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try run(arena.allocator(), src, o);
    if (!is(r.err, error.Starlark)) {
        std.debug.print("want the error {s}, the program ended with {?}:\n{s}", .{ message, r.err, r.rendered });
        return error.TestUnexpectedResult;
    }
    try t.expectEqualStrings(message, r.message);
}

/// `src` fails, rendered exactly as `rendered`.
pub fn expectRendered(src: []const u8, rendered: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try run(arena.allocator(), src, .{});
    try t.expectEqualStrings(rendered, r.rendered);
}

/// Whether an evaluation ended with the error `want`.
pub fn is(got: ?Error, want: Error) bool {
    const e = got orelse return false;
    return e == want;
}
