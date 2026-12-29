//! What the tests of configured targets share: the RULES.toml that names their platforms, the names of the configurations (`fill`), and a
//! run of `cquery` over one package with its answer or its refusal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

/// The platforms of RULES.toml these tests name: `linux_again` is a second name of `linux`'s target.
pub const platforms_toml =
    \\
    \\[platforms]
    \\linux = "root//cfg:linux_x86_64"
    \\linux_again = "root//cfg:linux_x86_64"
    \\linux_arm = "root//cfg:linux_arm64"
    \\mac = "root//cfg:macos_arm64"
    \\
;

/// RULES.toml with `execution_platforms = <list>` (a TOML array) and the platforms above.
pub fn rulesWith(comptime list: []const u8) []const u8 {
    // execution_platforms is a top-level key: it goes before the first table of RULES.toml.
    return "execution_platforms = " ++ list ++ "\n" ++ kit.rules_src ++ platforms_toml;
}

pub const linux_then_mac = rulesWith("[\"linux\", \"mac\"]");

/// `text` with `{L}`, `{A}` and `{M}` replaced by the configurations of the kit's platforms, as Buck2 prints them (`label#hash`).
pub fn fill(a: Allocator, text: []const u8) ![]const u8 {
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var out = text;
    for ([_][2][]const u8{ .{ "{L}", "//cfg:linux_x86_64" }, .{ "{A}", "//cfg:linux_arm64" }, .{ "{M}", "//cfg:macos_arm64" } }) |p| {
        const c = try config.platform.configurationOf(&g, try kit.label(&repo, a, p[1]));
        out = try std.mem.replaceOwned(u8, a, out, p[0], try c.text(a));
    }
    return out;
}

/// Expects `cquery` over `files` (`pkg/RULES` holding `build`) and RULES.toml `rules` with `argv` to give `want` (filled), as the kit
/// joins it; also run with allocations refused (kit `expectCqueryWith`).
pub fn expectRun(build: []const u8, rules: []const u8, argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{.{ "pkg/RULES", build }};
    const filled = try fill(arena.allocator(), want);
    const got = try kit.cquery(arena.allocator(), &files, rules, argv);
    try t.expectEqualStrings(filled, got);
    try kit.expectCqueryWith(&files, rules, argv, filled);
}

/// Expects `cquery` to refuse with `why` (filled).
pub fn expectRefusal(build: []const u8, rules: []const u8, argv: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectRun(build, rules, argv, try std.mem.concat(arena.allocator(), u8, &.{ "exit 1\nout:\nerr:\n", why, "\n" }));
}

pub const on_linux = "--target-platforms=//cfg:linux_x86_64";

pub const on_mac = "--target-platforms=//cfg:macos_arm64";

pub const exec_build =
    \\stub(name = "tool")
    \\stub(name = "lib")
    \\stub(name = "lib2")
    \\tool_user(name = "app", deps = [":lib"], exec_deps = [":tool"])
    \\
;
