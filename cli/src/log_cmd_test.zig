//! log: `buildrules log` reads a request's events from a store directory (engine/events, whose own tests hold the format, the merge, the
//! summary and the report): the usage lists it; a request with no job prints `Jobs: 0`; a job built and then found under `job-build
//! --request` is counted as ran and then as cached, and its build report is written; `--follow` reads again until the request has ended;
//! each flag's refusal is exit 2; a store that cannot be opened or read is exit 3, an object that is not an event exit 4, and a report
//! that cannot be written exit 1.

const std = @import("std");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const log_cmd = @import("log_cmd.zig");
const job = @import("job");
const events = @import("events");
const graph = @import("buck2_graph").graph;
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

/// `note` writes a file, in-process.
const defs_bzl =
    \\def _note(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".txt", "note " + ctx.label.name))]
    \\note = rule(impl = _note, attrs = {})
    \\
;

const p_build =
    \\load("//p:defs.bzl", "note")
    \\note(name = "n")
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

const Keyed = struct { label: []const u8, hex: [64]u8 };

/// The key of `target` at the harness's repository, as a caller makes it.
fn keyOf(h: *kit.Harness, target: []const u8) !Keyed {
    var dir = try h.tmp.dir.openDir("repo", .{});
    defer dir.close();
    var files = tree.DirTree.init(dir);
    var store_dir = try h.tmp.dir.openDir("store", .{});
    defer store_dir.close();
    var ds = graph.DirStore.init(h.a(), store_dir);
    var no_ctx: u8 = 0;
    var failure: job.target_job.Failure = .{};
    const k = try job.target_job.finalKey(h.a(), .{
        .tree = files.tree(),
        .store = ds.store(),
        .target = target,
        .platform = "//cfg:linux",
        .who = .{ .principal = .{ .name = "ci" }, .class = .trusted },
        .expected = undefined,
        .engine = main.version,
        .project_root = "/project",
        .sandbox = .{ .ctx = &no_ctx, .vtable = &.{ .run = undefined } },
        .providers = .{ .ctx = &no_ctx, .read = undefined },
    }, &failure);
    return .{ .label = k.key.label, .hex = std.fmt.bytesToHex(k.key.digest, .lower) };
}

/// `job-build` of `target` with the key `hex`, its events written to `request`.
fn jobBuild(h: *kit.Harness, target: []const u8, hex: []const u8, request: []const u8) kit.Run {
    return h.run(&.{ "job-build", "--tree", "repo", "--store", "store", "--target", target, "--platform", "//cfg:linux", "--principal", "ci", "--class", "trusted", "--key", hex, "--request", request });
}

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

test "log: listed in the usage, and its own help" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const top = h.run(&.{"--help"});
    try t.expect(kit.contains(top.out, "\n  log      the events of a request from a store"));
    const help = h.run(&.{ "log", "--help" });
    try t.expectEqual(@as(u8, 0), help.code);
    try t.expectEqualStrings(log_cmd.usage_text ++ "\n", help.out);
}

test "log: a request with zero jobs prints Jobs: 0 (cached: 0, ran: 0, failed: 0)" {
    const h = try harness();
    defer h.destroy();
    const r = h.run(&.{ "log", "none", "--store", "store" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("Jobs: 0 (cached: 0, ran: 0, failed: 0)\n", r.out);
    // Followed, it has ended at once: no client, and no job that has not finished.
    const followed = h.run(&.{ "log", "none", "--store", "store", "--follow" });
    try t.expectEqual(@as(u8, 0), followed.code);
    try t.expectEqualStrings("Jobs: 0 (cached: 0, ran: 0, failed: 0)\n", followed.out);
}

test "log: a job built is counted as ran, then found again as cached and not ran, and the build report is written (defect: a hit counted as ran)" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const built = jobBuild(h, "//p:n", &k.hex, "r1");
    try t.expectEqual(@as(u8, 0), built.code);
    const r = h.run(&.{ "log", "r1", "--store", "store", "--build-report", "out/report.json" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(kit.contains(r.out, try std.fmt.allocPrint(h.a(), "] //p:n: job started for //cfg:linux (trusted job of ci), key {s}\n", .{&k.hex})));
    try t.expect(kit.contains(r.out, "] //p:n: action `write "));
    try t.expect(kit.contains(r.out, try std.fmt.allocPrint(h.a(), "] //p:n: finished: built {s}, 1 actions ran, result ", .{k.label})));
    try t.expect(std.mem.endsWith(u8, r.out, "\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n"));
    try t.expectEqual(@as(usize, 4), kit.count(r.out, "\n"));

    const parsed = try std.json.parseFromSlice(std.json.Value, h.a(), h.read("out/report.json"), .{});
    const root = parsed.value.object;
    try t.expect(root.get("success").?.bool);
    const entry = root.get("results").?.object.get("//p:n").?.object;
    try t.expectEqualStrings("ran", entry.get("status").?.string);
    try t.expectEqualStrings("SUCCESS", entry.get("success").?.string);
    try t.expectEqualStrings(&k.hex, entry.get("key").?.string);
    try t.expectEqual(@as(i64, 1), root.get("jobs").?.object.get("ran").?.integer);

    // The same key again, under another request: a hit, counted as cached.
    const hit = jobBuild(h, "//p:n", &k.hex, "r2");
    try t.expectEqual(@as(u8, 0), hit.code);
    try t.expect(std.mem.startsWith(u8, hit.out, "hit "));
    const again = h.run(&.{ "log", "r2", "--store", "store" });
    try t.expectEqual(@as(u8, 0), again.code);
    try t.expect(kit.contains(again.out, "] //p:n: cached: result "));
    try t.expect(kit.contains(again.out, "] //p:n: finished: cached, result "));
    try t.expect(std.mem.endsWith(u8, again.out, "\nJobs: 1 (cached: 1, ran: 0, failed: 0)\n"));
}

/// The rest of a request, written between two reads of `--follow`: the job's finish, then the client's end.
const Rest = struct {
    a: std.mem.Allocator,
    job: *events.Writer,
    client: *events.Writer,
    calls: usize = 0,
    failed: ?anyerror = null,

    fn call(ctx: *anyopaque) void {
        const r: *Rest = @ptrCast(@alignCast(ctx));
        r.calls += 1;
        r.write() catch |e| {
            r.failed = e;
        };
    }

    fn write(r: *Rest) !void {
        try r.job.emit(r.a, .{ .finish = .{ .outcome = .built, .label = "root//p:x" } });
        try r.client.emit(r.a, .request_end);
    }
};

test "log: --follow prints what was written since each read, and stops when the client ended the request (defect: it stops before the request ended)" {
    const h = try harness();
    defer h.destroy();
    var store_dir = try h.tmp.dir.openDir("store", .{});
    defer store_dir.close();
    var ds = graph.DirStore.init(h.a(), store_dir);
    var counter: Counter = .{};
    const request = try events.writer.Id.init("req");
    var client = try events.Writer.init(ds.store(), request, try events.writer.Id.init(events.writer.client_job), counter.clock());
    var j = try events.Writer.init(ds.store(), request, try events.writer.Id.init("j1"), counter.clock());
    try client.emit(h.a(), .{ .request_start = .{ .targets = 1 } });
    try j.emit(h.a(), .{ .job_start = .{ .target = "//p:x", .platform = "//cfg:linux", .key = [_]u8{0} ** 32, .principal = "ci", .trusted = true } });

    var rest: Rest = .{ .a = h.a(), .job = &j, .client = &client };
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const code = log_cmd.runWith(&h.ctx, &.{ "req", "--store", "store", "--follow" }, .{ .ns = 0, .between = .{ .ctx = &rest, .call = Rest.call } });
    try t.expectEqual(@as(?anyerror, null), rest.failed);
    try t.expectEqualStrings("", h.err.written());
    try t.expectEqual(@as(u8, 0), code);
    // One wait: the first read found the request not ended, the second its end.
    try t.expectEqual(@as(usize, 1), rest.calls);
    try t.expectEqualStrings(
        "[0.000s] client: request started for 1 targets\n" ++
            "[0.000s] //p:x: job started for //cfg:linux (trusted job of ci), key " ++ "0" ** 64 ++ "\n" ++
            "[0.000s] //p:x: finished: built root//p:x, 0 actions ran\n" ++
            "[0.000s] client: request ended\n" ++
            "Jobs: 1 (cached: 0, ran: 1, failed: 0)\n",
        h.out.written(),
    );
}

test "log: each flag's refusal is a usage error" {
    const h = try harness();
    defer h.destroy();
    const cases = [_]struct { argv: []const []const u8, says: []const u8 }{
        .{ .argv = &.{"log"}, .says = "REQUEST is required" },
        .{ .argv = &.{ "log", "Bad", "--store", "store" }, .says = "Bad: a request id is lowercase letters" },
        .{ .argv = &.{ "log", "a", "b" }, .says = "one request at a time: b" },
        .{ .argv = &.{ "log", "a", "--frob" }, .says = "unknown argument --frob" },
        .{ .argv = &.{ "log", "a" }, .says = "--store is required" },
        .{ .argv = &.{ "log", "a", "--store" }, .says = "--store needs a value" },
        .{ .argv = &.{ "log", "a", "--store", "s", "--store", "t" }, .says = "--store given twice" },
        .{ .argv = &.{ "log", "a", "--store", "store", "--build-report" }, .says = "--build-report needs a value" },
    };
    for (cases) |c| {
        const r = h.run(c.argv);
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expect(std.mem.startsWith(u8, r.err, "buildrules: log: "));
        if (!kit.contains(r.err, c.says)) {
            std.debug.print("`{s}` does not say `{s}`\n", .{ r.err, c.says });
            return error.TestExpectedEqual;
        }
        try t.expect(kit.contains(r.err, log_cmd.usage_text));
    }
}

test "log: a store that cannot be opened or read is exit 3, so a caller retries it alone" {
    const h = try harness();
    defer h.destroy();
    try h.put("file", "not a directory");
    const open = h.run(&.{ "log", "r", "--store", "file" });
    try t.expectEqual(@as(u8, 3), open.code);
    try t.expect(std.mem.startsWith(u8, open.err, "buildrules: log: cannot open the store file: "));

    // A directory where the first slot's object would be: the store's read of it fails.
    try h.put("store/requests/r/jobs/0/x", "");
    const read = h.run(&.{ "log", "r", "--store", "store" });
    try t.expectEqual(@as(u8, 3), read.code);
    try t.expect(std.mem.startsWith(u8, read.err, "buildrules: log: the store failed ("));
    try t.expectEqualStrings("", read.out);
}

test "log: an object of the log that is not an event is exit 4, not the store's exit 3, as a retry does not mend it" {
    const h = try harness();
    defer h.destroy();
    try h.put("store/requests/r/jobs/0", "abc");
    try h.put("store/requests/r/abc/0", "garbage");
    const r = h.run(&.{ "log", "r", "--store", "store" });
    try t.expectEqual(@as(u8, 4), r.code);
    try t.expectEqualStrings("buildrules: log: the store holds an object that is not one (BadMagic)\n", r.err);
}

test "log: a build report that cannot be written is exit 1, after the log was printed" {
    const h = try harness();
    defer h.destroy();
    try h.put("out", "a file where the report's directory would be");
    const r = h.run(&.{ "log", "none", "--store", "store", "--build-report", "out/report.json" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("Jobs: 0 (cached: 0, ran: 0, failed: 0)\n", r.out);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: log: cannot write the build report out/report.json: "));
}

/// Counts the calls of a wait's hook.
const Calls = struct {
    n: usize = 0,

    fn call(ctx: *anyopaque) void {
        const c: *Calls = @ptrCast(@alignCast(ctx));
        c.n += 1;
    }
};

test "log: each wait calls its hook once, and a wait with the default hook returns (defect: a wait that skips its hook, or one that never returns)" {
    var calls: Calls = .{};
    const w: log_cmd.Wait = .{ .ns = 0, .between = .{ .ctx = &calls, .call = Calls.call } };
    w.wait();
    try t.expectEqual(@as(usize, 1), calls.n);
    w.wait();
    try t.expectEqual(@as(usize, 2), calls.n);
    // The default hook: the wait returns, and the hook of another wait is not called.
    (log_cmd.Wait{ .ns = 0 }).wait();
    try t.expectEqual(@as(usize, 2), calls.n);
}
