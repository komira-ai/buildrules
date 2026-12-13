//! One target built for linux x86_64, linux arm64 and macOS arm64, the three platforms of platforms/BUCK, each `select()` checked to pick
//! its platform's branch; the configuration rules declared by rules/minicfg/rules.bzl (staged as the tests' data), the engine computing
//! their providers. A platform missing one of its constraints fails the configuration of the target.

const std = @import("std");
const tree = @import("tree");
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

const rules_text =
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
;

/// The prelude: minicfg's rules, and `config_setting` and `stub` (minicfg has neither).
const prelude =
    \\load("//minicfg:rules.bzl", _constraint_setting = "constraint_setting", _constraint_value = "constraint_value", _platform = "platform")
    \\
    \\constraint_setting = _constraint_setting
    \\constraint_value = _constraint_value
    \\platform = _platform
    \\
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\config_setting = rule(impl = _impl, attrs = {"constraint_values": attrs.list(attrs.dep(providers = [ConstraintValueInfo]), default = [])})
    \\stub = rule(impl = _impl, attrs = {"os": attrs.string(), "cpu": attrs.string(), "host": attrs.string()})
    \\
;

/// platforms/BUCK's settings, values and platforms (its names), and its config settings of each (OS, CPU) pair.
const platforms_build =
    \\constraint_setting(name = "os")
    \\constraint_setting(name = "cpu")
    \\constraint_value(name = "linux", constraint_setting = ":os")
    \\constraint_value(name = "macos", constraint_setting = ":os")
    \\constraint_value(name = "x86_64", constraint_setting = ":cpu")
    \\constraint_value(name = "aarch64", constraint_setting = ":cpu")
    \\platform(name = "linux_x86_64", constraint_values = [":linux", ":x86_64"])
    \\platform(name = "linux_aarch64", constraint_values = [":linux", ":aarch64"])
    \\platform(name = "macos_aarch64", constraint_values = [":macos", ":aarch64"])
    \\platform(name = "linux_no_cpu", constraint_values = [":linux"])
    \\[config_setting(name = "is_" + os + "_" + cpu, constraint_values = [":" + os, ":" + cpu]) for os in ["linux", "macos"] for cpu in ["x86_64", "aarch64"]]
    \\
;

const app_build =
    \\stub(
    \\    name = "app",
    \\    os = select({"//platforms:linux": "linux", "//platforms:macos": "macos"}),
    \\    cpu = select({"//platforms:x86_64": "x86_64", "//platforms:aarch64": "aarch64"}),
    \\    host = select({
    \\        "//platforms:is_linux_x86_64": "linux-x86_64",
    \\        "//platforms:is_linux_aarch64": "linux-arm64",
    \\        "//platforms:is_macos_aarch64": "macos-arm64",
    \\        "//platforms:linux": "some linux",
    \\    }),
    \\)
    \\
;

fn run(a: std.mem.Allocator, platform: []const u8) ![]const u8 {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const minicfg = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "minicfg/rules.bzl" }), 1 << 20);
    var mem = try tree.MemTree.init(a);
    for ([_][2][]const u8{
        .{ "RULES.toml", rules_text },
        .{ "prelude/prelude.bzl", prelude },
        .{ "minicfg/rules.bzl", minicfg },
        .{ "platforms/RULES", platforms_build },
        .{ "app/RULES", app_build },
    }) |f| try mem.addFile(f[0], f[1]);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = config.cquery.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = mem.tree() }, &.{ "//app:app", "--target-platforms", platform, "-a", "os", "-a", "cpu", "-a", "host" });
    return std.fmt.allocPrint(a, "exit {d}\n{s}{s}", .{ code, out.written(), err.written() });
}

test "matrix: one target for linux x86-64, linux arm64 and macOS arm64, each select picking its platform's branch" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = [_][4][]const u8{
        .{ "//platforms:linux_x86_64", "linux", "x86_64", "linux-x86_64" },
        .{ "//platforms:linux_aarch64", "linux", "aarch64", "linux-arm64" },
        .{ "//platforms:macos_aarch64", "macos", "aarch64", "macos-arm64" },
    };
    var seen: [want.len][]const u8 = undefined;
    for (want, &seen) |w, *s| {
        const got = try run(a, w[0]);
        errdefer std.debug.print("{s}\n", .{got});
        const head = try std.fmt.allocPrint(a, "exit 0\n{{\n  \"root//app:app (root{s}#", .{w[0]});
        try t.expect(std.mem.startsWith(u8, got, head));
        const body = try std.fmt.allocPrint(a, ")\": {{\n    \"cpu\": \"{s}\",\n    \"host\": \"{s}\",\n    \"os\": \"{s}\"\n  }}\n}}\n", .{ w[2], w[3], w[1] });
        try t.expect(std.mem.endsWith(u8, got, body));
        s.* = got[head.len - 1 .. std.mem.indexOf(u8, got, ")").?];
    }
    // Three configurations, three hashes.
    try t.expect(!std.mem.eql(u8, seen[0], seen[1]) and !std.mem.eql(u8, seen[1], seen[2]) and !std.mem.eql(u8, seen[0], seen[2]));
}

test "matrix: a platform missing its cpu constraint fails the configuration, naming the select it cannot settle" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try run(a, "//platforms:linux_no_cpu");
    errdefer std.debug.print("{s}\n", .{got});
    try t.expect(std.mem.startsWith(u8, got, "exit 1\nNone of 2 conditions matched configuration `root//platforms:linux_no_cpu#"));
    try t.expect(std.mem.endsWith(u8, got, "` and no default was set:\n  root//platforms:x86_64\n  root//platforms:aarch64\n"));
}
