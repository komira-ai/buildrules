//! What the tests of the module share: a program evaluated in a session of the interpreter, as the file `root//foo/defs.bzl` in the bzl
//! dialect, with the universe, the `attrs` namespace (engine/attrs, its environment reading a `select()` in a default with this module's
//! `selector`), this module's globals (functions.zig), and these predeclared:
//!
//! - `assert_eq(got, want)`: fails with `assert_eq: got <repr>, want <repr>` unless `got == want`;
//! - `coerced(attr, value)`: Buck2's text of `value` coerced to the attribute's type (`attrs.coerce.coerce`, a select read by this module)
//!   in the build file of the package `root//foo`, or the refusal's text as the error;
//! - `target(attr, value)`: Buck2's text of a target's value for the attribute `x` (`attrs.coerce.coerceAttribute`) in that package;
//! - `fixed(attr, value)`: `target` for an attribute that is not configurable (`Ctx.configurable` false);
//! - `canonical(attr, value)`: the canonical text of a target's value;
//! - `node_json(attr, value)`: Buck2's JSON of a target's value (json.zig), or `Cannot serialize dict attr with non-string key type`;
//! - `bare(attr, value)`: `coerced` with no labels (`Ctx.labels` null), so a condition cannot be read;
//! - `__internal__.select_equal(a, b)`: whether the two values have the same `repr` (Buck2's test-only `select_equal`);
//! - `LintPlugin`: a plugin kind, for `attrs.plugin_dep`.
//!
//! The fixture: RULES.toml declares the cells `root` (`.`) and `other` (`other`); the build file is `RULES`. The tree holds `foo/RULES`,
//! `foo/a.c`, `foo/dir/x.c` and `cfg/RULES`. A program can `load("//lib:lib.bzl", ...)`, whose text the test gives.
//!
//! Each program is run again once for each allocation it makes, with that allocation refused (`run`, the interpreter's budget
//! `fail_after`): each such run must stop with `error: out of memory`, or end as the program did. So every allocation of this module, and
//! the coercion's (made in the evaluation's arena here), is shown to stop the evaluation cleanly.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const syntax = @import("starlark_syntax");
const rules_toml = @import("rules_toml");
const labels = @import("labels");
const tree = @import("tree");
const attrs = @import("attrs");
const select = @import("select.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
pub const Error = eval.interp.Error;
const t = std.testing;

const rules_src =
    \\[cells]
    \\root = "."
    \\other = "other"
    \\
;

/// The files of the fixture's tree, each with its bytes.
const files = [_][2][]const u8{
    .{ "foo/RULES", "" },
    .{ "foo/a.c", "a" },
    .{ "foo/dir/x.c", "x" },
    .{ "cfg/RULES", "" },
};

/// The fixture of one evaluation: the resolver, the tree, the package `root//foo`, and the environment.
const Fixture = struct {
    resolver: labels.Resolver,
    mem: tree.MemTree,
    package: attrs.Package,
    env: attrs.Env,

    fn init(a: Allocator) !*Fixture {
        const f = try a.create(Fixture);
        const rules = try a.create(rules_toml.Rules);
        var refusal: rules_toml.Refusal = .{};
        rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        f.resolver = try labels.Resolver.init(a, rules, &lf);
        f.mem = try tree.MemTree.init(a);
        for (files) |file| try f.mem.addFile(file[0], file[1]);
        f.package = .{ .path = "foo", .tree = f.mem.tree(), .tree_dir = "foo", .repo_dir = "foo", .build_file = "RULES" };
        f.env = .{ .resolver = &f.resolver, .provider = noProvider, .plugin_kind = pluginKindOf, .selector = &select.selector };
        return f;
    }

    fn labelsIn(f: *Fixture) attrs.Labels {
        return .{ .resolver = &f.resolver, .cell = "root", .package = &f.package };
    }
};

const plugin_kind: eval.value.HostKind = .{ .name = "PluginKind", .repr = writePluginKind };
const fixture_kind: eval.value.HostKind = .{ .name = "kit", .repr = writeKit };
const lint_plugin: attrs.types.PluginKind = .{ .name = "LintPlugin", .file = "root//lint/defs.bzl" };

fn writePluginKind(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const p: *const attrs.types.PluginKind = @ptrCast(@alignCast(ptr));
    return w.writeAll(p.name);
}

fn writeKit(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("kit");
}

fn noProvider(_: Value) ?attrs.types.ProviderId {
    return null;
}

fn pluginKindOf(_: *eval.interp.Eval, v: Value) eval.interp.Error!?attrs.types.PluginKind {
    if (v != .host or v.host.kind != &plugin_kind) return null;
    const p: *const attrs.types.PluginKind = @ptrCast(@alignCast(v.host.ptr));
    return p.*;
}

const b_assert_eq: eval.value.Builtin = .{ .name = "assert_eq", .call = assertEq };
const b_bare: eval.value.Builtin = .{ .name = "bare", .call = bareFn };
const b_canonical: eval.value.Builtin = .{ .name = "canonical", .call = canonicalFn };
const b_coerced: eval.value.Builtin = .{ .name = "coerced", .call = coercedFn };
const b_fixed: eval.value.Builtin = .{ .name = "fixed", .call = fixedFn };
const b_node_json: eval.value.Builtin = .{ .name = "node_json", .call = jsonFn };
const b_select_equal: eval.value.Builtin = .{ .name = "select_equal", .call = selectEqual };
const b_target: eval.value.Builtin = .{ .name = "target", .call = targetFn };

/// The names the kit predeclares besides the universe, sorted, for the fixture `f`: the builtins that read it are bound to it.
fn extra(a: Allocator, f: *Fixture) !eval.resolve.Predeclared {
    const ns = try attrs.namespace.predeclared(a, &f.env);
    const receiver: Value = .{ .host = .{ .kind = &fixture_kind, .ptr = f } };
    const bound = struct {
        fn of(al: Allocator, r: Value, b: *const eval.value.Builtin) !Value {
            const x = try al.create(eval.value.Bound);
            x.* = .{ .receiver = r, .method = b };
            return .{ .bound = x };
        }
    }.of;
    const internal = try a.create(eval.value.Struct);
    internal.* = .{ .names = &.{"select_equal"}, .values = try a.dupe(Value, &.{.{ .builtin = &b_select_equal }}), .kind = .namespace };
    const names: []const []const u8 = &.{ "LintPlugin", "__internal__", "assert_eq", "attrs", "bare", "canonical", "coerced", "fixed", "node_json", "target" };
    const values = try a.dupe(Value, &[_]Value{
        .{ .host = .{ .kind = &plugin_kind, .ptr = &lint_plugin } },
        .{ .structure = internal },
        .{ .builtin = &b_assert_eq },
        ns.values[0],
        .{ .builtin = &b_bare },
        try bound(a, receiver, &b_canonical),
        try bound(a, receiver, &b_coerced),
        try bound(a, receiver, &b_fixed),
        try bound(a, receiver, &b_node_json),
        try bound(a, receiver, &b_target),
    });
    const kit: eval.resolve.Predeclared = .{ .names = names, .values = values };
    return eval.builtins.merge(a, kit, try select.predeclared(a));
}

fn fixtureOf(self: ?Value) *Fixture {
    return @ptrCast(@alignCast(@constCast(self.?.host.ptr)));
}

fn assertEq(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "assert_eq", 2, 2);
    if (try eval.value.equals(ev, args.positional[0], args.positional[1])) return .none;
    return ev.fail("assert_eq: got {}, want {}", &.{ .{ .v = args.positional[0] }, .{ .v = args.positional[1] } });
}

fn selectEqual(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "select_equal", 2, 2);
    const a = try eval.value.toRepr(ev, args.positional[0]);
    const b = try eval.value.toRepr(ev, args.positional[1]);
    return .{ .bool = std.mem.eql(u8, a, b) };
}

const How = enum { coerced, target, fixed, bare };

/// The value of `args` (an attribute and a value) coerced in the package of `f`, as `how` says.
fn coerceIn(ev: *Eval, f: *Fixture, name: []const u8, args: Args, how: How) Error!attrs.NodeValue {
    try args.count(ev, name, 2, 2);
    const attr = attrs.Attr.fromValue(args.positional[0]) orelse return ev.fail("kit: not an attribute", &.{});
    var where = f.labelsIn();
    var ctx: attrs.coerce.Ctx = .{
        .ev = ev,
        .arena = ev.arena,
        .labels = if (how == .bare) null else &where,
        .selector = &select.selector,
        .configurable = how != .fixed,
    };
    return switch (how) {
        .coerced, .bare => attrs.coerce.coerce(&ctx, attr.ty, args.positional[1]),
        .target, .fixed => attrs.coerce.coerceAttribute(&ctx, attr, "x", args.positional[1]),
    } catch |e| return attrs.raise(&ctx, e);
}

fn text(ev: *Eval, v: attrs.NodeValue, canonical: bool) Error!Value {
    var out: Writer.Allocating = .init(ev.arena);
    (if (canonical) v.writeCanonical(&out.writer) else v.writeDisplay(&out.writer)) catch return ev.oom();
    return .{ .string = out.written() };
}

fn coercedFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return text(ev, try coerceIn(ev, fixtureOf(self), "coerced", args, .coerced), false);
}

fn targetFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return text(ev, try coerceIn(ev, fixtureOf(self), "target", args, .target), false);
}

fn fixedFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return text(ev, try coerceIn(ev, fixtureOf(self), "fixed", args, .fixed), false);
}

fn canonicalFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return text(ev, try coerceIn(ev, fixtureOf(self), "canonical", args, .target), true);
}

fn bareFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    // `bare` reads no label: its fixture is never read.
    var none: Fixture = undefined;
    return text(ev, try coerceIn(ev, &none, "bare", args, .bare), false);
}

fn jsonFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const v = try coerceIn(ev, fixtureOf(self), "node_json", args, .target);
    var out: Writer.Allocating = .init(ev.arena);
    select.json.write(ev.arena, &out.writer, v) catch |e| return switch (e) {
        error.NonStringKey => ev.fail("{}", &.{.{ .s = select.json.non_string_key }}),
        error.OutOfMemory, error.WriteFailed => ev.oom(),
    };
    return .{ .string = out.written() };
}

/// The fake loader: the one file `root//lib/lib.bzl`, with the text the test gives.
const Lib = struct {
    text: ?[]const u8,

    fn read(ctx: *anyopaque, _: Allocator, path: eval.loader.Path) Allocator.Error!?eval.loader.File {
        const self: *Lib = @ptrCast(@alignCast(ctx));
        if (!std.mem.eql(u8, path.cell, "root") or !std.mem.eql(u8, path.path, "lib/lib.bzl")) return null;
        return .{ .text = self.text orelse return null };
    }
};

/// How one evaluation ended: its error (null when it evaluated), the failure's message, the error as rendered, and whether an allocation
/// was refused.
pub const Ran = struct {
    err: ?Error,
    message: []const u8,
    rendered: []const u8,
    out: []const u8,
    induced: bool,
};

/// Evaluates `src` once, `lib` the text of `root//lib/lib.bzl` (null: there is no such file), with `fail_after` allocations made before
/// one is refused (null: none is).
pub fn runOnce(a: Allocator, src: []const u8, lib: ?[]const u8, fail_after: ?usize) !Ran {
    const f = try Fixture.init(a);
    const p = try eval.builtins.merge(a, eval.builtins.universe, try extra(a, f));
    var loader: Lib = .{ .text = lib };
    var out: Writer.Allocating = .init(a);
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{
        .kinds = .all(.{ .dialect = syntax.dialect.Dialect.bzl, .predeclared = p }),
        .loader = .{ .ctx = &loader, .read = Lib.read },
        .out = &out.writer,
    });
    defer session.deinit();
    session.budget.fail_after = fail_after;
    var rendered: Writer.Allocating = .init(a);
    var err: ?Error = null;
    var message: []const u8 = "";
    if (session.run(.{ .path = "main.bzl", .text = src, .at = .{ .cell = "root", .path = "foo/defs.bzl" } })) |_| {} else |e| {
        err = e;
        try session.render(&rendered.writer, e);
        if (e == error.Starlark) message = try a.dupe(u8, session.failure().message);
    }
    betweenRuns();
    return .{ .err = err, .message = message, .rendered = rendered.written(), .out = out.written(), .induced = session.budget.exhausted };
}

/// The coverage runner's step between evaluations (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`); nothing under zig's own
/// test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// Evaluates `src`, then again with its first allocation refused, its second, and on until a run makes all of them: each such run stops
/// with out of memory, or ends as the first did.
pub fn run(a: Allocator, src: []const u8, lib: ?[]const u8) !Ran {
    const full = try runOnce(a, src, lib, null);
    var k: usize = 0;
    while (true) : (k += 1) {
        const r = try runOnce(a, src, lib, k);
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
    return expectRunsWith(src, null);
}

/// `src` evaluates with no error, `lib` the text of `root//lib/lib.bzl`.
pub fn expectRunsWith(src: []const u8, lib: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try run(arena.allocator(), src, lib);
    if (r.err != null) {
        std.debug.print("the program failed:\n{s}", .{r.rendered});
        return error.TestUnexpectedResult;
    }
}

/// `src` fails with the Starlark error `message`, exactly.
pub fn expectError(src: []const u8, message: []const u8) !void {
    return expectErrorWith(src, null, message);
}

/// `src` fails with the Starlark error `message`, exactly, `lib` the text of `root//lib/lib.bzl`.
pub fn expectErrorWith(src: []const u8, lib: ?[]const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try run(arena.allocator(), src, lib);
    if (r.err == null or r.err.? != error.Starlark) {
        std.debug.print("want the error {s}, the program ended with {?}:\n{s}", .{ message, r.err, r.rendered });
        return error.TestUnexpectedResult;
    }
    try t.expectEqualStrings(message, r.message);
}

/// `src` evaluates once, with no allocation refused: for a program too long to run again for each allocation it makes (a sum nesting
/// 1000 sums), whose code the shorter programs sweep. Fails with the Starlark error `message`, exactly, when it is not null; else runs
/// with no error.
pub fn expectOnce(src: []const u8, message: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try runOnce(arena.allocator(), src, null, null);
    if (message) |m| {
        if (r.err == null or r.err.? != error.Starlark) {
            std.debug.print("want the error {s}, the program ended with {?}:\n{s}", .{ m, r.err, r.rendered });
            return error.TestUnexpectedResult;
        }
        return t.expectEqualStrings(m, r.message);
    }
    if (r.err != null) {
        std.debug.print("the program failed:\n{s}", .{r.rendered});
        return error.TestUnexpectedResult;
    }
}
