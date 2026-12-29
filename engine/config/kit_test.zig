//! What the tests of the module share: a repository in memory (RULES.toml, a prelude of the configuration rules and the files a test
//! gives), a graph over it (`Fixture`), and `cquery` and `ctargets` run over it (`cquery`, `ctargets`), each also run with allocations refused, one call stack
//! at a time (`sweep`).
//!
//! The prelude (`prelude/prelude.bzl`, RULES.toml's `globals`) declares the configuration rules as Buck2's nano prelude does
//! (tests/e2e_util/nano_prelude/cfg_rules.bzl); `stub`, a rule of every kind of attribute a select is tested in; and `tool_user` and
//! `toolchain_rule` (a toolchain rule), with dependencies of each kind in each kind of container; and `querier`, with a query, an arg and a dependency of
//! each kind.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config.zig");
const t = std.testing;

pub const rules_src =
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\other = "other"
    \\
    \\[config]
    \\flags = { type = "list", default = ["-g"], doc = "flags" }
    \\jobs = { type = "int", default = 4, doc = "jobs" }
    \\mode = { type = "string", default = "opt", doc = "mode" }
    \\strict = { type = "bool", default = true, doc = "strict" }
    \\
;

/// The configuration rules, as the nano prelude declares them, and `stub`.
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
    \\configuration_alias = rule(impl = _impl, is_configuration_rule = True, attrs = {"actual": attrs.dep()})
    \\execution_platform = rule(impl = _impl, attrs = {
    \\    "platform": attrs.dep(providers = [PlatformInfo]),
    \\    "local_enabled": attrs.bool(default = True),
    \\    "remote_enabled": attrs.bool(default = False),
    \\})
    \\execution_platforms = rule(impl = _impl, attrs = {
    \\    "platforms": attrs.option(attrs.list(attrs.dep(providers = [ExecutionPlatformInfo])), default = None),
    \\})
    \\stub = rule(impl = _impl, attrs = {
    \\    "labels": attrs.list(attrs.string(), default = []),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "env": attrs.dict(attrs.string(), attrs.string(), default = {}),
    \\    "ordered": attrs.dict(attrs.string(), attrs.string(), sorted = True, default = {}),
    \\    "out": attrs.string(default = ""),
    \\    "cmd": attrs.arg(default = ""),
    \\    "bar": attrs.one_of(attrs.list(attrs.string()), attrs.int(), default = []),
    \\    "pair": attrs.tuple(attrs.string(), attrs.list(attrs.string()), default = ("", [])),
    \\    "maybe": attrs.option(attrs.list(attrs.string()), default = None),
    \\    "n": attrs.int(default = 0),
    \\    "anything": attrs.any(default = None),
    \\})
    \\tool_user = rule(impl = _impl, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "dep": attrs.option(attrs.dep(), default = None),
    \\    "exec_deps": attrs.list(attrs.exec_dep(), default = []),
    \\    "toolchain": attrs.option(attrs.toolchain_dep(), default = None),
    \\    "by_name": attrs.dict(attrs.string(), attrs.dep(), default = {}),
    \\    "keyed": attrs.dict(attrs.dep(), attrs.string(), default = {}),
    \\    "either": attrs.one_of(attrs.dep(), attrs.int(), default = 0),
    \\    "pair": attrs.option(attrs.tuple(attrs.exec_dep(), attrs.string()), default = None),
    \\})
    \\querier = rule(impl = _impl, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "q": attrs.option(attrs.query(), default = None),
    \\    "cmd": attrs.arg(default = ""),
    \\    "exec_deps": attrs.list(attrs.exec_dep(), default = []),
    \\    "toolchain": attrs.option(attrs.toolchain_dep(), default = None),
    \\})
    \\toolchain_rule = rule(impl = _impl, is_toolchain_rule = True, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "exec_deps": attrs.list(attrs.exec_dep(), default = []),
    \\    "toolchain": attrs.option(attrs.toolchain_dep(), default = None),
    \\})
    \\
;

/// The `constraint` rules (prelude/decls/core_rules.bzl) and the prelude's `none_rule` (prelude/none.bzl), as `pkg/c.bzl`: the tests of
/// their providers load them, so that the prelude every other test evaluates stays as it was.
pub const constraint_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\none_rule = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "values": attrs.list(attrs.string()),
    \\    "default": attrs.string(),
    \\    "allow_trivial_constraint": attrs.bool(default = False),
    \\    "aliases": attrs.dict(attrs.string(), attrs.string(), default = {}),
    \\})
    \\exec_platform_marker_constraint = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "values": attrs.list(attrs.string()),
    \\    "default": attrs.string(),
    \\    "allow_trivial_constraint": attrs.bool(default = False),
    \\    "aliases": attrs.dict(attrs.string(), attrs.string(), default = {}),
    \\})
    \\
;

/// The `load` of `constraint_bzl`, as a build file starts with it.
pub const constraint_load = "load(\":c.bzl\", \"constraint\", \"exec_platform_marker_constraint\")\n";

/// The constraints and platforms most tests read, in `cfg/RULES`: settings `os` (`linux`, `macos`) and `cpu` (`x86_64`, `arm64`),
/// platforms of each pair, and config settings `is_linux`, `is_linux_arm64`.
pub const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux", constraint_setting = ":os")
    \\constraint_value(name = "macos", constraint_setting = ":os")
    \\constraint_setting(name = "cpu")
    \\constraint_value(name = "x86_64", constraint_setting = ":cpu")
    \\constraint_value(name = "arm64", constraint_setting = ":cpu")
    \\platform(name = "linux_x86_64", constraint_values = [":linux", ":x86_64"])
    \\platform(name = "linux_arm64", constraint_values = [":linux", ":arm64"])
    \\platform(name = "macos_arm64", constraint_values = [":macos", ":arm64"])
    \\config_setting(name = "is_linux", constraint_values = [":linux"])
    \\config_setting(name = "is_arm64", constraint_values = [":arm64"])
    \\config_setting(name = "is_linux_arm64", constraint_values = [":linux", ":arm64"])
    \\
;

/// A repository in memory: RULES.toml (`rules`), the prelude, `cfg/RULES` (`cfg_build`) and `files`.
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

    /// A graph over the repository, its results in `a`, its sessions on `gpa`, with the globals of providers.zig and engine/select.
    pub fn graph(r: *Repo, a: Allocator, gpa: Allocator) !config.Graph {
        return config.Graph.init(a, .{ .gpa = gpa, .rules = r.rules, .resolver = r.resolver, .repository = r.mem.tree(), .natives = try config.providers.natives(a) });
    }
};

/// The label `text` (absolute).
pub fn label(r: *Repo, a: Allocator, text: []const u8) !labels.Label {
    var lf: labels.Failure = .{};
    return r.resolver.label(a, text, .absolute, .{ .cell = "root" }, &lf);
}

/// What `cquery` gave: its exit code and its two streams, joined into one text: `exit N\n`, then `out:\n...`, then `err:\n...`. Everything,
/// the repository and the command's allocations included, is allocated from `a` (the command run by `runIn`, so each of its
/// allocations is one of `a`'s): `error.OutOfMemory` (or `error.WriteFailed`) when `a` refuses one.
pub fn cquery(a: Allocator, files: []const [2][]const u8, rules_text: []const u8, argv: []const []const u8) ![]const u8 {
    return command(a, .cquery, files, rules_text, argv);
}

/// `ctargets` over `files`, joined as `cquery` joins its run.
pub fn ctargets(a: Allocator, files: []const [2][]const u8, argv: []const []const u8) ![]const u8 {
    return command(a, .ctargets, files, rules_src, argv);
}

fn command(a: Allocator, which: config.cquery.Command, files: []const [2][]const u8, rules_text: []const u8, argv: []const []const u8) ![]const u8 {
    var repo = try Repo.init(a, files, rules_text);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const io: config.cquery.Io = .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = repo.mem.tree() };
    const code = try switch (which) {
        .cquery => config.cquery.runIn(a, io, argv),
        .ctargets => config.cquery.runCtargetsIn(a, io, argv),
    };
    return std.fmt.allocPrint(a, "exit {d}\nout:\n{s}err:\n{s}", .{ code, out.written(), err.written() });
}

/// Expects `cquery` over `files` with `argv` to give `want` (as `cquery` joins it), and, with allocations refused as `sweep` refuses them, to fail
/// with `error.OutOfMemory` or `error.WriteFailed`, to refuse (exit 1: an evaluation that ran out of memory), or to give `want`.
pub fn expectCquery(files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    try expectCqueryWith(files, rules_src, argv, want);
}

pub fn expectCqueryWith(files: []const [2][]const u8, rules_text: []const u8, argv: []const []const u8, want: []const u8) !void {
    try expectCommand(.cquery, files, rules_text, argv, want);
}

/// `expectCquery` for `ctargets`.
pub fn expectCtargets(files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    try expectCommand(.ctargets, files, rules_src, argv, want);
}

fn expectCommand(which: config.cquery.Command, files: []const [2][]const u8, rules_text: []const u8, argv: []const []const u8, want: []const u8) !void {
    const Run = struct {
        which: config.cquery.Command,
        files: []const [2][]const u8,
        rules_text: []const u8,
        argv: []const []const u8,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try command(a, r.which, r.files, r.rules_text, r.argv);
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "exit 1\n"));
        }
    };
    try sweepRuns(Run{ .which = which, .files = files, .rules_text = rules_text, .argv = argv, .want = want }, Run.run);
}

/// The refusal `cquery` gives for `argv` over `files` (its error stream, the last newline left out), expecting exit 1; also run with
/// allocations refused (`expectCquery`).
pub fn cqueryRefusal(a: Allocator, files: []const [2][]const u8, argv: []const []const u8) ![]const u8 {
    const got = try cquery(a, files, rules_src, argv);
    try expectCquery(files, argv, got);
    try t.expect(std.mem.startsWith(u8, got, "exit 1\nout:\nerr:\n"));
    return std.mem.trimEnd(u8, got["exit 1\nout:\nerr:\n".len..], "\n");
}

/// Runs `f(ctx, a)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each allocation
/// that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`). Every resize
/// is refused, so a growing buffer allocates anew and that allocation is counted. An allocation from a call stack already refused is
/// not refused again: the code that handles its refusal is the code that handled the first. A run that hits a refused allocation must
/// fail with `error.OutOfMemory` (or `error.WriteFailed`, a text writer that could not grow) or pass; any other error fails the test.
pub fn sweep(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator) anyerror!void) !void {
    const Run = struct {
        ctx: @TypeOf(ctx),
        fn run(r: @This(), a: Allocator, _: bool) !void {
            return f(r.ctx, a);
        }
    };
    try sweepRuns(Run{ .ctx = ctx }, Run.run);
}

/// Evaluates the package of `target` in a repository of `files` once for each allocation of the interpreter, refusing that allocation
/// and every one after it (engine/rule's `fail_after`, which reaches the allocations inside the interpreter's arenas: `sweep` refuses
/// the allocations of the allocator it is given, and the interpreter makes most of its own from arenas over it). Each run must be
/// refused as out of memory, until one with no allocation left to refuse gives the target.
pub fn sweepInterpreter(files: []const [2][]const u8, target: []const u8) !void {
    var k: usize = 0;
    while (true) : (k += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var repo = try Repo.init(a, files, rules_src);
        var g = try repo.graph(a, a);
        defer g.deinit();
        g.o.fail_after = k;
        _ = g.node(try label(&repo, a, target)) catch |e| {
            if (e != error.Refused) return e;
            try t.expect(std.mem.endsWith(u8, g.message, "error: out of memory"));
            continue;
        };
        return;
    }
}

/// Configures `target` on the platform `on` in a repository of `files` once for each allocation of the interpreter, refusing that
/// allocation and every one after it (`fail_after`, as `sweepInterpreter`). The budget is the package's session's, which a transition
/// of the package calls its `impl` in, so the runs reach each allocation of the values a transition makes and of its calls. Each run
/// must end in `error.OutOfMemory` or a refusal that says the evaluation ran out of memory, until one with no allocation left to
/// refuse configures the target, or, with `refused_with`, is refused with a message that holds it.
pub fn sweepConfigured(files: []const [2][]const u8, target: []const u8, on: []const u8, refused_with: ?[]const u8) !void {
    var k: usize = 0;
    while (true) : (k += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var repo = try Repo.init(a, files, rules_src);
        var g = try repo.graph(a, a);
        defer g.deinit();
        g.o.fail_after = k;
        configureOnce(&repo, &g, a, target, on) catch |e| switch (e) {
            error.OutOfMemory => continue,
            error.Refused => {
                if (std.mem.indexOf(u8, g.message, "out of memory") != null) continue;
                if (refused_with) |want| if (std.mem.indexOf(u8, g.message, want) != null) return;
                std.debug.print("refused, and not for memory, with {d} allocations allowed: {s}\n", .{ k, g.message });
                return e;
            },
            else => return e,
        };
        if (refused_with) |want| {
            std.debug.print("configured, though a refusal holding `{s}` was wanted\n", .{want});
            return error.TestUnexpectedResult;
        }
        return;
    }
}

fn configureOnce(repo: *Repo, g: *config.Graph, a: Allocator, target: []const u8, on: []const u8) !void {
    const n = try g.node(try label(repo, a, target));
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.targetConfiguration(g, n, try label(repo, a, on));
    var targets = config.configured.Targets.init(g);
    _ = try targets.requested(n, cfg, .pattern);
}

/// `sweep`, with `f` also told whether an allocation was refused in its run (`refused`), for a result it checks only when none was.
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
