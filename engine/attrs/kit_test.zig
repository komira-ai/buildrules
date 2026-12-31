//! What the tests of the module share: a program evaluated in a session of the interpreter, as the file `root//defs.bzl` in the bzl
//! dialect, with the universe, the `attrs` namespace (namespace.zig) for the fixture below, and these predeclared:
//!
//! - `assert_eq(got, want)`: fails with `assert_eq: got <repr>, want <repr>` unless `got == want`;
//! - `coerced(attr, value)`: Buck2's text of `value` coerced to the attribute's type (coerce.zig, `coerce`) in the build file of the
//!   package `root//foo`, or the refusal's text as the error;
//! - `canonical(attr, value)`: the same, its canonical text;
//! - `bare(attr, value)`: `coerced` with no labels (`Ctx.labels` null);
//! - `partial(attr, value)`: `canonical`, in a package whose missing sources are kept (`Package.missing_sources`);
//! - `each_refused(attr, value)`: what `target` gives, or its refusal's text, after coercing once for each allocation in the
//!   coercion's arena with that allocation refused, the package's record of the tree's answers emptied before each; with a third
//!   argument, in a package whose missing sources are kept, as `partial` has it;
//! - `target(attr, value)`: Buck2's text of a target's value for the attribute `x` (`coerceAttribute`) in the package `root//foo`, or
//!   the refusal's text as the error;
//! - `same(attr, value, attr2, value2)`: whether the two coerced values are equal, failing when equal values hash apart;
//! - `literals(attr, value)`: the target literals of the coerced query (or of the first query macro of the coerced arg), each a tuple
//!   `(start, end, label)`: its byte range in the query and the text of its label;
//! - `exec_group()` and `DefaultExecGroup` (exec_group.zig); `compat(attr)`: the name of the group an `attrs.exec_compatible_with`
//!   attribute constrains (`DefaultExecGroup` for the default), None for another attribute; `group(attr)`: the name of the named
//!   execution group in the type of an `attrs.exec_dep`, `attrs.toolchain_dep` or `attrs.arg` attribute, None for none; `marks(attr)`: the
//!   attribute's `Attr.marks`;
//! - `tool(attr, value)`: the text of the first macro of the coerced `value` that names a tool in an `attrs.arg` with no `exec_group`
//!   (exec_group.zig, `firstUngroupedTool`), None for none;
//! - `plugins(attr)`: the plugin kinds an `attrs.dep` attribute records, `(pulls_plugins, pulls_and_pushes_plugins)`, each a list of
//!   `(file, name)`; `pulled(attr, kind)`: whether it pulls the plugins of `kind` (None, False: pulled only, True: pulled and pushed);
//! - `records()`: each call the package's tree recorded, `<op> <path>` and ` failed <class>` when it failed;
//! - `TO`, `SPLIT` (a split transition) and `unassigned`, transition objects (transition.zig; `to_transition` and its kin);
//! - `RunInfo`, `DefaultInfo` (built-in providers), `FooInfo` (a provider of `root//foo/defs.bzl`), and `LintPlugin` (a plugin kind of
//!   `root//lint/defs.bzl`) and `RustProcMacro` (a plugin kind of `root//foo/defs.bzl`); `ALL`, the host's `plugins.All`; `Unbound`, a
//!   plugin kind the host refuses as not yet assigned to a global;
//! - `boom`: a value the kit's own selector refuses with the interpreter's error `boom`, at any type;
//! - `fake`: a value the kit's own selector reads (`Ctx.selector`, and the environment's for a default), in place of engine/select's
//!   `select()`: it is coerced, at any type, to the default the coercion was given, or to the string `"no default"`.
//!
//! The fixture: RULES.toml declares the cells `root` (`.`), `other` (`other`) and `nested` (`foo/nested`), the alias `o` of `other`, and
//! ignores `foo/ignored` and `**/*.tmp`; the build file is `RULES`. The tree holds `foo/RULES`, `foo/a.c`, `foo/b.c`, `foo/dir/x.c`,
//! `foo/dir/y/z.c`, `foo/dir/skip.tmp`, `foo/sub/RULES`, `foo/sub/s.c`, `foo/wide/w.c`, `foo/wide/inner/RULES`, `foo/wide/inner/i.c`,
//! `foo/ignored/i.c`, `foo/nested/n.c`, `foo/empty/` and the symlink `foo/link` to `a.c`, read through a `Recording`.
//!
//! Each program is run again once for each allocation it makes, with that allocation refused (`sweep`, the interpreter's budget
//! `fail_after`): each such run must stop with `error: out of memory`, or end as the program did, and free what it allocated. So every
//! allocation of this module is shown to stop the evaluation cleanly.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const syntax = @import("starlark_syntax");
const rules_toml = @import("rules_toml");
const labels = @import("labels");
const tree = @import("tree");
const attrs = @import("attrs.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
pub const Error = eval.interp.Error;
const t = std.testing;

pub const rules_src =
    \\ignore = ["foo/ignored", "**/*.tmp"]
    \\
    \\[cells]
    \\root = "."
    \\other = "other"
    \\nested = "foo/nested"
    \\
    \\[cell_aliases]
    \\o = "other"
    \\
;

/// The files of the fixture's tree, each with its bytes.
const files = [_][2][]const u8{
    .{ "foo/RULES", "" },
    .{ "foo/a.c", "a" },
    .{ "foo/b.c", "b" },
    .{ "foo/dir/x.c", "x" },
    .{ "foo/dir/y/z.c", "z" },
    .{ "foo/dir/skip.tmp", "t" },
    .{ "foo/sub/RULES", "" },
    .{ "foo/sub/s.c", "s" },
    .{ "foo/wide/w.c", "w" },
    .{ "foo/wide/inner/RULES", "" },
    .{ "foo/wide/inner/i.c", "i" },
    .{ "foo/ignored/i.c", "i" },
    .{ "foo/nested/n.c", "n" },
};

/// The fixture of one evaluation: the resolver, the tree and its recording, the package `root//foo`, and the environment.
pub const Fixture = struct {
    resolver: labels.Resolver,
    mem: tree.MemTree,
    recording: tree.Recording,
    package: attrs.Package,
    env: attrs.Env,

    /// The fixture, allocated in `a`; its tree is the memory tree, or the tree `wrap` makes of it.
    pub fn init(a: Allocator, wrap: ?*const fn (Allocator, tree.Tree) Allocator.Error!tree.Tree) !*Fixture {
        const f = try a.create(Fixture);
        const rules = try a.create(rules_toml.Rules);
        var refusal: rules_toml.Refusal = .{};
        rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        f.resolver = try labels.Resolver.init(a, rules, &lf);
        f.mem = try tree.MemTree.init(a);
        for (files) |file| try f.mem.addFile(file[0], file[1]);
        try f.mem.addDir("foo/empty");
        try f.mem.addSymlink("foo/link", "a.c");
        const inner = if (wrap) |w| try w(a, f.mem.tree()) else f.mem.tree();
        f.recording = tree.Recording.init(a, inner);
        f.package = .{ .path = "foo", .tree = f.recording.tree(), .tree_dir = "foo", .repo_dir = "foo", .build_file = "RULES" };
        f.env = .{ .resolver = &f.resolver, .provider = providerOf, .plugin_kind = pluginKindOf, .all_plugins = isAll, .selector = &fake_selector };
        return f;
    }

    /// Where a value of the package `root//foo` is read.
    fn labelsIn(f: *Fixture) attrs.Labels {
        return .{ .resolver = &f.resolver, .cell = "root", .package = &f.package };
    }
};

const provider_kind: eval.value.HostKind = .{ .name = "provider_callable", .repr = writeProvider };
const plugin_kind: eval.value.HostKind = .{ .name = "PluginKind", .repr = writePluginKind };
const all_kind: eval.value.HostKind = .{ .name = "AllPlugins", .repr = writeAll };
const unbound_kind: eval.value.HostKind = .{ .name = "PluginKind", .repr = writeUnbound };

fn writeAll(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("<all_plugins>");
}

fn writeUnbound(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("<plugin_kind <unbound>>");
}
const fixture_kind: eval.value.HostKind = .{ .name = "kit", .repr = writeKit };
const fake_kind: eval.value.HostKind = .{ .name = "Fake", .repr = writeFake };
const boom_kind: eval.value.HostKind = .{ .name = "Boom", .repr = writeBoom };

fn writeBoom(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("boom");
}

fn writeFake(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("fake");
}

/// The kit's selector: `fake` is coerced to the default the coercion was given, or to the string `"no default"`; any other value is not
/// its.
const fake_selector: attrs.coerce.Selector = .{ .coerce = coerceFake };

fn coerceFake(ctx: *attrs.coerce.Ctx, _: *const attrs.AttrType, v: Value, default: ?attrs.NodeValue) attrs.coerce.Error!?attrs.NodeValue {
    if (v == .host and v.host.kind == &boom_kind) return ctx.ev.fail("boom", &.{});
    if (v != .host or v.host.kind != &fake_kind) return null;
    return default orelse .{ .string = "no default" };
}

const run_info: attrs.types.ProviderId = .{ .name = "RunInfo" };
const default_info: attrs.types.ProviderId = .{ .name = "DefaultInfo" };
const foo_info: attrs.types.ProviderId = .{ .name = "FooInfo", .file = "root//foo/defs.bzl" };
const lint_plugin: attrs.types.PluginKind = .{ .name = "LintPlugin", .file = "root//lint/defs.bzl" };
const rust_proc_macro: attrs.types.PluginKind = .{ .name = "RustProcMacro", .file = "root//foo/defs.bzl" };

fn writeProvider(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const p: *const attrs.types.ProviderId = @ptrCast(@alignCast(ptr));
    return w.writeAll(p.name);
}

fn writePluginKind(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const p: *const attrs.types.PluginKind = @ptrCast(@alignCast(ptr));
    return w.writeAll(p.name);
}

fn writeKit(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("kit");
}

fn providerOf(v: Value) ?attrs.types.ProviderId {
    if (v != .host or v.host.kind != &provider_kind) return null;
    const p: *const attrs.types.ProviderId = @ptrCast(@alignCast(v.host.ptr));
    return p.*;
}

fn pluginKindOf(ev: *Eval, v: Value) Error!?attrs.types.PluginKind {
    if (v == .host and v.host.kind == &unbound_kind) return ev.fail("Plugin kind has not yet been assigned to a global", &.{});
    if (v != .host or v.host.kind != &plugin_kind) return null;
    const p: *const attrs.types.PluginKind = @ptrCast(@alignCast(v.host.ptr));
    return p.*;
}

const b_assert_eq: eval.value.Builtin = .{ .name = "assert_eq", .call = assertEq };
const b_bare: eval.value.Builtin = .{ .name = "bare", .call = bareFn };
const b_canonical: eval.value.Builtin = .{ .name = "canonical", .call = canonicalFn };
const b_coerced: eval.value.Builtin = .{ .name = "coerced", .call = coercedFn };
const b_compat: eval.value.Builtin = .{ .name = "compat", .call = compatFn };
const b_exec_group: eval.value.Builtin = .{ .name = "exec_group", .call = attrs.exec_group.execGroupFn };
const b_group: eval.value.Builtin = .{ .name = "group", .call = groupFn };
const b_marks: eval.value.Builtin = .{ .name = "marks", .call = marksFn };
const b_each_refused: eval.value.Builtin = .{ .name = "each_refused", .call = eachRefused };
const b_literals: eval.value.Builtin = .{ .name = "literals", .call = literalsFn };
const b_partial: eval.value.Builtin = .{ .name = "partial", .call = partialFn };
const b_plugins: eval.value.Builtin = .{ .name = "plugins", .call = pluginsFn };
const b_pulled: eval.value.Builtin = .{ .name = "pulled", .call = pulledFn };
const b_records: eval.value.Builtin = .{ .name = "records", .call = recordsFn };
const b_same: eval.value.Builtin = .{ .name = "same", .call = sameFn };
const b_target: eval.value.Builtin = .{ .name = "target", .call = targetFn };
const b_tool: eval.value.Builtin = .{ .name = "tool", .call = toolFn };

fn isAll(v: Value) bool {
    return v == .host and v.host.kind == &all_kind;
}

/// The transitions the kit predeclares: `TO` and `SPLIT` (split), named by globals of `root//tr.bzl`, and `unassigned`, which no global
/// names. None is ever called: their `impl` is `None`, and their module and session are never read.
pub const to_transition: attrs.transition.Transition = .{ .path = "root//tr.bzl", .name = "TO", .impl = .none, .refs = &.{}, .attrs = null, .split = false, .module = undefined, .session = undefined };
pub const split_transition: attrs.transition.Transition = .{ .path = "root//tr.bzl", .name = "SPLIT", .impl = .none, .refs = &.{}, .attrs = null, .split = true, .module = undefined, .session = undefined };
pub const unassigned_transition: attrs.transition.Transition = .{ .path = "root//tr.bzl", .impl = .none, .refs = &.{}, .attrs = null, .split = false, .module = undefined, .session = undefined };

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
    const names: []const []const u8 = &.{ "ALL", "DefaultExecGroup", "DefaultInfo", "FooInfo", "LintPlugin", "RunInfo", "RustProcMacro", "SPLIT", "TO", "Unbound", "assert_eq", "attrs", "bare", "boom", "canonical", "coerced", "compat", "each_refused", "exec_group", "fake", "group", "literals", "marks", "partial", "plugins", "pulled", "records", "same", "target", "tool", "unassigned" };
    const values = try a.dupe(Value, &[_]Value{
        .{ .host = .{ .kind = &all_kind, .ptr = f } },
        attrs.exec_group.default,
        .{ .host = .{ .kind = &provider_kind, .ptr = &default_info } },
        .{ .host = .{ .kind = &provider_kind, .ptr = &foo_info } },
        .{ .host = .{ .kind = &plugin_kind, .ptr = &lint_plugin } },
        .{ .host = .{ .kind = &provider_kind, .ptr = &run_info } },
        .{ .host = .{ .kind = &plugin_kind, .ptr = &rust_proc_macro } },
        split_transition.toValue(),
        to_transition.toValue(),
        .{ .host = .{ .kind = &unbound_kind, .ptr = f } },
        .{ .builtin = &b_assert_eq },
        ns.values[0],
        .{ .builtin = &b_bare },
        .{ .host = .{ .kind = &boom_kind, .ptr = f } },
        try bound(a, receiver, &b_canonical),
        try bound(a, receiver, &b_coerced),
        .{ .builtin = &b_compat },
        try bound(a, receiver, &b_each_refused),
        .{ .builtin = &b_exec_group },
        .{ .host = .{ .kind = &fake_kind, .ptr = f } },
        .{ .builtin = &b_group },
        try bound(a, receiver, &b_literals),
        .{ .builtin = &b_marks },
        try bound(a, receiver, &b_partial),
        .{ .builtin = &b_plugins },
        .{ .builtin = &b_pulled },
        try bound(a, receiver, &b_records),
        try bound(a, receiver, &b_same),
        try bound(a, receiver, &b_target),
        try bound(a, receiver, &b_tool),
        unassigned_transition.toValue(),
    });
    return .{ .names = names, .values = values };
}

fn fixtureOf(self: ?Value) *Fixture {
    return @ptrCast(@alignCast(@constCast(self.?.host.ptr)));
}

fn assertEq(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "assert_eq", 2, 2);
    if (try eval.value.equals(ev, args.positional[0], args.positional[1])) return .none;
    return ev.fail("assert_eq: got {}, want {}", &.{ .{ .v = args.positional[0] }, .{ .v = args.positional[1] } });
}

fn attrOf(ev: *Eval, v: Value) Error!*const attrs.Attr {
    return attrs.Attr.fromValue(v) orelse ev.fail("kit: not an attribute", &.{});
}

/// `each_refused(attr, value)`: a target's value for the attribute `x` (`coerceAttribute`) coerced again once for each allocation the
/// coercion makes in its own arena, with that allocation refused: each such coercion must stop with out of memory, which the call that
/// coerced reports as the interpreter's (`attrs.raise`). The package's record of the tree's answers is emptied before each coercion, so
/// each reads the tree again. A third argument has the package keep its missing sources, as `partial` does. Gives Buck2's text of the
/// value, or the text of its refusal.
fn eachRefused(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "each_refused", 2, 3);
    const f = fixtureOf(self);
    f.package.missing_sources = args.positional.len == 3;
    defer f.package.missing_sources = false;
    const attr = try attrOf(ev, args.positional[0]);
    var where = f.labelsIn();
    var k: usize = 0;
    while (true) : (k += 1) {
        betweenRuns();
        f.package.stats = .empty;
        f.package.listings = .empty;
        var failing = std.testing.FailingAllocator.init(ev.arena, .{ .fail_index = k });
        var ctx: attrs.coerce.Ctx = .{ .ev = ev, .arena = failing.allocator(), .labels = &where, .selector = &fake_selector };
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
        return display(ev, v, .display);
    }
}

const How = enum { display, canonical, target };

fn coercedFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return coerceWith(ev, fixtureOf(self), args, .display);
}

fn canonicalFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return coerceWith(ev, fixtureOf(self), args, .canonical);
}

fn partialFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const f = fixtureOf(self);
    f.package.missing_sources = true;
    defer f.package.missing_sources = false;
    return coerceWith(ev, f, args, .canonical);
}

fn targetFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return coerceWith(ev, fixtureOf(self), args, .target);
}

fn bareFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return coerceWith(ev, null, args, .display);
}

/// The value of `args` (an attribute and a value) coerced in the package of `f` (with no labels when null), as `how` says.
fn coerceIn(ev: *Eval, f: ?*Fixture, args: Args, how: How) Error!attrs.NodeValue {
    try args.count(ev, "coerced", 2, 2);
    const attr = try attrOf(ev, args.positional[0]);
    var where = if (f) |x| x.labelsIn() else undefined;
    var ctx: attrs.coerce.Ctx = .{ .ev = ev, .arena = ev.arena, .labels = if (f != null) &where else null, .selector = &fake_selector };
    return switch (how) {
        .target => attrs.coerce.coerceAttribute(&ctx, attr, "x", args.positional[1]),
        else => attrs.coerce.coerce(&ctx, attr.ty, args.positional[1]),
    } catch |e| return attrs.raise(&ctx, e);
}

fn coerceWith(ev: *Eval, f: ?*Fixture, args: Args, how: How) Error!Value {
    return display(ev, try coerceIn(ev, f, args, how), if (how == .canonical) .canonical else .display);
}

fn display(ev: *Eval, v: attrs.NodeValue, how: enum { display, canonical }) Error!Value {
    var out: Writer.Allocating = .init(ev.arena);
    (if (how == .canonical) v.writeCanonical(&out.writer) else v.writeDisplay(&out.writer)) catch return ev.oom();
    return .{ .string = out.written() };
}

/// `same(attr, value, attr2, value2)`: whether the two values, coerced in the package, are equal; equal values must hash alike.
fn sameFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "same", 4, 4);
    const f = fixtureOf(self);
    const x = try coerceIn(ev, f, .{ .positional = args.positional[0..2] }, .display);
    const y = try coerceIn(ev, f, .{ .positional = args.positional[2..4] }, .display);
    const equal = x.eql(y);
    if (equal and x.hash() != y.hash()) return ev.fail("same: equal values hash apart", &.{});
    return .{ .bool = equal };
}

/// `literals(attr, value)`: the target literals of the query `value` is coerced to, or of the first query macro of the arg it is coerced
/// to, each `(start, end, label text)`.
fn literalsFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const v = try coerceIn(ev, fixtureOf(self), args, .display);
    const found: []const attrs.node_value.QueryLiteral = switch (v) {
        .query => |q| q.literals,
        .arg => |x| for (x.parts) |p| {
            if (p == .macro and p.macro.what == .query) break p.macro.what.query.literals;
        } else return ev.fail("literals: the arg holds no query macro", &.{}),
        else => return ev.fail("literals: not a query", &.{}),
    };
    const l = try eval.ops.newList(ev, found.len);
    for (found) |lit| {
        const triple = try ev.arena.alloc(Value, 3);
        triple[0] = Value.of(@as(i64, @intCast(lit.start)));
        triple[1] = Value.of(@as(i64, @intCast(lit.end)));
        triple[2] = .{ .string = lit.target.text };
        l.items.appendAssumeCapacity(.{ .tuple = triple });
    }
    return .{ .list = l };
}

/// `plugins(attr)`: the plugin kinds the `attrs.dep` attribute `attr` records, `(pulls_plugins, pulls_and_pushes_plugins)`, each a
/// list of `(file, name)` in the order given.
fn pluginsFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "plugins", 1, 1);
    const attr = try attrOf(ev, args.positional[0]);
    if (attr.ty.* != .dep) return ev.fail("kit: not an attrs.dep attribute", &.{});
    const d = attr.ty.dep;
    const both = try ev.arena.alloc(Value, 2);
    for (both, [_][]const attrs.types.PluginKind{ d.pulls_plugins, d.pulls_and_pushes_plugins }) |*slot, kinds| {
        const l = try eval.ops.newList(ev, kinds.len);
        for (kinds) |k| {
            const pair = try ev.arena.alloc(Value, 2);
            pair[0] = .{ .string = k.file };
            pair[1] = .{ .string = k.name };
            l.items.appendAssumeCapacity(.{ .tuple = pair });
        }
        slot.* = .{ .list = l };
    }
    return .{ .tuple = both };
}

/// `pulled(attr, kind)`: whether the `attrs.dep` attribute `attr` pulls the plugins of `kind` (`AttrType.Dep.pulls`): None when it does
/// not, False when it pulls them only, True when it pulls and pushes them.
fn pulledFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "pulled", 2, 2);
    const attr = try attrOf(ev, args.positional[0]);
    const kind = (try pluginKindOf(ev, args.positional[1])).?;
    return if (attr.ty.dep.pulls(kind)) |b| .{ .bool = b } else .none;
}

/// `tool(attr, value)`: the text of the first macro of `value`, coerced in the package, that names a tool in an `attrs.arg` with no
/// `exec_group` (`firstUngroupedTool`), None for none.
fn toolFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const v = try coerceIn(ev, fixtureOf(self), args, .display);
    const attr = try attrOf(ev, args.positional[0]);
    const found = (try attrs.exec_group.firstUngroupedTool(ev.arena, attr.ty, v)) orelse return .none;
    return .{ .string = found };
}

/// `compat(attr)`: the name of the group the `attrs.exec_compatible_with` attribute `attr` constrains, None for another attribute.
fn compatFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "compat", 1, 1);
    const g = (try attrOf(ev, args.positional[0])).exec_compatible_with orelse return .none;
    return .{ .string = g.text() };
}

/// `group(attr)`: the name of the named execution group in the type of the dependency or arg attribute `attr`, None for none.
fn groupFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "group", 1, 1);
    const attr = try attrOf(ev, args.positional[0]);
    const g = switch (attr.ty.*) {
        .dep => |d| d.group,
        .arg => |x| x.group,
        else => return ev.fail("kit: not a dependency or an arg attribute", &.{}),
    } orelse return .none;
    return .{ .string = g.name };
}

/// `marks(attr)`: the attribute's `Attr.marks`, as an int.
fn marksFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "marks", 1, 1);
    return Value.of(@as(i64, (try attrOf(ev, args.positional[0])).marks));
}

/// `records()`: the calls of the package's tree, in order.
fn recordsFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "records", 0, 0);
    const f = fixtureOf(self);
    const l = try eval.ops.newList(ev, f.recording.records.items.len);
    for (f.recording.records.items) |r| {
        const failed = switch (r.seen) {
            .failed => |c| try std.mem.concat(ev.arena, u8, &.{ " failed ", @tagName(c) }),
            else => "",
        };
        l.items.appendAssumeCapacity(.{ .string = try std.mem.concat(ev.arena, u8, &.{ @tagName(r.op), " ", r.path, failed }) });
    }
    return .{ .list = l };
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

/// Evaluates `src` (the file `root//defs.bzl`) once, with `fail_after` allocations made before one is refused (null: none is), with the
/// fixture's tree wrapped by `wrap` when it is not null.
pub fn runWith(a: Allocator, src: []const u8, fail_after: ?usize, wrap: ?*const fn (Allocator, tree.Tree) Allocator.Error!tree.Tree) !Ran {
    const f = try Fixture.init(a, wrap);
    const p = try eval.builtins.merge(a, eval.builtins.universe, try extra(a, f));
    var out: Writer.Allocating = .init(a);
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .kinds = .all(.{ .dialect = syntax.dialect.Dialect.bzl, .predeclared = p }), .out = &out.writer });
    defer session.deinit();
    session.budget.fail_after = fail_after;
    var rendered: Writer.Allocating = .init(a);
    var err: ?Error = null;
    var message: []const u8 = "";
    if (session.run(.{ .path = "main.bzl", .text = src, .at = .{ .cell = "root", .path = "defs.bzl" } })) |_| {} else |e| {
        err = e;
        try session.render(&rendered.writer, e);
        if (e == error.Starlark) message = try a.dupe(u8, session.failure().message);
    }
    betweenRuns();
    return .{ .err = err, .message = message, .rendered = rendered.written(), .out = out.written(), .induced = session.budget.exhausted };
}

/// `runWith` of the memory tree itself.
pub fn runOnce(a: Allocator, src: []const u8, fail_after: ?usize) !Ran {
    return runWith(a, src, fail_after, null);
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
    return sweep(a, src, null);
}

fn sweep(a: Allocator, src: []const u8, wrap: ?*const fn (Allocator, tree.Tree) Allocator.Error!tree.Tree) !Ran {
    const full = try runWith(a, src, null, wrap);
    var k: usize = 0;
    while (true) : (k += 1) {
        const r = try runWith(a, src, k, wrap);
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
    return expectRunsIn(src, null);
}

/// `src` evaluates with no error, the fixture's tree wrapped by `wrap`.
pub fn expectRunsIn(src: []const u8, wrap: ?*const fn (Allocator, tree.Tree) Allocator.Error!tree.Tree) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try sweep(arena.allocator(), src, wrap);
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
