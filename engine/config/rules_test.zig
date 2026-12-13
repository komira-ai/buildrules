//! The configuration rules' providers, computed by the engine (rules.zig), and their refusals.

const std = @import("std");
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

/// The info of `target` in a repository of `files` (with the kit's `cfg/RULES`), or the refusal's message as `error: ...`; written as
/// text in `out` for comparison. The repository and graph are made on `a`.
fn infoText(out: std.mem.Allocator, a: std.mem.Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    const gpa = a;
    var repo = try kit.Repo.init(a, files, kit.rules_src);
    var g = try repo.graph(a, gpa);
    defer g.deinit();
    const i = g.info(try kit.label(&repo, a, target)) catch |e| switch (e) {
        error.Refused => return std.fmt.allocPrint(out, "error: {s}", .{g.message}),
        else => return e,
    };
    var text: std.Io.Writer.Allocating = .init(out);
    const w = &text.writer;
    switch (i) {
        .constraint_setting => |l| try w.print("setting {s}", .{try l.text(out)}),
        .constraint_value => |c| try w.print("value {s} of {s}", .{ try c.value.text(out), try c.setting.text(out) }),
        .config_setting => |s| {
            try w.writeAll("config_setting");
            for (s.constraints) |c| try w.print(" {s}={s}", .{ try c.setting.text(out), try c.value.text(out) });
            for (s.values) |kv| try w.print(" {s}:{s}", .{ kv.key, kv.value });
        },
        .platform => |p| try w.print("platform {s}", .{try p.configuration.text(out)}),
        .execution_platform => |e| try w.print("exec {s} {s} local={} remote={}", .{ try e.label.text(out), try e.configuration.text(out), e.local_enabled, e.remote_enabled }),
        .execution_platforms => |es| {
            try w.writeAll("exec platforms");
            for (es) |e| try w.print(" {s}", .{try e.label.text(out)});
        },
    }
    return text.written();
}

const Case = struct { files: []const [2][]const u8, target: []const u8, want: []const u8 };

fn check(c: Case, gpa: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(c.want, try infoText(arena.allocator(), gpa, c.files, c.target));
}

/// Expects the info of `target` with `build` as `pkg/RULES` to be `want`, also with allocations refused (kit `sweep`).
fn expectInfo(want: []const u8, build: []const u8, target: []const u8) !void {
    const files = [_][2][]const u8{.{ "pkg/RULES", build }};
    try kit.sweep(Case{ .files = &files, .target = target, .want = want }, check);
}

test "rules: constraint settings, values and config settings give Buck2's providers" {
    try expectInfo("setting root//cfg:os", "", "//cfg:os");
    try expectInfo("value root//cfg:linux of root//cfg:os", "", "//cfg:linux");
    // Constraints in Buck2's order (cpu before os), values sorted by key.
    try expectInfo(
        "config_setting root//cfg:cpu=root//cfg:arm64 root//cfg:os=root//cfg:linux a:1 b:2",
        "config_setting(name = \"c\", constraint_values = [\"//cfg:linux\", \"//cfg:arm64\"], values = {\"b\": \"2\", \"a\": \"1\"})\n",
        "//pkg:c",
    );
    // A later value of a setting replaces an earlier one.
    try expectInfo("config_setting root//cfg:os=root//cfg:macos", "config_setting(name = \"c\", constraint_values = [\"//cfg:linux\", \"//cfg:macos\"])\n", "//pkg:c");
}

test "rules: a platform's configuration is its deps' then its constraint values, a later one for a setting winning" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    const want = try config.Configuration.of(a, "root//pkg:p", &.{
        .{ .setting = try kit.label(&repo, a, "//cfg:os"), .value = try kit.label(&repo, a, "//cfg:linux") },
        .{ .setting = try kit.label(&repo, a, "//cfg:cpu"), .value = try kit.label(&repo, a, "//cfg:arm64") },
    });
    try expectInfo(try std.fmt.allocPrint(a, "platform {s}", .{try want.text(a)}),
        \\platform(name = "base", constraint_values = ["//cfg:linux", "//cfg:x86_64"])
        \\platform(name = "p", deps = [":base"], constraint_values = ["//cfg:arm64"])
        \\
    , "//pkg:p");
}

test "rules: a configuration_alias gives its actual's providers" {
    try expectInfo("value root//cfg:linux of root//cfg:os", "configuration_alias(name = \"l\", actual = \"//cfg:linux\")\n", "//pkg:l");
}

test "rules: execution platforms" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    // An execution platform's configuration is its platform's constraints, bound to its own label.
    const own = try config.Configuration.of(a, "root//pkg:e", &.{
        .{ .setting = try kit.label(&repo, a, "//cfg:os"), .value = try kit.label(&repo, a, "//cfg:linux") },
        .{ .setting = try kit.label(&repo, a, "//cfg:cpu"), .value = try kit.label(&repo, a, "//cfg:x86_64") },
    });
    const build =
        \\execution_platform(name = "e", platform = "//cfg:linux_x86_64", remote_enabled = True)
        \\execution_platforms(name = "all", platforms = [":e"])
        \\execution_platforms(name = "none")
        \\execution_platforms(name = "bad", platforms = ["//cfg:linux_x86_64"])
        \\
    ;
    try expectInfo(try std.fmt.allocPrint(a, "exec root//pkg:e {s} local=true remote=true", .{try own.text(a)}), build, "//pkg:e");
    try expectInfo("exec platforms root//pkg:e", build, "//pkg:all");
    try expectInfo("exec platforms root//pkg:none", build, "//pkg:none");
    try expectInfo("error: Expected `root//cfg:linux_x86_64` to be an `execution_platform()` target, but it had no `ExecutionPlatformInfo` provider.", build, "//pkg:bad");
}

test "rules: an unknown constraint is refused with its label" {
    // A platform that names a target that is no constraint value, or no target at all.
    try expectInfo(
        "error: Expected `root//cfg:os` to be a `constraint_value()` target, but it had no `ConstraintValueInfo` provider.",
        "platform(name = \"p\", constraint_values = [\"//cfg:os\"])\n",
        "//pkg:p",
    );
    try expectInfo("error: Unknown target `riscv` from package `root//cfg`.", "platform(name = \"p\", constraint_values = [\"//cfg:riscv\"])\n", "//pkg:p");
    try expectInfo(
        "error: Expected `root//cfg:linux` to be a `constraint_setting()` target, but it had no `ConstraintSettingInfo` provider.",
        "constraint_value(name = \"v\", constraint_setting = \"//cfg:linux\")\n",
        "//pkg:v",
    );
    try expectInfo(
        "error: Expected `root//cfg:linux` to be a `platform()` target, but it had no `PlatformInfo` provider.",
        "platform(name = \"p\", deps = [\"//cfg:linux\"])\n",
        "//pkg:p",
    );
}

test "rules: a target of another rule, a cycle, and a select in a configuration target are refused" {
    try expectInfo("error: `root//pkg:s` is a `stub` target, which has no configuration provider", "stub(name = \"s\")\n", "//pkg:s");
    // An execution platform list naming a target that is refused.
    try expectInfo(
        "error: `root//pkg:s` is a `stub` target, which has no configuration provider",
        "stub(name = \"s\")\nexecution_platforms(name = \"all\", platforms = [\":s\"])\n",
        "//pkg:all",
    );
    // Through an alias, and as the platform of an execution platform.
    try expectInfo("error: `root//pkg:s` is a `stub` target, which has no configuration provider", "stub(name = \"s\")\nconfiguration_alias(name = \"a\", actual = \":s\")\n", "//pkg:a");
    try expectInfo(
        "error: Expected `root//cfg:linux` to be a `platform()` target, but it had no `PlatformInfo` provider.",
        "execution_platform(name = \"e\", platform = \"//cfg:linux\")\n",
        "//pkg:e",
    );
    try expectInfo(
        "error: Cycle in configuration targets: root//pkg:a -> root//pkg:b -> root//pkg:a",
        "configuration_alias(name = \"a\", actual = \":b\")\nconfiguration_alias(name = \"b\", actual = \":a\")\n",
        "//pkg:a",
    );
    try expectInfo(
        "error: `root//pkg:p`: the attribute `constraint_values` of a configuration target cannot hold a `select()`",
        "platform(name = \"p\", constraint_values = select({\"DEFAULT\": [\"//cfg:linux\"]}))\n",
        "//pkg:p",
    );
    // A select in an element of a list, or in a value of a dict.
    try expectInfo(
        "error: `root//pkg:p`: the attribute `constraint_values` of a configuration target cannot hold a `select()`",
        "platform(name = \"p\", constraint_values = [\"//cfg:linux\", select({\"DEFAULT\": \"//cfg:arm64\"})])\n",
        "//pkg:p",
    );
    try expectInfo(
        "error: `root//pkg:c`: the attribute `values` of a configuration target cannot hold a `select()`",
        "config_setting(name = \"c\", values = {\"mode\": select({\"DEFAULT\": \"opt\"})})\n",
        "//pkg:c",
    );
    // A select as the dependency of an alias or of an execution platform, as an execution platform's bool, or as the list of an
    // execution platform list.
    try expectInfo(
        "error: `root//pkg:a`: the attribute `actual` of a configuration target cannot hold a `select()`",
        "configuration_alias(name = \"a\", actual = select({\"DEFAULT\": \"//cfg:linux\"}))\n",
        "//pkg:a",
    );
    try expectInfo(
        "error: `root//pkg:e`: the attribute `platform` of a configuration target cannot hold a `select()`",
        "execution_platform(name = \"e\", platform = select({\"DEFAULT\": \"//cfg:linux_x86_64\"}))\n",
        "//pkg:e",
    );
    try expectInfo(
        "error: `root//pkg:e`: the attribute `local_enabled` of a configuration target cannot hold a `select()`",
        "execution_platform(name = \"e\", platform = \"//cfg:linux_x86_64\", local_enabled = select({\"DEFAULT\": False}))\n",
        "//pkg:e",
    );
    try expectInfo(
        "error: `root//pkg:x`: the attribute `platforms` of a configuration target cannot hold a `select()`",
        "execution_platforms(name = \"x\", platforms = select({\"DEFAULT\": None}))\n",
        "//pkg:x",
    );
}

/// Configuration rules a repository declares with attributes of other types than Buck2's prelude: each in a file of its own, as a
/// rule is named by the global it is assigned to.
const odd = [_][2][]const u8{
    .{ "odd/a.bzl",
    \\def _impl(ctx):
    \\    return []
    \\constraint_value = rule(impl = _impl, attrs = {"constraint_setting": attrs.string()})
    \\platform = rule(impl = _impl, attrs = {"deps": attrs.string()})
    \\config_setting = rule(impl = _impl, attrs = {"constraint_values": attrs.list(attrs.string()), "values": attrs.list(attrs.string(), default = [])})
    \\execution_platform = rule(impl = _impl, attrs = {"platform": attrs.option(attrs.dep(), default = None)})
    \\configuration_alias = rule(impl = _impl, attrs = {"actual": attrs.label()})
    \\execution_platforms = rule(impl = _impl, attrs = {"platforms": attrs.string()})
    \\
    },
    .{ "odd/b.bzl",
    \\def _impl(ctx):
    \\    return []
    \\constraint_value = rule(impl = _impl, attrs = {})
    \\config_setting = rule(impl = _impl, attrs = {"values": attrs.dict(attrs.int(), attrs.string())})
    \\execution_platform = rule(impl = _impl, attrs = {"platform": attrs.dep(), "local_enabled": attrs.string()})
    \\configuration_alias = rule(impl = _impl, attrs = {})
    \\
    },
    .{ "odd/c.bzl",
    \\def _impl(ctx):
    \\    return []
    \\config_setting = rule(impl = _impl, attrs = {"values": attrs.dict(attrs.string(), attrs.int())})
    \\execution_platform = rule(impl = _impl, attrs = {"platform": attrs.dep(), "remote_enabled": attrs.string()})
    \\
    },
    .{ "odd/d.bzl",
    \\def _impl(ctx):
    \\    return []
    \\constraint_value = rule(impl = _impl, attrs = {"constraint_setting": attrs.one_of(attrs.string(), attrs.int())})
    \\execution_platforms = rule(impl = _impl, attrs = {})
    \\
    },
    .{ "odd/RULES",
    \\load("//odd:a.bzl", a_value = "constraint_value", a_platform = "platform", a_setting = "config_setting", a_exec = "execution_platform", a_alias = "configuration_alias", a_execs = "execution_platforms")
    \\load("//odd:b.bzl", b_value = "constraint_value", b_setting = "config_setting", b_exec = "execution_platform", b_alias = "configuration_alias")
    \\load("//odd:c.bzl", c_setting = "config_setting", c_exec = "execution_platform")
    \\load("//odd:d.bzl", d_value = "constraint_value", d_execs = "execution_platforms")
    \\a_value(name = "a_value", constraint_setting = "x")
    \\a_platform(name = "a_platform", deps = "x")
    \\a_setting(name = "a_setting", constraint_values = ["x"])
    \\a_setting(name = "a_values", constraint_values = [], values = ["x"])
    \\a_exec(name = "a_exec")
    \\a_alias(name = "a_alias", actual = "//cfg:linux")
    \\a_execs(name = "a_execs", platforms = "x")
    \\b_value(name = "b_value")
    \\b_setting(name = "b_setting", values = {1: "x"})
    \\b_exec(name = "b_exec", platform = "//cfg:linux_x86_64", local_enabled = "yes")
    \\b_alias(name = "b_alias")
    \\c_setting(name = "c_setting", values = {"k": 1})
    \\c_exec(name = "c_exec", platform = "//cfg:linux_x86_64", remote_enabled = "yes")
    \\d_value(name = "d_value", constraint_setting = "x")
    \\d_execs(name = "d_execs")
    \\
    },
};

const OddCase = struct { target: []const u8, want: []const u8 };

fn checkOdd(c: OddCase, a: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(c.want, try infoText(arena.allocator(), a, &odd, c.target));
}

test "rules: a configuration rule declared with attributes of other types is refused, naming the attribute" {
    const cases = [_]OddCase{
        .{ .target = "//odd:a_value", .want = "error: `root//odd:a_value`: the attribute `constraint_setting` is not a dependency" },
        .{ .target = "//odd:d_value", .want = "error: `root//odd:d_value`: the attribute `constraint_setting` is not a dependency" },
        .{ .target = "//odd:a_platform", .want = "error: `root//odd:a_platform`: the attribute `deps` is not a list of dependencies" },
        .{ .target = "//odd:a_setting", .want = "error: `root//odd:a_setting`: the attribute `constraint_values` is not a list of dependencies" },
        .{ .target = "//odd:a_values", .want = "error: `root//odd:a_values`: the attribute `values` is not a dict of strings" },
        .{ .target = "//odd:a_exec", .want = "error: `root//odd:a_exec` has no `platform`" },
        .{ .target = "//odd:a_execs", .want = "error: `root//odd:a_execs`: the attribute `platforms` is not a list of dependencies" },
        .{ .target = "//odd:b_value", .want = "error: `root//odd:b_value` has no `constraint_setting`" },
        .{ .target = "//odd:b_setting", .want = "error: `root//odd:b_setting`: the attribute `values` is not a dict of strings" },
        .{ .target = "//odd:b_exec", .want = "error: `root//odd:b_exec`: the attribute `local_enabled` is not a bool" },
        .{ .target = "//odd:b_alias", .want = "error: `root//odd:b_alias` has no `actual`" },
        .{ .target = "//odd:c_setting", .want = "error: `root//odd:c_setting`: the attribute `values` is not a dict of strings" },
        // No `local_enabled`: its default; `remote_enabled` read after it.
        .{ .target = "//odd:c_exec", .want = "error: `root//odd:c_exec`: the attribute `remote_enabled` is not a bool" },
        // No `platforms`: the target is its own one execution platform, with no constraint.
        .{ .target = "//odd:d_execs", .want = "exec platforms root//odd:d_execs" },
        // An `attrs.label()` is read as a dependency.
        .{ .target = "//odd:a_alias", .want = "value root//cfg:linux of root//cfg:os" },
    };
    for (cases) |c| try kit.sweep(c, checkOdd);
}

test "rules: a setting refines another when it has more and each of the other's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    const linux: config.Constraint = .{ .setting = try kit.label(&repo, a, "//cfg:os"), .value = try kit.label(&repo, a, "//cfg:linux") };
    const macos: config.Constraint = .{ .setting = linux.setting, .value = try kit.label(&repo, a, "//cfg:macos") };
    const arm: config.Constraint = .{ .setting = try kit.label(&repo, a, "//cfg:cpu"), .value = try kit.label(&repo, a, "//cfg:arm64") };
    const S = config.rules.Setting;
    const opt = [_]config.rules.KeyValue{.{ .key = "mode", .value = "opt" }};
    const dbg = [_]config.rules.KeyValue{.{ .key = "mode", .value = "dbg" }};
    const linux_arm: S = .{ .constraints = &.{ linux, arm }, .values = &.{} };
    try t.expect(linux_arm.refines(.{ .constraints = &.{linux}, .values = &.{} }));
    try t.expect(!(S{ .constraints = &.{linux}, .values = &.{} }).refines(linux_arm));
    // More, but not each of the other's: another value of a setting, a constraint missing, a config value missing or different.
    try t.expect(!(S{ .constraints = &.{ macos, arm }, .values = &.{} }).refines(.{ .constraints = &.{linux}, .values = &.{} }));
    try t.expect(!(S{ .constraints = &.{arm}, .values = &opt }).refines(.{ .constraints = &.{linux}, .values = &.{} }));
    try t.expect(!linux_arm.refines(.{ .constraints = &.{}, .values = &opt }));
    try t.expect(!(S{ .constraints = &.{linux}, .values = &dbg }).refines(.{ .constraints = &.{}, .values = &opt }));
    try t.expect((S{ .constraints = &.{linux}, .values = &opt }).refines(.{ .constraints = &.{}, .values = &opt }));
    const jobs_opt = [_]config.rules.KeyValue{ .{ .key = "jobs", .value = "4" }, .{ .key = "mode", .value = "opt" } };
    try t.expect((S{ .constraints = &.{linux}, .values = &jobs_opt }).refines(.{ .constraints = &.{}, .values = &opt }));
}
