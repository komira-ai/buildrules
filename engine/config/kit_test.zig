//! What the tests of the module share: a repository in memory (RULES.toml, a prelude of the configuration rules and the files a test
//! gives), a graph over it (`Fixture`), and `cquery` run over it (`cquery`), each also run with every allocation refused in turn
//! (`sweep`).
//!
//! The prelude (`prelude/prelude.bzl`, RULES.toml's `globals`) declares the configuration rules as Buck2's nano prelude does
//! (tests/e2e_util/nano_prelude/cfg_rules.bzl), and `stub`, a rule of every kind of attribute a select is tested in.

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
    \\
;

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
    var repo = try Repo.init(a, files, rules_text);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = try config.cquery.runIn(a, .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = repo.mem.tree() }, argv);
    return std.fmt.allocPrint(a, "exit {d}\nout:\n{s}err:\n{s}", .{ code, out.written(), err.written() });
}

/// Expects `cquery` over `files` with `argv` to give `want` (as `cquery` joins it), and, with each allocation refused in turn, to fail
/// with `error.OutOfMemory` or `error.WriteFailed`, to refuse (exit 1: an evaluation that ran out of memory), or to give `want`.
pub fn expectCquery(files: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    try expectCqueryWith(files, rules_src, argv, want);
}

pub fn expectCqueryWith(files: []const [2][]const u8, rules_text: []const u8, argv: []const []const u8, want: []const u8) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        const got = cquery(failing.allocator(), files, rules_text, argv) catch |e| {
            if (failing.has_induced_failure and (e == error.OutOfMemory or e == error.WriteFailed)) continue;
            return e;
        };
        if (!failing.has_induced_failure) return t.expectEqualStrings(want, got);
        if (!std.mem.eql(u8, got, want)) try t.expect(std.mem.startsWith(u8, got, "exit 1\n"));
    }
}

/// The refusal `cquery` gives for `argv` over `files` (its error stream, the last newline left out), expecting exit 1; also run with
/// each allocation refused in turn (`expectCquery`).
pub fn cqueryRefusal(a: Allocator, files: []const [2][]const u8, argv: []const []const u8) ![]const u8 {
    const got = try cquery(a, files, rules_src, argv);
    try expectCquery(files, argv, got);
    try t.expect(std.mem.startsWith(u8, got, "exit 1\nout:\nerr:\n"));
    return std.mem.trimEnd(u8, got["exit 1\nout:\nerr:\n".len..], "\n");
}

/// Runs `f(ctx, a)` with `a` a failing allocator over an arena of the testing allocator, refusing each allocation in turn until a run
/// needs no refusal (every allocation `f` makes, through `a`, is counted: nothing below `a` batches them). A run that hits a refused
/// allocation must fail with `error.OutOfMemory` (or `error.WriteFailed`, a text writer that could not grow) or pass; any other error,
/// or one without a refusal, fails the test.
pub fn sweep(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator) anyerror!void) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        f(ctx, failing.allocator()) catch |e| {
            if (!failing.has_induced_failure) return e;
            if (e != error.OutOfMemory and e != error.WriteFailed) return e;
            continue;
        };
        if (!failing.has_induced_failure) return;
    }
}

/// The coverage runner's step between the runs of a sweep (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`: a block's counter
/// is one byte, which a sweep could bring round to zero); nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
