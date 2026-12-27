//! The tests of the `npm_lock` module: one fixture per row of the tables of docs/design/npm-from-package-lock.md, section 3, each read
//! with `read` and held to the entries it gives or to every refusal, message for message (this file); the integrity reader on its own
//! (sri_test.zig); the paths and URLs of source.zig (source_test.zig); the package-lock.json of each npm package of this repository
//! read with no refusal (repo_test.zig); package.json held to the lockfile, section 7 (agree_test.zig); and the platform choice of
//! section 4 (platform_test.zig); and a script of package.json read without a shell, section 4 (script_test.zig).

const std = @import("std");
const npm = @import("npm_lock.zig");
const t = std.testing;

test {
    _ = @import("platform_test.zig");
    _ = @import("script_test.zig");
    _ = @import("sri_test.zig");
    _ = @import("source_test.zig");
    _ = @import("repo_test.zig");
    _ = @import("agree_test.zig");
    _ = @import("script_test.zig");
}

// Integrities of real bytes: the SHA-512, SHA-384, SHA-256 and SHA-1 of "a" and of "b".
const a512 = "sha512-H0D8ktokFpR1CXnubPWC8tXX0o4YM13gWrxU0FYOD1MChgxlK/CNVgJSql50IQVG82n7u86MEs/HlXsmUv6adQ==";
const b512 = "sha512-Umd2iCLuYk1I/OFexcp5y9YCy39MIVelFlVpkfIu+Me173sY0f9BxZNw77CFhlHUSpNsEbexRMSP4E3zxqPo2g==";
const a384 = "sha384-VKWbnyKwuAiA2EJ+VIt8I6vYc0huHwNdzpzWl+hRdQM8qojm1XvDXvrgta/TFF8x";
const a256 = "sha256-ypeBEsobvcr6wjGzmiPcTaeG7/gUfE5yuYB3ha/uSLs=";
const b256 = "sha256-PiPoFgA5WUoziU9lZOGxNIu9egCI1CxKy3PurtWcAJ0=";
const a1 = "sha1-hvfkN/qlp/zhXR3cuerq6jd2Z7g=";

const registry = "https://registry.npmjs.org";

/// A lockfileVersion 3 file whose `packages` holds `packages`, the text between its braces.
fn v3(comptime packages: []const u8) []const u8 {
    return "{\"name\": \"fixture\", \"lockfileVersion\": 3, \"requires\": true, \"packages\": {" ++ packages ++ "}}";
}

/// An entry of a registry package at `node_modules/<name>`, with its URL in the registry layout.
fn reg(comptime name: []const u8, comptime version: []const u8, comptime integrity: []const u8) []const u8 {
    const base = comptime if (std.mem.indexOfScalar(u8, name, '/')) |s| name[s + 1 ..] else name;
    return "\"node_modules/" ++ name ++ "\": {\"version\": \"" ++ version ++ "\", \"resolved\": \"" ++ registry ++ "/" ++ name ++ "/-/" ++
        base ++ "-" ++ version ++ ".tgz\", \"integrity\": \"" ++ integrity ++ "\"}";
}

fn readLock(arena: std.mem.Allocator, lockfile: []const u8) !npm.Lock {
    return switch (try npm.read(arena, lockfile, false)) {
        .lock => |l| l,
        .refused => |messages| {
            for (messages) |m| std.debug.print("refused: {s}\n", .{m});
            return error.TestUnexpectedResult;
        },
    };
}

fn expectRefusedBeside(lockfile: []const u8, shrinkwrap_beside: bool, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try npm.read(arena.allocator(), lockfile, shrinkwrap_beside)) {
        .lock => return error.TestUnexpectedResult,
        .refused => |got| {
            errdefer for (got) |m| std.debug.print("got: {s}\n", .{m});
            try t.expectEqual(want.len, got.len);
            for (want, got) |w, g| try t.expectEqualStrings(w, g);
        },
    }
}

fn expectRefused(lockfile: []const u8, want: []const []const u8) !void {
    return expectRefusedBeside(lockfile, false, want);
}

fn entryAt(lock: npm.Lock, path: []const u8) !npm.Entry {
    for (lock.entries) |e| {
        if (std.mem.eql(u8, e.path, path)) return e;
    }
    return error.TestExpectedEntry;
}

fn expectPin(e: npm.Entry, algo: npm.Algo, text: []const u8) !void {
    const pin = e.pin orelse return error.TestExpectedPin;
    try t.expectEqual(algo, pin.algo);
    try t.expectEqualStrings(text, pin.text);
    try t.expectEqual(algo.digestLength(), pin.digest.len);
}

// ---- Versions ------------------------------------------------------------------------------------------------------------------------

test "lockfileVersion 1 is refused with the npm command that rewrites it" {
    try expectRefused(
        \\{"name": "old", "lockfileVersion": 1, "requires": true, "dependencies": {}}
    , &.{"package-lock.json is lockfileVersion 1, which has no \"packages\" paths; run npm install --lockfile-version=3 with npm 7 or later"});
}

test "a lockfileVersion that is missing, another number or not a number is refused" {
    const want: []const []const u8 = &.{"package-lock.json has no lockfileVersion 2 or 3"};
    try expectRefused("{\"packages\": {}}", want);
    try expectRefused("{\"lockfileVersion\": 4, \"packages\": {}}", want);
    try expectRefused("{\"lockfileVersion\": 0, \"packages\": {}}", want);
    try expectRefused("{\"lockfileVersion\": \"3\", \"packages\": {}}", want);
    try expectRefused("{\"lockfileVersion\": 3.0, \"packages\": {}}", want);
}

/// The packages of the lockfiles of the version 2 test: a root and one registry package.
const root_and_a = "\"\": {\"name\": \"app\", \"version\": \"1.0.0\", \"dependencies\": {\"a\": \"^1.0.0\"}}," ++ reg("a", "1.0.0", a512);

test "a lockfileVersion 2 file reads the same entries as version 3: packages only, its dependencies section ignored" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const three = try readLock(arena.allocator(), v3(root_and_a));
    // The npm 6 section names another version and a sha1: it is not read.
    const two = try readLock(arena.allocator(), "{\"name\": \"app\", \"lockfileVersion\": 2, \"requires\": true, \"packages\": {" ++ root_and_a ++
        "}, \"dependencies\": {\"a\": {\"version\": \"9.9.9\", \"integrity\": \"" ++ a1 ++ "\"}}}");
    try t.expectEqual(@as(u8, 3), three.lockfile_version);
    try t.expectEqual(@as(u8, 2), two.lockfile_version);
    try t.expectEqualDeep(three.entries, two.entries);
    try t.expectEqualDeep(three.downloads, two.downloads);
    try t.expectEqual(@as(usize, 2), two.entries.len);
}

// ---- Each kind of entry ----------------------------------------------------------------------------------------------------------------

test "the root and a workspace member are read for their four dependency maps and download nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(
        \\"": {"name": "app", "version": "1.0.0", "workspaces": ["packages/*"],
        \\  "dependencies": {"a": "^1.0.0"}, "devDependencies": {"jest": "^29.7.0"},
        \\  "optionalDependencies": {"o": "1.0.0"}, "peerDependencies": {"p": ">=1"}},
        \\"packages/lib": {"name": "@app/lib", "version": "0.1.0", "dependencies": {"b": "2.0.0"}},
        \\"packages/nameless": {}
    ));
    const root = try entryAt(lock, "");
    try t.expectEqual(npm.Kind.root, root.kind);
    try t.expectEqualStrings("app", root.name);
    try t.expectEqualStrings("1.0.0", root.version);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "a", .value = "^1.0.0" }}), root.dependencies);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "o", .value = "1.0.0" }}), root.optional_dependencies);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "p", .value = ">=1" }}), root.peer_dependencies);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "jest", .value = "^29.7.0" }}), root.dev_dependencies);
    try t.expect(root.pin == null);
    const member = try entryAt(lock, "packages/lib");
    try t.expectEqual(npm.Kind.member, member.kind);
    try t.expectEqualStrings("@app/lib", member.name);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "b", .value = "2.0.0" }}), member.dependencies);
    const nameless = try entryAt(lock, "packages/nameless");
    try t.expectEqual(npm.Kind.member, nameless.kind);
    try t.expectEqualStrings("", nameless.name);
    try t.expectEqual(@as(usize, 0), lock.downloads.len);
    // A root with no name reads with the name "".
    const bare = try readLock(arena.allocator(), v3("\"\": {}"));
    try t.expectEqual(npm.Kind.root, bare.entries[0].kind);
    try t.expectEqualStrings("", bare.entries[0].name);
}

test "an entry with no node_modules in its path and a resolved is refused as the source it names" {
    try expectRefused(v3(
        \\"packages/a": {"version": "1.0.0", "resolved": "git+ssh://git@github.com/user/a.git#0123456789abcdef"},
        \\"packages/b": {"version": "1.0.0", "resolved": "file:../b"},
        \\"packages/c": {"version": "1.0.0", "resolved": "https://registry.npmjs.org/c/-/c-1.0.0.tgz"},
        \\"packages/d": {"version": "1.0.0", "resolved": "packages/d"}
    ), &.{
        "package-lock.json: packages[\"packages/a\"]: is a git dependency (git+ssh://git@github.com/user/a.git#0123456789abcdef); only registry packages are downloaded. Publish it to the registry",
        "package-lock.json: packages[\"packages/b\"]: resolved file:../b is a file: source; only registry packages and workspace members are read. Publish it, or make it a workspace member",
        "package-lock.json: packages[\"packages/c\"]: https://registry.npmjs.org/c/-/c-1.0.0.tgz is not a package of the npm registry; only registry packages are downloaded. Publish it to the registry",
        "package-lock.json: packages[\"packages/d\"]: packages/d is not a package of the npm registry; only registry packages are downloaded. Publish it to the registry",
    });
}

test "an installed entry whose name is not an npm package name is refused" {
    try expectRefused(v3(
        \\"node_modules/a": {"name": "../../etc", "version": "1.0.0", "integrity": "
    ++ a512 ++
        \\"},
        \\"node_modules/b": {"name": "", "inBundle": true},
        \\"node_modules/c/d": {"version": "1.0.0", "integrity": "
    ++ a512 ++
        \\"},
        \\"node_modules/e": {"name": "@s", "link": true, "resolved": "packages/e"}
    ), &.{
        "package-lock.json: packages[\"node_modules/a\"]: name ../../etc is not the name of an npm package",
        "package-lock.json: packages[\"node_modules/b\"]: name  is not the name of an npm package",
        "package-lock.json: packages[\"node_modules/c/d\"]: name c/d is not the name of an npm package",
        "package-lock.json: packages[\"node_modules/e\"]: name @s is not the name of an npm package",
    });
}

test "a registry package: its name from the path, its pin, and the registry path of its tarball whatever the host of resolved" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(
        \\"node_modules/tslib": {"version": "2.8.1", "resolved": "https://registry.npmjs.org/tslib/-/tslib-2.8.1.tgz", "integrity": "
    ++ a512 ++
        \\"},
        \\"node_modules/@types/node": {"version": "20.19.43", "resolved": "http://mirror.example/npm/@types/node/-/node-20.19.43.tgz#abc", "integrity": "
    ++ b512 ++
        \\"},
        \\"node_modules/@scope/x": {"version": "1.0.0", "resolved": "https://registry.example/@scope%2fx/-/x-1.0.0.tgz?cache=1", "integrity": "
    ++ a256 ++
        \\"},
        \\"node_modules/@scope/y": {"version": "1.0.0", "resolved": "https://registry.example/@scope%2Fy/-/y-1.0.0.tgz", "integrity": "
    ++ b256 ++
        \\"}
    ));
    const tslib = try entryAt(lock, "node_modules/tslib");
    try t.expectEqual(npm.Kind.registry, tslib.kind);
    try t.expectEqualStrings("tslib", tslib.name);
    try t.expectEqualStrings("2.8.1", tslib.version);
    try t.expectEqualStrings("tslib/-/tslib-2.8.1.tgz", tslib.tarball);
    try expectPin(tslib, .sha512, a512);
    const types = try entryAt(lock, "node_modules/@types/node");
    try t.expectEqualStrings("@types/node", types.name);
    try t.expectEqualStrings("@types/node/-/node-20.19.43.tgz", types.tarball);
    try t.expectEqualStrings("https://registry.npmjs.org/@types/node/-/node-20.19.43.tgz", try npm.tarballUrl(arena.allocator(), registry, types.tarball));
    try t.expectEqualStrings("@scope/x/-/x-1.0.0.tgz", (try entryAt(lock, "node_modules/@scope/x")).tarball);
    try t.expectEqualStrings("@scope/y/-/y-1.0.0.tgz", (try entryAt(lock, "node_modules/@scope/y")).tarball);
    try t.expectEqual(@as(usize, 4), lock.downloads.len);
}

test "resolved absent and integrity present is a registry package, downloaded by name and version" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(
        \\"node_modules/a/node_modules/b": {"version": "3.1.0", "integrity": "
    ++ a512 ++
        \\"}
    ));
    const b = try entryAt(lock, "node_modules/a/node_modules/b");
    try t.expectEqual(npm.Kind.registry, b.kind);
    try t.expectEqualStrings("b", b.name);
    try t.expectEqualStrings("b/-/b-3.1.0.tgz", b.tarball);
    try expectPin(b, .sha512, a512);
}

test "an alias installs its real name at its path, and its registry URL is made from the real name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(
        \\"node_modules/strip-ansi-cjs": {"name": "strip-ansi", "version": "6.0.1", "resolved": "https://registry.npmjs.org/strip-ansi/-/strip-ansi-6.0.1.tgz", "integrity": "
    ++ a512 ++
        \\"},
        \\"node_modules/old-types": {"name": "@types/node", "version": "18.0.0", "integrity": "
    ++ b512 ++
        \\"}
    ));
    const alias = try entryAt(lock, "node_modules/strip-ansi-cjs");
    try t.expectEqualStrings("strip-ansi", alias.name);
    try t.expectEqualStrings("https://registry.npmjs.org/strip-ansi/-/strip-ansi-6.0.1.tgz", try npm.tarballUrl(arena.allocator(), registry ++ "/", alias.tarball));
    const scoped = try entryAt(lock, "node_modules/old-types");
    try t.expectEqualStrings("@types/node", scoped.name);
    try t.expectEqualStrings("https://registry.npmjs.org/@types/node/-/node-18.0.0.tgz", try npm.tarballUrl(arena.allocator(), registry, scoped.tarball));
    // The URL of an alias is checked against the real name: the alias's own name is not in the registry layout.
    try expectRefused(v3(
        \\"node_modules/strip-ansi-cjs": {"name": "strip-ansi", "version": "6.0.1", "resolved": "https://registry.npmjs.org/strip-ansi-cjs/-/strip-ansi-cjs-6.0.1.tgz", "integrity": "
    ++ a512 ++
        \\"}
    ), &.{"package-lock.json: packages[\"node_modules/strip-ansi-cjs\"]: https://registry.npmjs.org/strip-ansi-cjs/-/strip-ansi-cjs-6.0.1.tgz is not a package of the npm registry; only registry packages are downloaded. Publish it to the registry"});
}

test "the same name@version at several paths is one download placed at each path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(reg("ms", "2.1.3", a512) ++ "," ++
        \\"node_modules/debug/node_modules/ms": {"version": "2.1.3", "integrity": "
    ++ a512 ++ " " ++ a1 ++
        \\"},
        \\"node_modules/x/node_modules/ms": {"version": "2.0.0", "integrity": "
    ++ b512 ++
        \\"}
    ));
    try t.expectEqual(@as(usize, 3), lock.entries.len);
    try t.expectEqual(@as(usize, 2), lock.downloads.len);
    const ms = lock.downloads[0];
    try t.expectEqualStrings("ms", ms.name);
    try t.expectEqualStrings("2.1.3", ms.version);
    try t.expectEqualStrings("ms/-/ms-2.1.3.tgz", ms.tarball);
    try t.expectEqualStrings(a512, ms.pin.text);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "node_modules/ms", "node_modules/debug/node_modules/ms" }), ms.paths);
    try t.expectEqualStrings("2.0.0", lock.downloads[1].version);
    try t.expectEqualDeep(@as([]const []const u8, &.{"node_modules/x/node_modules/ms"}), lock.downloads[1].paths);
}

test "the same name@version with two different integrities is refused, naming both and their paths" {
    try expectRefused(v3(reg("ms", "2.1.3", a512) ++ "," ++
        \\"node_modules/debug/node_modules/ms": {"version": "2.1.3", "integrity": "
    ++ b512 ++
        \\"},
        \\"node_modules/y/node_modules/ms": {"version": "2.1.3", "integrity": "
    ++ a256 ++
        \\"}
    ), &.{
        "package-lock.json: packages[\"node_modules/debug/node_modules/ms\"]: ms@2.1.3 has two integrities (" ++ a512 ++
            " at node_modules/ms, " ++ b512 ++ " at node_modules/debug/node_modules/ms)",
        "package-lock.json: packages[\"node_modules/y/node_modules/ms\"]: ms@2.1.3 has two integrities (" ++ a512 ++
            " at node_modules/ms, " ++ a256 ++ " at node_modules/y/node_modules/ms)",
    });
}

// ---- integrity -------------------------------------------------------------------------------------------------------------------------

test "a multi-hash integrity pins its strongest of SHA-512, SHA-384 and SHA-256, whatever the order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(
        reg("a", "1.0.0", a1 ++ " " ++ a256 ++ " " ++ a512 ++ " " ++ a384) ++ "," ++
            reg("b", "1.0.0", a384 ++ " " ++ a256) ++ "," ++
            reg("c", "1.0.0", a256 ++ " " ++ a1 ++ " md5-ignored") ++ "," ++
            reg("d", "1.0.0", a512 ++ " " ++ a512),
    ));
    try expectPin(try entryAt(lock, "node_modules/a"), .sha512, a512);
    try expectPin(try entryAt(lock, "node_modules/b"), .sha384, a384);
    try expectPin(try entryAt(lock, "node_modules/c"), .sha256, a256);
    try expectPin(try entryAt(lock, "node_modules/d"), .sha512, a512);
}

test "two different hashes of one algorithm in an integrity are refused" {
    try expectRefused(v3(reg("a", "1.0.0", a512 ++ " " ++ b512) ++ "," ++ reg("b", "1.0.0", a256 ++ " " ++ b256)), &.{
        "package-lock.json: packages[\"node_modules/a\"]: integrity has two sha512 hashes",
        "package-lock.json: packages[\"node_modules/b\"]: integrity has two sha256 hashes",
    });
}

test "a SHA-1 integrity is refused with the npm command that records the sha512" {
    try expectRefused(v3(reg("old", "0.1.0", a1)), &.{
        "package-lock.json: packages[\"node_modules/old\"]: old@0.1.0: integrity is sha1, which is not a pin these rules accept; delete the entry from package-lock.json and run npm install to record the registry's sha512",
    });
}

test "a SHA-256 or SHA-384 integrity alone is the pin" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(reg("a", "1.0.0", a256) ++ "," ++ reg("b", "1.0.0", a384)));
    try expectPin(try entryAt(lock, "node_modules/a"), .sha256, a256);
    try expectPin(try entryAt(lock, "node_modules/b"), .sha384, a384);
}

test "an integrity of another algorithm, or malformed, is refused with its text" {
    const malformed = [_][]const u8{
        "md5-1B2M2Y8AsgTpgAmY7PhCfg==",
        "",
        "sha512",
        "sha512-H0D8ktokFpR1CXnubPWC8tXX0o4YM13gWrxU0FYOD1MChgxlK", // too short for a SHA-512
        a256[0 .. a256.len - 1], // its padding cut
        "sha384-!KWbnyKwuAiA2EJ+VIt8I6vYc0huHwNdzpzWl+hRdQM8qojm1XvDXvrgta/TFF8x", // a character outside base64
        a512 ++ " sha256-short",
    };
    inline for (malformed) |text| {
        try expectRefused(v3(reg("a", "1.0.0", text)), &.{
            "package-lock.json: packages[\"node_modules/a\"]: integrity " ++ text ++ " is not sha512-, sha384- or sha256-<base64>",
        });
    }
}

test "a downloaded package with no integrity, or no version, is refused" {
    try expectRefused(v3(
        \\"node_modules/a": {"version": "1.0.0", "resolved": "https://registry.npmjs.org/a/-/a-1.0.0.tgz"},
        \\"node_modules/b": {"integrity": "
    ++ a512 ++
        \\"},
        \\"node_modules/c": {"resolved": "https://registry.npmjs.org/c/-/c-1.0.0.tgz", "integrity": "
    ++ a512 ++
        \\"}
    ), &.{
        "package-lock.json: packages[\"node_modules/a\"]: has no integrity; nothing pins its bytes",
        "package-lock.json: packages[\"node_modules/b\"]: has no version",
        "package-lock.json: packages[\"node_modules/c\"]: has no version",
    });
}

// ---- Sources that are refused ----------------------------------------------------------------------------------------------------------

test "a tarball URL not in the registry layout is refused" {
    const urls = [_][]const u8{
        "https://example.com/downloads/a.tgz",
        "https://registry.npmjs.org/a/-/a-2.0.0.tgz", // another version
        "https://registry.npmjs.org/b/-/a-1.0.0.tgz", // another name
        "https://registry.npmjs.org/xa/-/a-1.0.0.tgz", // the name is not a whole segment
        "https://registry.npmjs.org/a/-/a-1.0.0.zip",
        "https:///a/-/a-1.0.0.tgz", // no host
        "https://registry.npmjs.org", // no path
    };
    inline for (urls) |url| {
        try expectRefused(v3(
            \\"node_modules/a": {"version": "1.0.0", "resolved": "
        ++ url ++
            \\", "integrity": "
        ++ a512 ++
            \\"}
        ), &.{
            "package-lock.json: packages[\"node_modules/a\"]: " ++ url ++ " is not a package of the npm registry; only registry packages are downloaded. Publish it to the registry",
        });
    }
    // A resolved that is not a URL nor a known source, with no integrity: refused for its source alone.
    try expectRefused(v3(
        \\"node_modules/a": {"version": "1.0.0", "resolved": "npm:a@1.0.0"}
    ), &.{"package-lock.json: packages[\"node_modules/a\"]: npm:a@1.0.0 is not a package of the npm registry; only registry packages are downloaded. Publish it to the registry"});
}

test "a file: source, a tarball or a directory, is refused" {
    try expectRefused(v3(
        \\"node_modules/a": {"version": "1.0.0", "resolved": "file:../a-1.0.0.tgz", "integrity": "
    ++ a512 ++
        \\"},
        \\"node_modules/b": {"version": "1.0.0", "resolved": "file:vendor/b"}
    ), &.{
        "package-lock.json: packages[\"node_modules/a\"]: resolved file:../a-1.0.0.tgz is a file: source; only registry packages and workspace members are read. Publish it, or make it a workspace member",
        "package-lock.json: packages[\"node_modules/b\"]: resolved file:vendor/b is a file: source; only registry packages and workspace members are read. Publish it, or make it a workspace member",
    });
}

test "a git source is refused" {
    const sources = [_][]const u8{
        "git+ssh://git@github.com/user/a.git#0123456789abcdef0123456789abcdef01234567",
        "git+https://github.com/user/a.git#0123456789abcdef0123456789abcdef01234567",
        "github:user/a#0123456789abcdef0123456789abcdef01234567",
        "git://github.com/user/a.git",
        "gitlab:user/a",
        "bitbucket:user/a",
        "gist:11081aaa281",
    };
    inline for (sources) |url| {
        try expectRefused(v3(
            \\"node_modules/a": {"version": "1.0.0", "resolved": "
        ++ url ++
            \\"}
        ), &.{
            "package-lock.json: packages[\"node_modules/a\"]: is a git dependency (" ++ url ++ "); only registry packages are downloaded. Publish it to the registry",
        });
    }
}

// ---- Bundles and links -----------------------------------------------------------------------------------------------------------------

test "an inBundle entry is read with no download, though it has no version, resolved or integrity" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(reg("aws-cdk-lib", "2.200.0", a512) ++ "," ++
        \\"node_modules/aws-cdk-lib/node_modules/case": {"inBundle": true, "license": "(MIT OR GPL-3.0-or-later)"},
        \\"node_modules/aws-cdk-lib/node_modules/semver": {"version": "7.7.2", "inBundle": true, "bin": {"semver": "bin/semver.js"}}
    ));
    const case = try entryAt(lock, "node_modules/aws-cdk-lib/node_modules/case");
    try t.expectEqual(npm.Kind.bundled, case.kind);
    try t.expectEqualStrings("case", case.name);
    try t.expect(case.pin == null);
    const semver = try entryAt(lock, "node_modules/aws-cdk-lib/node_modules/semver");
    try t.expectEqual(npm.Kind.bundled, semver.kind);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "semver", .value = "bin/semver.js" }}), semver.bin);
    try t.expectEqual(@as(usize, 1), lock.downloads.len);
}

test "a link to a directory inside the lockfile's directory is read; one outside, or with no resolved, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(
        \\"node_modules/@app/lib": {"resolved": "packages/lib", "link": true},
        \\"node_modules/dot": {"resolved": "./packages/x/../dot", "link": true},
        \\"packages/lib": {"name": "@app/lib", "version": "0.1.0"}
    ));
    const lib = try entryAt(lock, "node_modules/@app/lib");
    try t.expectEqual(npm.Kind.link, lib.kind);
    try t.expectEqualStrings("@app/lib", lib.name);
    try t.expectEqualStrings("packages/lib", lib.link);
    try t.expectEqualStrings("packages/dot", (try entryAt(lock, "node_modules/dot")).link);
    try t.expectEqual(@as(usize, 0), lock.downloads.len);
    try expectRefused(v3(
        \\"node_modules/a": {"resolved": "../elsewhere/a", "link": true},
        \\"node_modules/b": {"resolved": "/abs/b", "link": true},
        \\"node_modules/c": {"resolved": "packages/../../c", "link": true},
        \\"node_modules/d": {"link": true},
        \\"node_modules/e": {"resolved": "https://example.com/e", "link": true},
        \\"node_modules/f": {"resolved": "file:../f", "link": true}
    ), &.{
        "package-lock.json: packages[\"node_modules/a\"]: links to ../elsewhere/a, outside the directory of package-lock.json; make it a workspace member or publish it",
        "package-lock.json: packages[\"node_modules/b\"]: links to /abs/b, outside the directory of package-lock.json; make it a workspace member or publish it",
        "package-lock.json: packages[\"node_modules/c\"]: links to packages/../../c, outside the directory of package-lock.json; make it a workspace member or publish it",
        "package-lock.json: packages[\"node_modules/d\"]: is a link with no resolved",
        "package-lock.json: packages[\"node_modules/e\"]: links to https://example.com/e, outside the directory of package-lock.json; make it a workspace member or publish it",
        "package-lock.json: packages[\"node_modules/f\"]: links to file:../f, outside the directory of package-lock.json; make it a workspace member or publish it",
    });
}

// ---- The file ------------------------------------------------------------------------------------------------------------------------

test "an npm-shrinkwrap.json beside the lockfile is refused, with the lockfile's own refusals after it" {
    const message = "npm-shrinkwrap.json is beside package-lock.json; npm ci reads the shrinkwrap, so name it as the lockfile or delete one";
    try expectRefusedBeside(v3(reg("a", "1.0.0", a512)), true, &.{message});
    try expectRefusedBeside(v3(reg("a", "1.0.0", a1)), true, &.{
        message,
        "package-lock.json: packages[\"node_modules/a\"]: a@1.0.0: integrity is sha1, which is not a pin these rules accept; delete the entry from package-lock.json and run npm install to record the registry's sha512",
    });
    try expectRefusedBeside("[]", true, &.{ message, "package-lock.json is not a JSON object" });
}

test "every refusal of the file is reported together, in the order of the file" {
    try expectRefused(v3(
        \\"": {"name": "app"},
        \\"node_modules/a": {"version": "1.0.0", "resolved": "file:a"},
    ++ reg("ok", "1.0.0", a512) ++ "," ++
        \\"node_modules/b": {"version": "1.0.0", "resolved": "https://example.com/b.tgz"},
        \\"node_modules/c": {"version": "1.0.0", "integrity": "
    ++ a1 ++
        \\"},
        \\"node_modules/x/node_modules/ok": {"version": "1.0.0", "integrity": "
    ++ b512 ++
        \\"},
        \\"node_modules/z": {"version": "1.0.0", "integrity": "
    ++ a1 ++
        \\"}
    ), &.{
        "package-lock.json: packages[\"node_modules/a\"]: resolved file:a is a file: source; only registry packages and workspace members are read. Publish it, or make it a workspace member",
        "package-lock.json: packages[\"node_modules/b\"]: https://example.com/b.tgz is not a package of the npm registry; only registry packages are downloaded. Publish it to the registry",
        "package-lock.json: packages[\"node_modules/b\"]: has no integrity; nothing pins its bytes",
        "package-lock.json: packages[\"node_modules/c\"]: c@1.0.0: integrity is sha1, which is not a pin these rules accept; delete the entry from package-lock.json and run npm install to record the registry's sha512",
        "package-lock.json: packages[\"node_modules/x/node_modules/ok\"]: ok@1.0.0 has two integrities (" ++ a512 ++ " at node_modules/ok, " ++ b512 ++ " at node_modules/x/node_modules/ok)",
        "package-lock.json: packages[\"node_modules/z\"]: z@1.0.0: integrity is sha1, which is not a pin these rules accept; delete the entry from package-lock.json and run npm install to record the registry's sha512",
    });
}

test "a file that is not JSON, not an object, or has no packages object is refused" {
    try expectRefused("{\"lockfileVersion\": 3,", &.{"package-lock.json is not JSON (UnexpectedEndOfInput)"});
    try expectRefused("{\"lockfileVersion\": 3, \"packages\": {\"\": {}, \"\": {}}}", &.{"package-lock.json is not JSON (DuplicateField)"});
    try expectRefused("3", &.{"package-lock.json is not a JSON object"});
    try expectRefused("{\"lockfileVersion\": 3}", &.{"package-lock.json has no \"packages\" object"});
    try expectRefused("{\"lockfileVersion\": 2, \"packages\": []}", &.{"package-lock.json has no \"packages\" object"});
}

test "an entry that is not an object, a path outside the directory, and a field of the wrong type are refused" {
    try expectRefused(v3(
        \\"node_modules/a": "1.0.0",
        \\"../node_modules/b": {},
        \\"/node_modules/b": {},
        \\"node_modules//b": {},
        \\"node_modules/./b": {},
        \\"node_modules\\b": {},
        \\"packages/a/node_modules": {},
        \\"node_modules/c": {"name": 1, "version": 1, "resolved": null, "integrity": [], "link": "yes", "inBundle": 0,
        \\  "optional": "true", "hasInstallScript": {}},
        \\"node_modules/d": {"os": {"linux": true}, "cpu": ["x64", 1], "libc": false},
        \\"node_modules/e": {"bin": ["a"], "dependencies": {"x": 1}, "optionalDependencies": "x", "peerDependencies": null}
    ), &.{
        "package-lock.json: packages[\"node_modules/a\"]: is not an object",
        "package-lock.json: packages[\"../node_modules/b\"]: is not the path of a package below the directory of package-lock.json",
        "package-lock.json: packages[\"/node_modules/b\"]: is not the path of a package below the directory of package-lock.json",
        "package-lock.json: packages[\"node_modules//b\"]: is not the path of a package below the directory of package-lock.json",
        "package-lock.json: packages[\"node_modules/./b\"]: is not the path of a package below the directory of package-lock.json",
        "package-lock.json: packages[\"node_modules\\b\"]: is not the path of a package below the directory of package-lock.json",
        "package-lock.json: packages[\"packages/a/node_modules\"]: is not the path of a package below the directory of package-lock.json",
        "package-lock.json: packages[\"node_modules/c\"]: name is not a string",
        "package-lock.json: packages[\"node_modules/c\"]: version is not a string",
        "package-lock.json: packages[\"node_modules/c\"]: resolved is not a string",
        "package-lock.json: packages[\"node_modules/c\"]: integrity is not a string",
        "package-lock.json: packages[\"node_modules/c\"]: link is not true or false",
        "package-lock.json: packages[\"node_modules/c\"]: inBundle is not true or false",
        "package-lock.json: packages[\"node_modules/c\"]: optional is not true or false",
        "package-lock.json: packages[\"node_modules/c\"]: hasInstallScript is not true or false",
        "package-lock.json: packages[\"node_modules/d\"]: os is not a list of strings",
        "package-lock.json: packages[\"node_modules/d\"]: cpu is not a list of strings",
        "package-lock.json: packages[\"node_modules/d\"]: libc is not a list of strings",
        "package-lock.json: packages[\"node_modules/e\"]: bin is not an object of strings",
        "package-lock.json: packages[\"node_modules/e\"]: dependencies is not an object of strings",
        "package-lock.json: packages[\"node_modules/e\"]: optionalDependencies is not an object of strings",
        "package-lock.json: packages[\"node_modules/e\"]: peerDependencies is not an object of strings",
    });
}

test "the fields an entry reads: optional, hasInstallScript, os, cpu, libc, bin and its dependency maps; the others are not read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const lock = try readLock(arena.allocator(), v3(
        \\"node_modules/fsevents": {"version": "2.3.3", "resolved": "https://registry.npmjs.org/fsevents/-/fsevents-2.3.3.tgz",
        \\  "integrity": "
    ++ a512 ++
        \\", "dev": true, "optional": true, "hasInstallScript": true, "os": ["darwin"], "license": "MIT", "funding": {"url": "x"},
        \\  "engines": {"node": ">=8"}, "deprecated": "old", "peerDependenciesMeta": {"p": {"optional": true}}},
        \\"node_modules/esbuild-linux": {"version": "0.1.0", "integrity": "
    ++ b512 ++
        \\", "os": "linux", "cpu": ["x64", "!arm64"], "libc": ["glibc"], "bin": {"esb": "bin/esb", "esb2": "b2"},
        \\  "dependencies": {"d": "1"}, "optionalDependencies": {"o": "2"}, "peerDependencies": {"p": "3"}}
    ));
    const fsevents = try entryAt(lock, "node_modules/fsevents");
    try t.expect(fsevents.optional);
    try t.expect(fsevents.has_install_script);
    try t.expectEqualDeep(@as([]const []const u8, &.{"darwin"}), fsevents.os_list);
    try t.expectEqual(@as(usize, 0), fsevents.cpu_list.len);
    const e = try entryAt(lock, "node_modules/esbuild-linux");
    try t.expect(!e.optional);
    try t.expect(!e.has_install_script);
    try t.expectEqualDeep(@as([]const []const u8, &.{"linux"}), e.os_list);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "x64", "!arm64" }), e.cpu_list);
    try t.expectEqualDeep(@as([]const []const u8, &.{"glibc"}), e.libc_list);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{ .{ .key = "esb", .value = "bin/esb" }, .{ .key = "esb2", .value = "b2" } }), e.bin);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "d", .value = "1" }}), e.dependencies);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "o", .value = "2" }}), e.optional_dependencies);
    try t.expectEqualDeep(@as([]const npm.Pair, &.{.{ .key = "p", .value = "3" }}), e.peer_dependencies);
}

// ---- Allocation failure ----------------------------------------------------------------------------------------------------------------

/// A file with an entry of every kind, and one with every refusal of an entry.
const every_kind = v3(
    \\"": {"name": "app", "version": "1.0.0", "dependencies": {"a": "1.0.0"}, "devDependencies": {"j": "1"}, "bundleDependencies": ["a"]},
    \\"packages/lib": {"name": "lib", "os": "linux", "cpu": ["x64"], "devDependencies": {"t": "1"}, "bundleDependencies": "t"},
    \\"node_modules/lib": {"resolved": "./packages/x/../lib", "link": true},
    \\"node_modules/@s/a": {"version": "1.0.0", "resolved": "https://r.example/@s%2Fa/-/a-1.0.0.tgz", "integrity": "
++ a1 ++ " " ++ a512 ++
    \\", "bin": {"a": "a.js"}},
    \\"node_modules/x/node_modules/@s/a": {"name": "@s/a", "version": "1.0.0", "integrity": "
++ a512 ++
    \\"},
    \\"node_modules/x/node_modules/b": {"inBundle": true},
    \\"node_modules/c": {"version": "1.0.0", "integrity": "
++ a256 ++
    \\", "optional": true, "hasInstallScript": true, "os": ["linux"], "cpu": "x64", "libc": ["glibc"],
    \\  "dependencies": {"d": "1"}, "optionalDependencies": {"o": "2"}, "peerDependencies": {"p": "3"}}
);
const every_refusal = v3(
    \\"node_modules/a": 1,
    \\"node_modules/..": {},
    \\"node_modules/b": {"name": 1, "os": [1], "bin": {"x": 1}},
    \\"node_modules/c": {"link": true},
    \\"node_modules/d": {"link": true, "resolved": "../d"},
    \\"node_modules/e": {"resolved": "file:e"},
    \\"node_modules/f": {"resolved": "github:u/f"},
    \\"node_modules/g": {"resolved": "ftp://g"},
    \\"node_modules/h": {"resolved": "https://r.example/h.tgz"},
    \\"node_modules/i": {"version": "1.0.0", "resolved": "https://r.example/i.tgz", "integrity": "
++ a512 ++
    \\"},
    \\"node_modules/j": {"version": "1.0.0"},
    \\"node_modules/k": {"version": "1.0.0", "integrity": "
++ a1 ++
    \\"},
    \\"node_modules/l": {"version": "1.0.0", "integrity": "
++ a512 ++ " " ++ b512 ++
    \\"},
    \\"node_modules/m": {"version": "1.0.0", "integrity": "bad"},
    \\"packages/p": {"resolved": "github:u/p"},
    \\"packages/q": {"resolved": "https://r.example/q.tgz"},
    \\"node_modules/r": {"name": "../r", "inBundle": true},
    \\"node_modules/s": {"link": true, "resolved": "https://r.example/s"},
++ reg("n", "1.0.0", a512) ++ "," ++
    \\"node_modules/o/node_modules/n": {"version": "1.0.0", "integrity": "
++ b512 ++
    \\"}
);

/// Reads `lockfile` with each allocation failing in turn, from the first, until a read needs no more: each failing read gives
/// OutOfMemory, and the last gives what an unfailing read gives.
fn expectEveryAllocationFails(lockfile: []const u8, shrinkwrap_beside: bool) !void {
    var whole = std.heap.ArenaAllocator.init(t.allocator);
    defer whole.deinit();
    const want = try npm.read(whole.allocator(), lockfile, shrinkwrap_beside);
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = fail_index });
        if (npm.read(failing.allocator(), lockfile, shrinkwrap_beside)) |got| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqualDeep(want, got);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "a failed allocation fails the read with OutOfMemory, at every allocation of a read and of each refusal" {
    try expectEveryAllocationFails(every_kind, false);
    try expectEveryAllocationFails(every_refusal, true);
    try expectEveryAllocationFails("{", true);
    try expectEveryAllocationFails("1", false);
    try expectEveryAllocationFails("{\"lockfileVersion\": 1}", false);
    try t.expectError(error.OutOfMemory, npm.tarballUrl(std.testing.failing_allocator, registry, "a/-/a-1.0.0.tgz"));
}
