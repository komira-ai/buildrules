//! The tests of the platform choice (platform.zig; docs/design/npm-from-package-lock.md, section 4, Platforms): each fixture lockfile is
//! read with `read`, then chosen for a platform and held to the paths of the entries chosen, in the order of the file, or to every
//! refusal, message for message.

const std = @import("std");
const npm = @import("npm_lock.zig");
const t = std.testing;

const a512 = "sha512-H0D8ktokFpR1CXnubPWC8tXX0o4YM13gWrxU0FYOD1MChgxlK/CNVgJSql50IQVG82n7u86MEs/HlXsmUv6adQ==";

/// A lockfileVersion 3 file whose `packages` holds `packages`, the text between its braces.
fn v3(comptime packages: []const u8) []const u8 {
    return "{\"name\": \"fixture\", \"lockfileVersion\": 3, \"requires\": true, \"packages\": {" ++ packages ++ "}}";
}

/// A registry package at `path`, version 1.0.0, with the fields `extra` (text after a comma, or "").
fn pkg(comptime path: []const u8, comptime extra: []const u8) []const u8 {
    return "\"" ++ path ++ "\": {\"version\": \"1.0.0\", \"integrity\": \"" ++ a512 ++ "\"" ++ (if (extra.len > 0) ", " else "") ++ extra ++ "}";
}

/// The same, marked optional.
fn opt(comptime path: []const u8, comptime extra: []const u8) []const u8 {
    return pkg(path, "\"optional\": true" ++ (if (extra.len > 0) ", " else "") ++ extra);
}

fn choose(arena: std.mem.Allocator, lockfile: []const u8, platform: []const u8) !npm.Choice {
    const lock = switch (try npm.read(arena, lockfile, false)) {
        .lock => |l| l,
        .refused => |messages| {
            for (messages) |m| std.debug.print("read refused: {s}\n", .{m});
            return error.TestUnexpectedResult;
        },
    };
    return npm.choose(arena, lock, platform);
}

/// Holds the entries `platform` chooses from `lockfile` to the paths `want`, in order.
fn expectChosen(lockfile: []const u8, platform: []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try choose(arena.allocator(), lockfile, platform)) {
        .refused => |messages| {
            for (messages) |m| std.debug.print("refused: {s}\n", .{m});
            return error.TestUnexpectedResult;
        },
        .entries => |got| {
            errdefer {
                std.debug.print("platform {s} chose:\n", .{platform});
                for (got) |e| std.debug.print("  \"{s}\"\n", .{e.path});
            }
            try t.expectEqual(want.len, got.len);
            for (want, got) |w, g| try t.expectEqualStrings(w, g.path);
        },
    }
}

fn expectRefused(lockfile: []const u8, platform: []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try choose(arena.allocator(), lockfile, platform)) {
        .entries => return error.TestUnexpectedResult,
        .refused => |got| {
            errdefer for (got) |m| std.debug.print("got: {s}\n", .{m});
            try t.expectEqual(want.len, got.len);
            for (want, got) |w, g| try t.expectEqualStrings(w, g);
        },
    }
}

const root = "\"\": {\"name\": \"app\", \"version\": \"1.0.0\"},";

test "the three platforms choose by os, cpu and libc in npm's names: linux x64 glibc, linux arm64 glibc, darwin arm64" {
    const lockfile = v3(root ++
        opt("node_modules/linux-x64-gnu", "\"os\": [\"linux\"], \"cpu\": [\"x64\"], \"libc\": [\"glibc\"]") ++ "," ++
        opt("node_modules/linux-x64-musl", "\"os\": [\"linux\"], \"cpu\": [\"x64\"], \"libc\": [\"musl\"]") ++ "," ++
        opt("node_modules/linux-arm64-gnu", "\"os\": [\"linux\"], \"cpu\": [\"arm64\"], \"libc\": [\"glibc\"]") ++ "," ++
        opt("node_modules/linux-x86_64", "\"os\": [\"linux\"], \"cpu\": [\"x86_64\"]") ++ "," ++
        opt("node_modules/darwin-arm64", "\"os\": [\"darwin\"], \"cpu\": [\"arm64\"]") ++ "," ++
        opt("node_modules/darwin-x64", "\"os\": \"darwin\", \"cpu\": \"x64\"") ++ "," ++
        opt("node_modules/macos", "\"os\": [\"macos\"]") ++ "," ++
        opt("node_modules/win32-x64", "\"os\": [\"win32\"], \"cpu\": [\"x64\"]") ++ "," ++
        pkg("node_modules/plain", "\"os\": [], \"cpu\": []"));
    try expectChosen(lockfile, "linux-x86_64", &.{ "", "node_modules/linux-x64-gnu", "node_modules/plain" });
    try expectChosen(lockfile, "linux-arm64", &.{ "", "node_modules/linux-arm64-gnu", "node_modules/plain" });
    try expectChosen(lockfile, "macos-arm64", &.{ "", "node_modules/darwin-arm64", "node_modules/plain" });
}

test "a list of only ! names matches every value it does not name" {
    const lockfile = v3(root ++
        opt("node_modules/not-win32", "\"os\": [\"!win32\"]") ++ "," ++
        opt("node_modules/not-darwin", "\"os\": [\"!darwin\", \"!win32\"]") ++ "," ++
        opt("node_modules/not-arm64", "\"cpu\": \"!arm64\"") ++ "," ++
        opt("node_modules/not-musl", "\"libc\": [\"!musl\"]") ++ "," ++
        opt("node_modules/not-glibc", "\"libc\": [\"!glibc\"]"));
    try expectChosen(lockfile, "linux-x86_64", &.{ "", "node_modules/not-win32", "node_modules/not-darwin", "node_modules/not-arm64", "node_modules/not-musl" });
    try expectChosen(lockfile, "linux-arm64", &.{ "", "node_modules/not-win32", "node_modules/not-darwin", "node_modules/not-musl" });
    try expectChosen(lockfile, "macos-arm64", &.{ "", "node_modules/not-win32", "node_modules/not-musl", "node_modules/not-glibc" });
}

test "a list with both kinds needs one plain name and none of the ! names; a ! name wins over the same plain name; [\"any\"] matches all" {
    const lockfile = v3(root ++
        opt("node_modules/linux-not-darwin", "\"os\": [\"linux\", \"!darwin\"]") ++ "," ++
        opt("node_modules/x64-not-arm64", "\"cpu\": [\"!arm64\", \"x64\"]") ++ "," ++
        opt("node_modules/both-arm64", "\"cpu\": [\"arm64\", \"!arm64\"]") ++ "," ++
        opt("node_modules/not-other", "\"os\": [\"darwin\", \"linux\", \"!win32\"]") ++ "," ++
        opt("node_modules/any", "\"os\": [\"any\"], \"cpu\": \"any\", \"libc\": [\"any\"]") ++ "," ++
        opt("node_modules/any-and-more", "\"os\": [\"any\", \"!win32\"]"));
    try expectChosen(lockfile, "linux-x86_64", &.{ "", "node_modules/linux-not-darwin", "node_modules/x64-not-arm64", "node_modules/not-other", "node_modules/any" });
    try expectChosen(lockfile, "linux-arm64", &.{ "", "node_modules/linux-not-darwin", "node_modules/not-other", "node_modules/any" });
    try expectChosen(lockfile, "macos-arm64", &.{ "", "node_modules/not-other", "node_modules/any" });
}

test "libc is not checked on darwin: an entry that needs musl is chosen there, optional or not" {
    try expectChosen(v3(root ++ opt("node_modules/musl", "\"libc\": [\"musl\"]") ++ "," ++ pkg("node_modules/required-musl", "\"libc\": \"musl\"")), "macos-arm64", &.{
        "",
        "node_modules/musl",
        "node_modules/required-musl",
    });
    try expectChosen(v3(root ++ opt("node_modules/musl", "\"libc\": [\"musl\"]")), "linux-x86_64", &.{""});
    try expectRefused(v3(root ++ pkg("node_modules/required-musl", "\"libc\": \"musl\"")), "linux-arm64", &.{
        "package-lock.json: packages[\"node_modules/required-musl\"]: needs libc [\"musl\"] and is not optional",
    });
}

test "an excluded entry that is not optional is refused, once per field it fails, every refusal of the file together" {
    const lockfile = v3(root ++
        pkg("node_modules/darwin-only", "\"os\": [\"darwin\"]") ++ "," ++
        opt("node_modules/optional-darwin", "\"os\": [\"darwin\"]") ++ "," ++
        pkg("node_modules/arm-musl", "\"os\": [\"linux\"], \"cpu\": [\"arm64\", \"!x64\"], \"libc\": [\"musl\"]") ++ "," ++
        pkg("node_modules/plain", ""));
    try expectRefused(lockfile, "linux-x86_64", &.{
        "package-lock.json: packages[\"node_modules/darwin-only\"]: needs os [\"darwin\"] and is not optional",
        "package-lock.json: packages[\"node_modules/arm-musl\"]: needs cpu [\"arm64\", \"!x64\"] and is not optional",
        "package-lock.json: packages[\"node_modules/arm-musl\"]: needs libc [\"musl\"] and is not optional",
    });
    try expectRefused(lockfile, "macos-arm64", &.{
        "package-lock.json: packages[\"node_modules/arm-musl\"]: needs os [\"linux\"] and is not optional",
    });
}

test "an excluded optional entry goes with its plain dependency of its own, and the chain below it" {
    const lockfile = v3(
        \\"": {"name": "app", "version": "1.0.0", "optionalDependencies": {"fsevents": "^2.3.2"}},
    ++ opt("node_modules/fsevents", "\"os\": [\"darwin\"], \"dependencies\": {\"dep\": \"1\"}") ++ "," ++
        opt("node_modules/dep", "\"dependencies\": {\"deeper\": \"1\"}") ++ "," ++
        opt("node_modules/deeper", ""));
    try expectChosen(lockfile, "linux-x86_64", &.{""});
    try expectChosen(lockfile, "linux-arm64", &.{""});
    try expectChosen(lockfile, "macos-arm64", &.{ "", "node_modules/fsevents", "node_modules/dep", "node_modules/deeper" });
}

test "a dependency of a left-out entry stays when a kept entry, the root's devDependencies or a member depends on it, with what it reaches" {
    const lockfile = v3(
        \\"": {"name": "app", "version": "1.0.0", "dependencies": {"kept": "1"}, "devDependencies": {"dev-shared": "1"}},
        \\"packages/m": {"name": "m", "peerDependencies": {"member-shared": "1"}},
        \\"node_modules/m": {"resolved": "packages/m", "link": true},
    ++ opt("node_modules/gone", "\"os\": [\"darwin\"], \"dependencies\": {\"shared\": \"1\", \"dev-shared\": \"1\", \"member-shared\": \"1\", \"m\": \"1\", \"only-gone\": \"1\"}") ++ "," ++
        pkg("node_modules/kept", "\"optionalDependencies\": {\"shared\": \"1\"}") ++ "," ++
        pkg("node_modules/shared", "\"dependencies\": {\"below-shared\": \"1\"}") ++ "," ++
        pkg("node_modules/below-shared", "") ++ "," ++
        pkg("node_modules/dev-shared", "") ++ "," ++
        pkg("node_modules/member-shared", "") ++ "," ++
        opt("node_modules/only-gone", ""));
    try expectChosen(lockfile, "linux-x86_64", &.{
        "",
        "packages/m",
        "node_modules/m",
        "node_modules/kept",
        "node_modules/shared",
        "node_modules/below-shared",
        "node_modules/dev-shared",
        "node_modules/member-shared",
    });
}

test "a dependency resolves as Node resolves it: the left-out entry's own node_modules first, and what is below it goes with it" {
    const lockfile = v3(root ++
        opt("node_modules/gone", "\"os\": [\"darwin\"], \"dependencies\": {\"q\": \"1\", \"bundled\": \"1\"}") ++ "," ++
        \\"node_modules/gone/node_modules/bundled": {"inBundle": true, "optional": true},
    ++ opt("node_modules/gone/node_modules/q", "\"dependencies\": {\"r\": \"1\"}") ++ "," ++
        opt("node_modules/gone/node_modules/q/node_modules/r", "") ++ "," ++
        // Below the left-out entry with nothing depending on it: it goes with the directory it is in.
        opt("node_modules/gone/node_modules/unlisted", "") ++ "," ++
        // The q and r Node finds from the root: nothing depends on them, and they stay.
        pkg("node_modules/q", "") ++ "," ++
        pkg("node_modules/r", "") ++ "," ++
        // A package below a directory with no entry, and one below a member: no edge from either directory.
        pkg("node_modules/no-entry/node_modules/s", "") ++ "," ++
        \\"packages/m": {"name": "m"},
    ++ pkg("packages/m/node_modules/t", ""));
    try expectChosen(lockfile, "linux-x86_64", &.{
        "",
        "node_modules/q",
        "node_modules/r",
        "node_modules/no-entry/node_modules/s",
        "packages/m",
        "packages/m/node_modules/t",
    });
}

test "a name a left-out entry depends on that resolves to no entry, and a cycle of left-out entries, leave out only those entries" {
    const lockfile = v3(root ++
        opt("node_modules/gone", "\"os\": [\"darwin\"], \"dependencies\": {\"absent\": \"1\", \"cycle\": \"1\", \"gone\": \"1\"}") ++ "," ++
        opt("node_modules/cycle", "\"peerDependencies\": {\"gone\": \"1\"}"));
    try expectChosen(lockfile, "linux-arm64", &.{""});
}

test "the root, a member and a link to it are not held to os, cpu and libc, optional or not, and stay" {
    const lockfile = v3(
        \\"": {"name": "app", "version": "1.0.0", "os": ["win32"], "cpu": ["ia32"]},
        \\"packages/m": {"name": "m", "optional": true, "os": ["win32"]},
        \\"node_modules/m": {"resolved": "packages/m", "link": true, "optional": true, "libc": ["musl"]}
    );
    try expectChosen(lockfile, "linux-x86_64", &.{ "", "packages/m", "node_modules/m" });
    try expectChosen(lockfile, "macos-arm64", &.{ "", "packages/m", "node_modules/m" });
}

test "a kept package does not keep a package below it that only a left-out entry depends on; one nothing depends on stays with it" {
    const lockfile = v3(
        \\"": {"name": "app", "version": "1.0.0", "dependencies": {"p": "1"}},
    ++ pkg("node_modules/p", "\"optionalDependencies\": {\"x\": \"1\"}") ++ "," ++
        opt("node_modules/p/node_modules/x", "\"os\": [\"darwin\"], \"dependencies\": {\"c\": \"1\"}") ++ "," ++
        opt("node_modules/p/node_modules/c", "") ++ "," ++
        pkg("node_modules/p/node_modules/unlisted", "") ++ "," ++
        // Below the left-out x with nothing depending on it: it goes with x. Below r, which gone reaches and q keeps: it stays with r.
        opt("node_modules/p/node_modules/x/node_modules/below-x", "") ++ "," ++
        pkg("node_modules/q", "\"dependencies\": {\"r\": \"1\"}") ++ "," ++
        opt("node_modules/gone", "\"os\": [\"darwin\"], \"dependencies\": {\"r\": \"1\"}") ++ "," ++
        pkg("node_modules/r", "") ++ "," ++
        pkg("node_modules/r/node_modules/unlisted", ""));
    try expectChosen(lockfile, "linux-x86_64", &.{
        "",
        "node_modules/p",
        "node_modules/p/node_modules/unlisted",
        "node_modules/q",
        "node_modules/r",
        "node_modules/r/node_modules/unlisted",
    });
}

test "a name resolves at the nearest directory above that has it, scoped names included, and a member's maps keep what they resolve to" {
    const lockfile = v3(root ++
        opt("node_modules/@s/gone", "\"os\": [\"darwin\"], \"dependencies\": {\"@s/dep\": \"1\"}") ++ "," ++
        opt("node_modules/@s/gone/node_modules/@s/dep", "\"dependencies\": {\"z\": \"1\"}") ++ "," ++
        // z is not below dep, so Node finds it one directory up, below @s/gone; the top-level z stays.
        opt("node_modules/@s/gone/node_modules/z", "") ++ "," ++
        pkg("node_modules/z", "") ++ "," ++
        pkg("node_modules/@s/dep", "") ++ "," ++
        \\"packages/m": {"name": "m", "dependencies": {"kept-by-member": "1"}, "devDependencies": {"dev-of-member": "1"}},
    ++ opt("node_modules/gone2", "\"cpu\": [\"ia32\"], \"dependencies\": {\"kept-by-member\": \"1\", \"dev-of-member\": \"1\"}") ++ "," ++
        pkg("node_modules/kept-by-member", "") ++ "," ++
        pkg("node_modules/dev-of-member", ""));
    try expectChosen(lockfile, "linux-arm64", &.{
        "",
        "node_modules/z",
        "node_modules/@s/dep",
        "packages/m",
        "node_modules/kept-by-member",
        "node_modules/dev-of-member",
    });
}

test "a platform that has no row is refused by name" {
    const lockfile = v3("\"\": {\"name\": \"app\"}");
    for ([_][]const u8{ "linux-riscv64", "macos-x86_64", "windows-x86_64", "", "Linux-x86_64" }) |p| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const want = try std.fmt.allocPrint(arena.allocator(), "npm_modules: the target platform {s} has no npm os, cpu and libc", .{p});
        try expectRefused(lockfile, p, &.{want});
    }
}

test "platform_names lists the three platforms in the order of their table, and choose knows each" {
    try t.expectEqualDeep(@as([]const []const u8, &.{ "linux-arm64", "linux-x86_64", "macos-arm64" }), @as([]const []const u8, &npm.platform_names));
    for (npm.platform_names) |p| try expectChosen(v3(root ++ pkg("node_modules/a", "")), p, &.{ "", "node_modules/a" });
}

test "the package-lock.json of each npm package of this repository is chosen for the three platforms; fsevents of infra/site only on darwin" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    for ([_][]const u8{ "beta/mixed/web/package-lock.json", "beta/node/web/package-lock.json", "examples/node/package-lock.json", "infra/site/package-lock.json" }) |path| {
        const bytes = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, path }), 64 << 20);
        const lock = (try npm.read(a, bytes, false)).lock;
        for ([_][]const u8{ "linux-x86_64", "linux-arm64", "macos-arm64" }) |platform| {
            errdefer std.debug.print("{s} on {s}\n", .{ path, platform });
            const chosen = (try npm.choose(a, lock, platform)).entries;
            var fsevents = false;
            for (chosen) |e| fsevents = fsevents or std.mem.eql(u8, e.path, "node_modules/fsevents");
            const darwin = std.mem.eql(u8, platform, "macos-arm64");
            const site = std.mem.eql(u8, path, "infra/site/package-lock.json");
            try t.expectEqual(darwin and site, fsevents);
            // Only fsevents, which has no dependencies, is left out.
            try t.expectEqual(lock.entries.len - @intFromBool(site and !darwin), chosen.len);
        }
    }
}

/// Chooses with each allocation failing in turn, from the first, until a choice needs no more: each failing choice gives OutOfMemory,
/// and the last gives what an unfailing choice gives.
fn expectEveryAllocationFails(lockfile: []const u8, platform: []const u8) !void {
    var whole = std.heap.ArenaAllocator.init(t.allocator);
    defer whole.deinit();
    const lock = (try npm.read(whole.allocator(), lockfile, false)).lock;
    const want = try npm.choose(whole.allocator(), lock, platform);
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = fail_index });
        if (npm.choose(failing.allocator(), lock, platform)) |got| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqualDeep(want, got);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "a failed allocation fails the choice with OutOfMemory, at every allocation of a choice and of each refusal" {
    const lockfile = v3(root ++
        opt("node_modules/gone", "\"os\": [\"darwin\"], \"dependencies\": {\"a\": \"1\"}") ++ "," ++
        opt("node_modules/gone/node_modules/a", "") ++ "," ++
        pkg("node_modules/a", "") ++ "," ++
        pkg("node_modules/needs", "\"cpu\": [\"x64\", \"!arm64\"]"));
    try expectEveryAllocationFails(lockfile, "linux-x86_64");
    try expectEveryAllocationFails(lockfile, "linux-arm64");
    try expectEveryAllocationFails(lockfile, "linux-riscv64");
}
