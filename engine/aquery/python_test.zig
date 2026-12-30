//! The prelude's Python rules (python_library, python_binary, python_test, python_bootstrap_library, python_bootstrap_binary,
//! prebuilt_python_library) analysed by the engine over the fixture project testdata/project, and their actions compared with those the
//! pinned Buck2 release lists for the same project in this build (`:buck2_actions`), as upstream_test.zig compares the generic rules
//! (upstream_kit_test.zig). The toolchains of the rules are the prelude's own `system_python_toolchain` and `python_bootstrap_toolchain`
//! over fake interpreters (the project's toolchains/BUCK.fixture), and the prelude's own tools (prelude//python/tools) are bootstrap
//! binaries over the fake interpreter: nothing is run, and no Python is installed.
//!
//! Each rule matches when, for each target platform of the project, its target's actions match Buck2's. The rules that do not match yet
//! are listed in testdata/python_excluded.txt, each with its reason: a rule listed there that matches fails the comparison, as does a rule
//! not listed that does not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const listing = @import("listing.zig");
const kit = @import("upstream_kit_test.zig");
const t = std.testing;
const Upstream = kit.Upstream;
const linux = kit.linux;
const macos = kit.macos;

const python_library: kit.Rule = .{ "python_library", "root//python_library:l" };
const python_binary: kit.Rule = .{ "python_binary", "root//python_binary:b" };
const python_test: kit.Rule = .{ "python_test", "root//python_test:t" };
const python_bootstrap_library: kit.Rule = .{ "python_bootstrap_library", "root//python_bootstrap_library:l" };
const python_bootstrap_binary: kit.Rule = .{ "python_bootstrap_binary", "root//python_bootstrap_binary:b" };
const prebuilt_python_library: kit.Rule = .{ "prebuilt_python_library", "root//prebuilt_python_library:p" };

/// The Python rules the exclusions file is for.
const python_rules = [_]kit.Rule{
    python_library,
    python_binary,
    python_test,
    python_bootstrap_library,
    python_bootstrap_binary,
    prebuilt_python_library,
};

test "aquery: each Python rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    // One project for every rule: each target is analysed once for each platform, a dependency shared by two rules once. The log names
    // each rule, MATCH, excluded or DIFFERS, then `matching N/M`.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    try t.expectEqual(@as(usize, 0), try kit.compareRules(a, &u, &python_rules, &python_rules, "python_excluded.txt"));
}

test "aquery: python_bootstrap_binary called without its required main fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const want = kit.missingLine(u.buck2.failure("root//python_missing:") orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
    const message = (try u.p.packageFailure("python_missing")) orelse return error.PackageLoaded;
    std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
    try t.expectEqualStrings("Missing named-only parameter `main` for call to `python_bootstrap_binary`", want);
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

test "aquery: python_binary analysed for linux x86_64 and for macos arm64 takes the package build flag each platform selects, as Buck2's does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = python_binary[1];
    for ([_][3][]const u8{ .{ linux, "--linux-only", "--macos-only" }, .{ macos, "--macos-only", "--linux-only" } }) |c| {
        const got = try engineActions(a, &u, target, c[0]);
        const engine_text = try kit.allValues(a, got.actions);
        const buck2_text = try kit.allValues(a, (u.buck2.find(target, c[0]) orelse return error.NoBuck2Target).actions);
        for ([_][]const u8{ engine_text, buck2_text }) |text| {
            try t.expect(std.mem.indexOf(u8, text, c[1]) != null);
            try t.expect(std.mem.indexOf(u8, text, c[2]) == null);
        }
    }
}

test "aquery: the engine's python_binary with two of its package build flags in the other order no longer matches Buck2's, and each difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = python_binary[1];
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
