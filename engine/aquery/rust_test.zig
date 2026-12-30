//! The prelude's Rust rules (rust_library, rust_binary, rust_test, and the toolchain rule of the group, system_rust_toolchain) analysed
//! by the engine over the fixture project testdata/project, and their actions compared with those the pinned Buck2 release lists for the
//! same project in this build (`:buck2_actions`), as cxx_test.zig compares the C/C++ rules (upstream_kit_test.zig). The Rust toolchain is
//! the prelude's own `system_rust_toolchain`, whose tools are words no action runs, and the C/C++ toolchain the binaries link with is
//! cxx_test.zig's, over fake tools (the project's toolchains/BUCK.fixture): nothing is compiled, and no compiler is installed.
//!
//! Each rule matches when, for each target platform of the project, its target's actions match Buck2's. The rules that do not match yet
//! are listed in testdata/rust_excluded.txt, each with its reason: a rule listed there that matches fails the comparison, as does a rule
//! not listed that does not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const listing = @import("listing.zig");
const kit = @import("upstream_kit_test.zig");
const t = std.testing;
const Upstream = kit.Upstream;
const linux = kit.linux;
const macos = kit.macos;

const rust_library: kit.Rule = .{ "rust_library", "root//rust_library:l" };
const rust_binary: kit.Rule = .{ "rust_binary", "root//rust_binary:b" };
const rust_test: kit.Rule = .{ "rust_test", "root//rust_test:t" };
const system_rust_toolchain: kit.Rule = .{ "system_rust_toolchain", "toolchains//:rust" };

/// The Rust rules the exclusions file is for.
const rust_rules = [_]kit.Rule{ rust_library, rust_binary, rust_test, system_rust_toolchain };

test "aquery: each Rust rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    // One project for every rule: each target is analysed once for each platform, a dependency shared by two rules once. The log names
    // each rule, MATCH, excluded or DIFFERS, then `matching N/M`.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    try t.expectEqual(@as(usize, 0), try kit.compareRules(a, &u, &rust_rules, &rust_rules, "rust_excluded.txt"));
}

test "aquery: rust_library called without its required name fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const want = kit.missingLine(u.buck2.failure("root//rust_missing:") orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
    const message = (try u.p.packageFailure("rust_missing")) orelse return error.PackageLoaded;
    std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
    try t.expectEqualStrings("Missing named-only parameter `name` for call to `rust_library`", want);
    try t.expectEqualStrings(want, kit.missingLine(message) orelse return error.NoMissingLine);
}

/// The actions of `target` for `platform` in the engine, or the test fails with the analysis's message printed.
fn engineActions(a: Allocator, u: *Upstream, target: []const u8, platform: []const u8) !kit.Engine {
    var failed: []const u8 = "";
    return (try u.engine(a, target, platform, &failed)) orelse {
        std.debug.print("{s}\n", .{failed});
        return error.AnalysisFailed;
    };
}

test "aquery: rust_library analysed for linux x86_64 and for macos arm64 takes the flags and target triple each platform selects, as Buck2's does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    // The library's own flag and the toolchain's, each selected by the target platform's OS, and the toolchain's default target triple,
    // selected by its OS and CPU.
    const cases = [_]struct { platform: []const u8, has: []const []const u8, lacks: []const []const u8 }{
        .{
            .platform = linux,
            .has = &.{ "--linux-only", "--toolchain-linux", "--target=x86_64-unknown-linux-gnu" },
            .lacks = &.{ "--macos-only", "--toolchain-macos", "apple-darwin" },
        },
        .{
            .platform = macos,
            .has = &.{ "--macos-only", "--toolchain-macos", "--target=aarch64-apple-darwin" },
            .lacks = &.{ "--linux-only", "--toolchain-linux", "linux-gnu" },
        },
    };
    for (cases) |c| {
        const got = try engineActions(a, &u, rust_library[1], c.platform);
        const engine_text = try kit.allValues(a, got.actions);
        const buck2_text = try kit.allValues(a, (u.buck2.find(rust_library[1], c.platform) orelse return error.NoBuck2Target).actions);
        for ([_][]const u8{ engine_text, buck2_text }) |text| {
            for (c.has) |s| try t.expect(std.mem.indexOf(u8, text, s) != null);
            for (c.lacks) |s| try t.expect(std.mem.indexOf(u8, text, s) == null);
        }
    }
}

test "aquery: the engine's rust_library with two of its rustc flags in the other order no longer matches Buck2's, and each difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = rust_library[1];
    const want = u.buck2.find(target, linux) orelse return error.NoBuck2Target;
    const want_dir = (try listing.targetDir(a, want.label, .buck2)).?;
    const got = try engineActions(a, &u, target, linux);
    // The defect: `--second-flag` before `--first-flag`, in every value that holds them.
    const changed = try a.alloc(listing.Action, got.actions.len);
    var touched: usize = 0;
    for (got.actions, changed) |x, *y| {
        const attrs = try a.alloc(listing.Attr, x.attrs.len);
        for (x.attrs, attrs) |at, *b| {
            b.* = .{ .name = at.name, .value = try kit.swapped(a, at.value, "--first-flag", "--second-flag") };
            touched += @intFromBool(b.value.ptr != at.value.ptr);
        }
        y.* = .{ .attrs = attrs, .outputs = x.outputs };
    }
    try t.expect(touched != 0);
    const before = try listing.compare(a, want.actions, want_dir, got.actions, got.dir);
    try t.expectEqual(@as(usize, 0), before.len);
    const after = try listing.compare(a, want.actions, want_dir, changed, got.dir);
    std.debug.print("\n", .{});
    for (after) |l| std.debug.print("{s}\n", .{l});
    // Each value the defect changed is one more difference, and each names its action and holds the flags in the changed order.
    try t.expectEqual(before.len + touched, after.len);
    var named: usize = 0;
    for (after) |l| named += @intFromBool(std.mem.startsWith(u8, l, "action ") and std.mem.indexOf(u8, l, "--second-flag\\n--first-flag") != null);
    try t.expectEqual(touched, named);
}
