//! The prelude's Android rules (android_library, android_resource, android_binary, keystore, and the toolchain rules of the group:
//! android_sdk_tools, system_android_toolchain_rule) analysed by the engine over the fixture project testdata/project, and their actions
//! compared with those the pinned Buck2 release lists for the same project in this build (`:buck2_actions`), as jvm_test.zig compares the
//! JVM rules (upstream_kit_test.zig). The Android toolchain is the prelude's own `system_android_toolchain_rule` over the prelude's
//! `android_sdk_tools` (an SDK at a path no action reads) and fake tools; the Java toolchain of the Android rules is a rule of the fixture
//! (the project's toolchains/toolchains.bzl) that gives the prelude's provider for the Java compiler daemon's protocol over the fake java
//! and jars of the toolchains cell: nothing is compiled, and no Android SDK or JDK is installed.
//!
//! Each rule matches when, for each target platform of the project, its target's actions match Buck2's. The rules that do not match yet
//! are listed in testdata/android_excluded.txt, each with its reason: a rule listed there that matches fails the comparison, as does a
//! rule not listed that does not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const listing = @import("listing.zig");
const kit = @import("upstream_kit_test.zig");
const t = std.testing;
const Upstream = kit.Upstream;
const linux = kit.linux;
const macos = kit.macos;

const android_binary: kit.Rule = .{ "android_binary", "root//android_binary:app" };
const android_library: kit.Rule = .{ "android_library", "root//android_library:l" };
const android_resource: kit.Rule = .{ "android_resource", "root//android_resource:r" };
const android_sdk_tools: kit.Rule = .{ "android_sdk_tools", "toolchains//:android_sdk" };
const keystore: kit.Rule = .{ "keystore", "root//android_binary:ks" };
const system_android_toolchain_rule: kit.Rule = .{ "system_android_toolchain_rule", "toolchains//:android" };

/// The Android rules the exclusions file is for.
const android_rules = [_]kit.Rule{
    android_binary,
    android_library,
    android_resource,
    android_sdk_tools,
    keystore,
    system_android_toolchain_rule,
};

test "aquery: each Android rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    // One project for every rule: each target is analysed once for each platform, a dependency shared by two rules once. The log names
    // each rule, MATCH, excluded or DIFFERS, then `matching N/M`.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    try t.expectEqual(@as(usize, 0), try kit.compareRules(a, &u, &android_rules, &android_rules, "android_excluded.txt"));
}

test "aquery: android_binary called without its required keystore fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const want = kit.missingLine(u.buck2.failure("root//android_missing:") orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
    const message = (try u.p.packageFailure("android_missing")) orelse return error.PackageLoaded;
    std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
    try t.expectEqualStrings("Missing named-only parameter `keystore` for call to `android_binary`", want);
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

test "aquery: android_resource, android_library and android_binary analysed for linux x86_64 and for macos arm64 take the aapt2 and compiler flags each platform selects, as Buck2's do" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    // The toolchain's aapt2 flag in android_resource's compile and android_binary's link; the library's own javac flag in its compile.
    const cases = [_][4][]const u8{
        .{ android_resource[1], linux, "--aapt2-linux", "--aapt2-macos" },
        .{ android_resource[1], macos, "--aapt2-macos", "--aapt2-linux" },
        .{ android_binary[1], linux, "--aapt2-linux", "--aapt2-macos" },
        .{ android_binary[1], macos, "--aapt2-macos", "--aapt2-linux" },
        .{ android_library[1], linux, "--linux-only", "--macos-only" },
        .{ android_library[1], macos, "--macos-only", "--linux-only" },
    };
    for (cases) |c| {
        const got = try engineActions(a, &u, c[0], c[1]);
        const engine_text = try kit.allValues(a, got.actions);
        const buck2_text = try kit.allValues(a, (u.buck2.find(c[0], c[1]) orelse return error.NoBuck2Target).actions);
        for ([_][]const u8{ engine_text, buck2_text }) |text| {
            try t.expect(std.mem.indexOf(u8, text, c[2]) != null);
            try t.expect(std.mem.indexOf(u8, text, c[3]) == null);
        }
    }
}

test "aquery: the engine's android_resource with two of its aapt2 flags in the other order no longer matches Buck2's, and each difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = android_resource[1];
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
    for (after) |l| named += @intFromBool(std.mem.startsWith(u8, l, "action ") and holdsInOrder(l, "--second-flag", "--first-flag"));
    try t.expectEqual(touched, named);
}

/// Whether `text` holds `x`, and `y` after it.
fn holdsInOrder(text: []const u8, x: []const u8, y: []const u8) bool {
    const i = std.mem.indexOf(u8, text, x) orelse return false;
    return std.mem.indexOfPos(u8, text, i + x.len, y) != null;
}
