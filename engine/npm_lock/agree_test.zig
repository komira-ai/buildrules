//! `agree` on fixtures of docs/design/npm-from-package-lock.md, section 7, check 1: a lockfile read with `read`, held to a package.json
//! and the package.json of each workspace member, and the result held to agreement or to its one message, word for word.

const std = @import("std");
const npm = @import("npm_lock.zig");
const t = std.testing;

const a512 = "sha512-H0D8ktokFpR1CXnubPWC8tXX0o4YM13gWrxU0FYOD1MChgxlK/CNVgJSql50IQVG82n7u86MEs/HlXsmUv6adQ==";
const b512 = "sha512-Umd2iCLuYk1I/OFexcp5y9YCy39MIVelFlVpkfIu+Me173sY0f9BxZNw77CFhlHUSpNsEbexRMSP4E3zxqPo2g==";

/// A lockfileVersion 3 file whose `packages` holds `packages`, the text between its braces.
fn v3(comptime packages: []const u8) []const u8 {
    return "{\"name\": \"app\", \"lockfileVersion\": 3, \"requires\": true, \"packages\": {" ++ packages ++ "}}";
}

/// An entry of a registry package at `path`, pinned by `integrity`, with no `resolved`.
fn reg(comptime path: []const u8, comptime version: []const u8, comptime integrity: []const u8) []const u8 {
    return "\"" ++ path ++ "\": {\"version\": \"" ++ version ++ "\", \"integrity\": \"" ++ integrity ++ "\"}";
}

const fix = "; run npm install and commit package-lock.json";
const prefix = "package.json and package-lock.json disagree: ";

/// `agree` on `lockfile`, which must read with no refusal, `package_json` and `members`.
fn check(a: std.mem.Allocator, lockfile: []const u8, package_json: []const u8, members: []const npm.Manifest) !?[]const u8 {
    const lock = switch (try npm.read(a, lockfile, false)) {
        .lock => |l| l,
        .refused => |messages| {
            for (messages) |m| std.debug.print("refused: {s}\n", .{m});
            return error.TestUnexpectedResult;
        },
    };
    return npm.agree(a, lock, package_json, members);
}

fn expectAgreeWith(lockfile: []const u8, package_json: []const u8, members: []const npm.Manifest) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    if (try check(arena.allocator(), lockfile, package_json, members)) |message| {
        std.debug.print("disagree: {s}\n", .{message});
        return error.TestUnexpectedResult;
    }
}

fn expectAgree(lockfile: []const u8, package_json: []const u8) !void {
    return expectAgreeWith(lockfile, package_json, &.{});
}

fn expectMessageWith(lockfile: []const u8, package_json: []const u8, members: []const npm.Manifest, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try check(arena.allocator(), lockfile, package_json, members) orelse return error.TestExpectedMessage;
    try t.expectEqualStrings(want, got);
}

fn expectMessage(lockfile: []const u8, package_json: []const u8, want: []const u8) !void {
    return expectMessageWith(lockfile, package_json, &.{}, want);
}

// ---- The root entry --------------------------------------------------------------------------------------------------------------------

/// A root entry with each of the four maps and `bundleDependencies`, and an entry for each name it installs.
const app = v3(
    \\"": {"name": "app", "version": "1.0.0", "dependencies": {"a": "^1.0.0", "b": "~2.0.0"},
    \\  "devDependencies": {"jest": "^29.7.0"}, "optionalDependencies": {"o": "1.0.0"}, "peerDependencies": {"p": ">=1"},
    \\  "bundleDependencies": ["a"]},
++ reg("node_modules/a", "1.0.0", a512) ++ "," ++ reg("node_modules/b", "2.0.1", a512) ++ "," ++
    reg("node_modules/jest", "29.7.0", a512) ++ "," ++ reg("node_modules/o", "1.0.0", a512));

/// package.json for `app`, its maps in another order of keys; `b_range` is its range of `b`, `bundle` its bundleDependencies.
fn appJson(comptime b_range: []const u8, comptime bundle: []const u8) []const u8 {
    return
    \\{"name": "app", "version": "1.0.0", "scripts": {"test": "jest"},
    \\ "dependencies": {"b": "
    ++ b_range ++
    \\", "a": "^1.0.0"}, "devDependencies": {"jest": "^29.7.0"},
    \\ "optionalDependencies": {"o": "1.0.0"}, "peerDependencies": {"p": ">=1"}, "bundleDependencies":
    ++ " " ++ bundle ++ "}";
}

test "package.json agrees with the root entry when its four maps and bundleDependencies are equal, in any order of keys" {
    try expectAgree(app, appJson("~2.0.0", "[\"a\"]"));
}

test "a map absent from package.json and from the root entry agrees, and so does one empty on one side and absent on the other" {
    try expectAgree(v3("\"\": {\"name\": \"app\"}"), "{}");
    try expectAgree(v3("\"\": {\"name\": \"app\", \"dependencies\": {}}"), "{\"devDependencies\": {}, \"bundleDependencies\": []}");
    // A lockfile with no root entry is read as a root with no maps.
    try expectAgree(v3(""), "{\"name\": \"app\"}");
}

test "a range changed in package.json fails, naming the map, the name, both ranges and the fix" {
    try expectMessage(
        v3("\"\": {\"devDependencies\": {\"jest\": \"^29.7.0\"}}," ++ reg("node_modules/jest", "29.7.0", a512)),
        "{\"devDependencies\": {\"jest\": \"^30.0.0\"}}",
        prefix ++ "package.json has \"devDependencies\" {\"jest\": \"^30.0.0\"}, the lockfile has \"^29.7.0\"" ++ fix,
    );
    // The locked 2.0.1 satisfies both ranges: the maps are compared, not the versions.
    try expectMessage(app, appJson("^2.0.0", "[\"a\"]"), prefix ++ "package.json has \"dependencies\" {\"b\": \"^2.0.0\"}, the lockfile has \"~2.0.0\"" ++ fix);
}

test "a dependency of package.json missing from the root entry fails, in each of the four maps" {
    try expectMessage(v3("\"\": {}"), "{\"dependencies\": {\"a\": \"^1.0.0\"}}", prefix ++ "package.json has \"dependencies\" {\"a\": \"^1.0.0\"}, the lockfile has no \"a\"" ++ fix);
    try expectMessage(v3("\"\": {}"), "{\"devDependencies\": {\"a\": \"1\"}}", prefix ++ "package.json has \"devDependencies\" {\"a\": \"1\"}, the lockfile has no \"a\"" ++ fix);
    try expectMessage(v3("\"\": {}"), "{\"optionalDependencies\": {\"a\": \"1\"}}", prefix ++ "package.json has \"optionalDependencies\" {\"a\": \"1\"}, the lockfile has no \"a\"" ++ fix);
    try expectMessage(v3("\"\": {}"), "{\"peerDependencies\": {\"a\": \"1\"}}", prefix ++ "package.json has \"peerDependencies\" {\"a\": \"1\"}, the lockfile has no \"a\"" ++ fix);
}

test "a dependency in the root entry that package.json does not have fails" {
    try expectMessage(
        v3("\"\": {\"dependencies\": {\"a\": \"^1.0.0\", \"c\": \"^2.0.0\"}}," ++ reg("node_modules/a", "1.0.0", a512) ++ "," ++ reg("node_modules/c", "2.0.0", a512)),
        "{\"dependencies\": {\"a\": \"^1.0.0\"}}",
        prefix ++ "the lockfile has \"dependencies\" {\"c\": \"^2.0.0\"}, package.json has no \"c\"" ++ fix,
    );
    // The same name in another map of package.json is still a difference.
    try expectMessage(
        v3("\"\": {\"peerDependencies\": {\"a\": \"1\"}}"),
        "{\"dependencies\": {\"a\": \"1\"}}",
        prefix ++ "package.json has \"dependencies\" {\"a\": \"1\"}, the lockfile has no \"a\"" ++ fix,
    );
}

test "the first difference is the one named: the maps in the order dependencies, devDependencies, optionalDependencies, peerDependencies" {
    try expectMessage(
        v3("\"\": {\"dependencies\": {\"a\": \"1\"}, \"peerDependencies\": {\"p\": \"1\"}}"),
        "{\"dependencies\": {\"a\": \"2\"}, \"peerDependencies\": {\"p\": \"2\"}}",
        prefix ++ "package.json has \"dependencies\" {\"a\": \"2\"}, the lockfile has \"1\"" ++ fix,
    );
}

test "a direct dependency with no entry at node_modules/<name> fails; a peer dependency needs none" {
    try expectMessage(
        v3("\"\": {\"dependencies\": {\"a\": \"1.0.0\"}}," ++ reg("node_modules/x/node_modules/a", "1.0.0", a512)),
        "{\"dependencies\": {\"a\": \"1.0.0\"}}",
        prefix ++ "package.json has \"dependencies\" {\"a\": \"1.0.0\"}, and the lockfile has no entry at node_modules/a" ++ fix,
    );
    try expectMessage(
        v3("\"\": {\"optionalDependencies\": {\"@s/o\": \"1\"}}"),
        "{\"optionalDependencies\": {\"@s/o\": \"1\"}}",
        prefix ++ "package.json has \"optionalDependencies\" {\"@s/o\": \"1\"}, and the lockfile has no entry at node_modules/@s/o" ++ fix,
    );
    try expectAgree(v3("\"\": {\"peerDependencies\": {\"p\": \"1\"}}"), "{\"peerDependencies\": {\"p\": \"1\"}}");
    // A link or a bundled entry at the path is where Node finds it, as a registry package is.
    try expectAgree(
        v3("\"\": {\"dependencies\": {\"l\": \"*\", \"b\": \"1\"}}, \"node_modules/l\": {\"link\": true, \"resolved\": \"l\"}," ++
            "\"node_modules/b\": {\"inBundle\": true}"),
        "{\"dependencies\": {\"l\": \"*\", \"b\": \"1\"}}",
    );
}

// ---- bundleDependencies ----------------------------------------------------------------------------------------------------------------

test "a bundleDependencies changed in package.json fails, listing both" {
    try expectMessage(app, appJson("~2.0.0", "[\"a\", \"b\"]"),
        prefix ++ "package.json has \"bundleDependencies\" [\"a\", \"b\"], the lockfile has [\"a\"]" ++ fix);
    try expectMessage(v3("\"\": {\"bundleDependencies\": [\"a\"]}"), "{}", prefix ++ "package.json has \"bundleDependencies\" [], the lockfile has [\"a\"]" ++ fix);
    // The order is npm's, which writes the list of package.json as it is.
    try expectMessage(
        v3("\"\": {\"bundleDependencies\": [\"b\", \"a\"]}"),
        "{\"bundleDependencies\": [\"a\", \"b\"]}",
        prefix ++ "package.json has \"bundleDependencies\" [\"a\", \"b\"], the lockfile has [\"b\", \"a\"]" ++ fix,
    );
}

test "bundleDependencies is read as npm normalizes it: true is every dependency, an object its keys, false none, bundledDependencies the same" {
    const both = v3("\"\": {\"dependencies\": {\"a\": \"1\", \"b\": \"1\"}, \"bundleDependencies\": [\"a\", \"b\"]}," ++
        reg("node_modules/a", "1.0.0", a512) ++ "," ++ reg("node_modules/b", "1.0.0", a512));
    const deps = "\"dependencies\": {\"a\": \"1\", \"b\": \"1\"}";
    try expectAgree(both, "{" ++ deps ++ ", \"bundleDependencies\": true}");
    try expectAgree(both, "{" ++ deps ++ ", \"bundledDependencies\": true}");
    try expectAgree(both, "{" ++ deps ++ ", \"bundleDependencies\": {\"a\": \"1\", \"b\": \"1\"}}");
    try expectAgree(both, "{" ++ deps ++ ", \"bundledDependencies\": [\"a\", \"b\"]}");
    // bundleDependencies is read when both are present.
    try expectAgree(both, "{" ++ deps ++ ", \"bundleDependencies\": [\"a\", \"b\"], \"bundledDependencies\": []}");
    const none = v3("\"\": {" ++ deps ++ "}," ++ reg("node_modules/a", "1.0.0", a512) ++ "," ++ reg("node_modules/b", "1.0.0", a512));
    try expectAgree(none, "{" ++ deps ++ ", \"bundleDependencies\": false}");
    try expectMessage(none, "{" ++ deps ++ ", \"bundleDependencies\": true}", prefix ++ "package.json has \"bundleDependencies\" [\"a\", \"b\"], the lockfile has []" ++ fix);
}

// ---- Workspace members -----------------------------------------------------------------------------------------------------------------

/// A root and two members: `packages/lib` with its own `b`, and `packages/web` whose `a` is hoisted to the root's node_modules.
const workspace = v3(
    \\"": {"name": "app", "workspaces": ["packages/*"], "devDependencies": {"jest": "^29.7.0"}},
    \\"packages/lib": {"name": "@app/lib", "version": "0.1.0", "dependencies": {"b": "2.0.0"}, "devDependencies": {"t": "1"},
    \\  "bundleDependencies": ["b"]},
    \\"packages/web": {"name": "@app/web", "dependencies": {"a": "^1.0.0", "@app/lib": "*"}},
++ reg("node_modules/jest", "29.7.0", a512) ++ "," ++ reg("node_modules/a", "1.0.0", a512) ++ "," ++
    reg("node_modules/t", "1.0.0", a512) ++ "," ++ reg("packages/lib/node_modules/b", "2.0.0", a512) ++ "," ++
    \\"node_modules/@app/lib": {"link": true, "resolved": "packages/lib"},
    \\"node_modules/@app/web": {"link": true, "resolved": "packages/web"}
);
const workspace_json = "{\"name\": \"app\", \"workspaces\": [\"packages/*\"], \"devDependencies\": {\"jest\": \"^29.7.0\"}}";
const lib_json = "{\"name\": \"@app/lib\", \"dependencies\": {\"b\": \"2.0.0\"}, \"devDependencies\": {\"t\": \"1\"}, \"bundleDependencies\": [\"b\"]}";
const web_json = "{\"name\": \"@app/web\", \"dependencies\": {\"@app/lib\": \"*\", \"a\": \"^1.0.0\"}}";

test "each workspace member agrees with its entry, its dependencies found in its own node_modules or one above it" {
    try expectAgreeWith(workspace, workspace_json, &.{ .{ .path = "packages/lib", .bytes = lib_json }, .{ .path = "packages/web", .bytes = web_json } });
}

test "a member whose package.json disagrees with its entry fails, naming the member's package.json" {
    const lib: npm.Manifest = .{ .path = "packages/lib", .bytes = lib_json };
    try expectMessageWith(workspace, workspace_json, &.{ lib, .{ .path = "packages/web", .bytes = "{\"dependencies\": {\"@app/lib\": \"*\", \"a\": \"^1.1.0\"}}" } },
        prefix ++ "packages/web/package.json has \"dependencies\" {\"a\": \"^1.1.0\"}, the lockfile has \"^1.0.0\"" ++ fix);
    try expectMessageWith(workspace, workspace_json, &.{ lib, .{ .path = "packages/web", .bytes = "{\"dependencies\": {\"@app/lib\": \"*\"}}" } },
        prefix ++ "the lockfile has \"dependencies\" {\"a\": \"^1.0.0\"}, packages/web/package.json has no \"a\"" ++ fix);
    try expectMessageWith(workspace, workspace_json, &.{ .{ .path = "packages/lib", .bytes = "{\"dependencies\": {\"b\": \"2.0.0\"}, \"devDependencies\": {\"t\": \"1\"}}" } },
        prefix ++ "packages/lib/package.json has \"bundleDependencies\" [], the lockfile has [\"b\"]" ++ fix);
}

test "a member's dependency with no entry in its node_modules or one above it fails, naming the nearest path" {
    try expectMessageWith(
        v3("\"\": {}, \"packages/deep/lib\": {\"dependencies\": {\"b\": \"1\"}}," ++ reg("packages/other/node_modules/b", "1.0.0", a512)),
        "{}",
        &.{.{ .path = "packages/deep/lib", .bytes = "{\"dependencies\": {\"b\": \"1\"}}" }},
        prefix ++ "packages/deep/lib/package.json has \"dependencies\" {\"b\": \"1\"}, and the lockfile has no entry at packages/deep/lib/node_modules/b or in a node_modules above it" ++ fix,
    );
    // A node_modules between the member and the root is above it too.
    try expectAgreeWith(
        v3("\"\": {}, \"packages/deep/lib\": {\"dependencies\": {\"b\": \"1\"}}," ++ reg("packages/node_modules/b", "1.0.0", a512)),
        "{}",
        &.{.{ .path = "packages/deep/lib", .bytes = "{\"dependencies\": {\"b\": \"1\"}}" }},
    );
}

test "a member with no entry in the lockfile, and a member entry that is no member, each fail" {
    const lib: npm.Manifest = .{ .path = "packages/lib", .bytes = lib_json };
    const web: npm.Manifest = .{ .path = "packages/web", .bytes = web_json };
    try expectMessageWith(workspace, workspace_json, &.{ lib, web, .{ .path = "packages/new", .bytes = "{}" } },
        prefix ++ "packages/new/package.json is a workspace member, and the lockfile has no entry packages[\"packages/new\"]" ++ fix);
    try expectMessageWith(workspace, workspace_json, &.{web},
        prefix ++ "the lockfile has the workspace member packages[\"packages/lib\"], and package.json's workspaces do not" ++ fix);
    // An installed entry at a member's path is not its entry.
    try expectMessageWith(v3("\"\": {}," ++ reg("node_modules/m", "1.0.0", a512)), "{}", &.{.{ .path = "node_modules/m", .bytes = "{}" }},
        prefix ++ "node_modules/m/package.json is a workspace member, and the lockfile has no entry packages[\"node_modules/m\"]" ++ fix);
}

// ---- overrides -------------------------------------------------------------------------------------------------------------------------

/// `semver` at two paths, and once more bundled, whose version the lockfile does not record.
const semvers = v3(
    \\"": {"dependencies": {"x": "1"}},
++ reg("node_modules/x", "1.0.0", a512) ++ "," ++ reg("node_modules/semver", "7.6.3", a512) ++ "," ++
    reg("node_modules/x/node_modules/semver", "7.5.0", b512) ++ "," ++
    \\"node_modules/y/node_modules/semver": {"inBundle": true, "version": "6.0.0"}
);

test "an exact-version override that an entry breaks fails, naming the entry and its version" {
    try expectMessage(semvers, "{\"dependencies\": {\"x\": \"1\"}, \"overrides\": {\"semver\": \"7.6.3\"}}",
        "overrides sets semver to 7.6.3, and node_modules/x/node_modules/semver is 7.5.0; run npm install");
}

test "an exact-version override every registry entry of its name keeps agrees; a bundled entry is not held to it" {
    try expectAgree(
        v3("\"\": {\"dependencies\": {\"x\": \"1\"}}," ++ reg("node_modules/x", "1.0.0", a512) ++ "," ++ reg("node_modules/semver", "7.6.3", a512) ++ "," ++
            reg("node_modules/x/node_modules/semver", "7.6.3", a512) ++ ", \"node_modules/y/node_modules/semver\": {\"inBundle\": true, \"version\": \"6.0.0\"}"),
        "{\"dependencies\": {\"x\": \"1\"}, \"overrides\": {\"semver\": \"7.6.3\", \"absent\": \"1.0.0\", \"@s/p\": \"1.0.0-rc-1.2\"}}",
    );
}

test "an override holds the entries installed under its name: an alias of the name to another is held, one of the name under another is not" {
    // `"semver5": "npm:semver@5.7.2"` installs semver at node_modules/semver5, which npm does not override.
    try expectAgree(
        v3("\"\": {}, \"node_modules/semver5\": {\"name\": \"semver\", \"version\": \"5.7.2\", \"integrity\": \"" ++ a512 ++ "\"}"),
        "{\"overrides\": {\"semver\": \"7.6.3\"}}",
    );
    // `"semver": "npm:other@7.5.0"` installs other at node_modules/semver, which npm does.
    try expectMessage(
        v3("\"\": {}, \"node_modules/semver\": {\"name\": \"other\", \"version\": \"7.5.0\", \"integrity\": \"" ++ a512 ++ "\"}"),
        "{\"overrides\": {\"semver\": \"7.6.3\"}}",
        "overrides sets semver to 7.6.3, and node_modules/semver is 7.5.0; run npm install",
    );
}

test "an override that is not of a package name to an exact version is refused by name" {
    const shapes = [_]struct { []const u8, []const u8 }{
        .{ "semver", "^7.6.3" }, // a range
        .{ "semver", "7.x" },
        .{ "semver", "latest" }, // a tag
        .{ "semver", "$semver" }, // a reference to the root's dependency
        .{ "semver", "npm:other@7.6.3" }, // an alias
        .{ "semver", "" },
        .{ "semver", "7" },
        .{ "semver", "7.6" },
        .{ "semver", "7.6.3.4.5" },
        .{ "semver", "7.6.x" },
        .{ "semver", "7,6.3" },
        .{ "semver", "7.6.3+build" },
        .{ "semver", "7.6.3-" },
        .{ "semver", "7.6.3-rc 1" },
        .{ "semver", "v7.6.3" },
        .{ "semver@^7", "7.6.3" }, // a key that selects a range of a name
        .{ "@s/semver@7", "7.6.3" },
        .{ "../semver", "7.6.3" }, // not a package name
    };
    inline for (shapes) |s| {
        try expectMessage(semvers, "{\"dependencies\": {\"x\": \"1\"}, \"overrides\": {\"" ++ s[0] ++ "\": \"" ++ s[1] ++ "\"}}",
            "overrides[\"" ++ s[0] ++ "\"] is not an exact version; these rules check only exact-version overrides");
    }
    // A nested override and a number.
    try expectMessage(semvers, "{\"dependencies\": {\"x\": \"1\"}, \"overrides\": {\"x\": {\"semver\": \"7.6.3\"}}}",
        "overrides[\"x\"] is not an exact version; these rules check only exact-version overrides");
    try expectMessage(semvers, "{\"dependencies\": {\"x\": \"1\"}, \"overrides\": {\"semver\": 7}}",
        "overrides[\"semver\"] is not an exact version; these rules check only exact-version overrides");
}

test "overrides are checked after the maps, and a member's overrides are not read, as npm reads only the root's" {
    try expectMessage(semvers, "{\"dependencies\": {\"x\": \"2\"}, \"overrides\": {\"semver\": \"^7\"}}",
        prefix ++ "package.json has \"dependencies\" {\"x\": \"2\"}, the lockfile has \"1\"" ++ fix);
    try expectAgreeWith(
        v3("\"\": {}, \"packages/lib\": {}," ++ reg("node_modules/semver", "7.5.0", a512)),
        "{}",
        &.{.{ .path = "packages/lib", .bytes = "{\"overrides\": {\"semver\": \"^7\", \"x\": 1}}" }},
    );
}

// ---- package.json ----------------------------------------------------------------------------------------------------------------------

test "a package.json that is not JSON, not an object, or has a field of the wrong type is refused, naming the file" {
    const root = v3("\"\": {}, \"packages/lib\": {}");
    try expectMessage(root, "{", "package.json is not JSON (UnexpectedEndOfInput)");
    try expectMessage(root, "[]", "package.json is not a JSON object");
    try expectMessage(root, "{\"dependencies\": []}", "package.json: \"dependencies\" is not an object of strings");
    try expectMessage(root, "{\"peerDependencies\": {\"p\": 1}}", "package.json: \"peerDependencies\" is not an object of strings");
    try expectMessage(root, "{\"bundleDependencies\": \"a\"}", "package.json: \"bundleDependencies\" is not true, false, a list of strings or an object");
    try expectMessage(root, "{\"bundledDependencies\": [1]}", "package.json: \"bundleDependencies\" is not true, false, a list of strings or an object");
    try expectMessage(root, "{\"overrides\": [\"semver\"]}", "package.json: \"overrides\" is not an object");
    try expectMessageWith(root, "{}", &.{.{ .path = "packages/lib", .bytes = "1" }}, "packages/lib/package.json is not a JSON object");
    try expectMessageWith(root, "{}", &.{.{ .path = "packages/lib", .bytes = "{\"devDependencies\": null}" }},
        "packages/lib/package.json: \"devDependencies\" is not an object of strings");
}

// ---- What the lockfile read gives the check --------------------------------------------------------------------------------------------

test "the root and a member entry read devDependencies and bundleDependencies; an installed entry's are not read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = switch (try npm.read(arena.allocator(), v3(
        \\"": {"devDependencies": {"jest": "^29.7.0"}, "bundleDependencies": ["a"]},
        \\"packages/lib": {"devDependencies": {"t": "1"}, "bundleDependencies": "b"},
    ++ "\"node_modules/x\": {\"version\": \"1.0.0\", \"integrity\": \"" ++ a512 ++ "\", \"devDependencies\": {\"d\": \"1\"}, \"bundleDependencies\": [\"c\"]}"), false)) {
        .lock => |l| l,
        .refused => return error.TestUnexpectedResult,
    };
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "jest", .value = "^29.7.0" }}), lock.entries[0].dev_dependencies);
    try t.expectEqualDeep(@as([]const []const u8, &.{"a"}), lock.entries[0].bundle_dependencies);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "t", .value = "1" }}), lock.entries[1].dev_dependencies);
    try t.expectEqualDeep(@as([]const []const u8, &.{"b"}), lock.entries[1].bundle_dependencies);
    try t.expectEqual(@as(usize, 0), lock.entries[2].dev_dependencies.len);
    try t.expectEqual(@as(usize, 0), lock.entries[2].bundle_dependencies.len);
}

test "a root or member entry whose devDependencies or bundleDependencies has the wrong type is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try npm.read(arena.allocator(), v3(
        \\"": {"devDependencies": [], "bundleDependencies": true},
        \\"packages/lib": {"devDependencies": {"t": 1}}
    ), false)).refused;
    const want: []const []const u8 = &.{
        "package-lock.json: packages[\"\"]: devDependencies is not an object of strings",
        "package-lock.json: packages[\"\"]: bundleDependencies is not a list of strings",
        "package-lock.json: packages[\"packages/lib\"]: devDependencies is not an object of strings",
    };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

// ---- Allocation failure ----------------------------------------------------------------------------------------------------------------

/// Checks `package_json` and `members` against `lockfile` with each allocation of the check failing in turn, from the first, until a
/// check needs no more: each failing check gives OutOfMemory, and the last gives what an unfailing check gives.
fn expectEveryAllocationFails(lockfile: []const u8, package_json: []const u8, members: []const npm.Manifest) !void {
    var whole = std.heap.ArenaAllocator.init(t.allocator);
    defer whole.deinit();
    const lock = (try npm.read(whole.allocator(), lockfile, false)).lock;
    const want = try npm.agree(whole.allocator(), lock, package_json, members);
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = fail_index });
        if (npm.agree(failing.allocator(), lock, package_json, members)) |got| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqualDeep(want, got);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "a failed allocation fails the check with OutOfMemory, at every allocation of a check and of each message" {
    const lib: npm.Manifest = .{ .path = "packages/lib", .bytes = lib_json };
    const web: npm.Manifest = .{ .path = "packages/web", .bytes = web_json };
    try expectEveryAllocationFails(workspace, workspace_json, &.{ lib, web });
    try expectEveryAllocationFails(app, appJson("~2.0.0", "[\"a\"]"), &.{});
    try expectEveryAllocationFails(app, appJson("^2.0.0", "[\"a\"]"), &.{});
    try expectEveryAllocationFails(app, "{\"dependencies\": {\"a\": \"^1.0.0\", \"b\": \"~2.0.0\", \"c\": \"1\"}}", &.{});
    try expectEveryAllocationFails(app, "{\"dependencies\": {\"a\": \"^1.0.0\"}}", &.{});
    try expectEveryAllocationFails(app, appJson("~2.0.0", "[\"a\", \"b\"]"), &.{});
    try expectEveryAllocationFails(app, appJson("~2.0.0", "true"), &.{});
    try expectEveryAllocationFails(workspace, workspace_json, &.{.{ .path = "packages/x", .bytes = "{}" }});
    try expectEveryAllocationFails(workspace, workspace_json, &.{web});
    try expectEveryAllocationFails(semvers, "{\"dependencies\": {\"x\": \"1\"}, \"overrides\": {\"semver\": \"7.6.3\"}}", &.{});
    try expectEveryAllocationFails(semvers, "{\"dependencies\": {\"x\": \"1\"}, \"overrides\": {\"semver\": \"^7\"}}", &.{});
    try expectEveryAllocationFails(v3("\"\": {\"dependencies\": {\"a\": \"1\"}}"), "{\"dependencies\": {\"a\": \"1\"}}", &.{});
    try expectEveryAllocationFails(v3("\"\": {}"), "{", &.{});
    try expectEveryAllocationFails(v3("\"\": {}"), "1", &.{});
    try expectEveryAllocationFails(v3("\"\": {}"), "{\"dependencies\": 1}", &.{});
    try expectEveryAllocationFails(v3("\"\": {}"), "{\"bundleDependencies\": 1}", &.{});
    try expectEveryAllocationFails(v3("\"\": {}"), "{\"overrides\": 1}", &.{});
    try expectEveryAllocationFails(v3("\"\": {}, \"packages/lib\": {}"), "{}", &.{.{ .path = "packages/lib", .bytes = "1" }});
}
