//! job-build, the arms of its answers that the replays of `Harness.run` cannot reach (they run the command with its own sandbox and no
//! command that fails): a command that fails or a sandbox that cannot run, with output streams that fail, is still exit 1 and stores
//! nothing; with memory that runs out at each block the job asks for, a failed command or a refused sandbox ends non-zero with a message
//! and a run that did not run out says what it would, and an untrusted job's answer is its principal's namespace or, where the text of
//! it cannot be made, the namespace's kind alone.

const std = @import("std");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const job_build = @import("job_build.zig");
const job = @import("job");
const client = @import("client");
const events = @import("events");
const fetch = @import("fetch");
const tree = @import("query").tree;
const t = std.testing;

const rules_toml =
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

const prelude_bzl =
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

const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// `note` writes a file; `cc` runs a command.
const defs_bzl =
    \\def _note(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".txt", "note " + ctx.label.name))]
    \\note = rule(impl = _note, attrs = {})
    \\def _cc(ctx):
    \\    out = ctx.actions.declare_output("a.o")
    \\    ctx.actions.run(cmd_args("cc", "-o", out.as_output()), category = "cc")
    \\    return [DefaultInfo(default_output = out)]
    \\cc = rule(impl = _cc, attrs = {})
    \\
;

const p_build =
    \\load("//p:defs.bzl", "note", "cc")
    \\note(name = "n")
    \\cc(name = "c")
    \\
;

/// A harness whose directory holds the repository at `repo/` and an empty store at `store/`.
fn harness() !*kit.Harness {
    const h = try kit.Harness.create();
    try h.put("repo/RULES.toml", rules_toml);
    try h.put("repo/prelude/prelude.bzl", prelude_bzl);
    try h.put("repo/cfg/RULES", cfg_build);
    try h.put("repo/p/defs.bzl", defs_bzl);
    try h.put("repo/p/RULES", p_build);
    try h.tmp.dir.makePath("store");
    return h;
}

/// The key of `target` at the harness's repository, as a caller makes it.
fn keyOf(h: *kit.Harness, target: []const u8) ![64]u8 {
    var dir = try h.tmp.dir.openDir("repo", .{});
    defer dir.close();
    var files = tree.DirTree.init(dir);
    var store_dir = try h.tmp.dir.openDir("store", .{});
    defer store_dir.close();
    var ds = @import("buck2_graph").graph.DirStore.init(h.a(), store_dir);
    var no_ctx: u8 = 0;
    var table = client.analyses.Analyses.init(h.a(), .{
        .tree = files.tree(),
        .store = ds.store(),
        .target = target,
        .platform = "//cfg:linux",
        .who = .{ .principal = .{ .name = "ci" }, .class = .trusted },
        .expected = undefined,
        .deps = &.{},
        .engine = main.version,
        .project_root = "/project",
        .sandbox = .{ .ctx = &no_ctx, .vtable = &.{ .run = undefined } },
        .providers = undefined,
    });
    table.base.providers = table.providers();
    var failure: job.target_job.Failure = .{};
    const k = switch (try job.target_job.finalKey(h.a(), table.base, &failure)) {
        .key => |x| x,
        .refused => |r| {
            std.debug.print("the key of `{s}` was refused: {s}\n", .{ target, r.message });
            return error.TestUnexpectedResult;
        },
    };
    return std.fmt.bytesToHex(k.digest, .lower);
}

/// The job-build flags of `target` with the key `hex`, without the command's name, as a principal of the class `class` says.
fn flags(a: std.mem.Allocator, target: []const u8, hex: []const u8, principal: []const u8, class: []const u8) ![]const []const u8 {
    const argv = [_][]const u8{ "--tree", "repo", "--store", "store", "--target", target, "--platform", "//cfg:linux", "--principal", principal, "--class", class, "--key", hex };
    return a.dupe([]const u8, &argv);
}

fn sha(bytes: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

/// A sandbox that cannot run anything.
const Broken = struct {
    fn sandbox(b: *Broken) job.executor.Sandbox {
        return .{ .ctx = b, .vtable = &.{ .run = run } };
    }

    fn run(_: *anyopaque, _: std.mem.Allocator, _: job.executor.Request) anyerror!job.executor.Finished {
        return error.NoSandbox;
    }
};

/// A sandbox whose command ends as `status` says, having written to stdout and stderr.
const Ends = struct {
    status: job.executor.Status,

    fn sandbox(e: *Ends) job.executor.Sandbox {
        return .{ .ctx = e, .vtable = &.{ .run = run } };
    }

    fn run(ctx: *anyopaque, a: std.mem.Allocator, req: job.executor.Request) anyerror!job.executor.Finished {
        const e: *Ends = @ptrCast(@alignCast(ctx));
        const outs = try a.alloc(job.executor.Produced, req.outputs.len);
        @memset(outs, .missing);
        return .{ .status = e.status, .stdout = "out\n", .stderr = "err\n", .outputs = outs };
    }
};

/// A clock that is a counter: each read is one microsecond after the last.
const Counter = struct {
    us: u64 = 1_000_000,

    fn clock(c: *Counter) events.writer.Clock {
        return .{ .ctx = c, .now_us = now };
    }

    fn now(ctx: *anyopaque) u64 {
        const c: *Counter = @ptrCast(@alignCast(ctx));
        c.us += 1;
        return c.us;
    }
};

/// An `Http` that refuses every connection.
const Network = struct {
    fn http(n: *Network) fetch.Http {
        return .{ .ctx = n, .vtable = &.{ .get = get } };
    }

    fn get(_: *anyopaque, _: []const u8, _: u64, _: fetch.Sink, _: *u16) anyerror!void {
        return error.ConnectionRefused;
    }
};

/// An allocator that fails its `fail_index`th allocation (counting from 0) and never grows a block in place, so that an arena over it asks
/// it for a new block whenever the block it has is full.
const Stingy = struct {
    backing: std.mem.Allocator,
    fail_index: usize,
    asked: usize = 0,
    failed: bool = false,

    fn allocator(s: *Stingy) std.mem.Allocator {
        return .{ .ptr = s, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const s: *Stingy = @ptrCast(@alignCast(ctx));
        const index = s.asked;
        s.asked += 1;
        if (index == s.fail_index) {
            s.failed = true;
            return null;
        }
        return s.backing.rawAlloc(len, alignment, ra);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const s: *Stingy = @ptrCast(@alignCast(ctx));
        s.backing.rawFree(memory, alignment, ra);
    }
};

const Stung = struct { code: u8, failed: bool, out: []const u8, err: []const u8 };

/// The job `argv` over the harness `h` with `sandbox`, its allocator `Stingy` failing the `index`th time it is asked, the store made
/// empty first.
fn runStingy(h: *kit.Harness, argv: []const []const u8, sandbox: ?job.executor.Sandbox, index: usize) !Stung {
    try h.tmp.dir.deleteTree("store");
    try h.tmp.dir.makePath("store");
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    var s: Stingy = .{ .backing = t.allocator, .fail_index = index };
    var c = h.ctx;
    c.a = s.allocator();
    var counter: Counter = .{};
    var refusing: Network = .{};
    const code = job_build.runWith(&c, argv, main.version, sandbox, counter.clock(), refusing.http());
    return .{ .code = code, .failed = s.failed, .out = h.out.written(), .err = h.err.written() };
}

const statuses = [_]struct { status: job.executor.Status, says: []const u8 }{
    .{ .status = .{ .exited = 3 }, .says = "action `cc` exited 3; its log: stdout " },
    .{ .status = .{ .signaled = 9 }, .says = "action `cc` was killed by signal 9; its log: stdout " },
    .{ .status = .timed_out, .says = "action `cc` ran out of time; its log: stdout " },
};

test "job-build: a command that fails, with output streams that fail, is still exit 1 and stores nothing (defect: a stream that cannot be written changing the exit code)" {
    const h = try harness();
    defer h.destroy();
    const c = try keyOf(h, "//p:c");
    const argv = try flags(h.a(), "//p:c", &c, "ci", "trusted");
    for (statuses) |x| {
        var ends: Ends = .{ .status = x.status };
        var failing = std.Io.Writer.failing;
        var ctx = h.ctx;
        ctx.out = &failing;
        ctx.err = &failing;
        var counter: Counter = .{};
        var refusing: Network = .{};
        try t.expectEqual(@as(u8, 1), job_build.runWith(&ctx, argv, main.version, ends.sandbox(), counter.clock(), refusing.http()));
    }
    try t.expect(!h.has("store/ns/shared/tr"));
}

test "job-build: a sandbox that cannot run, with output streams that fail, is still exit 1 and stores nothing (defect: the refusal lost with the stream)" {
    const h = try harness();
    defer h.destroy();
    const c = try keyOf(h, "//p:c");
    const argv = try flags(h.a(), "//p:c", &c, "ci", "trusted");
    var broken: Broken = .{};
    var failing = std.Io.Writer.failing;
    var ctx = h.ctx;
    ctx.out = &failing;
    ctx.err = &failing;
    var counter: Counter = .{};
    var refusing: Network = .{};
    try t.expectEqual(@as(u8, 1), job_build.runWith(&ctx, argv, main.version, broken.sandbox(), counter.clock(), refusing.http()));
    try t.expect(!h.has("store/ns/shared/tr"));
}

test "job-build: memory that runs out at each block of a job whose command fails ends it non-zero with a message, and a run that did not run out says what the command did (defect: a failed command answered as a built target when memory ran out)" {
    const h = try harness();
    defer h.destroy();
    const c = try keyOf(h, "//p:c");
    const argv = try flags(h.a(), "//p:c", &c, "ci", "trusted");
    for (statuses) |x| {
        var ends: Ends = .{ .status = x.status };
        var index: usize = 0;
        while (true) : (index += 1) {
            if (index == 2000) return error.SweepDidNotEnd;
            const r = try runStingy(h, argv, ends.sandbox(), index);
            if (!r.failed) {
                try t.expectEqual(@as(u8, 1), r.code);
                try t.expectEqualStrings("", r.out);
                try t.expect(kit.contains(r.err, x.says));
                try t.expect(kit.contains(r.err, try std.fmt.allocPrint(h.a(), "stdout {s} (4 bytes), stderr {s} (4 bytes)\n", .{ &sha("out\n"), &sha("err\n") })));
                break;
            }
            try t.expect(r.code == 1 or r.code == 3 or r.code == 4);
            try t.expectEqualStrings("", r.out);
            try t.expect(std.mem.endsWith(u8, r.err, "\n"));
            try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-build: "));
        }
    }
    try t.expect(!h.has("store/ns/shared/tr"));
}

test "job-build: memory that runs out at each block of a job whose sandbox cannot run ends it non-zero with a message, and a run that did not run out names the action (defect: a refused sandbox answered as a success when memory ran out)" {
    const h = try harness();
    defer h.destroy();
    const c = try keyOf(h, "//p:c");
    const argv = try flags(h.a(), "//p:c", &c, "ci", "trusted");
    var broken: Broken = .{};
    var index: usize = 0;
    while (true) : (index += 1) {
        if (index == 2000) return error.SweepDidNotEnd;
        const r = try runStingy(h, argv, broken.sandbox(), index);
        if (!r.failed) {
            try t.expectEqual(@as(u8, 1), r.code);
            try t.expectEqualStrings("buildrules: job-build: action `cc` could not run its process in the sandbox\n", r.err);
            break;
        }
        try t.expect(r.code == 1 or r.code == 3 or r.code == 4);
        try t.expectEqualStrings("", r.out);
        try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-build: "));
    }
    try t.expect(!h.has("store/ns/shared/tr"));
}

test "job-build: memory that runs out at each block of an untrusted job ends it non-zero or answers its principal's namespace, or the namespace's kind where its text cannot be made (defect: a namespace named wrongly, or a job built and not said)" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const argv = try flags(h.a(), "//p:n", &k, "alice", "untrusted");
    const whole = try runStingy(h, argv, null, std.math.maxInt(usize));
    try t.expect(!whole.failed);
    try t.expectEqualStrings("", whole.err);
    try t.expectEqual(@as(u8, 0), whole.code);
    try t.expect(std.mem.endsWith(u8, whole.out, " private/alice written ran 1\n"));
    const answer = try h.a().dupe(u8, whole.out);
    const kind_only = try std.mem.replaceOwned(u8, h.a(), answer, " private/alice ", " private ");
    var index: usize = 0;
    while (true) : (index += 1) {
        if (index == 2000) return error.SweepDidNotEnd;
        const r = try runStingy(h, argv, null, index);
        if (!r.failed) {
            try t.expectEqual(@as(u8, 0), r.code);
            try t.expectEqualStrings(answer, r.out);
            break;
        }
        if (r.code == 0) {
            try t.expect(std.mem.eql(u8, r.out, answer) or std.mem.eql(u8, r.out, kind_only));
        } else {
            try t.expect(r.code == 1 or r.code == 3 or r.code == 4);
            try t.expectEqualStrings("", r.out);
            try t.expect(r.err.len > 0);
        }
    }
}
