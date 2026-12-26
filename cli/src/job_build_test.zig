//! job-build: `buildrules job-build` runs the target job (engine/job/target_job.zig, whose own tests hold what the job does) over a tree
//! and a store directory: the usage lists it; a target of writes is built (exit 0, `built`), then found (`hit`), with the cutoff against a
//! trunk's digest; with --request its events are written to the request's log; a target with a dynamic step is built, the step run in
//! the job; a target with a dependency is built, the dependency's providers read by analysing it, and one whose key is not the one given
//! is refused; each flag's refusal is exit 2, as is a key that is not the target's; a refused build, dynamic steps past
//! --dynamic-max-rounds, a dynamic step that cannot run (each step and action not run printed), a failed command (its log's digests
//! printed) and an action the sandbox cannot run (a sandbox that fails, a command the bridge refuses) are exit 1; a call of the store that
//! failed is exit 3, and an object the store gave that is not one is exit 4. A download_file is fetched from a file host on loopback,
//! stored as the blob of its SHA-256 with the action record that names it; a host the network refuses and bytes that are not the pin's
//! are exit 1 and store nothing; and a target changed where its download is not finds the download's record and blob behind a network
//! that refuses everything, asking it nothing.

const std = @import("std");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const job_build = @import("job_build.zig");
const Ctx = @import("ctx.zig").Ctx;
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

/// `note` writes a file; `use` writes a file and depends on its `deps`; `cc` runs a command; `dyn` writes a file a dynamic step reads;
/// `endless` has a step that registers itself again for ever; `lost` writes the file its step reads, then runs a command (`Forgets`).
const defs_bzl =
    \\def _note(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".txt", "note " + ctx.label.name))]
    \\note = rule(impl = _note, attrs = {})
    \\def _use(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write("use.txt", "use"))]
    \\use = rule(impl = _use, attrs = {"deps": attrs.list(attrs.dep())})
    \\def _cc(ctx):
    \\    out = ctx.actions.declare_output("a.o")
    \\    ctx.actions.run(cmd_args("cc", "-o", out.as_output()), category = "cc")
    \\    return [DefaultInfo(default_output = out)]
    \\cc = rule(impl = _cc, attrs = {})
    \\def _dyn(ctx):
    \\    mid = ctx.actions.write("mid.txt", "m")
    \\    out = ctx.actions.declare_output("out.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), artifacts[mid].read_string())
    \\    ctx.actions.dynamic_output(dynamic = [mid], outputs = [out.as_output()], f = f)
    \\    ctx.actions.copy_file("copy.txt", out)
    \\    return [DefaultInfo(default_output = out)]
    \\dyn = rule(impl = _dyn, attrs = {})
    \\def _again(ctx, artifacts, outputs):
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [list(outputs.values())[0].as_output()], f = _again)
    \\def _endless(ctx):
    \\    out = ctx.actions.declare_output("out.txt")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = _again)
    \\    return [DefaultInfo(default_output = out)]
    \\endless = rule(impl = _endless, attrs = {})
    \\def _lost(ctx):
    \\    mid = ctx.actions.write("mid.txt", "lost")
    \\    gone = ctx.actions.declare_output("gone")
    \\    ctx.actions.run(cmd_args("forget", gone.as_output()), category = "forget")
    \\    out = ctx.actions.declare_output("out.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), artifacts[mid].read_string())
    \\    ctx.actions.dynamic_output(dynamic = [mid], outputs = [out.as_output()], f = f)
    \\    ctx.actions.copy_file("copy.txt", out)
    \\    return [DefaultInfo(default_output = gone)]
    \\lost = rule(impl = _lost, attrs = {})
    \\
;

const p_build =
    \\load("//p:defs.bzl", "note", "use", "cc", "dyn", "endless", "lost")
    \\note(name = "n")
    \\use(name = "u", deps = [":n"])
    \\cc(name = "c")
    \\dyn(name = "d")
    \\endless(name = "e")
    \\lost(name = "l")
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

const Keyed = struct { label: []const u8, hex: [64]u8, digest: [32]u8, providers: *const job.target_job.Collection };

/// The key of `target` at the harness's repository, as a caller makes it: the configured label, the key's hexadecimal and the providers
/// of its analysis.
fn keyOf(h: *kit.Harness, target: []const u8) !Keyed {
    return keyWith(h, target, &.{});
}

/// `keyOf` of a target whose dependencies `deps` (each as `keyOf` gave it) a caller keyed first.
fn keyWith(h: *kit.Harness, target: []const u8, deps: []const Keyed) !Keyed {
    var dir = try h.tmp.dir.openDir("repo", .{});
    defer dir.close();
    var files = tree.DirTree.init(dir);
    var store_dir = try h.tmp.dir.openDir("store", .{});
    defer store_dir.close();
    var ds = @import("buck2_graph").graph.DirStore.init(h.a(), store_dir);
    var no_ctx: u8 = 0;
    const dep_keys = try h.a().alloc(job.target_job.DepKey, deps.len);
    for (deps, dep_keys) |d, *k| k.* = .{ .label = d.label, .key = d.digest };
    var table = client.analyses.Analyses.init(h.a(), .{
        .tree = files.tree(),
        .store = ds.store(),
        .target = target,
        .platform = "//cfg:linux",
        .who = .{ .principal = .{ .name = "ci" }, .class = .trusted },
        .expected = undefined,
        .deps = dep_keys,
        .engine = main.version,
        .project_root = "/project",
        .sandbox = .{ .ctx = &no_ctx, .vtable = &.{ .run = undefined } },
        .providers = undefined,
    });
    for (deps) |d| try table.keep(d.label, d.providers);
    table.base.providers = table.providers();
    var failure: job.target_job.Failure = .{};
    const k = switch (try job.target_job.finalKey(h.a(), table.base, &failure)) {
        .key => |x| x,
        .refused => |r| {
            std.debug.print("the key of `{s}` was refused: {s}\n", .{ target, r.message });
            return error.TestUnexpectedResult;
        },
    };
    return .{ .label = k.label, .hex = std.fmt.bytesToHex(k.digest, .lower), .digest = k.digest, .providers = k.providers };
}

/// Builds `k` (as `keyOf` gave it) with a job, as a caller builds a dependency before it keys what depends on it: the key of a target
/// reads the result record of each dependency.
fn buildDep(h: *kit.Harness, target: []const u8, k: Keyed) !void {
    const built = h.run(try flags(h.a(), target, &k.hex, &.{}));
    if (built.code != 0) {
        std.debug.print("the job of the dependency `{s}` exited {d}: {s}\n", .{ target, built.code, built.err });
        return error.TestUnexpectedResult;
    }
}

/// The flags of a job of `target` with the key `hex`, then `more`.
fn flags(a: std.mem.Allocator, target: []const u8, hex: []const u8, more: []const []const u8) ![]const []const u8 {
    const base = [_][]const u8{ "job-build", "--tree", "repo", "--store", "store", "--target", target, "--platform", "//cfg:linux", "--principal", "ci", "--class", "trusted", "--key", hex };
    return std.mem.concat(a, []const u8, &.{ &base, more });
}

const zeros = "0" ** 64;

test "job-build: listed in the usage, and its own help" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const top = h.run(&.{"--help"});
    try t.expect(kit.contains(top.out, "\n  job-build  build one target at a tree into a store, or find its result there"));
    const help = h.run(&.{ "job-build", "--help" });
    try t.expectEqual(@as(u8, 0), help.code);
    try t.expectEqualStrings(job_build.usage_text ++ "\n", help.out);
}

test "job-build: builds a target of writes, then finds it, and says whether it is the trunk's" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const built = h.run(try flags(h.a(), "//p:n", &k.hex, &.{}));
    try t.expectEqualStrings("", built.err);
    try t.expectEqual(@as(u8, 0), built.code);
    try t.expect(std.mem.startsWith(u8, built.out, "built "));
    // Its one action is a write, run in-process: one action ran.
    try t.expect(std.mem.endsWith(u8, built.out, " shared written ran 1\n"));
    // With no --request, no event is written.
    try t.expect(!h.has("store/requests"));
    // A copy: the output is overwritten by the next run.
    if (built.out.len < "built ".len + 64) {
        std.debug.print("expected `built <64 hex digits> ...`, got:\n{s}\n", .{built.out});
        return error.TestUnexpectedResult;
    }
    const digest = try h.a().dupe(u8, built.out["built ".len..][0..64]);

    const hit = h.run(try flags(h.a(), "//p:n", &k.hex, &.{ "--trunk", digest }));
    try t.expectEqual(@as(u8, 0), hit.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "hit {s} shared\ncutoff yes\n", .{digest}), hit.out);
    const other = h.run(try flags(h.a(), "//p:n", &k.hex, &.{ "--trunk", zeros }));
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "hit {s} shared\ncutoff no\n", .{digest}), other.out);
}

test "job-build: with --request the job writes its events under its key in the request's log, and takes the request's first slot (defect: events written nowhere a reader finds them)" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const r = h.run(try flags(h.a(), "//p:n", &k.hex, &.{ "--request", "r1" }));
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    // The slot names the stream: the job id is the key's hexadecimal.
    try t.expectEqualStrings(&k.hex, h.read("store/requests/r1/jobs/0"));
    try t.expect(!h.has("store/requests/r1/jobs/1"));
    // The job's start, its one write (in-process: an end and no start) and its finish.
    for (0..3) |i| try t.expect(h.has(try std.fmt.allocPrint(h.a(), "store/requests/r1/{s}/{d}", .{ &k.hex, i })));
    try t.expect(!h.has(try std.fmt.allocPrint(h.a(), "store/requests/r1/{s}/3", .{&k.hex})));
}

test "job-build: an untrusted job writes its principal's namespace, and says so" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const r = h.run(&.{ "job-build", "--tree", "repo", "--store", "store", "--target", "//p:n", "--platform", "//cfg:linux", "--principal", "alice", "--class", "untrusted", "--key", &k.hex, "--trunk", zeros });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(std.mem.endsWith(u8, r.out, " private/alice written ran 1\ncutoff no\n"));
    try t.expect(h.has(try std.fmt.allocPrint(h.a(), "store/ns/private/alice/tr/{s}", .{&k.hex})));
    try t.expect(!h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&k.hex})));
}

test "job-build: each flag's refusal is a usage error" {
    const h = try harness();
    defer h.destroy();
    const cases = [_]struct { argv: []const []const u8, says: []const u8 }{
        .{ .argv = &.{ "job-build", "--tree" }, .says = "--tree needs a value" },
        .{ .argv = &.{ "job-build", "--frob", "x" }, .says = "unknown argument --frob" },
        .{ .argv = &.{ "job-build", "--tree", "a", "--tree", "b" }, .says = "--tree given twice" },
        .{ .argv = &.{ "job-build", "--tree", "repo" }, .says = "--store is required" },
        .{ .argv = try flags(h.a(), "//p:n", zeros, &.{ "--dep", "nolabel" }), .says = "--dep nolabel: give LABEL=HEX" },
        .{ .argv = try flags(h.a(), "//p:n", zeros, &.{ "--dep", "x=12" }), .says = "--dep x=12: the key is not 64 hexadecimal digits" },
        .{ .argv = try flags(h.a(), "//p:n", zeros, &.{ "--trunk", "zz" }), .says = "--trunk zz: not 64 hexadecimal digits" },
        .{ .argv = try flags(h.a(), "//p:n", "12", &.{}), .says = "--key 12: not 64 hexadecimal digits" },
        .{ .argv = try flags(h.a(), "//p:n", zeros, &.{ "--dynamic-max-rounds", "0" }), .says = "--dynamic-max-rounds 0: not a number of at least 1" },
        .{ .argv = try flags(h.a(), "//p:n", zeros, &.{ "--dynamic-max-rounds", "many" }), .says = "--dynamic-max-rounds many: not a number of at least 1" },
        .{ .argv = try flags(h.a(), "//p:n", zeros, &.{ "--request", "Bad" }), .says = "--request Bad: lowercase letters" },
        .{ .argv = &.{ "job-build", "--tree", "repo", "--store", "store", "--target", "//p:n", "--platform", "//cfg:linux", "--principal", "ci", "--class", "friend", "--key", zeros }, .says = "--class friend: trusted or untrusted" },
        .{ .argv = &.{ "job-build", "--tree", "repo", "--store", "store", "--target", "//p:n", "--platform", "//cfg:linux", "--principal", "Ci", "--class", "trusted", "--key", zeros }, .says = "--principal Ci: lowercase letters" },
    };
    for (cases) |c| {
        const r = h.run(c.argv);
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-build: "));
        if (!kit.contains(r.err, c.says)) {
            std.debug.print("`{s}` does not say `{s}`\n", .{ r.err, c.says });
            return error.TestExpectedEqual;
        }
        try t.expect(kit.contains(r.err, job_build.usage_text));
    }
}

test "job-build: a key that is not the target's is a usage error, and nothing is stored" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const r = h.run(try flags(h.a(), "//p:n", zeros, &.{}));
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "buildrules: job-build: {s}: its key at this tree is {s}, not the expected {s}\n", .{ k.label, &k.hex, zeros }), r.err);
    try t.expect(!h.has("store/ns"));
}

test "job-build: a target the tree does not have is refused, exit 1, naming it" {
    const h = try harness();
    defer h.destroy();
    const missing = h.run(try flags(h.a(), "//p:nope", zeros, &.{}));
    try t.expectEqual(@as(u8, 1), missing.code);
    try t.expect(kit.contains(missing.err, "Unknown target `nope` from package `root//p`."));
}

test "job-build: a target with a dependency is built, its dependency's providers read by analysing the dependency, as a job holds no table of them (defect: a dependency refused for want of a stored providers reader)" {
    const h = try harness();
    defer h.destroy();
    const n = try keyOf(h, "//p:n");
    try buildDep(h, "//p:n", n);
    const u = try keyWith(h, "//p:u", &.{n});
    const dep = try std.fmt.allocPrint(h.a(), "{s}={s}", .{ n.label, &n.hex });
    const built = h.run(try flags(h.a(), "//p:u", &u.hex, &.{ "--dep", dep }));
    try t.expectEqualStrings("", built.err);
    try t.expectEqual(@as(u8, 0), built.code);
    // Only the dependent's one write ran: the dependency was found, not built again.
    try t.expect(std.mem.endsWith(u8, built.out, " shared written ran 1\n"));
    try t.expect(h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&u.hex})));
    // The second job finds the record.
    const hit = h.run(try flags(h.a(), "//p:u", &u.hex, &.{ "--dep", dep }));
    try t.expect(std.mem.startsWith(u8, hit.out, "hit "));
}

test "job-build: a dependency whose key is not the one given cannot be read and the target is refused, exit 1, naming the dependency" {
    const h = try harness();
    defer h.destroy();
    const n = try keyOf(h, "//p:n");
    try buildDep(h, "//p:n", n);
    // The dependent keyed as a caller that held the dependency's providers keyed it; then `n`'s rule changes, so its analysis no longer
    // makes the key its record is under, the key the job is given.
    const u = try keyWith(h, "//p:u", &.{n});
    const changed = try std.mem.replaceOwned(u8, h.a(), defs_bzl, "\"note \"", "\"changed note \"");
    if (std.mem.eql(u8, changed, defs_bzl)) {
        std.debug.print("defs_bzl no longer holds the text of `note` this test changes\n", .{});
        return error.TestUnexpectedResult;
    }
    try h.put("repo/p/defs.bzl", changed);
    const dep = try std.fmt.allocPrint(h.a(), "{s}={s}", .{ n.label, &n.hex });
    const r = h.run(try flags(h.a(), "//p:u", &u.hex, &.{ "--dep", dep }));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(kit.contains(r.err, try std.fmt.allocPrint(h.a(), ": the stored providers of its dependency `{s}` cannot be read back\n", .{n.label})));
}

test "job-build: an action the sandbox cannot run is exit 1, naming it; the bridge that is the default says why it refused the command" {
    const h = try harness();
    defer h.destroy();
    const c = try keyOf(h, "//p:c");
    // A sandbox that fails.
    var broken: Broken = .{};
    var counter: Counter = .{};
    const argv = (try flags(h.a(), "//p:c", &c.hex, &.{}))[1..];
    var refusing: Network = .{};
    try t.expectEqual(@as(u8, 1), job_build.runWith(&h.ctx, argv, main.version, broken.sandbox(), counter.clock(), refusing.http()));
    try t.expectEqualStrings("buildrules: job-build: action `cc` could not run its process in the sandbox\n", h.err.written());
    // The bridge the command makes: `cc` is not one of the action's inputs, which the bridge refuses before it starts a process.
    const cc = h.run(try flags(h.a(), "//p:c", &c.hex, &.{}));
    try t.expectEqual(@as(u8, 1), cc.code);
    const says = "buildrules: job-build: action `cc` could not run its process in the sandbox: ";
    try t.expect(std.mem.startsWith(u8, cc.err, says));
    try t.expect(cc.err.len > says.len + 1);
    try t.expect(!h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&c.hex})));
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

test "job-build: a target's dynamic step runs in the job, then the copy of what it wrote, and the target is built" {
    const h = try harness();
    defer h.destroy();
    const d = try keyOf(h, "//p:d");
    const r = h.run(try flags(h.a(), "//p:d", &d.hex, &.{}));
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    // The write of mid.txt, the step's write of out.txt and the copy, all in-process.
    try t.expect(std.mem.endsWith(u8, r.out, " shared written ran 3\n"));
}

test "job-build: dynamic steps past --dynamic-max-rounds are exit 1, naming the step not run, and nothing is stored" {
    const h = try harness();
    defer h.destroy();
    const e = try keyOf(h, "//p:e");
    const r = h.run(try flags(h.a(), "//p:e", &e.hex, &.{ "--dynamic-max-rounds", "2" }));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "buildrules: job-build: {s}: its dynamic steps did not end within 2 rounds (--dynamic-max-rounds); not run: dynamic step 2 (root//p/defs.bzl _again)\n", .{e.label}), r.err);
    try t.expect(!h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&e.hex})));
}

/// A sandbox whose command deletes the blob of `bytes` from the store at `dir` (as a store that lost it), then writes its one output.
const Forgets = struct {
    dir: std.fs.Dir,
    bytes: []const u8,

    fn sandbox(f: *Forgets) job.executor.Sandbox {
        return .{ .ctx = f, .vtable = &.{ .run = run } };
    }

    fn run(ctx: *anyopaque, a: std.mem.Allocator, _: job.executor.Request) anyerror!job.executor.Finished {
        const f: *Forgets = @ptrCast(@alignCast(ctx));
        try f.dir.deleteFile(try std.fmt.allocPrint(a, "cas/l/{s}", .{&sha(f.bytes)}));
        return .{ .status = .{ .exited = 0 }, .outputs = try a.dupe(job.executor.Produced, &.{.{ .file = .{ .mode = 0o644, .bytes = "x" } }}) };
    }
};

/// The job of `//p:l` over the harness `h`, whose command forgets the file its step reads, with `c`'s streams.
fn runLost(h: *kit.Harness, c: *Ctx) !u8 {
    const l = try keyOf(h, "//p:l");
    var store_dir = try h.tmp.dir.openDir("store", .{});
    defer store_dir.close();
    var forgets: Forgets = .{ .dir = store_dir, .bytes = "lost" };
    var refusing: Network = .{};
    var counter: Counter = .{};
    return job_build.runWith(c, (try flags(h.a(), "//p:l", &l.hex, &.{}))[1..], main.version, forgets.sandbox(), counter.clock(), refusing.http());
}

test "job-build: a dynamic step whose file the store lost is exit 1: each step not run and what it waits for, and each action not run; with streams that fail, still exit 1" {
    const h = try harness();
    defer h.destroy();
    const code = try runLost(h, &h.ctx);
    const err = h.err.written();
    try t.expectEqual(@as(u8, 1), code);
    try t.expect(kit.contains(err, "buildrules: job-build: dynamic step 0 (root//p/defs.bzl f) waits for "));
    try t.expect(kit.contains(err, "/mid.txt\nbuildrules: job-build: action `copy "));
    try t.expect(kit.contains(err, "copy.txt` has not run\n"));
    try t.expect(std.mem.endsWith(u8, err, "buildrules: job-build: the target's dynamic steps cannot all run: no result was stored\n"));

    const h2 = try harness();
    defer h2.destroy();
    var failing = std.Io.Writer.failing;
    var c = h2.ctx;
    c.out = &failing;
    c.err = &failing;
    try t.expectEqual(@as(u8, 1), try runLost(h2, &c));
}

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

test "job-build: a command that fails is exit 1, and its log's digests are printed" {
    const h = try harness();
    defer h.destroy();
    const c = try keyOf(h, "//p:c");
    const argv = (try flags(h.a(), "//p:c", &c.hex, &.{}))[1..];
    const cases = [_]struct { status: job.executor.Status, says: []const u8 }{
        .{ .status = .{ .exited = 3 }, .says = "action `cc` exited 3; its log: stdout " },
        .{ .status = .{ .signaled = 9 }, .says = "action `cc` was killed by signal 9; its log: stdout " },
        .{ .status = .timed_out, .says = "action `cc` ran out of time; its log: stdout " },
    };
    var refusing: Network = .{};
    var counter: Counter = .{};
    for (cases) |x| {
        var ends: Ends = .{ .status = x.status };
        h.out.clearRetainingCapacity();
        h.err.clearRetainingCapacity();
        const code = job_build.runWith(&h.ctx, argv, main.version, ends.sandbox(), counter.clock(), refusing.http());
        try t.expectEqual(@as(u8, 1), code);
        const err = h.err.written();
        try t.expect(kit.contains(err, x.says));
        try t.expect(kit.contains(err, try std.fmt.allocPrint(h.a(), "stdout {s} (4 bytes), stderr {s} (4 bytes)\n", .{ &sha("out\n"), &sha("err\n") })));
    }
    try t.expect(!h.has("store/ns/shared/tr"));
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

fn sha(bytes: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

test "job-build: an object the store gave that is not one is exit 4, not the store's exit 3, as a retry does not mend it" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    // A record under the key that is not one: the store answered, with bytes the job cannot read.
    try h.put(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&k.hex}), "garbage");
    const damaged = h.run(try flags(h.a(), "//p:n", &k.hex, &.{}));
    try t.expectEqual(@as(u8, 4), damaged.code);
    try t.expectEqualStrings("buildrules: job-build: the job failed (BadMagic), at the step probe\n", damaged.err);
}

test "job-build: an error of the store is exit 3, so a caller retries it alone" {
    const h = try harness();
    defer h.destroy();
    try h.put("file", "not a directory");
    const k = try keyOf(h, "//p:n");
    const argv = [_][]const u8{ "job-build", "--tree", "repo", "--store", "file", "--target", "//p:n", "--platform", "//cfg:linux", "--principal", "ci", "--class", "trusted", "--key", &k.hex };
    const open = h.run(&argv);
    try t.expectEqual(@as(u8, 3), open.code);
    try t.expect(std.mem.startsWith(u8, open.err, "buildrules: job-build: cannot open the store file: "));

    // A directory where the record's object would be: the store's read of it fails.
    try h.put(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}/x", .{&k.hex}), "");
    const failed = h.run(try flags(h.a(), "//p:n", &k.hex, &.{}));
    try t.expectEqual(@as(u8, 3), failed.code);
    try t.expect(std.mem.startsWith(u8, failed.err, "buildrules: job-build: the store failed ("));
    try t.expect(std.mem.endsWith(u8, failed.err, "), at the step probe\n"));

    const no_tree = h.run(&.{ "job-build", "--tree", "none", "--store", "store", "--target", "//p:n", "--platform", "//cfg:linux", "--principal", "ci", "--class", "trusted", "--key", &k.hex });
    try t.expectEqual(@as(u8, 1), no_tree.code);
    try t.expect(std.mem.startsWith(u8, no_tree.err, "buildrules: job-build: cannot open the tree none: "));
}

test "job-build: a store directory that does not exist is exit 3 naming it, as one that is a file is (defect: a store that cannot be resolved ending in another code, or in a crash)" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const argv = [_][]const u8{ "job-build", "--tree", "repo", "--store", "nowhere", "--target", "//p:n", "--platform", "//cfg:linux", "--principal", "ci", "--class", "trusted", "--key", &k.hex };
    const r = h.run(&argv);
    try t.expectEqual(@as(u8, 3), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("buildrules: job-build: cannot open the store nowhere: FileNotFound\n", r.err);
}

/// An allocator that fails its `fail_index`th allocation (counting from 0) and never grows a block in place, so that an arena over it asks
/// it for a new block whenever the block it has is full: the allocation that fails is the one that needs a block, in the same place every
/// run.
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

/// The job-build `argv` (without the command's name) over the harness `h`, its allocator `Stingy` failing the `index`th time it is asked,
/// with the store directory `store` made empty first (a run that failed leaves part of a result in it).
fn runStingy(h: *kit.Harness, store: []const u8, argv: []const []const u8, index: usize) !Stung {
    try h.tmp.dir.deleteTree(store[0 .. std.mem.indexOfScalar(u8, store, '/') orelse store.len]);
    try h.tmp.dir.makePath(store);
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    var s: Stingy = .{ .backing = t.allocator, .fail_index = index };
    var c = h.ctx;
    c.a = s.allocator();
    var counter: Counter = .{};
    var refusing: Network = .{};
    const code = job_build.runWith(&c, argv, main.version, null, counter.clock(), refusing.http());
    return .{ .code = code, .failed = s.failed, .out = h.out.written(), .err = h.err.written() };
}

test "job-build: memory that runs out at each step of a job ends it with its own message, the store's exit 3 where the store's path cannot be resolved, and a run that did not run out answers as it would (defect: an out-of-memory answered as a success, or by a crash)" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const home = try h.tmp.dir.realpathAlloc(h.a(), ".");
    // A store whose path is far longer than the tree's: the arena the job allocates from takes a block for it, and then a third for the
    // path of the scratch directory joined to it, which is the allocation that is failed second.
    const tree_len = home.len + "/repo".len;
    var deep: std.ArrayList(u8) = .empty;
    while (home.len + 1 + deep.items.len < 5 * tree_len + 600) {
        if (deep.items.len > 0) try deep.append(h.a(), '/');
        try deep.appendNTimes(h.a(), 'x', 200);
    }
    if (home.len + 1 + deep.items.len > 3800) {
        std.debug.print("skipped: the scratch directory's path is too long for a store path of the length this test needs\n", .{});
        return error.SkipZigTest;
    }
    // The flags of the job, without the command's name, and the store's path in place of the harness's.
    const argv = try h.a().dupe([]const u8, (try flags(h.a(), "//p:n", &k.hex, &.{}))[1..]);
    argv[3] = deep.items;

    const whole = try runStingy(h, deep.items, argv, std.math.maxInt(usize));
    try t.expect(!whole.failed);
    try t.expectEqualStrings("", whole.err);
    try t.expectEqual(@as(u8, 0), whole.code);
    try t.expect(std.mem.startsWith(u8, whole.out, "built "));
    const answer = try h.a().dupe(u8, whole.out);

    var said_out_of_memory = false;
    var index: usize = 0;
    while (true) : (index += 1) {
        if (index == 500) return error.SweepDidNotEnd;
        const r = try runStingy(h, deep.items, argv, index);
        if (!r.failed) {
            try t.expectEqual(@as(u8, 0), r.code);
            try t.expectEqualStrings(answer, r.out);
            break;
        }
        switch (index) {
            0 => {
                try t.expectEqual(@as(u8, 1), r.code);
                try t.expectEqualStrings("buildrules: job-build: cannot resolve the tree repo: OutOfMemory\n", r.err);
            },
            1 => {
                try t.expectEqual(@as(u8, 3), r.code);
                const says = "buildrules: job-build: cannot open the store {s}: OutOfMemory\n";
                try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), says, .{deep.items}), r.err);
            },
            else => {},
        }
        if (r.code == 0) {
            // An allocation that failed and was answered by another way to the same result is not a wrong answer.
            try t.expectEqualStrings(answer, r.out);
        } else {
            try t.expect(r.err.len > 0);
            try t.expectEqualStrings("", r.out);
        }
        if (std.mem.eql(u8, r.err, "buildrules: job-build: out of memory\n")) said_out_of_memory = true;
    }
    try t.expect(said_out_of_memory);
}

test "job-build: a --dep that memory cannot hold is exit 1, out of memory, and nothing is built (defect: a dependency dropped for want of memory, the target built without it)" {
    const h = try harness();
    defer h.destroy();
    const k = try keyOf(h, "//p:n");
    const argv = (try flags(h.a(), "//p:n", &k.hex, &.{ "--dep", "root//p:x=" ++ zeros }))[1..];
    const r = try runStingy(h, "store", argv, 0);
    try t.expect(r.failed);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("buildrules: job-build: out of memory\n", r.err);
    try t.expect(!h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&k.hex})));
}

test "main: a build, test or run whose local runner cannot be started, for want of memory, is exit 1, naming the verb and the failure (defect: a command that goes on with a runner it does not have)" {
    const h = try harness();
    defer h.destroy();
    const verbs = [_][]const u8{ "build", "test", "run" };
    for (verbs) |verb| {
        // The first three allocations of the runner's start: the path of the directory, of the program and the request's id.
        for (0..3) |index| {
            var backing = std.heap.ArenaAllocator.init(t.allocator);
            defer backing.deinit();
            var fa = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
            var c = h.ctx;
            c.a = fa.allocator();
            h.out.clearRetainingCapacity();
            h.err.clearRetainingCapacity();
            const code = main.run(&c, &.{ verb, "//p:n", "--platform", "//cfg:linux", "--store", "store" });
            try t.expect(fa.has_induced_failure);
            try t.expectEqual(@as(u8, 1), code);
            try t.expectEqualStrings("", h.out.written());
            const says = "buildrules: {s}: cannot start the local runner: OutOfMemory\n";
            try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), says, .{verb}), h.err.written());
        }
    }
}

// ---- downloads ----------------------------------------------------------------------------------------------------------------------

/// `dl` downloads `url` pinned by `sha256` and `size` as `file.bin`, and, when `note` is not empty, writes it as `note.txt`: a change of
/// the note changes the target's key and not the download's action key, which holds the pin and not the URL.
const dl_defs =
    \\def _dl(ctx):
    \\    out = ctx.actions.download_file("file.bin", ctx.attrs.url, sha256 = ctx.attrs.sha256, size_bytes = ctx.attrs.size)
    \\    if ctx.attrs.note:
    \\        ctx.actions.write("note.txt", ctx.attrs.note)
    \\    return [DefaultInfo(default_output = out)]
    \\dl = rule(impl = _dl, attrs = {"url": attrs.string(), "sha256": attrs.string(), "size": attrs.int(), "note": attrs.string(default = "")})
    \\
;

/// The bytes the file host serves, and the pin of a download of them.
const served = "the pinned file\n";

/// Writes the package `d` at the harness's repository: one `dl` target `//d:f` of `url`, pinned by `sha256` and the size of `served`,
/// with the note `note`.
fn putDownload(h: *kit.Harness, url: []const u8, sha256: []const u8, note: []const u8) !void {
    try h.put("repo/d/defs.bzl", dl_defs);
    try h.put("repo/d/RULES", try std.fmt.allocPrint(h.a(),
        \\load("//d:defs.bzl", "dl")
        \\dl(name = "f", url = "{s}", sha256 = "{s}", size = {d}, note = "{s}")
        \\
    , .{ url, sha256, served.len, note }));
}

/// A file host on the loopback interface, port 0, on a thread of the test: each connection is one GET, answered with `served` whatever
/// its path, then closed. A connection that sends no request in 10 seconds is closed unanswered, so a client that gave up before it sent
/// one (an allocation the replays of the harness fail) does not hold the host. It bounds how long the host waits, and no test reads time.
const FileHost = struct {
    listener: std.net.Server,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),

    fn start(self: *FileHost) !void {
        const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
        self.* = .{ .listener = try addr.listen(.{ .reuse_address = true }) };
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
    }

    fn stop(self: *FileHost) void {
        self.stopping.store(true, .release);
        // One more connection wakes the accept; the thread sees the flag and ends.
        if (std.net.tcpConnectToAddress(self.listener.listen_address)) |s| s.close() else |_| {}
        self.thread.join();
        self.listener.deinit();
    }

    fn url(self: *FileHost, a: std.mem.Allocator) ![]const u8 {
        return std.fmt.allocPrint(a, "http://127.0.0.1:{d}/file.bin", .{self.listener.listen_address.getPort()});
    }

    fn serve(self: *FileHost) void {
        while (true) {
            const conn = self.listener.accept() catch return;
            defer conn.stream.close();
            if (self.stopping.load(.acquire)) return;
            answer(conn.stream) catch {};
        }
    }

    fn answer(s: std.net.Stream) !void {
        const wait: std.posix.timeval = .{ .sec = 10, .usec = 0 };
        try std.posix.setsockopt(s.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&wait));
        var buf: [4096]u8 = undefined;
        var n: usize = 0;
        while (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n") == null) {
            if (n == buf.len) return;
            const got = try s.read(buf[n..]);
            if (got == 0) return;
            n += got;
        }
        var head: [128]u8 = undefined;
        try s.writeAll(try std.fmt.bufPrint(&head, "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {d}\r\n\r\n", .{served.len}));
        try s.writeAll(served);
    }
};

/// The URL of a port of the loopback interface that nothing listens on: a connection to it is refused, as the network of a job refuses
/// one to a host it does not allow.
fn refusedUrl(a: std.mem.Allocator) ![]const u8 {
    const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
    var l = try addr.listen(.{ .reuse_address = true });
    const port = l.listen_address.getPort();
    l.deinit();
    return std.fmt.allocPrint(a, "http://127.0.0.1:{d}/file.bin", .{port});
}

/// An `Http` that refuses every connection, as a job's network with nothing allowed does, and counts the GETs it was asked.
const Network = struct {
    gets: usize = 0,

    fn http(n: *Network) fetch.Http {
        return .{ .ctx = n, .vtable = &.{ .get = get } };
    }

    fn get(ctx: *anyopaque, _: []const u8, _: u64, _: fetch.Sink, _: *u16) anyerror!void {
        const n: *Network = @ptrCast(@alignCast(ctx));
        n.gets += 1;
        return error.ConnectionRefused;
    }
};

/// The names in the directory `path` of the harness, or none when it is not there.
fn entries(h: *kit.Harness, path: []const u8) ![]const []const u8 {
    var dir = h.tmp.dir.openDir(path, .{ .iterate = true }) catch |e| return if (e == error.FileNotFound) &.{} else e;
    defer dir.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |e| try names.append(h.a(), try h.a().dupe(u8, e.name));
    return names.items;
}

/// The SHA-256 of `bytes`, as bytes.
fn digestOf(bytes: []const u8) [32]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return d;
}

test "job-build: a download_file target fetches its pinned file, stores it as the blob of its SHA-256 and writes the action record that names it (defect: a download refused for want of a fetcher)" {
    const h = try harness();
    defer h.destroy();
    var host: FileHost = undefined;
    try host.start();
    defer host.stop();
    try putDownload(h, try host.url(h.a()), &sha(served), "");
    const k = try keyOf(h, "//d:f");
    const r = h.run(try flags(h.a(), "//d:f", &k.hex, &.{}));
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    // The one action, the download, ran.
    try t.expect(std.mem.endsWith(u8, r.out, " shared written ran 1\n"));
    try t.expectEqualStrings(served, h.read(try std.fmt.allocPrint(h.a(), "store/cas/l/{s}", .{&sha(served)})));
    // One action record, and it names the blob.
    const records = try entries(h, "store/ns/shared/ac");
    try t.expectEqual(@as(usize, 1), records.len);
    const ac = h.read(try std.fmt.allocPrint(h.a(), "store/ns/shared/ac/{s}", .{records[0]}));
    try t.expect(std.mem.indexOf(u8, ac, &digestOf(served)) != null);
    try t.expect(h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&k.hex})));
}

test "job-build: a download from a host the network refuses is exit 1, naming its URL, and stores nothing (defect: a refused connection answered as a build)" {
    const h = try harness();
    defer h.destroy();
    const url = try refusedUrl(h.a());
    try putDownload(h, url, &sha(served), "");
    const k = try keyOf(h, "//d:f");
    const r = h.run(try flags(h.a(), "//d:f", &k.hex, &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-build: "));
    try t.expect(std.mem.endsWith(u8, r.err, try std.fmt.allocPrint(h.a(), "`: ConnectionRefused `{s}`\n", .{url})));
    try t.expect(!h.has("store/cas"));
    try t.expect(!h.has("store/ns"));
}

test "job-build: a download whose bytes are not the pin's is exit 1, says what was refused, and stores nothing (defect: bytes stored without their hash checked)" {
    const h = try harness();
    defer h.destroy();
    var host: FileHost = undefined;
    try host.start();
    defer host.stop();
    const url = try host.url(h.a());
    // A pin of other bytes of the same size: only the hash tells them apart.
    const other = "another one, too";
    try t.expectEqual(served.len, other.len);
    try putDownload(h, url, &sha(other), "");
    const k = try keyOf(h, "//d:f");
    const r = h.run(try flags(h.a(), "//d:f", &k.hex, &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.out);
    const why = try std.fmt.allocPrint(h.a(), "`: PinMismatch `{s}`\nbuildrules: job-build: the bytes at {s} have sha256 {s}; the pin says {s}. Nothing was stored\n", .{ url, url, &sha(served), &sha(other) });
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-build: "));
    try t.expect(std.mem.endsWith(u8, r.err, why));
    try t.expect(!h.has("store/cas"));
    try t.expect(!h.has("store/ns"));
}

test "job-build: a target whose download is unchanged finds the download's action record and blob, and asks the network nothing (defect: a second fetch of a present pin goes to the network)" {
    const h = try harness();
    defer h.destroy();
    var host: FileHost = undefined;
    try host.start();
    defer host.stop();
    try putDownload(h, try host.url(h.a()), &sha(served), "one");
    const first = try keyOf(h, "//d:f");
    const built = h.run(try flags(h.a(), "//d:f", &first.hex, &.{}));
    try t.expectEqualStrings("", built.err);
    try t.expect(std.mem.endsWith(u8, built.out, " shared written ran 2\n"));

    // The note changes, so the target's key does; the download's pin does not. Its URL now names a refused port, and the network handed in
    // refuses every connection as well.
    try putDownload(h, try refusedUrl(h.a()), &sha(served), "two");
    const second = try keyOf(h, "//d:f");
    try t.expect(!std.mem.eql(u8, &first.hex, &second.hex));
    var network: Network = .{};
    var counter: Counter = .{};
    var no_ctx: u8 = 0;
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const code = job_build.runWith(&h.ctx, (try flags(h.a(), "//d:f", &second.hex, &.{}))[1..], main.version, .{ .ctx = &no_ctx, .vtable = &.{ .run = undefined } }, counter.clock(), network.http());
    try t.expectEqualStrings("", h.err.written());
    try t.expectEqual(@as(u8, 0), code);
    try t.expectEqual(@as(usize, 0), network.gets);
    // The write of the new note ran; the download was found.
    try t.expect(std.mem.endsWith(u8, h.out.written(), " shared written ran 1\n"));
    try t.expect(h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&second.hex})));
}
