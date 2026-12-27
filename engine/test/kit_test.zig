//! What the runner's tests share: a repository in memory whose targets are built by the target job (engine/job) as a request would build
//! them, the configured graph of those built targets (`Graph`), an object store in memory that can fail its calls from one on, and a fake
//! sandbox that counts its runs and answers by a behaviour the test picks (no process runs, no time is read).
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const graph = @import("buck2_graph").graph;
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const analysis = @import("analysis");
const store = @import("store");
const ac = store.ac_record;
const job = @import("job");
const executor = job.executor;
const target_job = job.target_job;
const runner = @import("runner.zig");
const selection = @import("selection.zig");
const t = std.testing;

pub const Digest = ac.Digest;
pub const Node = selection.Node;

pub fn sha(bytes: []const u8) Digest {
    var d: Digest = undefined;
    Sha256.hash(bytes, &d, .{});
    return d;
}

pub fn hex(d: Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

/// RULES.toml: the prelude, the cell `root`, `//cfg:exec` the one execution platform and `//cfg:linux` the target platform.
pub const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

/// RULES.toml with the config key `rerun` declared, its default `r1`.
pub const rules_rerun_src = rules_src ++
    \\
    \\[config.rerun]
    \\type = "string"
    \\default = "r1"
    \\doc = "Change it to run the tests again."
    \\
;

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
    \\})
    \\
;

pub const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// `tool` writes a program and gives it as its `RunInfo`; `check` is a test whose command is the tool, `--case`, a file it writes and its
/// source, with the environment `MODE`; `test_suite` groups tests; `lib` is a target that is not a test; `odd` gives an
/// `ExternalRunnerTestInfo` of the shape its `case` names.
pub const defs_bzl =
    \\def _tool(ctx):
    \\    exe = ctx.actions.write("run_tool", "tool\n", is_executable = True)
    \\    return [DefaultInfo(default_output = exe), RunInfo(args = cmd_args(exe))]
    \\tool = rule(impl = _tool, attrs = {})
    \\
    \\def _check(ctx):
    \\    case = ctx.actions.write(ctx.label.name + ".case", "case " + ctx.label.name)
    \\    return [
    \\        DefaultInfo(default_output = case),
    \\        ExternalRunnerTestInfo(
    \\            type = ctx.attrs.kind,
    \\            command = [ctx.attrs.tool[RunInfo], "--case", case, ctx.attrs.src],
    \\            env = {"MODE": ctx.attrs.mode},
    \\            labels = ctx.attrs.tags,
    \\        ),
    \\    ]
    \\check = rule(impl = _check, attrs = {
    \\    "kind": attrs.string(default = "custom"),
    \\    "mode": attrs.string(default = "unit"),
    \\    "src": attrs.source(),
    \\    "tags": attrs.list(attrs.string(), default = []),
    \\    "tool": attrs.dep(),
    \\})
    \\
    \\def _suite(ctx):
    \\    return [DefaultInfo()]
    \\test_suite = rule(impl = _suite, attrs = {"deps": attrs.list(attrs.dep(), default = [])})
    \\
    \\def _lib(ctx):
    \\    return [DefaultInfo()]
    \\lib = rule(impl = _lib, attrs = {})
    \\
    \\def _odd(ctx):
    \\    c = ctx.attrs.case
    \\    src = ctx.attrs.src
    \\    if c == "no_command":
    \\        info = ExternalRunnerTestInfo(type = "custom")
    \\    elif c == "empty":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = [cmd_args()])
    \\    elif c == "tuple":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = ("run", src), labels = ("x", "timeout=30"))
    \\    elif c == "resource":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = ["run"], local_resources = {"cpu": None, "db": ctx.label})
    \\    elif c == "free_resource":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = ["run"], local_resources = {"cpu": None})
    \\    elif c == "cell_root":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = ["run"], run_from_project_root = False)
    \\    elif c == "relative":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = ["run"], use_project_relative_paths = False, run_from_project_root = True)
    \\    elif c == "parent":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = [cmd_args(src, parent = 6)])
    \\    elif c == "dirs":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = ["run", ctx.attrs.dir, ctx.actions.symlink_file("l", src)])
    \\    elif c == "env_list":
    \\        info = ExternalRunnerTestInfo(type = "custom", command = ["run"], env = {"A": cmd_args("x", src)}, use_project_relative_paths = True)
    \\    else:
    \\        info = ExternalRunnerTestInfo(type = "custom", command = ["run"], labels = ctx.attrs.tags)
    \\    return [DefaultInfo(), info]
    \\odd = rule(impl = _odd, attrs = {
    \\    "case": attrs.string(default = ""),
    \\    "dir": attrs.option(attrs.source(allow_directory = True), default = None),
    \\    "src": attrs.source(),
    \\    "tags": attrs.list(attrs.string(), default = []),
    \\})
    \\
;

pub const t_build =
    \\load(":defs.bzl", "check", "lib", "odd", "test_suite", "tool")
    \\tool(name = "tool")
    \\check(name = "t1", src = "t1.txt", tool = ":tool", tags = ["unit"])
    \\check(name = "t2", src = "t2.txt", tool = ":tool", tags = ["slow", "timeout=9"])
    \\check(name = "t3", src = "t1.txt", tool = ":tool", tags = ["unit", "flaky"])
    \\check(name = "junit", kind = "junit", src = "t1.txt", tool = ":tool")
    \\test_suite(name = "all", deps = [":t1", ":t2"])
    \\test_suite(name = "outer", deps = [":all", ":t1", ":t3"])
    \\test_suite(name = "mixed", deps = [":t1", ":tool"])
    \\lib(name = "lib", tests = [":t2", ":all"])
    \\lib(name = "bare")
    \\
;

/// The targets of `odd`, built when a test asks (`Kit.odd`).
pub const o_build =
    \\load("//t:defs.bzl", "odd")
    \\odd(name = "no_command", case = "no_command", src = "x.txt")
    \\odd(name = "empty", case = "empty", src = "x.txt")
    \\odd(name = "tuple", case = "tuple", src = "x.txt")
    \\odd(name = "resource", case = "resource", src = "x.txt")
    \\odd(name = "free_resource", case = "free_resource", src = "x.txt")
    \\odd(name = "cell_root", case = "cell_root", src = "x.txt")
    \\odd(name = "relative", case = "relative", src = "x.txt")
    \\odd(name = "parent", case = "parent", src = "x.txt")
    \\odd(name = "env_list", case = "env_list", src = "x.txt")
    \\odd(name = "dirs", case = "dirs", src = "x.txt", dir = "d")
    \\odd(name = "plain", src = "x.txt", tags = ["a", "timeout=12"])
    \\odd(name = "untimed", src = "x.txt", tags = ["a"])
    \\odd(name = "two", src = "x.txt", tags = ["timeout=1", "timeout=2"])
    \\odd(name = "zero", src = "x.txt", tags = ["timeout=0"])
    \\odd(name = "word", src = "x.txt", tags = ["timeout=abc"])
    \\odd(name = "plus", src = "x.txt", tags = ["timeout=+5"])
    \\odd(name = "under", src = "x.txt", tags = ["timeout=1_0"])
    \\odd(name = "big", src = "x.txt", tags = ["timeout=4294967296"])
    \\odd(name = "max", src = "x.txt", tags = ["timeout=4294967295"])
    \\
;

pub const files = [_][2][]const u8{
    .{ "RULES.toml", rules_src },
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "cfg/RULES", cfg_build },
    .{ "t/defs.bzl", defs_bzl },
    .{ "t/RULES", t_build },
    .{ "t/t1.txt", "one\n" },
    .{ "t/t2.txt", "two\n" },
    .{ "t/x.txt", "x\n" },
    .{ "o/RULES", o_build },
    .{ "o/x.txt", "x\n" },
    .{ "o/d/a.txt", "a\n" },
};

/// A trusted runner (a build of the trunk) and an untrusted one, of the principal `alice`.
pub const trusted: runner.Who = .{ .principal = .{ .name = "ci" }, .class = .trusted };
pub const alice: runner.Who = .{ .principal = .{ .name = "alice" }, .class = .untrusted };

// ---------------------------------------------------------------------------------------------------------------------------------
// The store.

/// Objects in memory. `calls` counts every call; with `fail_at`, the call of that number (counted from 0) and every call after it fail
/// with `error.Transport` and change nothing. A `get` of `lose` finds nothing, while `get_range` still finds it: a store that lost the
/// object between a check and a read.
pub const MemStore = struct {
    a: Allocator,
    objects: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    calls: usize = 0,
    fail_at: ?usize = null,
    lose: ?[]const u8 = null,

    pub fn store(m: *MemStore) graph.ObjectStore {
        return .{ .ctx = m, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn call(m: *MemStore) error{Transport}!void {
        defer m.calls += 1;
        if (m.fail_at) |n| if (m.calls >= n) return error.Transport;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const m = of(ctx);
        try m.call();
        if (m.lose) |l| if (std.mem.eql(u8, l, key)) return error.NotFound;
        return gpa.dupe(u8, m.objects.get(key) orelse return error.NotFound);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        const m = of(ctx);
        try m.call();
        const bytes = m.objects.get(key) orelse return error.NotFound;
        if (offset > bytes.len or buf.len > bytes.len - offset) return error.ShortRead;
        @memcpy(buf, bytes[@intCast(offset)..][0..buf.len]);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const m = of(ctx);
        try m.call();
        if (m.objects.contains(key)) return error.Exists;
        try m.objects.put(m.a, try m.a.dupe(u8, key), try m.a.dupe(u8, bytes));
    }

    fn putReplace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Unsupported;
    }

    /// Writes `bytes` under `key`, replacing what is there.
    pub fn set(m: *MemStore, key: []const u8, bytes: []const u8) !void {
        try m.objects.put(m.a, try m.a.dupe(u8, key), try m.a.dupe(u8, bytes));
    }

    /// A copy of the objects held, for `restore`.
    pub fn snapshot(m: *MemStore) !std.StringArrayHashMapUnmanaged([]const u8) {
        return m.objects.clone(m.a);
    }

    /// Holds the objects of `snap` again, and only them; counts no call and fails none.
    pub fn restore(m: *MemStore, snap: std.StringArrayHashMapUnmanaged([]const u8)) !void {
        m.objects = try snap.clone(m.a);
        m.calls = 0;
        m.fail_at = null;
        m.lose = null;
    }

    /// Loses the object `key`, as a store that dropped it would.
    pub fn remove(m: *MemStore, key: []const u8) void {
        _ = m.objects.orderedRemove(key);
    }

    /// The number of objects whose key has `part` in it.
    pub fn count(m: *const MemStore, part: []const u8) usize {
        var n: usize = 0;
        for (m.objects.keys()) |k| {
            if (std.mem.indexOf(u8, k, part) != null) n += 1;
        }
        return n;
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// The sandbox.

/// A sandbox in memory. `runs` counts the runs; a run of number `fail_run` (from 0) fails with `fail_with`; every other is answered by
/// `behave`. `last` is the request of the last run.
pub const Fake = struct {
    behave: Behave = passes,
    runs: usize = 0,
    fail_run: ?usize = null,
    fail_with: anyerror = error.SandboxBroke,
    last: ?executor.Request = null,

    pub const Behave = *const fn (f: *Fake, req: executor.Request) executor.Finished;

    pub fn sandbox(f: *Fake) executor.Sandbox {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = run };

    fn run(ctx: *anyopaque, _: Allocator, req: executor.Request) anyerror!executor.Finished {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        defer f.runs += 1;
        f.last = req;
        if (f.fail_run) |n| if (f.runs == n) return f.fail_with;
        return f.behave(f, req);
    }
};

/// A test that passes, saying so on stdout.
pub fn passes(_: *Fake, _: executor.Request) executor.Finished {
    return .{ .status = .{ .exited = 0 }, .stdout = "ok\n", .duration_us = 40, .outputs = &.{} };
}

/// A test that fails with 1, its log on stdout and stderr.
pub fn fails(_: *Fake, _: executor.Request) executor.Finished {
    return .{ .status = .{ .exited = 1 }, .stdout = "case 1\n", .stderr = "assertion failed\n", .duration_us = 50, .outputs = &.{} };
}

/// A test that skips itself (exit 77).
pub fn skips(_: *Fake, _: executor.Request) executor.Finished {
    return .{ .status = .{ .exited = 77 }, .stdout = "skipped\n", .duration_us = 5, .outputs = &.{} };
}

/// A test killed by signal 9.
pub fn killed(_: *Fake, _: executor.Request) executor.Finished {
    return .{ .status = .{ .signaled = 9 }, .stderr = "killed\n", .duration_us = 60, .outputs = &.{} };
}

/// A test that ran out of time.
pub fn slow(_: *Fake, _: executor.Request) executor.Finished {
    return .{ .status = .timed_out, .stdout = "still going\n", .duration_us = 9_000_000, .outputs = &.{} };
}

/// Passes at its first run, fails after.
pub fn passesFirst(f: *Fake, req: executor.Request) executor.Finished {
    return if (f.runs == 0) passes(f, req) else fails(f, req);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The repository.

/// A repository in memory, its targets built by the target job into the store, and the graph of those built.
pub const Kit = struct {
    a: Allocator,
    mem: *tree.MemTree,
    m: *MemStore,
    /// The sandbox of the builds: the targets of the repository run no process.
    builds: *Fake,
    /// The sandbox of the tests.
    fake: *Fake,
    /// In place of `builds` and `fake` when set: a sandbox that runs the commands (npm_node_test.zig's).
    build_sandbox: ?executor.Sandbox = null,
    test_sandbox: ?executor.Sandbox = null,
    /// What fetches the builds' `download_file` actions; with none they are refused.
    fetcher: ?executor.Fetcher = null,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    /// The key of each target built, which a later job is given for its dependencies.
    keys: std.ArrayList(target_job.DepKey) = .empty,
    /// Each target built, by its label as the tests write it (`//t:t1`).
    nodes: std.ArrayList(Named) = .empty,
    /// The providers of each target built, by the SHA-256 of their blob.
    providers: std.ArrayList(Provided) = .empty,

    pub const Named = struct { short: []const u8, node: Node };
    const Provided = struct { sha256: Digest, collection: *const analysis.Collection };

    /// A kit over `fs`, the store `m` (made here when null), and every target of `t/RULES` built.
    pub fn init(a: Allocator, fs: []const [2][]const u8, m: ?*MemStore) !*Kit {
        const k = try empty(a, fs, m);
        try k.build("//t:tool", "tool", &.{}, &.{});
        for ([_][]const u8{ "//t:t1", "//t:t2", "//t:t3", "//t:junit" }) |x| try k.build(x, "check", &.{"//t:tool"}, &.{});
        try k.build("//t:all", "test_suite", &.{ "//t:t1", "//t:t2" }, &.{});
        try k.build("//t:outer", "test_suite", &.{ "//t:all", "//t:t1", "//t:t3" }, &.{});
        try k.build("//t:mixed", "test_suite", &.{ "//t:t1", "//t:tool" }, &.{});
        try k.build("//t:lib", "lib", &.{}, &.{ "//t:t2", "//t:all" });
        try k.build("//t:bare", "lib", &.{}, &.{});
        return k;
    }

    /// A kit over `fs` (RULES.toml first) and the store `m` (made here when null), with nothing built.
    pub fn empty(a: Allocator, fs: []const [2][]const u8, m: ?*MemStore) !*Kit {
        const mem = try a.create(tree.MemTree);
        mem.* = try tree.MemTree.init(a);
        for (fs) |x| try mem.addFile(x[0], x[1]);
        const k = try a.create(Kit);
        const s = m orelse blk: {
            const n = try a.create(MemStore);
            n.* = .{ .a = a };
            break :blk n;
        };
        const builds = try a.create(Fake);
        builds.* = .{};
        const fake = try a.create(Fake);
        fake.* = .{};
        const rules = try a.create(rules_toml.Rules);
        var rf: rules_toml.Refusal = .{};
        rules.* = try rules_toml.load(a, "RULES.toml", fs[0][1], &rf);
        var lf: labels.Failure = .{};
        const resolver = try a.create(labels.Resolver);
        resolver.* = try labels.Resolver.init(a, rules, &lf);
        k.* = .{ .a = a, .mem = mem, .m = s, .builds = builds, .fake = fake, .rules = rules, .resolver = resolver };
        return k;
    }

    /// Builds `target` (of the rule `rule`, its dependencies `deps` built before it) and keeps it, with the targets of its `tests`
    /// attribute `tests`. A name of `deps` or `tests` not built yet stays as it is written.
    pub fn build(k: *Kit, target: []const u8, rule: []const u8, deps: []const []const u8, tests: []const []const u8) !void {
        return k.buildOn(target, "//cfg:linux", rule, deps, tests);
    }

    /// `build`, the target configured for the platform `platform`: `//cfg:exec` gives a target the label an `exec_dep` names it by.
    pub fn buildOn(k: *Kit, target: []const u8, platform: []const u8, rule: []const u8, deps: []const []const u8, tests: []const []const u8) !void {
        const o = try k.job(target, platform);
        if (o != .built) {
            if (o == .refused) std.debug.print("refused: {s}\n", .{o.refused.message});
            return error.TestUnexpectedResult;
        }
        const b = o.built;
        try k.keys.append(k.a, .{ .label = b.label, .key = b.record.key });
        try k.providers.append(k.a, .{ .sha256 = b.record.providers.sha256, .collection = b.providers });
        var outputs: std.ArrayList([]const ac.Output) = .empty;
        try outputs.append(k.a, b.record.outputs);
        for (deps) |d| try outputs.appendSlice(k.a, k.node(d).outputs);
        try k.nodes.append(k.a, .{ .short = target, .node = .{
            .label = b.label,
            .rule = rule,
            .key = b.record.key,
            .providers = b.providers,
            .deps = try k.labelsOf(deps),
            .tests = try k.labelsOf(tests),
            .outputs = outputs.items,
        } });
    }

    /// The outcome of the target job of `target` on `platform`, given the keys of the targets built so far; one whose key is refused is
    /// that refusal.
    pub fn job(k: *Kit, target: []const u8, platform: []const u8) !target_job.Outcome {
        var failure: target_job.Failure = .{};
        const keyed = try target_job.finalKey(k.a, k.jobInputs(target, platform, undefined), &failure);
        if (keyed == .refused) return .{ .refused = keyed.refused };
        return target_job.run(k.a, k.jobInputs(target, platform, keyed.key.digest), &failure);
    }

    fn jobInputs(k: *Kit, target: []const u8, platform: []const u8, expected: Digest) target_job.Inputs {
        return .{
            .tree = k.mem.tree(),
            .store = k.m.store(),
            .target = target,
            .platform = platform,
            .who = trusted,
            .expected = expected,
            .deps = k.keys.items,
            .engine = "engine 1",
            .project_root = "/project",
            .sandbox = k.build_sandbox orelse k.builds.sandbox(),
            .providers = .{ .ctx = k, .read = readProviders },
            .executor = .{ .fetcher = k.fetcher },
        };
    }

    /// The collection of the blob `bytes`, as a reader of the provider format would make it (a copy of the one kept).
    fn readProviders(ctx: *anyopaque, a: Allocator, _: labels.ConfiguredLabel, bytes: []const u8) Allocator.Error!?*const analysis.Collection {
        const k: *Kit = @ptrCast(@alignCast(ctx));
        const d = sha(bytes);
        for (k.providers.items) |e| if (std.mem.eql(u8, &e.sha256, &d)) {
            const c = try a.create(analysis.Collection);
            c.* = e.collection.*;
            return c;
        };
        return null;
    }

    /// The configured labels of the targets `shorts` name: a target not built keeps its name.
    fn labelsOf(k: *Kit, shorts: []const []const u8) ![]const []const u8 {
        const out = try k.a.alloc([]const u8, shorts.len);
        for (shorts, out) |s, *o| o.* = if (k.find(s)) |n| n.label else s;
        return out;
    }

    /// Keeps `n` as the target `short`, as if it had been built: a node a test shapes by hand.
    pub fn put(k: *Kit, short: []const u8, n: Node) !void {
        try k.nodes.append(k.a, .{ .short = short, .node = n });
    }

    pub fn find(k: *const Kit, short: []const u8) ?Node {
        for (k.nodes.items) |n| if (std.mem.eql(u8, n.short, short)) return n.node;
        return null;
    }

    /// The node of the target built as `short`.
    pub fn node(k: *const Kit, short: []const u8) Node {
        return k.find(short).?;
    }

    /// The configured label of the target built as `short`.
    pub fn label(k: *const Kit, short: []const u8) []const u8 {
        return k.node(short).label;
    }

    /// Builds the target `//o:<name>` of the rule `odd` unless it is built, and gives its node.
    pub fn odd(k: *Kit, name: []const u8) !Node {
        const short = try std.fmt.allocPrint(k.a, "//o:{s}", .{name});
        if (k.find(short)) |n| return n;
        try k.build(short, "odd", &.{}, &.{});
        return k.node(short);
    }

    pub fn graph(k: *Kit) selection.Graph {
        return .{ .ctx = k, .get = get };
    }

    fn get(ctx: *anyopaque, l: []const u8) ?Node {
        const k: *Kit = @ptrCast(@alignCast(ctx));
        for (k.nodes.items) |n| if (std.mem.eql(u8, n.node.label, l)) return n.node;
        return null;
    }

    /// The runner's inputs for `who`, over the kit's store, sandbox and graph.
    pub fn inputs(k: *Kit, who: runner.Who) runner.Inputs {
        return .{
            .store = k.m.store(),
            .who = who,
            .sandbox = k.test_sandbox orelse k.fake.sandbox(),
            .tree = k.mem.tree(),
            .resolver = k.resolver,
            .graph = k.graph(),
        };
    }

    /// Runs the tests of the targets `shorts` with `in`.
    pub fn runWith(k: *Kit, in: runner.Inputs, shorts: []const []const u8) !runner.Outcome {
        var failure: runner.Failure = .{};
        return runner.run(k.a, in, try k.labelsOf(shorts), &failure);
    }

    /// Runs the tests of the targets `shorts` for `who`, which must give a report.
    pub fn report(k: *Kit, who: runner.Who, shorts: []const []const u8) !runner.Report {
        return reportOf(try k.runWith(k.inputs(who), shorts));
    }
};

/// The report of `o`, which must be one.
pub fn reportOf(o: runner.Outcome) !runner.Report {
    if (o == .refused) {
        std.debug.print("refused: {s}\n", .{o.refused});
        return error.TestUnexpectedResult;
    }
    return o.report;
}

/// The run of the result `r`, which must have run or been found.
pub fn doneOf(r: runner.Result) !runner.Done {
    if (r.outcome == .refused) {
        std.debug.print("refused: {s}\n", .{r.outcome.refused});
        return error.TestUnexpectedResult;
    }
    return r.outcome.done;
}

pub fn expectContains(hay: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, hay, needle) == null) {
        std.debug.print("`{s}` does not contain `{s}`\n", .{ hay, needle });
        return error.TestExpectedEqual;
    }
}

/// A coverage build counts how often each block ran in one byte that wraps, so a block a sweep runs 256 times reads as one that did not
/// run. A counter that is not zero is set to one here, after each run of a sweep (as engine/job's kit does). In a build without the
/// counters this does nothing.
pub fn saturateCounters() void {
    @disableInstrumentation();
    if (!@import("builtin").fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}

test "kit: every target of the repository is built, and a suite's member is its configured label" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try Kit.init(ar.allocator(), &files, null);
    try t.expectEqual(@as(usize, 10), k.nodes.items.len);
    try t.expectEqualStrings(k.label("//t:t1"), k.node("//t:all").deps[0]);
    try t.expectEqual(@as(usize, 0), k.builds.runs);
}
