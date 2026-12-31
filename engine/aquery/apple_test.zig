//! The prelude's Apple rules (apple_library, apple_binary, apple_resource, apple_bundle, apple_test, and the toolchain rules of the
//! group: apple_toolchain, swift_toolchain, required_reasons_tools) analysed by the engine over the fixture project
//! testdata/apple_project, and their actions compared with those the pinned Buck2 release lists for the same project in this build
//! (`:buck2_apple_actions`), as jvm_test.zig compares the JVM rules over testdata/project (upstream_kit_test.zig). The toolchains are the
//! prelude's own apple_toolchain, swift_toolchain and required_reasons_tools over fake tools, an SDK and a platform named by paths no
//! action reads, and the prelude's cxx_toolchain of a darwin linker; the Apple tools of the rules (`_apple_tools`) are a rule of the
//! fixture (the project's toolchains/toolchains.bzl), as the prelude's own target fails its analysis in the open-source build: nothing is
//! compiled, and no Xcode is installed.
//!
//! Each rule matches when, for each target platform of the project, its target's actions match Buck2's. The rules that do not match yet
//! are listed in testdata/apple_excluded.txt, each with its reason: a rule listed there that matches fails the comparison, as does a rule
//! not listed that does not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const listing = @import("listing.zig");
const kit = @import("upstream_kit_test.zig");
const t = std.testing;
const Upstream = kit.Upstream;
const linux = kit.linux;
const macos = kit.macos;

const apple_binary: kit.Rule = .{ "apple_binary", "root//apple_binary:b" };
const apple_bundle: kit.Rule = .{ "apple_bundle", "root//apple_bundle:app" };
const apple_library: kit.Rule = .{ "apple_library", "root//apple_library:l" };
const apple_resource: kit.Rule = .{ "apple_resource", "root//apple_resource:r" };
const apple_test: kit.Rule = .{ "apple_test", "root//apple_test:t" };
const apple_toolchain: kit.Rule = .{ "apple_toolchain", "toolchains//:apple-default" };
const required_reasons_tools: kit.Rule = .{ "required_reasons_tools", "toolchains//:required_reasons_tools" };
const swift_toolchain: kit.Rule = .{ "swift_toolchain", "toolchains//:swift" };

/// The Apple rules the exclusions file is for.
const apple_rules = [_]kit.Rule{
    apple_binary,
    apple_bundle,
    apple_library,
    apple_resource,
    apple_test,
    apple_toolchain,
    required_reasons_tools,
    swift_toolchain,
};

/// The Apple project and Buck2's listing of it.
fn initApple(u: *Upstream, a: Allocator) !void {
    return u.initProject(a, "apple_project", "buck2_apple_actions.txt");
}

test "aquery: each Apple rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    // One project for every rule: each target is analysed once for each platform, a dependency shared by two rules once. The log names
    // each rule, MATCH, excluded or DIFFERS, then `matching N/M`.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try initApple(&u, a);
    defer u.deinit();
    try t.expectEqual(@as(usize, 0), try kit.compareRules(a, &u, &apple_rules, &apple_rules, "apple_excluded.txt"));
}

test "aquery: apple_bundle called without its required info_plist fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try initApple(&u, a);
    defer u.deinit();
    const want = kit.missingLine(u.buck2.failure("root//apple_missing:") orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
    const message = (try u.p.packageFailure("apple_missing")) orelse return error.PackageLoaded;
    std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
    try t.expectEqualStrings("Missing named-only parameter `info_plist` for call to `apple_bundle`", want);
    try t.expectEqualStrings(want, kit.missingLine(message) orelse return error.NoMissingLine);
}

test "aquery: apple_test fails its analysis at the line of the prelude where Buck2's fails, with Buck2's error, for linux x86_64 and macos arm64" {
    // The prelude at the pin passes `ctx.attrs.default_target_platform`, None for a target that does not set it, to a function whose
    // `platform` is a `str` (apple_test.bzl:286), so that Buck2 fails the analysis of this apple_test, in the configuration its
    // incoming transition gives, as `buck2 bxl root//aquery.bxl:main -- --target root//apple_test:t` printed it over this project:
    //
    //     * prelude/apple/apple_test.bzl:286, in _get_test_info
    //         test_device_type = get_default_test_device(sdk = sdk_name, platform = ctx.att...
    //   error: Value `None` of type `NoneType` does not match the type annotation `str` for argument `platform`
    //      --> prelude/apple/apple_test.bzl:286:28
    //
    // A target whose analysis fails has no listing, so `:buck2_apple_actions` does not ask for it (testdata/apple_excluded.txt).
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try initApple(&u, a);
    defer u.deinit();
    try t.expect(u.buck2.find(apple_test[1], linux) == null);
    for (kit.platforms) |p| {
        var failed: []const u8 = "";
        if (try u.engine(a, apple_test[1], p, &failed)) |_| return error.Analysed;
        std.debug.print("\n{s}\n", .{failed});
        try t.expect(std.mem.indexOf(u8, failed, "Value `None` of type `NoneType` does not match the type annotation `str` for argument `platform`") != null);
        try t.expect(std.mem.indexOf(u8, failed, "apple_test.bzl:286") != null);
    }
}

/// The actions of `target` for `platform` in the engine, or the test fails with the analysis's message printed.
fn engineActions(a: Allocator, u: *Upstream, target: []const u8, platform: []const u8) !kit.Engine {
    var failed: []const u8 = "";
    return (try u.engine(a, target, platform, &failed)) orelse {
        std.debug.print("{s}\n", .{failed});
        return error.AnalysisFailed;
    };
}

test "aquery: apple_library, apple_binary, apple_resource and apple_bundle analysed for linux x86_64 and for macos arm64 take the flags and files each platform selects, as Buck2's do" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try initApple(&u, a);
    defer u.deinit();
    // The library's compiler flag; the toolchain's dsymutil flag in the binary's debug symbols; the resource file in the resource's
    // Xcode data; the code signing flag of the bundle.
    const cases = [_][4][]const u8{
        .{ apple_library[1], linux, "--linux-only", "--macos-only" },
        .{ apple_library[1], macos, "--macos-only", "--linux-only" },
        .{ apple_binary[1], linux, "--dsymutil-linux", "--dsymutil-macos" },
        .{ apple_binary[1], macos, "--dsymutil-macos", "--dsymutil-linux" },
        .{ apple_resource[1], linux, "linux.txt", "macos.txt" },
        .{ apple_resource[1], macos, "macos.txt", "linux.txt" },
        .{ apple_bundle[1], linux, "--sign-linux", "--sign-macos" },
        .{ apple_bundle[1], macos, "--sign-macos", "--sign-linux" },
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

test "aquery: the engine's apple_library with two of its compiler flags in the other order no longer matches Buck2's, and each difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try initApple(&u, a);
    defer u.deinit();
    const target = apple_library[1];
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
