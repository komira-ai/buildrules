//! What the tests of the module share: a repository in memory (RULES.toml, a prelude of the configuration rules and of `node` and
//! `tool`, the platforms of `cfg/RULES` and the files a test gives); `cquery` run over it (`run`, `expectRun`) with its configurations
//! written `{L}` (`//cfg:linux`), `{M}` (`//cfg:macos`) and `{E}` (`//cfg:exec`, the execution platform); and a target analysed after its
//! dependencies with the queries of closure.zig (`Fixture`).
//!
//! `node` has dependencies of each kind (`deps`, `exec_deps`, `toolchain`), `tests` (labels), `srcs`, `flag`, a `select`able list, a
//! query and an arg; `tool` is a toolchain rule. `cfg/RULES` has the settings `os` (`linux`, `macos`, `host`), the platforms `linux`,
//! `macos` and `exec`, and the config settings `is_linux` and `is_macos`, each visible to every package.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const analysis = @import("analysis");
const eval = @import("starlark_eval");
const cquery = @import("cquery.zig");
const t = std.testing;

pub const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\other = "other"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\macos = "root//cfg:macos"
    \\
;

/// `rules_src` with the directory `pkg/skipped` ignored.
pub const rules_ignoring = "ignore = [\"pkg/skipped\"]\n" ++ rules_src;

pub const prelude_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\    "deps": attrs.list(attrs.dep(providers = [PlatformInfo]), default = []),
    \\})
    \\config_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConstraintValueInfo]), default = []),
    \\    "values": attrs.dict(attrs.string(), attrs.string(), default = {}),
    \\})
    \\node = rule(impl = _impl, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "exec_deps": attrs.list(attrs.exec_dep(), default = []),
    \\    "toolchain": attrs.option(attrs.toolchain_dep(), default = None),
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "flag": attrs.string(default = ""),
    \\    "meta": attrs.dict(attrs.string(), attrs.list(attrs.string()), default = {}),
    \\    "q": attrs.option(attrs.query(), default = None),
    \\    "cmd": attrs.arg(default = ""),
    \\    "files": attrs.dict(attrs.string(), attrs.source(), default = {}),
    \\    "by_src": attrs.dict(attrs.source(), attrs.string(), default = {}),
    \\    "either": attrs.one_of(attrs.source(), attrs.int(), default = 0),
    \\    "pair": attrs.option(attrs.tuple(attrs.source(), attrs.string()), default = None),
    \\})
    \\tool = rule(impl = _impl, is_toolchain_rule = True, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "exec_deps": attrs.list(attrs.exec_dep(), default = []),
    \\})
    \\
;

pub const cfg_build =
    \\constraint_setting(name = "os", visibility = ["PUBLIC"])
    \\constraint_value(name = "linux_os", constraint_setting = ":os", visibility = ["PUBLIC"])
    \\constraint_value(name = "macos_os", constraint_setting = ":os", visibility = ["PUBLIC"])
    \\constraint_value(name = "host_os", constraint_setting = ":os", visibility = ["PUBLIC"])
    \\platform(name = "linux", constraint_values = [":linux_os"], visibility = ["PUBLIC"])
    \\platform(name = "macos", constraint_values = [":macos_os"], visibility = ["PUBLIC"])
    \\platform(name = "exec", constraint_values = [":host_os"], visibility = ["PUBLIC"])
    \\config_setting(name = "is_linux", constraint_values = [":linux_os"], visibility = ["PUBLIC"])
    \\config_setting(name = "is_macos", constraint_values = [":macos_os"], visibility = ["PUBLIC"])
    \\
;

pub const on_linux = "--target-platforms=//cfg:linux";
pub const on_macos = "--target-platforms=//cfg:macos";

/// The files of a repository with the one build file `pkg/RULES`.
pub fn buildFiles(comptime build: []const u8) [1][2][]const u8 {
    return .{.{ "pkg/RULES", build }};
}

/// A target `t` whose dependencies are a `select` on the platform's OS, and the two it picks from.
pub const select_build =
    \\node(name = "a")
    \\node(name = "b")
    \\node(name = "t", deps = select({"//cfg:is_linux": [":a"], "//cfg:is_macos": [":b"]}))
    \\
;

/// Buck2's notice of a query with no target literal and no `--target-universe`.
pub const notice = "Query has no target literals and `--target-universe` is not specified.\n" ++
    "Such query is correct, but the result is always empty.\n" ++
    "Consider specifying `--target-universe` for this query\n" ++
    "or using `uquery` instead of `cquery`\n";

/// A target `t` with an attribute of each type the module reads: dependencies of each kind (`a`, `b` by a select, the toolchain `tc`, the
/// exec dep `e`), a test, sources in a list, a dict, a one_of and a tuple, a query and an arg whose `$(source ...)` names a file; `u`
/// has a configuration dependency; `mac_only` is compatible with macOS alone.
pub const rich_build =
    \\node(name = "a", srcs = ["a.txt"])
    \\node(name = "b")
    \\tool(name = "tc")
    \\node(name = "e")
    \\node(name = "tst")
    \\node(name = "t",
    \\     deps = [":a"] + select({"//cfg:is_linux": [":b"], "DEFAULT": []}),
    \\     exec_deps = [":e"], toolchain = ":tc", tests = [":tst"],
    \\     srcs = ["a.txt", "b.txt"], flag = "x", meta = {"k": ["v"]},
    \\     cmd = "cat $(source b.txt) $(location :b) $(source d)", by_src = {"a.txt": "v"}, files = {"k": "a.txt"}, either = "b.txt", pair = ("a.txt", "z"),
    \\     q = "deps(:a)")
    \\node(name = "u", deps = ["//cfg:linux_os"])
    \\node(name = "big", deps = [":a", ":b", ":e", ":tst", ":u", ":t"] + [":n%d" % i for i in range(20)])
    \\[node(name = "n%d" % i) for i in range(20)]
    \\node(name = "mac_only", target_compatible_with = ["//cfg:is_macos"])
    \\
;

pub const rich_files = [_][2][]const u8{
    .{ "pkg/RULES", rich_build },
    .{ "pkg/a.txt", "a" },
    .{ "pkg/b.txt", "b" },
    .{ "pkg/d/x.txt", "x" },
    .{ "pkg/d/y.txt", "y" },
};

/// A rule `moved` whose incoming transition moves its targets to the platform with the macOS constraint (so `//pkg:m` is a forward node
/// that stands for the target in that configuration), and `at`, whose `deps` are `transition_dep`s of the same transition.
pub const moved_defs =
    \\def _impl(platform, refs):
    \\    val = refs.value[ConstraintValueInfo]
    \\    constraints = dict(platform.configuration.constraints)
    \\    constraints[val.setting.label] = val
    \\    tag = "+" + val.label.name
    \\    label = platform.label if tag in platform.label else platform.label + tag
    \\    return PlatformInfo(
    \\        label = label,
    \\        configuration = ConfigurationInfo(constraints = constraints, values = platform.configuration.values),
    \\    )
    \\def _r(ctx):
    \\    return []
    \\TR = transition(impl = _impl, refs = {"value": "//cfg:macos_os"})
    \\moved = rule(impl = _r, attrs = {"deps": attrs.list(attrs.dep(), default = [])}, cfg = TR)
    \\at = rule(impl = _r, attrs = {"deps": attrs.list(attrs.transition_dep(cfg = TR), default = [])})
    \\
;

pub const moved_build =
    \\load(":defs.bzl", "moved", "at")
    \\moved(name = "m", deps = [":b"], tests = ["//pkg:c"])
    \\moved(name = "b")
    \\at(name = "c")
    \\at(name = "x", deps = [":b"])
    \\
;

pub const moved_files = [_][2][]const u8{ .{ "pkg/defs.bzl", moved_defs }, .{ "pkg/RULES", moved_build } };

/// A writer whose every drain fails: with a buffer, what fits in it is accepted until it is flushed.
pub fn failingWriter(buffer: []u8) std.Io.Writer {
    return .{ .vtable = &failing_vtable, .buffer = buffer };
}

const failing_vtable: std.Io.Writer.VTable = .{ .drain = failDrain };

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

/// A tree whose listing of a directory fails, and every other call is its `inner`'s.
pub const ListFails = struct {
    inner: tree.Tree,

    pub fn asTree(self: *ListFails) tree.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const self: *ListFails = @ptrCast(@alignCast(ptr));
        return self.inner.read(a, path, failure);
    }

    fn list(_: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        return tree.fail(a, failure, .unreadable, path, &.{"the directory cannot be listed"});
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const self: *ListFails = @ptrCast(@alignCast(ptr));
        return self.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const self: *ListFails = @ptrCast(@alignCast(ptr));
        return self.inner.digest(a, path, failure);
    }
};

/// A tree that runs out of memory in one kind of call (`fails`): that call answers `error.OutOfMemory`, every other is its `inner`'s.
pub const Faulty = struct {
    inner: tree.Tree,
    fails: Op,

    pub const Op = enum { read, list, stat };

    pub fn asTree(self: *Faulty) tree.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const self: *Faulty = @ptrCast(@alignCast(ptr));
        if (self.fails == .read) return error.OutOfMemory;
        return self.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const self: *Faulty = @ptrCast(@alignCast(ptr));
        if (self.fails == .list) return error.OutOfMemory;
        return self.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const self: *Faulty = @ptrCast(@alignCast(ptr));
        if (self.fails == .stat) return error.OutOfMemory;
        return self.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const self: *Faulty = @ptrCast(@alignCast(ptr));
        return self.inner.digest(a, path, failure);
    }
};

/// A repository in memory: RULES.toml, the prelude, `cfg/RULES` and `files`.
pub const Repo = struct {
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,

    pub fn init(a: Allocator, files: []const [2][]const u8, rules_text: []const u8) !Repo {
        var r: Repo = .{ .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver) };
        try r.mem.addFile("RULES.toml", rules_text);
        try r.mem.addFile("prelude/prelude.bzl", prelude_bzl);
        try r.mem.addFile("cfg/RULES", cfg_build);
        for (files) |f| try r.mem.addFile(f[0], f[1]);
        var refusal: rules_toml.Refusal = .{};
        r.rules.* = try rules_toml.load(a, "RULES.toml", rules_text, &refusal);
        var lf: labels.Failure = .{};
        r.resolver.* = try labels.Resolver.init(a, r.rules, &lf);
        return r;
    }

    /// A graph over the repository, with the globals of engine/config's providers.
    pub fn graph(r: *Repo, a: Allocator) !config.Graph {
        return config.Graph.init(a, .{ .gpa = a, .rules = r.rules, .resolver = r.resolver, .repository = r.mem.tree(), .natives = try config.providers.natives(a) });
    }

    /// The label `text` (absolute, in the root cell).
    pub fn label(r: *Repo, a: Allocator, text: []const u8) !labels.Label {
        var lf: labels.Failure = .{};
        return r.resolver.label(a, text, .absolute, .{ .cell = "root" }, &lf);
    }
};

/// `text` with `{L}`, `{M}` and `{E}` the configurations of `//cfg:linux`, `//cfg:macos` and `//cfg:exec`.
pub fn expand(a: Allocator, text: []const u8) ![]const u8 {
    var repo = try Repo.init(a, &.{}, rules_src);
    var g = try repo.graph(a);
    defer g.deinit();
    var out = text;
    for ([_][2][]const u8{ .{ "{L}", "//cfg:linux" }, .{ "{M}", "//cfg:macos" }, .{ "{E}", "//cfg:exec" } }) |p| {
        const c = try config.platform.configurationOf(&g, try repo.label(a, p[1]));
        out = try std.mem.replaceOwned(u8, a, out, p[0], try c.name().text(a));
    }
    return out;
}

/// What `cquery` gave for `argv`: its exit code and its two streams, joined into one text: `exit N\n`, then `out:\n...`, then `err:\n...`.
pub fn run(a: Allocator, files: []const [2][]const u8, argv: []const []const u8) ![]const u8 {
    return runWith(a, rules_src, files, argv);
}

/// `run` over a RULES.toml of `rules_text`.
pub fn runWith(a: Allocator, rules_text: []const u8, files: []const [2][]const u8, argv: []const []const u8) ![]const u8 {
    var repo = try Repo.init(a, files, rules_text);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const io: cquery.command.Io = .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = repo.mem.tree() };
    const code = try cquery.command.runIn(a, io, argv);
    return std.fmt.allocPrint(a, "exit {d}\nout:\n{s}err:\n{s}", .{ code, out.written(), err.written() });
}

/// What `cquery` gave for `argv` over `repo`, written to `out` and `err`: its exit code.
pub fn runIo(a: Allocator, repo: *Repo, out: *std.Io.Writer, err: *std.Io.Writer, argv: []const []const u8) !u8 {
    return runTree(a, repo.mem.tree(), out, err, argv);
}

/// `runIo` over the tree `tr`.
pub fn runTree(a: Allocator, tr: tree.Tree, out: *std.Io.Writer, err: *std.Io.Writer, argv: []const []const u8) !u8 {
    const io: cquery.command.Io = .{ .gpa = a, .out = out, .err = err, .tree = tr };
    return cquery.command.runIn(a, io, argv);
}

/// Expects `run` over `files` with `argv` to give `want`, its configurations written `{L}`, `{M}` and `{E}`.
pub fn expectRun(files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    return expectRunWith(rules_src, files, argv, want);
}

pub fn expectRunWith(rules_text: []const u8, files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(try expand(a, want), try runWith(a, rules_text, files, argv));
}

/// `expectRun`, and, with allocations refused as `sweepRuns` refuses them, to fail with `error.OutOfMemory`, to refuse (exit 1: an
/// evaluation that ran out of memory) or to give `want`. A sweep runs the command once for each allocation site, so the tests that sweep
/// are the ones that between them reach each step of the command.
pub fn expectSwept(files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    return expectSweptWith(rules_src, files, argv, want);
}

pub fn expectSweptWith(rules_text: []const u8, files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    try sweepCommand(false, true, rules_text, files, argv, want);
}

/// `expectSwept`, with an allocation refused one at a time (`sweepAll`), for a command that does little before it ends.
pub fn expectEvery(files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    try sweepCommand(true, true, rules_src, files, argv, want);
}

/// `expectEvery`, the result only begun with `prefix` (a message Buck2's text is not known for).
pub fn expectEveryPrefix(files: []const [2][]const u8, argv: []const []const u8, prefix: []const u8) !void {
    try sweepCommand(true, false, rules_src, files, argv, prefix);
}

fn sweepCommand(comptime all: bool, comptime exact: bool, rules_text: []const u8, files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    const Run = struct {
        rules_text: []const u8,
        files: []const [2][]const u8,
        argv: []const []const u8,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const want_text = expand(a, r.want) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
            const got = try runWith(a, r.rules_text, r.files, r.argv);
            const matches = if (exact) std.mem.eql(u8, got, want_text) else std.mem.startsWith(u8, got, want_text);
            if (!refused) return if (exact) t.expectEqualStrings(want_text, got) else t.expect(matches);
            if (!matches) try t.expect(std.mem.startsWith(u8, got, "exit 1\n"));
        }
    };
    const ctx: Run = .{ .rules_text = rules_text, .files = files, .argv = argv, .want = want };
    if (all) try sweepAll(ctx, Run.run) else try sweepRuns(ctx, Run.run);
}

/// Expects the analysis of `target` over `files`, with the queries of closure.zig, to give `want` (`Fixture.outcome`, `{L}` the
/// configuration), and, with allocations refused, to fail with `error.OutOfMemory`, give an error, or give `want`. `want` is what `outcome`
/// gives, cut by `cut` (null: whole).
pub fn expectOutcome(files: []const [2][]const u8, target: []const u8, want: []const u8, cut: ?*const fn ([]const u8) []const u8) !void {
    const Run = struct {
        files: []const [2][]const u8,
        target: []const u8,
        want: []const u8,
        cut: ?*const fn ([]const u8) []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            var f: Fixture = undefined;
            f.init(a, r.files) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
            defer f.deinit();
            f.queries = cquery.queries();
            const got = f.outcome(r.target) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
            const text = if (r.cut) |c| c(got) else got;
            const want_text = try f.plain(r.want);
            if (!refused) return t.expectEqualStrings(want_text, text);
            if (!std.mem.eql(u8, text, want_text)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try sweepRuns(Run{ .files = files, .target = target, .want = want, .cut = cut }, Run.run);
}

/// Runs `f(ctx, a, refused)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each
/// allocation that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`).
/// Every resize is refused, so a growing buffer allocates anew and that allocation is counted. A run that hits a refused allocation must
/// fail with `error.OutOfMemory` (or `error.WriteFailed`, a text writer that could not grow) or pass; any other error fails the test.
pub fn sweepRuns(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator, bool) anyerror!void) !void {
    var plan = std.heap.ArenaAllocator.init(t.allocator);
    defer plan.deinit();
    var stacks: std.ArrayList(u64) = .empty;
    {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
        try f(ctx, r.allocator(), false);
        if (r.failed) return error.OutOfMemory;
    }
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (stacks.items, 0..) |stack, i| {
        if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .refuse_from = i };
        f(ctx, r.allocator(), true) catch |e| {
            if (!r.refused) return e;
            if (e != error.OutOfMemory and e != error.WriteFailed) return e;
            continue;
        };
        try t.expect(r.refused);
    }
}

/// `sweepRuns` for a run that is quick: it refuses each allocation of the run in turn, not one for each call stack (a stack is a hash of
/// its frame pointers, which two allocation sites can share).
pub fn sweepAll(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator, bool) anyerror!void) !void {
    var count: usize = 0;
    {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator() };
        try f(ctx, r.allocator(), false);
        count = r.count;
    }
    for (0..count) |i| {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .refuse_from = i };
        f(ctx, r.allocator(), true) catch |e| {
            if (!r.refused) return e;
            if (e != error.OutOfMemory and e != error.WriteFailed) return e;
            continue;
        };
        try t.expect(r.refused);
    }
}

/// An allocator over `under` that counts its allocations and refuses each from the `refuse_from`th on, and every resize and remap. With
/// `stacks`, it appends there (in `stacks_a`) a hash of the call stack of each allocation it makes.
const Refuser = struct {
    under: Allocator,
    refuse_from: ?usize = null,
    stacks: ?*std.ArrayList(u64) = null,
    stacks_a: Allocator = undefined,
    count: usize = 0,
    refused: bool = false,
    /// The record of a call stack could not be kept.
    failed: bool = false,

    fn allocator(r: *Refuser) Allocator {
        return .{ .ptr = r, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        if (r.refuse_from) |from| if (r.count >= from) {
            r.refused = true;
            return null;
        };
        if (r.stacks) |s| s.append(r.stacks_a, stackHash()) catch {
            r.failed = true;
        };
        r.count += 1;
        return r.under.rawAlloc(len, alignment, ret);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        r.under.rawFree(memory, alignment, ret);
    }
};

/// A hash of the return addresses of the calls on the stack, by its frame pointers (the tests are built in Debug, which keeps them).
fn stackHash() u64 {
    var h = std.hash.Wyhash.init(0);
    var it = std.debug.StackIterator.init(null, null);
    defer it.deinit();
    while (it.next()) |address| h.update(std.mem.asBytes(&address));
    return h.final();
}

/// The coverage runner's step between the runs of a sweep (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`: a block's counter
/// is one byte, which a sweep could bring round to zero); nothing under zig's own test runner.
pub fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// A graph over a repository, evaluated with the natives of engine/analysis and `get_args(x)` (the argument list of `x`, rendered), its
/// targets configured for `//cfg:linux`, and the providers of each target analysed so far. It does not move once `init` made it.
pub const Fixture = struct {
    a: Allocator,
    repo: Repo,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,
    /// The configuration of `//cfg:exec`.
    exec: *config.Configuration,
    done: std.ArrayList(Done) = .empty,
    failure: analysis.Failure = .{},
    /// What each analysis evaluates its queries through; null: it is given none.
    queries: ?analysis.context.Queries = null,

    const Done = struct { node: *const config.configured.Node, collection: *const analysis.Collection };

    pub fn init(f: *Fixture, a: Allocator, files: []const [2][]const u8) !void {
        return f.initOn(a, files, try natives(a));
    }

    /// `init` with the globals of engine/config's providers (what the command evaluates a repository with) in place of the analysis's.
    pub fn initConfig(f: *Fixture, a: Allocator, files: []const [2][]const u8) !void {
        return f.initOn(a, files, try config.providers.natives(a));
    }

    fn initOn(f: *Fixture, a: Allocator, files: []const [2][]const u8, globals: @import("rule").package.Natives) !void {
        f.* = .{ .a = a, .repo = try Repo.init(a, files, rules_src), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration), .exec = try a.create(config.Configuration) };
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.repo.rules, .resolver = f.repo.resolver, .repository = f.repo.mem.tree(), .natives = globals });
        f.targets = config.configured.Targets.init(&f.graph);
        f.cfg.* = try config.platform.configurationOf(&f.graph, try f.repo.label(a, "//cfg:linux"));
        f.exec.* = try config.platform.configurationOf(&f.graph, try f.repo.label(a, "//cfg:exec"));
    }

    pub fn deinit(f: *Fixture) void {
        f.graph.deinit();
    }

    /// The target `text` configured for `//cfg:linux`.
    pub fn node(f: *Fixture, text: []const u8) !*const config.configured.Node {
        const n = try f.graph.node(try f.repo.label(f.a, text));
        return (try f.targets.requested(n, f.cfg, .named)).?;
    }

    /// The providers of the target `text`, analysed after each of its dependencies (each once).
    pub fn analyse(f: *Fixture, text: []const u8) !*const analysis.Collection {
        return f.analyseNode(try f.node(text));
    }

    fn analyseNode(f: *Fixture, n: *const config.configured.Node) !*const analysis.Collection {
        for (f.done.items) |d| {
            if (d.node == n) return d.collection;
        }
        for (n.deps) |d| _ = try f.analyseNode(d);
        const in: analysis.Inputs = .{ .node = n, .deps = .{ .ctx = f, .get = get }, .queries = f.queries };
        const c = try analysis.run(f.a, in, &f.failure);
        try f.done.append(f.a, .{ .node = n, .collection = c });
        return c;
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        for (f.done.items) |d| {
            if (d.node.label.label.eql(l.label) and std.mem.eql(u8, d.node.label.cfg.name, l.cfg.name)) return d.collection;
        }
        return null;
    }

    /// What analysing `target` gave as text: the representation of its collection, or `error: <message>`; its configurations written
    /// `{L}`.
    pub fn outcome(f: *Fixture, target: []const u8) ![]const u8 {
        const text = if (f.analyse(target)) |c| blk: {
            var out: std.Io.Writer.Allocating = .init(f.a);
            try eval.value.writeRepr(&out.writer, c.toValue(), 0);
            break :blk out.written();
        } else |e| switch (e) {
            error.AnalysisFailed => try std.fmt.allocPrint(f.a, "error: {s}", .{f.failure.message}),
            error.Refused => try std.fmt.allocPrint(f.a, "error: {s}", .{f.graph.message}),
            else => return e,
        };
        return f.plain(text);
    }

    /// `text` with the configuration of `//cfg:linux` written `{L}`, that of `//cfg:exec` `{E}`.
    pub fn plain(f: *Fixture, text: []const u8) ![]const u8 {
        return f.plainIn(f.a, text);
    }

    /// `plain`, made in `a`.
    pub fn plainIn(f: *Fixture, a: Allocator, text: []const u8) ![]const u8 {
        const l = try std.mem.replaceOwned(u8, a, text, try f.cfg.text(a), "{L}");
        return std.mem.replaceOwned(u8, a, l, try f.exec.text(a), "{E}");
    }
};

/// The module's natives, and `get_args(x)`: the argument list of `x`, rendered.
fn natives(a: Allocator) Allocator.Error!@import("rule").package.Natives {
    var n = try analysis.natives(a);
    const globals = try a.alloc(eval.value.Named, n.globals.len + 1);
    @memcpy(globals[0..n.globals.len], n.globals);
    globals[n.globals.len] = .{ .name = "get_args", .value = .{ .builtin = &b_get_args } };
    std.mem.sort(eval.value.Named, globals, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    n.globals = globals;
    return n;
}

const b_get_args: eval.value.Builtin = .{ .name = "get_args", .call = getArgs };

fn getArgs(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "get_args", 1, 1);
    const argv = (try analysis.render.render(ev, args.positional[0], &.{}, resolver)).argv;
    const l = try eval.ops.newList(ev, argv.len);
    for (argv) |x| l.items.appendAssumeCapacity(.{ .string = x });
    return .{ .list = l };
}

/// The resolver the arguments the tests render are made through: a source artifact is its path, an output `out/<target>/<path>`.
const resolver: analysis.Resolver = .{ .ctx = &no_ctx, .artifact = artifactPath, .cell = cellPath };
var no_ctx: u8 = 0;

fn cellPath(_: *anyopaque, cell: []const u8) []const u8 {
    return if (std.mem.eql(u8, cell, "root")) "" else cell;
}

fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => std.mem.concat(a, u8, &.{ "out/", x.output().?.owner.label.label.name, "/", x.full }),
    };
}
