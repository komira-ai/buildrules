//! The platform a target is configured for (platform.zig), and the execution platforms.

const std = @import("std");
const tree = @import("tree");
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

/// The configuration `cquery` prints for `target`, with `flag` (`--target-platforms`) when not null, in a repository of `files` and
/// RULES.toml `rules`; or the refusal.
fn cfgOf(a: std.mem.Allocator, files: []const [2][]const u8, rules: []const u8, target: []const u8, flag: ?[]const u8) ![]const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(a, target);
    if (flag) |f| try argv.appendSlice(a, &.{ "--target-platforms", f });
    const got = try kit.cquery(a, files, rules, argv.items);
    try kit.expectCqueryWith(files, rules, argv.items, got);
    if (!std.mem.startsWith(u8, got, "exit 0\nout:\n")) return got;
    const line = got["exit 0\nout:\n".len..];
    const open = std.mem.indexOfScalar(u8, line, '(').?;
    return line[open + 1 .. std.mem.indexOfScalar(u8, line, ')').?];
}

const with_detectors = kit.rules_src ++
    \\
    \\[platforms]
    \\linux = "root//cfg:linux_x86_64"
    \\mac = "root//cfg:macos_arm64"
    \\
    \\[[platform_detectors]]
    \\path = "apps/mac"
    \\platform = "mac"
    \\
    \\[[platform_detectors]]
    \\path = "."
    \\platform = "linux"
    \\
;

test "platform: the flag, then default_target_platform, then the first detector that holds the package, then <unspecified>" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{
        .{ "apps/mac/RULES", "stub(name = \"t\")\nstub(name = \"d\", default_target_platform = \"//cfg:linux_arm64\")\n" },
        .{ "apps/RULES", "stub(name = \"t\")\n" },
    };
    const mac = try cfgOf(a, &files, with_detectors, "//apps/mac:t", null);
    try t.expect(std.mem.startsWith(u8, mac, "root//cfg:macos_arm64#"));
    try t.expect(std.mem.startsWith(u8, try cfgOf(a, &files, with_detectors, "//apps:t", null), "root//cfg:linux_x86_64#"));
    try t.expect(std.mem.startsWith(u8, try cfgOf(a, &files, with_detectors, "//apps/mac:d", null), "root//cfg:linux_arm64#"));
    // The flag wins over both, as a [platforms] name or a label.
    try t.expectEqualStrings(try cfgOf(a, &files, with_detectors, "//apps:t", null), try cfgOf(a, &files, with_detectors, "//apps/mac:d", "linux"));
    try t.expectEqualStrings(mac, try cfgOf(a, &files, with_detectors, "//apps/mac:d", "//cfg:macos_arm64"));
    // No detector, no default: Buck2's built-in configuration.
    try t.expectEqualStrings("<unspecified>", try cfgOf(a, &files, kit.rules_src, "//apps:t", null));
}

fn twoPlatforms(_: void, a: std.mem.Allocator) !void {
    const files = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\")\n" }};
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const n = try g.node(try kit.label(&repo, a, "//pkg:t"));
    const x = try config.platform.targetConfiguration(&g, n, try kit.label(&repo, a, "//cfg:linux_x86_64"));
    const y = try config.platform.targetConfiguration(&g, n, try kit.label(&repo, a, "//cfg:linux_arm64"));
    const cx = config.data.configured(n.label, &x);
    const cy = config.data.configured(n.label, &y);
    try t.expect(cx.label.eql(cy.label));
    try t.expect(!std.mem.eql(u8, &x.bound.hash, &y.bound.hash));
    try t.expect(!std.mem.eql(u8, try cx.text(a), try cy.text(a)));
    try t.expect(std.mem.startsWith(u8, try cx.text(a), "root//pkg:t (root//cfg:linux_x86_64#"));
}

test "platform: configuring one target for two platforms gives two configured labels with different hashes and one unconfigured label" {
    try kit.sweep({}, twoPlatforms);
}

test "platform: the hash does not depend on where the repository is checked out" {
    // The same files in two directories of different paths give the same configured label.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var texts: [2][]const u8 = undefined;
    for (&texts, [_][]const u8{ "one", "checkout/two/deeper" }) |*text, where| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.makePath(where);
        var root = try tmp.dir.openDir(where, .{});
        defer root.close();
        for ([_][2][]const u8{
            .{ "RULES.toml", kit.rules_src },
            .{ "prelude/prelude.bzl", kit.prelude_bzl },
            .{ "cfg/RULES", kit.cfg_build },
            .{ "pkg/RULES", "stub(name = \"t\")\n" },
        }) |f| {
            if (std.fs.path.dirname(f[0])) |d| try root.makePath(d);
            try root.writeFile(.{ .sub_path = f[0], .data = f[1] });
        }
        var dir = tree.DirTree.init(root);
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        try t.expectEqual(@as(u8, 0), config.cquery.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = dir.tree() }, &.{ "//pkg:t", "--target-platforms", "//cfg:linux_arm64" }));
        text.* = out.written();
    }
    try t.expectEqualStrings(texts[0], texts[1]);
}

/// Expects `r` to be the refusal `error.Refused` (an `error.OutOfMemory` passed on to the sweep).
fn expectRefused(r: anytype) !void {
    if (r) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
}

fn platformLabels(_: void, a: std.mem.Allocator) !void {
    const files = [_][2][]const u8{.{ "pkg/RULES", "configuration_alias(name = \"alias\", actual = \"//cfg:linux_x86_64\")\nstub(name = \"t\")\n" }};
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    // Through an alias, the label is the actual platform's, which gives the same configuration (Buck2's test_platform_via_alias).
    const via = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//pkg:alias"));
    try t.expectEqualStrings("root//cfg:linux_x86_64", via.bound.label);
    // A platform whose PlatformInfo names another platform with another configuration (Buck2's test_platform_wrong_label).
    const wrong = try kit.label(&repo, a, "//pkg:t");
    try g.infos.append(a, .{ .label = wrong, .info = .{ .platform = .{ .label = "root//cfg:linux_x86_64", .configuration = try config.Configuration.of(a, "root//cfg:linux_x86_64", &.{}) } } });
    try expectRefused(config.platform.configurationOf(&g, wrong));
    try t.expectEqualStrings("Platform target `root//pkg:t` evaluation returned `ProviderInfo` label `root//cfg:linux_x86_64` which resolved to an unequal configuration", g.message);
    // One that names no platform, or text that is no label, is refused the same way.
    const t2 = try kit.label(&repo, a, "//pkg:t2");
    try g.infos.append(a, .{ .label = t2, .info = .{ .platform = .{ .label = "root//cfg:linux", .configuration = try config.Configuration.of(a, "root//cfg:linux", &.{}) } } });
    try expectRefused(config.platform.configurationOf(&g, t2));
    const t3 = try kit.label(&repo, a, "//pkg:t3");
    try g.infos.append(a, .{ .label = t3, .info = .{ .platform = .{ .label = "not a label", .configuration = try config.Configuration.of(a, "x", &.{}) } } });
    try expectRefused(config.platform.configurationOf(&g, t3));
}

test "platform: a platform label of another platform is held to an equal configuration" {
    try kit.sweep({}, platformLabels);
}

fn executionPlatforms(_: void, a: std.mem.Allocator) !void {
    // execution_platforms is a top-level key: it goes before the first table of RULES.toml.
    const fixed = try std.mem.concat(a, u8, &.{ "execution_platforms = [\"linux\", \"mac\"]\n", kit.rules_src, "\n[platforms]\nlinux = \"root//cfg:linux_x86_64\"\nmac = \"root//cfg:macos_arm64\"\n" });
    const files = [_][2][]const u8{.{ "pkg/RULES", "config_setting(name = \"opt\", values = {\"mode\": \"opt\"})\nconfig_setting(name = \"dbg\", values = {\"mode\": \"dbg\"})\n" }};
    var repo = try kit.Repo.init(a, &files, fixed);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const all = try config.platform.executionPlatforms(&g);
    try t.expectEqual(@as(usize, 2), all.len);
    try t.expectEqualStrings("linux", (try config.platform.executionFor(&g, "root//pkg:t", &.{})).name);
    try t.expectEqualStrings("mac", (try config.platform.executionFor(&g, "root//pkg:t", &.{try kit.label(&repo, a, "//cfg:arm64")})).name);
    try t.expectEqualStrings("linux", (try config.platform.executionFor(&g, "root//pkg:t", &.{try kit.label(&repo, a, "//cfg:is_linux")})).name);
    // A config setting key matches by its config values too: RULES.toml's `mode` is "opt".
    try t.expectEqualStrings("mac", (try config.platform.executionFor(&g, "root//pkg:t", &.{ try kit.label(&repo, a, "//cfg:arm64"), try kit.label(&repo, a, "//pkg:opt") })).name);
    try expectRefused(config.platform.executionFor(&g, "root//pkg:t", &.{try kit.label(&repo, a, "//pkg:dbg")}));
    try t.expectEqualStrings("No compatible execution platform for `root//pkg:t`.", g.message);
    try expectRefused(config.platform.executionFor(&g, "root//pkg:t", &.{ try kit.label(&repo, a, "//cfg:linux"), try kit.label(&repo, a, "//cfg:arm64") }));
    try t.expectEqualStrings("No compatible execution platform for `root//pkg:t`.", g.message);
}

test "platform: a target runs on the first execution platform each of its exec_compatible_with keys matches" {
    try kit.sweep({}, executionPlatforms);
}

test "platform: a platform RULES.toml names with text that is no label is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try std.mem.concat(a, u8, &.{ kit.rules_src, "\n[platforms]\nbad = \"not a label\"\n" });
    const files = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\")\n" }};
    const got = try kit.cquery(a, &files, rules, &.{ "//pkg:t", "--target-platforms=bad" });
    errdefer std.debug.print("{s}\n", .{got});
    try t.expectEqualStrings("exit 1\nout:\nerr:\nRULES.toml: the platform `bad`: Expected pattern to contain `:`, trailing `/...` or literal `...`.\n", got);
}

test "platform: a target platform or an execution platform that is no platform is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\")\n" }};
    try t.expectEqualStrings(
        "Expected `root//cfg:linux` to be a `platform()` target, but it had no `PlatformInfo` provider.",
        try kit.cqueryRefusal(a, &files, &.{ "//pkg:t", "--target-platforms=//cfg:linux" }),
    );
    try kit.sweep({}, execNoPlatform);
}

fn execNoPlatform(_: void, a: std.mem.Allocator) !void {
    const fixed = try std.mem.concat(a, u8, &.{ "execution_platforms = [\"v\"]\n", kit.rules_src, "\n[platforms]\nv = \"root//cfg:linux\"\n" });
    var repo = try kit.Repo.init(a, &.{}, fixed);
    var g = try repo.graph(a, a);
    defer g.deinit();
    try expectRefused(config.platform.executionPlatforms(&g));
    try t.expectEqualStrings("Expected `root//cfg:linux` to be a `platform()` target, but it had no `PlatformInfo` provider.", g.message);
}

test "platform: a detector naming a platform whose target is no label is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = kit.rules_src ++ "\n[platforms]\nbad = \"not a label\"\n\n[[platform_detectors]]\npath = \".\"\nplatform = \"bad\"\n";
    const files = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\")\n" }};
    try t.expectEqualStrings(
        "exit 1\nout:\nerr:\nRULES.toml: the platform `bad`: Expected pattern to contain `:`, trailing `/...` or literal `...`.\n",
        try cfgOf(a, &files, rules, "//pkg:t", null),
    );
}

test "platform: a detector's path is a path of the repository: a target of another cell is held by its cell's directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = kit.rules_src ++
        \\
        \\[platforms]
        \\linux = "root//cfg:linux_x86_64"
        \\mac = "root//cfg:macos_arm64"
        \\
        \\[[platform_detectors]]
        \\path = "pkg/sub"
        \\platform = "mac"
        \\
        \\[[platform_detectors]]
        \\path = "other"
        \\platform = "mac"
        \\
        \\[[platform_detectors]]
        \\path = "."
        \\platform = "linux"
        \\
    ;
    const files = [_][2][]const u8{ .{ "pkg/RULES", "stub(name = \"t\")\n" }, .{ "other/pkg/RULES", "stub(name = \"t\")\n" } };
    // `pkg/sub` does not hold the package `pkg`, `other` does not hold `pkg` of the root cell; `other` holds `pkg` of the cell `other`.
    try t.expect(std.mem.startsWith(u8, try cfgOf(a, &files, rules, "//pkg:t", null), "root//cfg:linux_x86_64#"));
    try t.expect(std.mem.startsWith(u8, try cfgOf(a, &files, rules, "other//pkg:t", null), "root//cfg:macos_arm64#"));
}

fn execBadLabel(_: void, a: std.mem.Allocator) !void {
    const fixed = "execution_platforms = [\"bad\"]\n" ++ kit.rules_src ++ "\n[platforms]\nbad = \"not a label\"\n";
    var repo = try kit.Repo.init(a, &.{}, fixed);
    var g = try repo.graph(a, a);
    defer g.deinit();
    try expectRefused(config.platform.executionPlatforms(&g));
    try t.expectEqualStrings("RULES.toml: the platform `bad`: Expected pattern to contain `:`, trailing `/...` or literal `...`.", g.message);
}

test "platform: an execution platform whose target is no label is refused, naming it" {
    try kit.sweep({}, execBadLabel);
}

fn execListKey(_: void, a: std.mem.Allocator) !void {
    const fixed = "execution_platforms = [\"linux\"]\n" ++ kit.rules_src ++ "\n[platforms]\nlinux = \"root//cfg:linux_x86_64\"\n";
    const files = [_][2][]const u8{.{ "pkg/RULES", "config_setting(name = \"fl\", values = {\"flags\": \"-g\"})\n" }};
    var repo = try kit.Repo.init(a, &files, fixed);
    var g = try repo.graph(a, a);
    defer g.deinit();
    try expectRefused(config.platform.executionFor(&g, "root//pkg:t", &.{try kit.label(&repo, a, "//pkg:fl")}));
    try t.expectEqualStrings("config_setting `values`: the config key `flags` is a list, and a value compares one string", g.message);
}

test "platform: an exec_compatible_with key comparing a list config key is refused" {
    try kit.sweep({}, execListKey);
}
