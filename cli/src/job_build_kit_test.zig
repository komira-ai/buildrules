//! What the tests of job-build (job_build_test.zig and job_build_fetch_test.zig) share: a repository of targets of writes, dynamic steps,
//! a dependency and commands that fail (`harness`, with an empty store beside it), the key a caller makes for a target (`keyOf`,
//! `keyWith`), a dependency built first (`buildDep`), the flags of a job (`flags`), a clock that is a counter, the SHA-256 of bytes, and
//! a network that refuses every connection.

const std = @import("std");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const job = @import("job");
const client = @import("client");
const events = @import("events");
const fetch = @import("fetch");
const tree = @import("query").tree;

pub const rules_toml =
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

/// `note` writes a file; `use` writes a file and depends on its `deps`; `cc` runs a command; `dyn` writes a file a dynamic step reads;
/// `endless` has a step that registers itself again for ever; `lost` writes the file its step reads, then runs a command (`Forgets`).
pub const defs_bzl =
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

pub const p_build =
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
pub fn harness() !*kit.Harness {
    const h = try kit.Harness.create();
    try h.put("repo/RULES.toml", rules_toml);
    try h.put("repo/prelude/prelude.bzl", prelude_bzl);
    try h.put("repo/cfg/RULES", cfg_build);
    try h.put("repo/p/defs.bzl", defs_bzl);
    try h.put("repo/p/RULES", p_build);
    try h.tmp.dir.makePath("store");
    return h;
}

pub const Keyed = struct { label: []const u8, hex: [64]u8, digest: [32]u8, providers: *const job.target_job.Collection };

/// The key of `target` at the harness's repository, as a caller makes it: the configured label, the key's hexadecimal and the providers
/// of its analysis.
pub fn keyOf(h: *kit.Harness, target: []const u8) !Keyed {
    return keyWith(h, target, &.{});
}

/// `keyOf` of a target whose dependencies `deps` (each as `keyOf` gave it) a caller keyed first.
pub fn keyWith(h: *kit.Harness, target: []const u8, deps: []const Keyed) !Keyed {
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
pub fn buildDep(h: *kit.Harness, target: []const u8, k: Keyed) !void {
    const built = h.run(try flags(h.a(), target, &k.hex, &.{}));
    if (built.code != 0) {
        std.debug.print("the job of the dependency `{s}` exited {d}: {s}\n", .{ target, built.code, built.err });
        return error.TestUnexpectedResult;
    }
}

/// The flags of a job of `target` with the key `hex`, then `more`.
pub fn flags(a: std.mem.Allocator, target: []const u8, hex: []const u8, more: []const []const u8) ![]const []const u8 {
    const base = [_][]const u8{ "job-build", "--tree", "repo", "--store", "store", "--target", target, "--platform", "//cfg:linux", "--principal", "ci", "--class", "trusted", "--key", hex };
    return std.mem.concat(a, []const u8, &.{ &base, more });
}

pub const zeros = "0" ** 64;

/// A clock that is a counter: each read is one microsecond after the last.
pub const Counter = struct {
    us: u64 = 1_000_000,

    pub fn clock(c: *Counter) events.writer.Clock {
        return .{ .ctx = c, .now_us = now };
    }

    fn now(ctx: *anyopaque) u64 {
        const c: *Counter = @ptrCast(@alignCast(ctx));
        c.us += 1;
        return c.us;
    }
};

pub fn sha(bytes: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

/// An `Http` that refuses every connection, as a job's network with nothing allowed does, and counts the GETs it was asked.
pub const Network = struct {
    gets: usize = 0,

    pub fn http(n: *Network) fetch.Http {
        return .{ .ctx = n, .vtable = &.{ .get = get } };
    }

    fn get(ctx: *anyopaque, _: []const u8, _: u64, _: fetch.Sink, _: *u16) anyerror!void {
        const n: *Network = @ptrCast(@alignCast(ctx));
        n.gets += 1;
        return error.ConnectionRefused;
    }
};
