//! The parts of the farm runner (farm.zig) a program gives it: the job keyer, which analyses a target here to make the key its job
//! checks, over a repository in memory; and the pause, the thread's sleep.
const std = @import("std");
const job = @import("job");
const tree = @import("tree");
const farm = @import("farm.zig");
const kit = @import("farm_kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

test "farm program: the job keyer makes the key the job makes, and says what the job refuses (defect: the farm sent a key its job refuses)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    for (repo) |x| try mem.addFile(x[0], x[1]);
    const store = try std.heap.page_allocator.create(kit.MemStore);
    store.* = .{};
    var none: u8 = 0;
    const in: job.target_job.Inputs = .{
        .tree = mem.tree(),
        .store = store.store(),
        .target = "",
        .platform = "//cfg:linux",
        .who = .{ .principal = .{ .name = "ci" }, .class = .trusted },
        .expected = undefined,
        .engine = "engine 1",
        .project_root = "/project",
        .sandbox = .{ .ctx = &none, .vtable = &.{ .run = noRun } },
        .providers = .{ .ctx = &none, .read = noProviders },
    };
    var jk: farm.JobKeyer = .{ .inputs = in };
    const k = try jk.keyer().key(a, "//p:a", &.{});
    var direct = in;
    direct.target = "//p:a";
    var failure: job.target_job.Failure = .{};
    const want = try job.target_job.finalKey(a, direct, &failure);
    try t.expectEqualSlices(u8, &want.key.digest, &k.key.digest);
    try t.expectEqualStrings(want.key.label, k.key.label);
    try t.expectEqual(@as(?u32, null), k.key.cores);
    const refused = try jk.keyer().key(a, "//p:nope", &.{});
    try t.expect(refused == .refused);
    try t.expect(refused.refused.len > 0);
    // An allocation that fails while the key is made is the keyer's error.
    var i: usize = 0;
    while (true) : (i += 1) {
        var each = std.heap.ArenaAllocator.init(t.allocator);
        defer each.deinit();
        var fa = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = i });
        if (jk.keyer().key(fa.allocator(), "//p:a", &.{})) |got| {
            try t.expect(got == .key);
            try t.expectEqualSlices(u8, &want.key.digest, &got.key.digest);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

fn noRun(_: *anyopaque, _: Allocator, _: job.executor.Request) anyerror!job.executor.Finished {
    return error.NoSandbox;
}

fn noProviders(_: *anyopaque, _: Allocator, _: job.target_job.ConfiguredLabel, _: []const u8) Allocator.Error!?*const job.target_job.Collection {
    return null;
}

/// A repository of one package `p` whose target `a` writes a file.
const repo = [_][2][]const u8{
    .{ "RULES.toml", "execution_platforms = [\"exec\"]\nglobals = \"prelude/prelude.bzl\"\n\n[cells]\nroot = \".\"\n\n[platforms]\nexec = \"root//cfg:exec\"\nlinux = \"root//cfg:linux\"\n" },
    .{ "prelude/prelude.bzl",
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
    },
    .{ "cfg/RULES",
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
    },
    .{ "p/defs.bzl",
    \\def _w(ctx):
    \\    out = ctx.actions.write("o.txt", "x")
    \\    return [DefaultInfo(default_output = out)]
    \\w = rule(impl = _w, attrs = {})
    \\
    },
    .{ "p/RULES", "load(\"//p:defs.bzl\", \"w\")\nw(name = \"a\")\n" },
};

test "farm program: the pause of a program is the thread's sleep, called here for no time" {
    // Zero milliseconds: the call is made and nothing is timed (a test asserts no time); the other tests count their pauses instead.
    farm.sleeping().wait(0);
}
