//! What the tests of the local runner share: a repository (RULES.toml, the prelude, the platforms and packages of rules that compile, link,
//! run, test and download), kept in memory or in a scratch directory; a store in memory that can fail its calls, or in a scratch directory;
//! a sandbox that counts its runs and answers by the first word of the command; a host that logs what it is asked and emulates a child
//! `buildrules job-build` by running the target job in this process over a table of analyses of its own, as a child that holds no table
//! does; and a fetcher over a fake `Http` that records each URL.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const graph = @import("buck2_graph").graph;
const tree = @import("tree");
const labels = @import("labels");
const events = @import("events");
const job = @import("job");
const executor = job.executor;
const target_job = job.target_job;
const runner = @import("runner");
const fetch = @import("fetch");
const local = @import("local.zig");
const analyses = @import("analyses.zig");
const t = std.testing;

// ---------------------------------------------------------------------------------------------------------------------------------
// The repository.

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
    \\[[platform_detectors]]
    \\path = "."
    \\platform = "linux"
    \\
;

/// RULES.toml with no platform detector: a target is built for `--platform` or for the `default_target_platform` it names.
pub const rules_no_detector_src =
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

/// RULES.toml with the config key `rerun` declared.
pub const rules_rerun_src = rules_src ++
    \\
    \\[config.rerun]
    \\type = "string"
    \\default = "r1"
    \\doc = "Change it to run the tests again."
    \\
;

/// RULES.toml with the config key `rerun` declared as an integer: the key a test reads must be a string.
pub const rules_rerun_int_src = rules_src ++
    \\
    \\[config.rerun]
    \\type = "int"
    \\default = 1
    \\doc = "Not a string."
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

/// The rules of package `p`: `lib` compiles its source with one `run`; `app` writes a note and links its dependencies' objects with one
/// `run`, and gives a `RunInfo` that runs its output; `bad` runs a command that fails; `dirs` makes a directory output and gives one of
/// its entries as a sub-target; `check` is a test whose command's first word is its `verdict`; `suite` groups tests; `fwd` forwards a
/// dependency's default output; `bare` gives a `DefaultInfo` with nothing in it; `ask` is a rule whose one output is a pinned download.
pub const defs_bzl =
    \\Info = provider(fields = ["out"])
    \\def _lib(ctx):
    \\    out = ctx.actions.declare_output(ctx.label.name + ".o")
    \\    ctx.actions.run(cmd_args("cc", "-c", ctx.attrs.src, "-o", out.as_output()), category = "cc", identifier = ctx.label.name)
    \\    return [DefaultInfo(default_output = out), Info(out = out)]
    \\lib = rule(impl = _lib, attrs = {"src": attrs.source()})
    \\def _app(ctx):
    \\    note = ctx.actions.write("note.txt", "linked by " + ctx.label.name)
    \\    out = ctx.actions.declare_output("app")
    \\    ctx.actions.run(cmd_args("ld", [d[Info].out for d in ctx.attrs.deps], note, "-o", out.as_output()), category = "ld")
    \\    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out, "--flag"))]
    \\app = rule(impl = _app, attrs = {"deps": attrs.list(attrs.dep())})
    \\def _bad(ctx):
    \\    out = ctx.actions.declare_output("bad.o")
    \\    ctx.actions.run(cmd_args("false", out.as_output()), category = "bad")
    \\    return [DefaultInfo(default_output = out), Info(out = out)]
    \\bad = rule(impl = _bad, attrs = {})
    \\def _dirs(ctx):
    \\    d = ctx.actions.declare_output("d", dir = True)
    \\    ctx.actions.run(cmd_args("mk", d.as_output()), category = "mk")
    \\    return [DefaultInfo(default_output = d, sub_targets = {"content": [DefaultInfo(default_output = d.project("content"))]})]
    \\dirs = rule(impl = _dirs, attrs = {})
    \\def _check(ctx):
    \\    note = ctx.actions.write(ctx.label.name + ".case", "case " + ctx.label.name)
    \\    return [
    \\        DefaultInfo(default_output = note),
    \\        ExternalRunnerTestInfo(type = "custom", command = [ctx.attrs.verdict, note], labels = []),
    \\    ]
    \\check = rule(impl = _check, attrs = {"verdict": attrs.string(default = "pass")})
    \\def _suite(ctx):
    \\    return [DefaultInfo()]
    \\test_suite = rule(impl = _suite, attrs = {"deps": attrs.list(attrs.dep(), default = [])})
    \\def _fwd(ctx):
    \\    return [DefaultInfo(default_outputs = ctx.attrs.dep[DefaultInfo].default_outputs)]
    \\fwd = rule(impl = _fwd, attrs = {"dep": attrs.dep()})
    \\def _bare(ctx):
    \\    return [DefaultInfo()]
    \\bare = rule(impl = _bare, attrs = {})
    \\def _src(ctx):
    \\    return [DefaultInfo(default_output = ctx.attrs.src)]
    \\src = rule(impl = _src, attrs = {"src": attrs.source()})
    \\
;

pub const p_build =
    \\load("//p:defs.bzl", "lib", "app", "bad", "dirs", "check", "test_suite", "fwd", "bare", "src")
    \\lib(name = "a", src = "a.c")
    \\lib(name = "b", src = "b.c")
    \\app(name = "app", deps = [":a", ":b"])
    \\bad(name = "bad")
    \\app(name = "over_bad", deps = [":bad"])
    \\dirs(name = "dirs")
    \\check(name = "good_test", verdict = "pass")
    \\check(name = "bad_test", verdict = "fail")
    \\check(name = "slow_test", verdict = "slow")
    \\check(name = "skip_test", verdict = "skip")
    \\test_suite(name = "suite", deps = [":good_test", ":bad_test"])
    \\fwd(name = "fwd", dep = ":a")
    \\bare(name = "bare")
    \\src(name = "source", src = "a.c")
    \\
;

/// The repository of most tests.
pub const files = [_][2][]const u8{
    .{ "RULES.toml", rules_src },
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "cfg/RULES", cfg_build },
    .{ "p/defs.bzl", defs_bzl },
    .{ "p/RULES", p_build },
    .{ "p/a.c", "int a;\n" },
    .{ "p/b.c", "int b;\n" },
    .{ "q/RULES", "load(\"//p:defs.bzl\", \"lib\")\nlib(name = \"c\", src = \"c.c\")\n" },
    .{ "q/c.c", "int c;\n" },
};

/// `files` with the file `path` given other contents, or added.
pub fn filesWith(a: Allocator, path: []const u8, content: []const u8) ![]const [2][]const u8 {
    var out: std.ArrayList([2][]const u8) = .empty;
    var found = false;
    for (files) |f| {
        if (std.mem.eql(u8, f[0], path)) {
            found = true;
            try out.append(a, .{ path, content });
        } else try out.append(a, f);
    }
    if (!found) try out.append(a, .{ path, content });
    return out.items;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Where the repository is.

/// A repository the runner reads through a tree: in memory (`mem`), or in a scratch directory (`dir`).
pub const Checkout = struct {
    tree: tree.Tree,
    /// The project's root as the runner is told it.
    root: []const u8,
    mem: ?*tree.MemTree = null,
    disk: ?*tree.DirTree = null,

    /// A repository of `fs` in memory.
    pub fn memory(a: Allocator, fs: []const [2][]const u8) !Checkout {
        const m = try a.create(tree.MemTree);
        m.* = try tree.MemTree.init(a);
        for (fs) |f| try m.addFile(f[0], f[1]);
        return .{ .tree = m.tree(), .root = "/project", .mem = m };
    }

    /// A repository of `fs` in the scratch directory `tmp` (opened with `iterate`).
    pub fn onDisk(a: Allocator, tmp: *t.TmpDir, fs: []const [2][]const u8) !Checkout {
        for (fs) |f| try put(tmp.dir, f[0], f[1]);
        const d = try a.create(tree.DirTree);
        d.* = tree.DirTree.init(tmp.dir);
        return .{ .tree = d.tree(), .root = try tmp.dir.realpathAlloc(a, "."), .disk = d };
    }
};

/// Writes `bytes` to `path` of `dir`, making the directories above it.
pub fn put(dir: std.fs.Dir, path: []const u8, bytes: []const u8) !void {
    if (std.fs.path.dirname(path)) |d| try dir.makePath(d);
    try dir.writeFile(.{ .sub_path = path, .data = bytes });
}

/// Objects in memory. With `fail_at`, the call of that number (from 0) and every call after it fail with `error.Transport`.
pub const MemStore = struct {
    a: Allocator,
    objects: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    calls: usize = 0,
    fail_at: ?usize = null,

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
        return gpa.dupe(u8, m.objects.get(key) orelse return error.NotFound);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        const m = of(ctx);
        try m.call();
        const bytes = m.objects.get(key) orelse return error.NotFound;
        const from = std.math.cast(usize, offset) orelse return error.ShortRead;
        if (from > bytes.len or buf.len > bytes.len - from) return error.ShortRead;
        @memcpy(buf, bytes[from..][0..buf.len]);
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

    /// The number of objects whose key has `part` in it.
    pub fn count(m: *MemStore, part: []const u8) usize {
        var n: usize = 0;
        for (m.objects.keys()) |k| {
            if (std.mem.indexOf(u8, k, part) != null) n += 1;
        }
        return n;
    }

    /// Loses the object `key`.
    pub fn remove(m: *MemStore, key: []const u8) void {
        _ = m.objects.orderedRemove(key);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// The sandbox, the clock and the network.

pub fn sha(bytes: []const u8) [32]u8 {
    var d: [32]u8 = undefined;
    Sha256.hash(bytes, &d, .{});
    return d;
}

pub fn hex(d: [32]u8) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

/// A sandbox in memory. It counts its runs. It answers by the first word of the command: `false` exits 3 with a log and no output, `pass`
/// exits 0, `fail` exits 1 with a log, `skip` exits 77, `slow` runs out of time; any other writes, for each output, a file that holds the
/// command and the digest of each input (a directory output holds that file and a link to it).
pub const Sandbox = struct {
    runs: usize = 0,
    /// The first word of the command of each run.
    words: std.ArrayList([]const u8) = .empty,
    a: Allocator,

    pub fn sandbox(s: *Sandbox) executor.Sandbox {
        return .{ .ctx = s, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = run };

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const s: *Sandbox = @ptrCast(@alignCast(ctx));
        s.runs += 1;
        const word = req.argv[0];
        try s.words.append(s.a, try s.a.dupe(u8, word));
        const outs = try a.alloc(executor.Produced, req.outputs.len);
        if (std.mem.eql(u8, word, "false")) {
            @memset(outs, .missing);
            return .{ .status = .{ .exited = 3 }, .stdout = "partial\n", .stderr = "boom\n", .outputs = outs };
        }
        if (std.mem.eql(u8, word, "pass")) return .{ .status = .{ .exited = 0 }, .stdout = "ok\n", .outputs = outs };
        if (std.mem.eql(u8, word, "fail")) return .{ .status = .{ .exited = 1 }, .stdout = "out\n", .stderr = "err\n", .outputs = outs };
        if (std.mem.eql(u8, word, "skip")) return .{ .status = .{ .exited = 77 }, .outputs = outs };
        if (std.mem.eql(u8, word, "slow")) return .{ .status = .timed_out, .outputs = outs };
        for (req.outputs, outs) |o, *p| {
            const text = try echoText(a, req, o.path);
            p.* = if (o.type == .directory) .{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{
                .{ .name = "content", .node = .{ .file = .{ .mode = 0o755, .bytes = text } } },
                .{ .name = "link", .node = .{ .symlink = "content" } },
                .{ .name = "sub", .node = .{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{
                    .{ .name = "inner", .node = .{ .file = .{ .mode = 0o644, .bytes = "inner" } } },
                }) } } },
            }) } } else .{ .file = .{ .mode = 0o644, .bytes = text } };
        }
        return .{ .status = .{ .exited = 0 }, .stdout = "echoed\n", .duration_us = 7, .outputs = outs };
    }

    /// The text an output holds: its path, the command, and each input's path and digest.
    fn echoText(a: Allocator, req: executor.Request, path: []const u8) ![]const u8 {
        var buf: std.ArrayList(u8) = .empty;
        try buf.appendSlice(a, path);
        for (req.argv) |arg| try buf.print(a, " {s}", .{arg});
        for (req.inputs) |in| {
            const d: [32]u8 = switch (in.what) {
                .file => |b| b.sha256,
                .directory => |x| x,
                .symlink => |s| sha(s),
            };
            try buf.print(a, " {s}={s}", .{ in.path, &hex(d) });
        }
        return buf.items;
    }
};

/// A clock that is a counter: each reading is one more microsecond.
pub const Clock = struct {
    n: u64 = 0,

    pub fn clock(c: *Clock) events.writer.Clock {
        return .{ .ctx = c, .now_us = now };
    }

    fn now(ctx: *anyopaque) u64 {
        const c: *Clock = @ptrCast(@alignCast(ctx));
        c.n += 1;
        return c.n;
    }
};

/// The network: records each URL asked, answers `body` for the one URL it knows and refuses every other.
pub const Net = struct {
    a: Allocator,
    known: []const u8 = "",
    body: []const u8 = "",
    urls: std.ArrayList([]const u8) = .empty,
    fetch_state: fetch.Fetch = undefined,

    pub fn fetcher(n: *Net) executor.Fetcher {
        n.fetch_state = .{ .http = .{ .ctx = n, .vtable = &vtable } };
        return n.fetch_state.fetcher();
    }

    const vtable = fetch.Http.VTable{ .get = get };

    fn get(ctx: *anyopaque, url: []const u8, _: u64, sink: fetch.Sink, status: *u16) anyerror!void {
        const n: *Net = @ptrCast(@alignCast(ctx));
        try n.urls.append(n.a, try n.a.dupe(u8, url));
        if (!std.mem.eql(u8, url, n.known)) {
            status.* = 404;
            return error.HttpStatus;
        }
        status.* = 200;
        try sink.write(n.body);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// The host.

/// One thing the runner had the host write.
pub const Place = struct {
    path: []const u8,
    what: local.Placed,
};

/// What a child that is not run answers.
pub const Forced = struct { code: ?u8, stdout: []const u8 = "", stderr: []const u8 = "" };

const Pending = struct { id: u32, argv: []const []const u8 };

/// The machine, in memory. Its children are run when they are waited for.
pub const Host = struct {
    a: Allocator,
    store: graph.ObjectStore,
    sandbox: executor.Sandbox,
    /// What the host's `Opened.why` gives: null, a sandbox that says nothing of a failure.
    sandbox_why: ?*const []const u8 = null,
    co: Checkout,
    clock: events.writer.Clock,
    fetcher: ?executor.Fetcher = null,
    /// The directory `open` was given, and how many times it was asked to open.
    opened_dir: ?[]const u8 = null,
    opens: usize = 0,
    places: std.ArrayList(Place) = .empty,
    /// The argv of each child started, and the order of what the host was asked: `start` and `wait`.
    argvs: std.ArrayList([]const []const u8) = .empty,
    ops: std.ArrayList([]const u8) = .empty,
    pending: std.ArrayList(Pending) = .empty,
    next_id: u32 = 1,
    /// Every child answers this, and runs nothing.
    forced: ?Forced = null,
    fail_open: bool = false,
    fail_place: bool = false,
    fail_start: bool = false,
    fail_wait: bool = false,
    /// A child that ends with the id of another (the host's mistake).
    wrong_id: bool = false,

    pub const engine = "engine 1";

    pub fn host(h: *Host) local.Host {
        return .{ .ctx = h, .vtable = &vtable };
    }

    const vtable = local.Host.VTable{ .open = open, .place = place, .start = start, .wait = wait };

    fn of(ctx: *anyopaque) *Host {
        return @ptrCast(@alignCast(ctx));
    }

    fn open(ctx: *anyopaque, _: Allocator, dir: ?[]const u8) anyerror!local.Opened {
        const h = of(ctx);
        h.opens += 1;
        h.opened_dir = dir;
        if (h.fail_open) return error.StoreDirectory;
        return .{ .store = h.store, .path = "STORE", .sandbox = h.sandbox, .why = h.sandbox_why };
    }

    fn place(ctx: *anyopaque, _: Allocator, path: []const u8, what: local.Placed) anyerror!void {
        const h = of(ctx);
        if (h.fail_place) return error.DiskFull;
        const kept: local.Placed = switch (what) {
            .file => |f| .{ .file = .{ .bytes = try h.a.dupe(u8, f.bytes), .executable = f.executable } },
            .directory => .directory,
            .symlink => |s| .{ .symlink = try h.a.dupe(u8, s) },
        };
        try h.places.append(h.a, .{ .path = try h.a.dupe(u8, path), .what = kept });
    }

    fn start(ctx: *anyopaque, _: Allocator, argv: []const []const u8) anyerror!u32 {
        const h = of(ctx);
        if (h.fail_start) return error.NoProcess;
        const kept = try h.a.alloc([]const u8, argv.len);
        for (argv, kept) |x, *o| o.* = try h.a.dupe(u8, x);
        try h.argvs.append(h.a, kept);
        const id = h.next_id;
        h.next_id += 1;
        try h.pending.append(h.a, .{ .id = id, .argv = kept });
        try h.ops.append(h.a, try std.fmt.allocPrint(h.a, "start {s}", .{flag(kept, "--target") orelse "?"}));
        return id;
    }

    fn wait(ctx: *anyopaque, a: Allocator) anyerror!local.Ended {
        const h = of(ctx);
        if (h.fail_wait) return error.NoProcess;
        const p = h.pending.orderedRemove(0);
        try h.ops.append(h.a, "wait");
        var ended = try h.child(a, p.argv);
        ended.id = if (h.wrong_id) p.id + 1000 else p.id;
        return ended;
    }

    /// The value of the flag `name` of `argv`, or null.
    pub fn flag(argv: []const []const u8, name: []const u8) ?[]const u8 {
        var i: usize = 0;
        while (i + 1 < argv.len) : (i += 1) if (std.mem.eql(u8, argv[i], name)) return argv[i + 1];
        return null;
    }

    /// Runs the child `argv` describes, as `buildrules job-build` runs it: the target job, over a table of analyses of its own.
    fn child(h: *Host, a: Allocator, argv: []const []const u8) anyerror!local.Ended {
        if (h.forced) |f| return .{ .id = 0, .code = f.code, .stdout = f.stdout, .stderr = f.stderr };
        const w = h.a;
        const deps = try depsOf(w, argv);
        var expected: [32]u8 = undefined;
        _ = try std.fmt.hexToBytes(&expected, flag(argv, "--key") orelse return error.MissingFlag);
        const key_hex = hex(expected);
        var stream: events.Writer = .{
            .store = h.store,
            .request = .{ .name = flag(argv, "--request") orelse return error.MissingFlag },
            .job = .{ .name = &key_hex },
            .clock = h.clock,
        };
        const in: target_job.Inputs = .{
            .tree = h.co.tree,
            .store = h.store,
            .target = flag(argv, "--target") orelse return error.MissingFlag,
            .platform = flag(argv, "--platform") orelse return error.MissingFlag,
            .who = local.who,
            .expected = expected,
            .deps = deps,
            .engine = flag(argv, "--engine") orelse return error.MissingFlag,
            .project_root = flag(argv, "--tree") orelse return error.MissingFlag,
            .sandbox = h.sandbox,
            .providers = undefined,
            .executor = .{ .fetcher = h.fetcher },
            .events = &stream,
        };
        // The child holds no table: its dependencies' providers are analysed from their keys.
        var table = analyses.Analyses.init(w, in);
        var with = in;
        with.providers = table.providers();
        var failure: target_job.Failure = .{};
        const outcome = try target_job.run(w, with, &failure);
        return switch (outcome) {
            .hit => |x| .{ .id = 0, .code = 0, .stdout = try std.fmt.allocPrint(a, "hit {s} shared\n", .{&hex(x.digest)}), .stderr = "" },
            .built => |x| .{ .id = 0, .code = 0, .stdout = try std.fmt.allocPrint(a, "built {s} shared {s} ran {d}\n", .{ &hex(x.digest), @tagName(x.put), x.ran }), .stderr = "" },
            .failed => |x| .{ .id = 0, .code = 1, .stdout = "", .stderr = try std.fmt.allocPrint(a, "buildrules: job-build: action `{s}` failed\n", .{x.action}) },
            .pending => .{ .id = 0, .code = 1, .stdout = "", .stderr = "buildrules: job-build: pending\n" },
            .refused => |x| .{ .id = 0, .code = if (x.kind == .key_mismatch) 2 else 1, .stdout = "", .stderr = try std.fmt.allocPrint(a, "buildrules: job-build: {s}\n", .{x.message}) },
        };
    }

    /// How many children were started.
    pub fn starts(h: *const Host) usize {
        return h.argvs.items.len;
    }

    /// The number of `wait` calls.
    pub fn waits(h: *const Host) usize {
        var n: usize = 0;
        for (h.ops.items) |o| {
            if (std.mem.eql(u8, o, "wait")) n += 1;
        }
        return n;
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// A runner over it.

/// The runner's parts: a host over a store and a checkout, and a `Local` made over it. It does not move once `init` made it.
pub const Setup = struct {
    a: Allocator,
    sandbox: *Sandbox,
    clock: *Clock,
    host: *Host,
    l: local.Local,

    pub const Options = struct {
        /// The store; null: a fresh one in memory.
        store: ?graph.ObjectStore = null,
        fetcher: ?executor.Fetcher = null,
        /// The id of the request: the events go under it.
        request: []const u8 = "req1",
        /// The allocator `Local` allocates what it keeps from.
        gpa: ?Allocator = null,
    };

    pub fn init(s: *Setup, a: Allocator, co: Checkout, opts: Options) !void {
        const sb = try a.create(Sandbox);
        sb.* = .{ .a = a };
        const clock = try a.create(Clock);
        clock.* = .{};
        const st: graph.ObjectStore = opts.store orelse blk: {
            const m = try a.create(MemStore);
            m.* = .{ .a = a };
            break :blk m.store();
        };
        const h = try a.create(Host);
        h.* = .{ .a = a, .store = st, .sandbox = sb.sandbox(), .co = co, .clock = clock.clock(), .fetcher = opts.fetcher };
        s.* = .{
            .a = a,
            .sandbox = sb,
            .clock = clock,
            .host = h,
            .l = local.Local.init(.{
                .gpa = opts.gpa orelse t.allocator,
                .tree = co.tree,
                .project_root = co.root,
                .host = h.host(),
                .fetcher = opts.fetcher,
                .clock = clock.clock(),
                .engine = Host.engine,
                .program = "buildrules",
                .request = try events.writer.Id.init(opts.request),
            }),
        };
    }

    pub fn deinit(s: *Setup) void {
        s.l.deinit();
    }

    pub fn rn(s: *Setup) runner.Runner {
        return s.l.runner();
    }
};

/// The pattern of the target `package:name` of the root cell.
pub fn target(package_path: []const u8, name: []const u8) labels.Pattern {
    return .{ .target = .{ .cell = "root", .package = package_path, .name = name } };
}

/// The pattern of the target with sub-targets.
pub fn targetSub(package_path: []const u8, name: []const u8, sub: []const []const u8) labels.Pattern {
    return .{ .target = .{ .cell = "root", .package = package_path, .name = name, .sub = sub } };
}

/// The pattern of every target of the package.
pub fn pkg(path: []const u8) labels.Pattern {
    return .{ .package = .{ .cell = "root", .path = path } };
}

/// The pattern of every target below the directory.
pub fn below(path: []const u8) labels.Pattern {
    return .{ .recursive = .{ .cell = "root", .path = path } };
}

/// The platform `//cfg:linux`.
pub const linux: labels.Label = .{ .cell = "root", .package = "cfg", .name = "linux" };

/// A request of `verb` over `patterns`, for `//cfg:linux` unless it says otherwise.
pub fn requestOf(verb: runner.Verb, patterns: []const labels.Pattern) runner.Request {
    return .{ .verb = verb, .patterns = patterns, .platform = linux };
}

/// Begins `rq` on `r`, builds each of its patterns and ends it; gives the batch of each pattern.
pub fn buildAll(a: Allocator, r: runner.Runner, rq: *const runner.Request) ![]const runner.Batch {
    _ = try r.begin(a, rq);
    const out = try a.alloc(runner.Batch, rq.patterns.len);
    for (rq.patterns, out) |p, *o| o.* = try r.build(a, p);
    try r.end(a);
    return out;
}

/// The status of the target named `label` among the targets of `b`.
pub fn statusOf(b: runner.Batch, label: []const u8) !runner.Status {
    for (b.targets) |x| if (std.mem.eql(u8, x.label, label)) return x.status;
    std.debug.print("no target {s} in the batch\n", .{label});
    return error.TestUnexpectedResult;
}

pub fn expectContains(hay: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, hay, needle) == null) {
        std.debug.print("`{s}` does not contain `{s}`\n", .{ hay, needle });
        return error.TestExpectedEqual;
    }
}

/// A coverage build counts how often each block ran in one byte that wraps, so a block a sweep runs 256 times reads as one that did not
/// run. A counter that is not zero is set to one here, after each run of a sweep. In a build without the counters this does nothing.
pub fn saturateCounters() void {
    @disableInstrumentation();
    if (!@import("builtin").fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}

/// The place of the output at `path` (a suffix of the path it was written at) among what the host was asked to write, or null.
pub fn placedAt(h: *const Host, suffix: []const u8) ?Place {
    for (h.places.items) |p| if (std.mem.endsWith(u8, p.path, suffix)) return p;
    return null;
}

/// How many writes the host was asked for at a path that ends in `suffix`.
pub fn placedCount(h: *const Host, suffix: []const u8) usize {
    var n: usize = 0;
    for (h.places.items) |p| {
        if (std.mem.endsWith(u8, p.path, suffix)) n += 1;
    }
    return n;
}

/// The lines of the events of the request `id` that the store holds, as `buildrules log` prints them, and the summary line.
pub fn logOf(a: Allocator, store: graph.ObjectStore, id: []const u8) ![]const u8 {
    var f = events.Follower.init(a, store, try events.writer.Id.init(id));
    var out: std.ArrayList(u8) = .empty;
    while (true) {
        const got = try f.poll();
        if (got.len == 0) break;
        for (got) |e| {
            try out.appendSlice(a, try f.line(a, e));
            try out.append(a, '\n');
        }
    }
    try out.appendSlice(a, try f.summary().line(a));
    if (f.done()) try out.appendSlice(a, " (ended)");
    return out.items;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Checks that fail a test with what the runner did, where indexing or unwrapping would end the whole test binary.

/// The key of each `--dep LABEL=HEX` of the argv of a child, in order.
pub fn depsOf(a: Allocator, argv: []const []const u8) ![]target_job.DepKey {
    var deps: std.ArrayList(target_job.DepKey) = .empty;
    var i: usize = 0;
    while (i + 1 < argv.len) : (i += 1) {
        if (!std.mem.eql(u8, argv[i], "--dep")) continue;
        const eq = std.mem.lastIndexOfScalar(u8, argv[i + 1], '=') orelse {
            std.debug.print("--dep {s}: no `=`\n", .{argv[i + 1]});
            return error.TestUnexpectedResult;
        };
        var k: [32]u8 = undefined;
        _ = try std.fmt.hexToBytes(&k, argv[i + 1][eq + 1 ..]);
        try deps.append(a, .{ .label = argv[i + 1][0..eq], .key = k });
    }
    return deps.items;
}

/// Prints each target of `b`: its label, its status and its message, and the summary of its jobs.
pub fn printBatch(b: runner.Batch) void {
    std.debug.print("  {d} target(s); jobs {d}, cached {d}, ran {d}, failed {d}\n", .{ b.targets.len, b.jobs.jobs, b.jobs.cached, b.jobs.ran, b.jobs.failed });
    for (b.targets) |x| std.debug.print("  {s}: {s} ({s})\n", .{ x.label, @tagName(x.status), x.message });
}

/// The batch `i` of `bs`; a test failure that prints how many there are when there is none.
pub fn batchAt(bs: []const runner.Batch, i: usize) !runner.Batch {
    if (i < bs.len) return bs[i];
    std.debug.print("no batch {d}: the request answered {d}\n", .{ i, bs.len });
    return error.TestUnexpectedResult;
}

/// The target `i` of the batch `b`; a test failure that prints the batch when it holds fewer.
pub fn builtAt(b: runner.Batch, i: usize) !runner.Built {
    if (i < b.targets.len) return b.targets[i];
    std.debug.print("no target {d} in the batch:\n", .{i});
    printBatch(b);
    return error.TestUnexpectedResult;
}

/// The target `i` of the batch `i_batch` of `bs`.
pub fn builtOf(bs: []const runner.Batch, i_batch: usize, i: usize) !runner.Built {
    return builtAt(try batchAt(bs, i_batch), i);
}

/// Fails, printing the batch, unless the batch holds `n` targets.
pub fn expectTargets(b: runner.Batch, n: usize) !void {
    if (b.targets.len == n) return;
    std.debug.print("the batch holds {d} target(s), not {d}:\n", .{ b.targets.len, n });
    printBatch(b);
    return error.TestUnexpectedResult;
}

/// Fails, printing the batch, unless the target `i` of `b` ended with `status`.
pub fn expectStatusAt(b: runner.Batch, i: usize, status: runner.Status) !void {
    const x = try builtAt(b, i);
    if (x.status == status) return;
    std.debug.print("target {d} ended {s}, expected {s}:\n", .{ i, @tagName(x.status), @tagName(status) });
    printBatch(b);
    return error.TestUnexpectedResult;
}

/// Fails, printing the batch, unless the target `i` of `b` ended with `message` exactly.
pub fn expectMessageAt(b: runner.Batch, i: usize, message: []const u8) !void {
    const x = try builtAt(b, i);
    if (std.mem.eql(u8, x.message, message)) return;
    std.debug.print("target {d} says `{s}`, expected `{s}`:\n", .{ i, x.message, message });
    printBatch(b);
    return error.TestUnexpectedResult;
}

/// Fails, printing the batch, unless every target of `b` ended with `status` (and `b` holds at least one).
pub fn expectAll(b: runner.Batch, status: runner.Status) !void {
    if (b.targets.len == 0) {
        std.debug.print("the batch holds no target\n", .{});
        return error.TestUnexpectedResult;
    }
    for (b.targets) |x| if (x.status != status) {
        std.debug.print("expected every target {s}:\n", .{@tagName(status)});
        printBatch(b);
        return error.TestUnexpectedResult;
    };
}

/// Fails, printing the batch, unless the summary of the jobs of `b` is `want`.
pub fn expectSummary(b: runner.Batch, want: runner.Summary) !void {
    if (std.meta.eql(b.jobs, want)) return;
    std.debug.print("the jobs are {any}, expected {any}:\n", .{ b.jobs, want });
    printBatch(b);
    return error.TestUnexpectedResult;
}

/// Fails, printing what the host was asked and each batch, unless the host started `n` children.
pub fn expectStarts(h: *const Host, n: usize, bs: []const runner.Batch) !void {
    if (h.starts() == n) return;
    std.debug.print("the host started {d} child(ren), expected {d}; it was asked:\n", .{ h.starts(), n });
    for (h.ops.items) |o| std.debug.print("  {s}\n", .{o});
    for (bs, 0..) |b, i| {
        std.debug.print("batch {d}:\n", .{i});
        printBatch(b);
    }
    return error.TestUnexpectedResult;
}

/// The argv of the child `i` the host started; a test failure that prints what the host was asked when there is none.
pub fn argvOf(h: *const Host, i: usize) ![]const []const u8 {
    if (i < h.argvs.items.len) return h.argvs.items[i];
    std.debug.print("no child {d}: the host started {d}; it was asked:\n", .{ i, h.argvs.items.len });
    for (h.ops.items) |o| std.debug.print("  {s}\n", .{o});
    return error.TestUnexpectedResult;
}

/// The value of the flag `name` of `argv`; a test failure that prints the argv when it has none.
pub fn flagOf(argv: []const []const u8, name: []const u8) ![]const u8 {
    if (Host.flag(argv, name)) |v| return v;
    std.debug.print("no {s} in the argv:", .{name});
    for (argv) |x| std.debug.print(" {s}", .{x});
    std.debug.print("\n", .{});
    return error.TestUnexpectedResult;
}

/// Fails, printing every operation the host was asked, unless the operation `i` was `want`.
pub fn expectOp(h: *const Host, i: usize, want: []const u8) !void {
    if (i < h.ops.items.len and std.mem.eql(u8, h.ops.items[i], want)) return;
    std.debug.print("operation {d} of the host should be `{s}`; it was asked:\n", .{ i, want });
    for (h.ops.items) |o| std.debug.print("  {s}\n", .{o});
    return error.TestUnexpectedResult;
}

/// The word `i` the sandbox ran; a test failure that prints them all when it ran fewer.
pub fn wordAt(s: *const Sandbox, i: usize) ![]const u8 {
    if (i < s.words.items.len) return s.words.items[i];
    std.debug.print("no run {d}: the sandbox ran {d}:", .{ i, s.words.items.len });
    for (s.words.items) |w| std.debug.print(" {s}", .{w});
    std.debug.print("\n", .{});
    return error.TestUnexpectedResult;
}

/// The URL `i` the network was asked for; a test failure that prints them all when it was asked fewer.
pub fn urlAt(n: *const Net, i: usize) ![]const u8 {
    if (i < n.urls.items.len) return n.urls.items[i];
    std.debug.print("no request {d}: the network was asked for {d} URL(s)\n", .{ i, n.urls.items.len });
    return error.TestUnexpectedResult;
}

/// `v`, or a test failure saying `what` was null.
pub fn some(comptime T: type, v: ?T, what: []const u8) !T {
    return v orelse {
        std.debug.print("{s} is null\n", .{what});
        return error.TestUnexpectedResult;
    };
}
