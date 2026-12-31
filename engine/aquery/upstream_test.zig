//! The prelude's generic rules (genrule, export_file, filegroup, alias, command_alias, sh_binary, sh_test, test_suite, http_file,
//! http_archive, remote_file, zip_file) analysed by the engine over the fixture project testdata/project, with Buck2's prelude at the commit
//! its RULES.toml pins (engine/rules_toml's `:buck2`, unpacked), and their actions compared with those the pinned Buck2 release lists for
//! the same project in this build (`:buck2_actions`, tools/buck2_cases/prelude_actions.zig). The project's build files are named
//! `BUCK.fixture` in the repository (so that they are no packages of it); the tests read each as `BUCK`, as Buck2's project does.
//!
//! A rule matches when, for each target platform of the project, its target's actions match Buck2's (listing.zig's `compare`). The rules
//! that do not match yet are listed in testdata/excluded.txt, each with its reason: a rule listed there that matches fails the test, as
//! does a rule not listed that does not. The tests print the comparison (`matching N/M` and each difference) to the test's log.

const std = @import("std");
const Allocator = std.mem.Allocator;
const listing = @import("listing.zig");
const kit = @import("upstream_kit_test.zig");
const t = std.testing;
const Upstream = kit.Upstream;
const linux = kit.linux;
const macos = kit.macos;

/// The target of each rule in the fixture project.
const rules_under_test = [_]kit.Rule{
    .{ "alias", "root//alias:a" },
    .{ "command_alias", "root//command_alias:c" },
    .{ "export_file", "root//export_file:e" },
    .{ "filegroup", "root//filegroup:f" },
    .{ "genrule", "root//genrule:g" },
    .{ "http_archive", "root//http_archive:ha" },
    .{ "http_file", "root//http_file:h" },
    .{ "remote_file", "root//remote_file:r" },
    .{ "sh_binary", "root//sh_binary:s" },
    .{ "sh_test", "root//sh_test:t" },
    .{ "test_suite", "root//test_suite:ts" },
    .{ "zip_file", "root//zip_file:z" },
};

test "aquery: each generic rule of the prelude gives the actions Buck2 gives it, for linux x86_64 and macos arm64, but the rules excluded with their reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    try t.expectEqual(@as(usize, 0), try kit.compareRules(a, &u, &rules_under_test, &rules_under_test, "excluded.txt"));
}

test "aquery: a rule called without a required attribute fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const want = kit.missingLine(u.buck2.failure("root//missing:") orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
    const message = (try u.p.packageFailure("missing")) orelse return error.PackageLoaded;
    std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
    try t.expectEqualStrings("Missing named-only parameter `main` for call to `sh_binary`", want);
    try t.expectEqualStrings(want, kit.missingLine(message) orelse return error.NoMissingLine);
}

test "aquery: one target analysed for linux x86_64 and for macos arm64 takes the flag each platform selects, as Buck2's does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = "root//genrule:g";
    for ([_][3][]const u8{ .{ linux, "--linux-only", "--macos-only" }, .{ macos, "--macos-only", "--linux-only" } }) |c| {
        var failed: []const u8 = "";
        const got = (try u.engine(a, target, c[0], &failed)) orelse {
            std.debug.print("{s}\n", .{failed});
            return error.AnalysisFailed;
        };
        const engine_text = try kit.allValues(a, got.actions);
        const buck2_text = try kit.allValues(a, (u.buck2.find(target, c[0]) orelse return error.NoBuck2Target).actions);
        for ([_][]const u8{ engine_text, buck2_text }) |text| {
            try t.expect(std.mem.indexOf(u8, text, c[1]) != null);
            try t.expect(std.mem.indexOf(u8, text, c[2]) == null);
        }
        try t.expectEqual(@as(usize, 0), (try u.differences(a, target, c[0])).len);
    }
}

test "aquery: the engine's genrule with two of its flags in the other order no longer matches Buck2's, and the difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = "root//genrule:g";
    const want = u.buck2.find(target, linux) orelse return error.NoBuck2Target;
    const want_dir = (try listing.targetDir(a, want.label, .buck2)).?;
    var failed: []const u8 = "";
    const got = (try u.engine(a, target, linux, &failed)) orelse {
        std.debug.print("{s}\n", .{failed});
        return error.AnalysisFailed;
    };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, want.actions, want_dir, got.actions, got.dir)).len);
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
    const lines = try listing.compare(a, want.actions, want_dir, changed, got.dir);
    std.debug.print("\n", .{});
    for (lines) |l| std.debug.print("{s}\n", .{l});
    try t.expectEqual(touched, lines.len);
    for (lines) |l| try t.expect(std.mem.startsWith(u8, l, "action ") and std.mem.indexOf(u8, l, "--second-flag --first-flag") != null);
}
