//! The prelude's C/C++ rules (cxx_library, cxx_binary, cxx_test, cxx_toolchain, prebuilt_cxx_library, cxx_genrule,
//! cxx_precompiled_header) analysed by the engine over the fixture project testdata/project, and their actions compared with those the
//! pinned Buck2 release lists for the same project in this build (`:buck2_actions`), as upstream_test.zig compares the generic rules
//! (upstream_kit_test.zig). The toolchain of the rules is the prelude's own `cxx_toolchain` over fake tools (the project's
//! toolchains/BUCK.fixture): nothing is compiled, and no compiler is installed.
//!
//! Each rule matches when, for each target platform of the project, its target's actions match Buck2's. The rules that do not match yet
//! are listed in testdata/cxx_excluded.txt, each with its reason: a rule listed there that matches fails its test, as does a rule not
//! listed that does not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const listing = @import("listing.zig");
const kit = @import("upstream_kit_test.zig");
const t = std.testing;
const Upstream = kit.Upstream;
const linux = kit.linux;
const macos = kit.macos;

const cxx_library: kit.Rule = .{ "cxx_library", "root//cxx_library:l" };
const cxx_binary: kit.Rule = .{ "cxx_binary", "root//cxx_binary:b" };
const cxx_test: kit.Rule = .{ "cxx_test", "root//cxx_test:t" };
const cxx_toolchain: kit.Rule = .{ "cxx_toolchain", "toolchains//:cxx" };
const prebuilt_cxx_library: kit.Rule = .{ "prebuilt_cxx_library", "root//prebuilt_cxx_library:p" };
const cxx_genrule: kit.Rule = .{ "cxx_genrule", "root//cxx_genrule:g" };
/// The library compiled with the precompiled header: the header's own target has no action, in Buck2 as in the engine.
const cxx_precompiled_header: kit.Rule = .{ "cxx_precompiled_header", "root//cxx_precompiled_header:l" };

/// The C/C++ rules the exclusions file is for.
const cxx_rules = [_]kit.Rule{ cxx_library, cxx_binary, cxx_test, cxx_toolchain, prebuilt_cxx_library, cxx_genrule, cxx_precompiled_header };

/// The rule `r` compared with Buck2's, for both platforms; it fails when it is wrong (`kit.compareRules`).
fn expectRule(r: kit.Rule) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    try t.expectEqual(@as(usize, 0), try kit.compareRules(a, &u, &.{r}, &cxx_rules, "cxx_excluded.txt"));
}

test "aquery: cxx_library gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try expectRule(cxx_library);
}

test "aquery: cxx_binary gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try expectRule(cxx_binary);
}

test "aquery: cxx_test gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try expectRule(cxx_test);
}

test "aquery: cxx_toolchain over fake tools gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try expectRule(cxx_toolchain);
}

test "aquery: prebuilt_cxx_library gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try expectRule(prebuilt_cxx_library);
}

test "aquery: cxx_genrule gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try expectRule(cxx_genrule);
}

test "aquery: a library compiled with a cxx_precompiled_header gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try expectRule(cxx_precompiled_header);
}

test "aquery: cxx_precompiled_header called without its required src fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const want = kit.missingLine(u.buck2.failure("root//cxx_missing:") orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
    const message = (try u.p.packageFailure("cxx_missing")) orelse return error.PackageLoaded;
    std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
    try t.expectEqualStrings("Missing named-only parameter `src` for call to `cxx_precompiled_header`", want);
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

test "aquery: cxx_toolchain analysed for linux x86_64 and for macos arm64 takes the C compiler flag each platform selects, as Buck2's does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    // The C compiler flag of the toolchain, selected by the target platform's OS. (cxx_library's own selected flag is compared with the
    // rule, once it is no longer excluded.)
    const cases = [_][4][]const u8{
        .{ cxx_toolchain[1], linux, "--toolchain-linux", "--toolchain-macos" },
        .{ cxx_toolchain[1], macos, "--toolchain-macos", "--toolchain-linux" },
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

test "aquery: the engine's cxx_toolchain with two of its C compiler flags in the other order no longer matches Buck2's, and each difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = cxx_toolchain[1];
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
