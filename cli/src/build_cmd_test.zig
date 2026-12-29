//! `buildrules build`, `test` and `run` through the command line (cli/build holds the commands and their own tests): the usage lists them
//! and `--help` prints each one's flags; the binary, with no runner given, builds with the local runner over a store directory: a target of
//! writes is built, then found, its events are in the store for `buildrules log`, and a target it cannot plan is exit 1; a runner the
//! context gives builds, and `run` starts the program through the context's seam with the arguments after `--`.
const std = @import("std");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const ctxm = @import("ctx.zig");
const build_cmd = @import("build_cmd");
const t = std.testing;

const rules_toml =
    \\[cells]
    \\root = "."
    \\
;

test "build_cmd: the usage lists build, test and run, and each one's --help prints its flags (defect: a command the usage does not name)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const top = h.run(&.{"--help"});
    try t.expect(kit.contains(top.out, "\n  build   build targets with a runner"));
    try t.expect(kit.contains(top.out, "\n  test    build and run the tests"));
    try t.expect(kit.contains(top.out, "\n  run     build one target and run its RunInfo"));
    for ([_][]const u8{ "build", "test", "run" }) |verb| {
        const r = h.run(&.{ verb, "--help" });
        try t.expectEqual(@as(u8, 0), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "{s}\n", .{build_cmd.usageText(build_cmd.verbOf(verb).?)}), r.out);
    }
}

const exec_rules_toml =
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

/// `note` writes one file.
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

/// The repository of one target that only writes a file.
fn fixture(h: *kit.Harness) !void {
    try h.put("RULES.toml", exec_rules_toml);
    try h.put("prelude/prelude.bzl", prelude_bzl);
    try h.put("cfg/RULES", cfg_build);
    try h.put("p/defs.bzl", defs_bzl);
    try h.put("p/RULES", p_build);
}

/// The id after `Request: ` on the first line of `out`.
fn requestOf(out: []const u8) ![]const u8 {
    const line = std.mem.sliceTo(out, '\n');
    if (!std.mem.startsWith(u8, line, "Request: ")) {
        std.debug.print("the first line of the output is not `Request: ID`; the output:\n{s}\n", .{out});
        return error.TestUnexpectedResult;
    }
    return line["Request: ".len..];
}

/// A command that ended 0 with nothing on standard error; otherwise prints what it said and fails the test.
fn expectCleanRun(r: kit.Run) !void {
    if (r.code == 0 and r.err.len == 0) return;
    std.debug.print("exit {d}\nstandard output:\n{s}\nstandard error:\n{s}\n", .{ r.code, r.out, r.err });
    return error.TestUnexpectedResult;
}

test "build_cmd: the binary with no runner given builds with the local runner into the store directory, and a second build finds the result and runs nothing (defect: a build that claims to have run, or a store that keeps nothing)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try fixture(h);
    const argv = [_][]const u8{ "build", "//p:n", "--platform", "//cfg:linux", "--store", "store" };
    const first = h.run(&argv);
    try expectCleanRun(first);
    try t.expectEqualStrings("", first.err);
    try t.expectEqual(@as(u8, 0), first.code);
    try t.expect(std.mem.startsWith(u8, first.out, "Request: local-"));
    try t.expect(kit.contains(first.out, "\nran root//p:n\n"));
    try t.expect(std.mem.endsWith(u8, first.out, "\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n"));
    try t.expect(h.has("store/ns/shared"));
    const id = try h.a().dupe(u8, try requestOf(first.out));

    const second = h.run(&argv);
    try expectCleanRun(second);
    try t.expectEqualStrings("", second.err);
    try t.expectEqual(@as(u8, 0), second.code);
    try t.expect(kit.contains(second.out, "\nhit root//p:n\n"));
    try t.expect(std.mem.endsWith(u8, second.out, "\nJobs: 1 (cached: 1, ran: 0, failed: 0)\n"));
    // Each request has an id of its own.
    try t.expect(!std.mem.eql(u8, id, try requestOf(second.out)));

    // The first request's events are in the store, where `buildrules log` reads them.
    const log = h.run(&.{ "log", id, "--store", "store" });
    try t.expectEqual(@as(u8, 0), log.code);
    try t.expect(std.mem.endsWith(u8, log.out, "Jobs: 1 (cached: 0, ran: 1, failed: 0)\n"));
}

test "build_cmd: a target the local runner cannot plan is exit 1, and a command line it refuses is exit 2 before any store is made" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try fixture(h);
    const missing = h.run(&.{ "build", "//p:nope", "--platform", "//cfg:linux", "--store", "store" });
    try t.expectEqual(@as(u8, 1), missing.code);
    // A pattern the plan refuses is a target that failed, said on standard output with the reason.
    try t.expectEqualStrings("", missing.err);
    try t.expect(kit.contains(missing.out, "\nfailed root//p:nope: "));
    const unknown_package = h.run(&.{ "build", "//a:b", "--store", "other" });
    try t.expectEqual(@as(u8, 1), unknown_package.code);
    try t.expectEqualStrings("", unknown_package.err);
    try t.expect(kit.contains(unknown_package.out, "\nfailed root//a:b: "));
    const usage = h.run(&.{ "test", "//a:b", "--frob", "--store", "none" });
    try t.expectEqual(@as(u8, 2), usage.code);
    try t.expect(!h.has("none"));
}

var spawned: [8][]const u8 = undefined;
var spawned_len: usize = 0;

fn fakeSpawn(ctx: *ctxm.Ctx, argv: []const []const u8) anyerror!u8 {
    if (!kit.replaying) {
        spawned_len = 0;
        for (argv) |x| {
            if (spawned_len == spawned.len) {
                std.debug.print("the program was started with more than {d} arguments\n", .{spawned.len});
                return error.TestUnexpectedResult;
            }
            spawned[spawned_len] = try ctx.a.dupe(u8, x);
            spawned_len += 1;
        }
    }
    return 5;
}

/// A runner whose one target has a RunInfo.
const Runner = struct {
    const vtable = build_cmd.Runner.VTable{ .begin = begin, .build = build, .testPattern = testPattern, .end = end, .report = report };
    var unused: u8 = 0;

    fn runner() build_cmd.Runner {
        return .{ .ctx = &unused, .vtable = &vtable };
    }

    fn begin(_: *anyopaque, a: std.mem.Allocator, _: *const build_cmd.runner.Request) anyerror![]const u8 {
        return a.dupe(u8, "r1");
    }

    fn build(_: *anyopaque, a: std.mem.Allocator, _: build_cmd.runner.Pattern) anyerror!build_cmd.runner.Batch {
        const targets = try a.alloc(build_cmd.runner.Built, 1);
        targets[0] = .{ .label = "root//a:bin", .status = .ran, .run = &.{"buck-out/bin"} };
        return .{ .targets = targets, .jobs = .{ .jobs = 1, .ran = 1 } };
    }

    fn testPattern(_: *anyopaque, _: std.mem.Allocator, _: build_cmd.runner.Pattern) anyerror!build_cmd.runner.Tested {
        return error.NotHere;
    }

    fn end(_: *anyopaque, _: std.mem.Allocator) anyerror!void {}

    fn report(_: *anyopaque, _: std.mem.Allocator) anyerror![]const u8 {
        return error.NotHere;
    }
};

test "build_cmd: run builds with the context's runner and starts the program through the context's seam, exiting with its code (defect: the program started outside the seam, or its code lost)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put("RULES.toml", rules_toml);
    h.ctx.builder = Runner.runner();
    h.ctx.runner = &fakeSpawn;
    spawned_len = 0;
    const r = h.run(&.{ "run", "//a:bin", "--", "x" });
    try t.expectEqual(@as(u8, 5), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("Request: r1\nran root//a:bin\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", r.err);
    try t.expectEqual(@as(usize, 2), spawned_len);
    try t.expectEqualStrings("buck-out/bin", spawned[0]);
    try t.expectEqualStrings("x", spawned[1]);
    // the runner's other calls, which this runner refuses, for the record of the test.
    try t.expectError(error.NotHere, Runner.testPattern(&Runner.unused, h.a(), .{ .recursive = .{ .cell = "root", .path = "" } }));
    try t.expectError(error.NotHere, Runner.report(&Runner.unused, h.a()));
}
