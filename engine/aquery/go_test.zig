//! The prelude's Go rules (go_library, go_binary, go_test, go_exported_library, go_library with cgo, go_bootstrap_binary, and the toolchain
//! rules go_toolchain and go_bootstrap_toolchain) analysed by the engine over the fixture project testdata/project, and
//! their actions compared with those the pinned Buck2 release lists for the same project in this build (`:buck2_actions`), as
//! cxx_test.zig compares the C/C++ rules (upstream_kit_test.zig). The toolchains of the rules are the prelude's own go_distr,
//! go_toolchain, go_bootstrap_distr and go_bootstrap_toolchain over a directory that stands for a Go distribution (the project's
//! toolchains/BUCK.fixture): nothing is compiled, and no Go is installed. The pinned prelude has no rule `cgo_library`: a go_library
//! with cgo enabled and a C file stands for it.
//!
//! Each rule matches when, for each target platform of the project, its target's actions match Buck2's. The rules that do not match yet
//! are listed in testdata/go_excluded.txt, each with its reason: a rule listed there that matches fails the comparison, as does a rule not
//! listed that does not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const listing = @import("listing.zig");
const kit = @import("upstream_kit_test.zig");
const t = std.testing;
const Upstream = kit.Upstream;
const linux = kit.linux;
const macos = kit.macos;

const go_library: kit.Rule = .{ "go_library", "root//go_library:l" };
const go_binary: kit.Rule = .{ "go_binary", "root//go_binary:b" };
const go_test: kit.Rule = .{ "go_test", "root//go_test:t" };
const go_exported_library: kit.Rule = .{ "go_exported_library", "root//go_exported_library:e" };
/// The library with cgo: go_library over a Go file that imports "C", a C file and a header, with cgo enabled.
const cgo_library: kit.Rule = .{ "go_library (cgo)", "root//go_cgo:c" };
const go_bootstrap_binary: kit.Rule = .{ "go_bootstrap_binary", "root//go_bootstrap_binary:b" };
const go_toolchain: kit.Rule = .{ "go_toolchain", "toolchains//:go" };
const go_bootstrap_toolchain: kit.Rule = .{ "go_bootstrap_toolchain", "toolchains//:go_bootstrap" };

/// The Go rules the exclusions file is for.
const go_rules = [_]kit.Rule{
    go_library,
    go_binary,
    go_test,
    go_exported_library,
    cgo_library,
    go_bootstrap_binary,
    go_toolchain,
    go_bootstrap_toolchain,
};

test "aquery: each Go rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    // One project for every rule: each target is analysed once for each platform, a dependency shared by two rules once. The log names
    // each rule, MATCH, excluded or DIFFERS, then `matching N/M`.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    try t.expectEqual(@as(usize, 0), try kit.compareRules(a, &u, &go_rules, &go_rules, "go_excluded.txt"));
}

test "aquery: go_library called without its required name fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const want = kit.missingLine(u.buck2.failure("root//go_missing:") orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
    const message = (try u.p.packageFailure("go_missing")) orelse return error.PackageLoaded;
    std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
    try t.expectEqualStrings("Missing named-only parameter `name` for call to `go_library`", want);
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

test "aquery: go_library analysed for linux x86_64 and for macos arm64 lists its package for the GOOS and build tag each platform selects, as Buck2's does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    // The toolchain's GOOS and its build tag, both selected by the target platform's OS, as `go list` (the prelude's pkg_analyzer) takes them.
    const cases = [_][4][]const u8{
        .{ linux, "-goos, linux", "first_tag,second_tag,linux_tag", "macos_tag" },
        .{ macos, "-goos, darwin", "first_tag,second_tag,macos_tag", "linux_tag" },
    };
    for (cases) |c| {
        const got = try engineActions(a, &u, go_library[1], c[0]);
        const engine_text = try kit.allValues(a, got.actions);
        const buck2_text = try kit.allValues(a, (u.buck2.find(go_library[1], c[0]) orelse return error.NoBuck2Target).actions);
        for ([_][]const u8{ engine_text, buck2_text }) |text| {
            try t.expect(std.mem.indexOf(u8, text, c[1]) != null);
            try t.expect(std.mem.indexOf(u8, text, c[2]) != null);
            try t.expect(std.mem.indexOf(u8, text, c[3]) == null);
        }
    }
}

test "aquery: the engine's go_library with two of its toolchain's build tags in the other order no longer matches Buck2's, and each difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = go_library[1];
    const want = u.buck2.find(target, linux) orelse return error.NoBuck2Target;
    const want_dir = (try listing.targetDir(a, want.label, .buck2)).?;
    const got = try engineActions(a, &u, target, linux);
    // The defect: `second_tag` before `first_tag`, in every value that holds them.
    const changed = try a.alloc(listing.Action, got.actions.len);
    var touched: usize = 0;
    for (got.actions, changed) |x, *y| {
        const attrs = try a.alloc(listing.Attr, x.attrs.len);
        for (x.attrs, attrs) |at, *b| {
            b.* = .{ .name = at.name, .value = try kit.swapped(a, at.value, "first_tag", "second_tag") };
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
    // Each value the defect changed is one more difference, and each names its action and holds the tags in the changed order.
    try t.expectEqual(before.len + touched, after.len);
    var named: usize = 0;
    for (after) |l| named += @intFromBool(std.mem.startsWith(u8, l, "action ") and std.mem.indexOf(u8, l, "second_tag,first_tag") != null);
    try t.expectEqual(touched, named);
}
