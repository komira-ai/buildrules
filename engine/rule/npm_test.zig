//! `npm_lock(path)` (npm.zig): the package-lock.json of a package read at load time through the package's recording of the tree
//! (docs/design/npm-from-package-lock.md, sections 3 and 10, step 5). Its read is in the package's validity set, so an edit of the lockfile
//! marks the package for evaluation again; a refusal of engine/npm_lock fails the load with the entry's message; the entries are plain
//! values, a registry package's with the URL of its tarball at the registry RULES.toml names. `npm_script(path, script)`: the commands of a
//! script of package.json, with its `pre` and `post` scripts, read without a shell at load time through the same recording (section 4); a
//! script that needs a shell fails the load with its message.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

// The SHA-512 of "a" and the SHA-1 of "a", as integrities.
const a512 = "sha512-H0D8ktokFpR1CXnubPWC8tXX0o4YM13gWrxU0FYOD1MChgxlK/CNVgJSql50IQVG82n7u86MEs/HlXsmUv6adQ==";
const a1 = "sha1-hvfkN/qlp/zhXR3cuerq6jd2Z7g=";

/// A lockfileVersion 3 file whose `packages` holds `packages`, the text between its braces.
fn v3(comptime packages: []const u8) []const u8 {
    return "{\"name\": \"fixture\", \"lockfileVersion\": 3, \"requires\": true, \"packages\": {" ++ packages ++ "}}";
}

/// A lockfile with one registry package, `a@1.0.0`.
const one = v3(
    \\"": {"name": "fixture", "dependencies": {"a": "^1.0.0"}},
    \\"node_modules/a": {"version": "1.0.0", "resolved": "https://registry.npmjs.org/a/-/a-1.0.0.tgz", "integrity": "
++ a512 ++
    \\"}
);

/// A build file that declares `simple` target `x` whose `out` is the paths of the entries of `pkg/package-lock.json`.
const paths_build = "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"x\", out = \" \".join([e.path for e in npm_lock(\"package-lock.json\")]))\n";

/// Whether `records` has a record of `op` on `path` that saw `seen` (a digest, or the class of a failure).
fn recorded(records: []const tree.Recording.Record, op: tree.Recording.Op, path: []const u8, seen: tree.Recording.Seen) bool {
    for (records) |r| {
        if (r.op == op and std.mem.eql(u8, r.path, path) and std.meta.eql(r.seen, seen)) return true;
    }
    return false;
}

/// Expects the build file `build` with the files `more` beside it to be refused with `message`, and to stop cleanly with each allocation
/// refused.
fn refused(build: []const u8, more: []const [2][]const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fs: std.ArrayList([2][]const u8) = .empty;
    try fs.append(a, .{ "rules/defs.bzl", kit.defs_bzl });
    try fs.append(a, .{ "pkg/RULES", build });
    try fs.appendSlice(a, more);
    try kit.expectRefused(fs.items, .{}, message);
}

test "npm_lock: the read of the lockfile, and the look for npm-shrinkwrap.json beside it, are in the package's recording" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", paths_build },
        .{ "pkg/package-lock.json", one },
    };
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expectEqualStrings(" node_modules/a", p.node("x").?.get("out").?.string);
    try t.expect(recorded(p.validity, .read, "pkg/package-lock.json", .{ .digest = tree.sha256(one) }));
    try t.expect(recorded(p.validity, .stat, "pkg/npm-shrinkwrap.json", .{ .failed = .not_found }));
    try t.expect(try rule.holds(arena.allocator(), p.validity, repo.mem.tree()));
}

test "npm_lock: an edit of the lockfile, or an npm-shrinkwrap.json added beside it, marks the package for evaluation again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", paths_build },
        .{ "pkg/package.json", "{}" },
    };
    var repo = try kit.Repo.init(a, &base, kit.rules_src);
    try repo.mem.addFile("pkg/package-lock.json", one);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expect(try rule.holds(a, p.validity, repo.mem.tree()));

    // The same lockfile, one byte added: the package no longer holds, though its entries are the same.
    var edited = try kit.Repo.init(a, &base, kit.rules_src);
    try edited.mem.addFile("pkg/package-lock.json", one ++ "\n");
    try t.expect(!try rule.holds(a, p.validity, edited.mem.tree()));

    // A file the evaluation did not read, beside the lockfile or elsewhere, leaves it holding.
    try repo.mem.addFile("pkg/README.md", "x");
    try repo.mem.addFile("other/package-lock.json", one);
    try t.expect(try rule.holds(a, p.validity, repo.mem.tree()));
    // An npm-shrinkwrap.json added beside the lockfile does not: the next evaluation refuses it.
    try repo.mem.addFile("pkg/npm-shrinkwrap.json", "{}");
    try t.expect(!try rule.holds(a, p.validity, repo.mem.tree()));

    // The lockfile removed does not either.
    var removed = try kit.Repo.init(a, &base, kit.rules_src);
    try t.expect(!try rule.holds(a, p.validity, removed.mem.tree()));
}

test "npm_lock: a refusal of the lockfile fails the load with the entry's message, every refusal of the file together" {
    const unpinned = v3(
        \\"": {"name": "fixture"},
        \\"node_modules/a": {"version": "1.0.0", "integrity": "
    ++ a1 ++
        \\"},
        \\"node_modules/b": {"version": "2.0.0"}
    );
    try refused(paths_build, &.{.{ "pkg/package-lock.json", unpinned }}, "package-lock.json: packages[\"node_modules/a\"]: a@1.0.0: integrity is sha1, which is not a pin these rules accept; delete the entry from package-lock.json and run npm install to record the registry's sha512\n" ++
        "package-lock.json: packages[\"node_modules/b\"]: has no integrity; nothing pins its bytes");
    try refused(paths_build, &.{.{ "pkg/package-lock.json", "{\"lockfileVersion\": 1, \"dependencies\": {}}" }}, "package-lock.json is lockfileVersion 1, which has no \"packages\" paths; run npm install --lockfile-version=3 with npm 7 or later");
    try refused(paths_build, &.{ .{ "pkg/package-lock.json", one }, .{ "pkg/npm-shrinkwrap.json", "{}" } }, "npm-shrinkwrap.json is beside package-lock.json; npm ci reads the shrinkwrap, so name it as the lockfile or delete one");
    // Beside is the lockfile's directory, not the package's: a shrinkwrap in the package's directory is not beside `web/package-lock.json`,
    // one in `web` is.
    const web_build = "npm_lock(\"web/package-lock.json\")\n";
    try refused(web_build ++ "fail(\"read\")\n", &.{ .{ "pkg/web/package-lock.json", one }, .{ "pkg/npm-shrinkwrap.json", "{}" } }, "fail: read");
    try refused(web_build, &.{ .{ "pkg/web/package-lock.json", one }, .{ "pkg/web/npm-shrinkwrap.json", "{}" } }, "npm-shrinkwrap.json is beside package-lock.json; npm ci reads the shrinkwrap, so name it as the lockfile or delete one");
}

test "npm_lock: the entries are plain values, one struct per entry of packages in the order of the file" {
    const lock = v3(
        \\"": {"name": "fixture", "version": "1.0.0", "dependencies": {"a": "^1.0.0", "w": "*"}, "devDependencies": {"c": "^3"}, "bundleDependencies": ["a"]},
        \\"w": {"name": "w", "version": "0.1.0"},
        \\"node_modules/w": {"resolved": "w", "link": true},
        \\"node_modules/a": {"version": "1.0.0", "resolved": "https://registry.npmjs.org/a/-/a-1.0.0.tgz", "integrity": "
    ++ a512 ++
        \\", "optional": true, "hasInstallScript": true, "os": ["linux"], "cpu": "x64", "libc": ["glibc"], "bin": {"a": "bin/a.js"}, "dependencies": {"b": "^2"}, "optionalDependencies": {"d": "^4"}, "peerDependencies": {"e": "^5"}},
        \\"node_modules/a/node_modules/b": {"version": "2.0.0", "inBundle": true}
    );
    const want = "fail: [" ++
        "struct(path=\"\", kind=\"root\", name=\"fixture\", version=\"1.0.0\", pin=None, tarball=None, url=None, link=None, optional=False, has_install_script=False, os=[], cpu=[], libc=[], bin={}, dependencies={\"a\": \"^1.0.0\", \"w\": \"*\"}, optional_dependencies={}, peer_dependencies={}, dev_dependencies={\"c\": \"^3\"}, bundle_dependencies=[\"a\"], scripts={\"postinstall\": \"node p.js\"}), " ++
        "struct(path=\"w\", kind=\"member\", name=\"w\", version=\"0.1.0\", pin=None, tarball=None, url=None, link=None, optional=False, has_install_script=False, os=[], cpu=[], libc=[], bin={}, dependencies={}, optional_dependencies={}, peer_dependencies={}, dev_dependencies={}, bundle_dependencies=[], scripts={\"prepare\": \"tsc\"}), " ++
        "struct(path=\"node_modules/w\", kind=\"link\", name=\"w\", version=\"\", pin=None, tarball=None, url=None, link=\"w\", optional=False, has_install_script=False, os=[], cpu=[], libc=[], bin={}, dependencies={}, optional_dependencies={}, peer_dependencies={}, dev_dependencies={}, bundle_dependencies=[], scripts={}), " ++
        "struct(path=\"node_modules/a\", kind=\"registry\", name=\"a\", version=\"1.0.0\", pin=\"" ++ a512 ++ "\", tarball=\"a/-/a-1.0.0.tgz\", url=\"https://registry.npmjs.org/a/-/a-1.0.0.tgz\", link=None, optional=True, has_install_script=True, os=[\"linux\"], cpu=[\"x64\"], libc=[\"glibc\"], bin={\"a\": \"bin/a.js\"}, dependencies={\"b\": \"^2\"}, optional_dependencies={\"d\": \"^4\"}, peer_dependencies={\"e\": \"^5\"}, dev_dependencies={}, bundle_dependencies=[], scripts={}), " ++
        "struct(path=\"node_modules/a/node_modules/b\", kind=\"bundled\", name=\"b\", version=\"2.0.0\", pin=None, tarball=None, url=None, link=None, optional=False, has_install_script=False, os=[], cpu=[], libc=[], bin={}, dependencies={}, optional_dependencies={}, peer_dependencies={}, dev_dependencies={}, bundle_dependencies=[], scripts={})" ++
        "]";
    try refused("fail(repr(npm_lock(\"package-lock.json\")))\n", &.{
        .{ "pkg/package-lock.json", lock },
        .{ "pkg/package.json", "{\"scripts\": {\"test\": \"jest\", \"prepare\": \"\", \"postinstall\": \"node p.js\"}}" },
        .{ "pkg/w/package.json", "{\"scripts\": {\"prepare\": \"tsc\"}}" },
    }, want);
    // A link to the directory of the lockfile itself is `""`, which a link to nothing (`None`) is not; native names it too, and the path
    // may be named.
    const self_link = v3(
        \\"": {"name": "fixture"},
        \\"node_modules/fixture": {"resolved": ".", "link": true}
    );
    try refused("fail(repr([e.link for e in native.npm_lock(path = \"package-lock.json\")]))\n", &.{.{ "pkg/package-lock.json", self_link }}, "fail: [None, \"\"]");
}

test "npm_lock: a registry package's url is its tarball below the registry of RULES.toml's [npm], whatever host its resolved names (defect: the lockfile's resolved URL, or the default registry, downloaded from)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lock = v3(
        \\"": {"name": "fixture", "dependencies": {"@s/p": "^1.0.0"}},
        \\"node_modules/@s/p": {"version": "1.0.0", "resolved": "https://elsewhere.example/@s/p/-/p-1.0.0.tgz", "integrity": "
    ++ a512 ++
        \\"}
    );
    const files = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "fail(repr([(e.tarball, e.url) for e in npm_lock(\"package-lock.json\")]))\n" },
        .{ "pkg/package-lock.json", lock },
    };
    const rules = try std.mem.concat(a, u8, &.{ kit.rules_src, "\n[npm]\nregistry = \"https://mirror.example/npm\"\n" });
    try kit.expectRefused(&files, .{ .rules = rules }, "fail: [(None, None), (\"@s/p/-/p-1.0.0.tgz\", \"https://mirror.example/npm/@s/p/-/p-1.0.0.tgz\")]");
    try kit.expectRefused(&files, .{}, "fail: [(None, None), (\"@s/p/-/p-1.0.0.tgz\", \"https://registry.npmjs.org/@s/p/-/p-1.0.0.tgz\")]");
}

test "npm_lock: the path is the package's, read in a subdirectory too; a lockfile that cannot be read fails the load naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const nested = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"x\", out = \" \".join([e.path for e in npm_lock(\"web/package-lock.json\")]))\n" },
        .{ "pkg/web/package-lock.json", one },
    };
    var repo = try kit.Repo.init(arena.allocator(), &nested, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expectEqualStrings(" node_modules/a", p.node("x").?.get("out").?.string);
    try t.expect(recorded(p.validity, .stat, "pkg/web/npm-shrinkwrap.json", .{ .failed = .not_found }));

    // The package at the root of the repository: its lockfile and the shrinkwrap beside it are at the root.
    const at_root = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "RULES", paths_build },
        .{ "package-lock.json", one },
    };
    var root_repo = try kit.Repo.init(arena.allocator(), &at_root, kit.rules_src);
    var root = try root_repo.eval(t.allocator, "root", "", &failure);
    defer root.deinit();
    try t.expectEqualStrings(" node_modules/a", root.node("x").?.get("out").?.string);
    try t.expect(recorded(root.validity, .read, "package-lock.json", .{ .digest = tree.sha256(one) }));
    try t.expect(recorded(root.validity, .stat, "npm-shrinkwrap.json", .{ .failed = .not_found }));

    try refused(paths_build, &.{}, "npm_lock: cannot read `package-lock.json`: `pkg/package-lock.json` does not exist in the tree");
    try refused("npm_lock(\"../package-lock.json\")\n", &.{}, "npm_lock: cannot read `../package-lock.json`: `pkg/../package-lock.json` has a `..` part; a path of the tree never leaves the directory it names");
    try refused("npm_lock(\"web\")\n", &.{.{ "pkg/web/package.json", "{}" }}, "npm_lock: cannot read `web`: `pkg/web` is a directory, not a file");
}

test "npm_lock: its argument is one string, and it is a build file's only" {
    try refused("npm_lock()\n", &.{}, "npm_lock: missing argument for path");
    try refused("npm_lock(\"a\", \"b\")\n", &.{}, "npm_lock: got 2 arguments, want at most 1");
    try refused("npm_lock(1)\n", &.{}, "Type of parameter `path` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused("load(\"//rules:b.bzl\", \"b\")\n", &.{.{ "rules/b.bzl", "npm_lock(\"package-lock.json\")\nb = 1\n" }}, "`npm_lock()` can only be called from a build file context; current file context is Bzl");
}

/// A tree over a memory tree that fails each call on the path `broken` as the operating system's refusal.
const Broken = struct {
    inner: tree.Tree,
    broken: []const u8,

    fn tree_(b: *Broken) tree.Tree {
        return .{ .ptr = b, .vtable = &.{ .read = read, .list = list, .stat = stat, .digest = digest } };
    }

    fn check(b: *Broken, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!void {
        if (std.mem.eql(u8, path, b.broken)) return tree.fail(a, failure, .unreadable, path, &.{ "cannot stat `", path, "`: AccessDenied" });
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        try b.check(a, path, failure);
        return b.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        try b.check(a, path, failure);
        return b.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        try b.check(a, path, failure);
        return b.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        try b.check(a, path, failure);
        return b.inner.digest(a, path, failure);
    }
};

test "npm_lock: a look for npm-shrinkwrap.json that fails other than by its absence fails the load" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", paths_build },
        .{ "pkg/package-lock.json", one },
    };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var broken: Broken = .{ .inner = repo.mem.tree(), .broken = "pkg/npm-shrinkwrap.json" };
    var failure: rule.package.Failure = .{};
    try t.expectError(error.PackageFailed, rule.evalPackage(a, .{ .gpa = t.allocator, .resolver = repo.resolver, .rules = repo.rules, .repository = broken.tree_(), .package = .{ .cell = "root", .path = "pkg" } }, &failure));
    try t.expectEqualStrings("npm_lock: cannot look for npm-shrinkwrap.json beside `package-lock.json`: cannot stat `pkg/npm-shrinkwrap.json`: AccessDenied", failure.message);
}

/// A lockfile with a workspace member at `w` and its link.
const with_member = v3(
    \\"": {"name": "fixture"},
    \\"w": {"name": "w", "version": "0.1.0"},
    \\"node_modules/w": {"resolved": "w", "link": true}
);

/// A build file that declares `simple` target `x` whose `out` is each entry's path and scripts, of `web/package-lock.json`.
const scripts_build = "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"x\", out = repr([(e.path, e.scripts) for e in npm_lock(\"web/package-lock.json\")]))\n";

test "npm_lock: the package.json beside the lockfile and each member's are read through the recording, so an edit of one marks the package for evaluation again; one that is missing has no scripts and its absence is recorded (defect: an install script added to package.json and never seen)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root_json = "{\"scripts\": {\"install\": \"node i.js\", \"preinstall\": \"node p.js\"}}";
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", scripts_build },
        .{ "pkg/web/package-lock.json", with_member },
        .{ "pkg/web/package.json", root_json },
    };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    // The root's scripts in npm's order, the member's none, the link's none.
    try t.expectEqualStrings("[(\"\", {\"preinstall\": \"node p.js\", \"install\": \"node i.js\"}), (\"w\", {}), (\"node_modules/w\", {})]", p.node("x").?.get("out").?.string);
    try t.expect(recorded(p.validity, .read, "pkg/web/package.json", .{ .digest = tree.sha256(root_json) }));
    try t.expect(recorded(p.validity, .read, "pkg/web/w/package.json", .{ .failed = .not_found }));
    try t.expect(try rule.holds(a, p.validity, repo.mem.tree()));
    // The member's package.json added, and the root's edited: each marks the package for evaluation again.
    try repo.mem.addFile("pkg/web/w/package.json", "{\"scripts\": {\"prepare\": \"tsc\"}}");
    try t.expect(!try rule.holds(a, p.validity, repo.mem.tree()));
    var edited = try kit.Repo.init(a, fs[0..3], kit.rules_src);
    try edited.mem.addFile("pkg/web/package.json", "{}");
    try t.expect(!try rule.holds(a, p.validity, edited.mem.tree()));
    var again = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer again.deinit();
    try t.expectEqualStrings("[(\"\", {\"preinstall\": \"node p.js\", \"install\": \"node i.js\"}), (\"w\", {\"prepare\": \"tsc\"}), (\"node_modules/w\", {})]", again.node("x").?.get("out").?.string);
}

test "npm_lock: a package.json that is not JSON, not an object, or has scripts that are not strings, or that cannot be read, fails the load naming it from the package's directory (defect: an install script hidden by a package.json the engine could not read)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build = "npm_lock(\"web/package-lock.json\")\n";
    const cases = [_][3][]const u8{
        .{ "pkg/web/package.json", "{", "npm_lock: `web/package.json` is not JSON" },
        .{ "pkg/web/package.json", "[]", "npm_lock: `web/package.json` is not a JSON object" },
        .{ "pkg/web/package.json", "{\"scripts\": 1}", "npm_lock: `web/package.json` has a \"scripts\" that is not an object" },
        .{ "pkg/web/w/package.json", "{\"scripts\": {\"prepare\": false}}", "npm_lock: `web/w/package.json` has a script \"prepare\" that is not a string" },
        .{ "pkg/web/package.json/x", "", "npm_lock: cannot read `web/package.json`: `pkg/web/package.json` is a directory, not a file" },
    };
    for (cases) |c| try refused(build, &.{ .{ "pkg/web/package-lock.json", with_member }, .{ c[0], c[1] } }, c[2]);
    // The lockfile in the package's own directory: the path is package.json alone.
    try refused("npm_lock(\"package-lock.json\")\n", &.{ .{ "pkg/package-lock.json", one }, .{ "pkg/package.json", "1" } }, "npm_lock: `package.json` is not a JSON object");
    // A read that fails other than by its absence.
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", paths_build },
        .{ "pkg/package-lock.json", one },
    };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var broken: Broken = .{ .inner = repo.mem.tree(), .broken = "pkg/package.json" };
    var failure: rule.package.Failure = .{};
    try t.expectError(error.PackageFailed, rule.evalPackage(a, .{ .gpa = t.allocator, .resolver = repo.resolver, .rules = repo.rules, .repository = broken.tree_(), .package = .{ .cell = "root", .path = "pkg" } }, &failure));
    try t.expectEqualStrings("npm_lock: cannot read `package.json`: cannot stat `pkg/package.json`: AccessDenied", failure.message);
}

// ---- npm_script ------------------------------------------------------------------------------------------------------------------------

/// A package.json with a `pretest`, a `test` of two commands and a `posttest`.
const scripts_json =
    \\{"name": "fixture", "scripts": {"posttest": "node report.js", "test": "A=1 B='x y' jest --ci && node check.js", "pretest": "tsc"}}
;

test "npm_script: the commands of a script are plain values, its pre script before it and its post script after it" {
    try refused("fail(repr(npm_script(\"package.json\", \"test\")))\n", &.{.{ "pkg/package.json", scripts_json }}, "fail: [" ++
        "struct(script=\"pretest\", env={}, argv=[\"tsc\"]), " ++
        "struct(script=\"test\", env={\"A\": \"1\", \"B\": \"x y\"}, argv=[\"jest\", \"--ci\"]), " ++
        "struct(script=\"test\", env={}, argv=[\"node\", \"check.js\"]), " ++
        "struct(script=\"posttest\", env={}, argv=[\"node\", \"report.js\"])" ++
        "]");
    // Named, through native, and from a package.json in a subdirectory of the package.
    try refused("fail(repr([c.argv for c in native.npm_script(path = \"web/package.json\", script = \"posttest\")]))\n", &.{.{ "pkg/web/package.json", scripts_json }}, "fail: [[\"node\", \"report.js\"]]");
}

test "npm_script: the read of package.json is in the package's recording, so an edit of it marks the package for evaluation again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build = "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"x\", out = \" \".join([c.script for c in npm_script(\"package.json\", \"test\")]))\n";
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", build },
    };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    try repo.mem.addFile("pkg/package.json", scripts_json);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expectEqualStrings("pretest test test posttest", p.node("x").?.get("out").?.string);
    try t.expect(recorded(p.validity, .read, "pkg/package.json", .{ .digest = tree.sha256(scripts_json) }));
    try t.expect(try rule.holds(a, p.validity, repo.mem.tree()));
    var edited = try kit.Repo.init(a, &fs, kit.rules_src);
    try edited.mem.addFile("pkg/package.json", scripts_json ++ "\n");
    try t.expect(!try rule.holds(a, p.validity, edited.mem.tree()));
    // package.json removed does not hold either.
    var removed = try kit.Repo.init(a, &fs, kit.rules_src);
    try t.expect(!try rule.holds(a, p.validity, removed.mem.tree()));
}

test "npm_script: a script that needs a shell fails the load with its message, and so do a missing script and a package.json that is not one" {
    const build = "npm_script(\"package.json\", \"test\")\n";
    try refused(build, &.{.{ "pkg/package.json", "{\"scripts\": {\"pretest\": \"tsc\", \"test\": \"jest | tee log\"}}" }}, "the script \"jest | tee log\" cannot be run without a shell: a pipe at byte 5");
    try refused(build, &.{.{ "pkg/package.json", "{\"scripts\": {\"test\": \"npm run lint\"}}" }}, "the script \"npm run lint\" cannot be run without a shell: `npm run lint` (give the script \"lint\" a target of its own) at byte 0");
    try refused(build, &.{.{ "pkg/package.json", "{\"scripts\": {\"build\": \"tsc\"}}" }}, "package.json has no script \"test\"");
    try refused(build, &.{.{ "pkg/package.json", "[]" }}, "package.json is not a JSON object");
    try refused(build, &.{}, "npm_script: cannot read `package.json`: `pkg/package.json` does not exist in the tree");
}

test "npm_script: its arguments are two strings, and it is a build file's only" {
    try refused("npm_script(\"package.json\")\n", &.{}, "npm_script: missing argument for script");
    try refused("npm_script(1, \"test\")\n", &.{}, "Type of parameter `path` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused("npm_script(\"package.json\", None)\n", &.{}, "Type of parameter `script` doesn't match, expected `str`, actual `NoneType (repr: None)`");
    try refused("load(\"//rules:b.bzl\", \"b\")\n", &.{.{ "rules/b.bzl", "npm_script(\"package.json\", \"test\")\nb = 1\n" }}, "`npm_script()` can only be called from a build file context; current file context is Bzl");
}

// ---- npm_platforms (section 4, Platforms) ----------------------------------------------------------------------------------------

/// A lockfile with a darwin-only optional package `f` and its own dependency `fd`, a package `m` that needs musl and is not optional,
/// and a plain package `p`.
const platformed = v3(
    \\"": {"name": "fixture", "dependencies": {"p": "1"}, "optionalDependencies": {"f": "1"}},
    \\"node_modules/f": {"version": "1.0.0", "integrity": "
++ a512 ++
    \\", "optional": true, "os": ["darwin"], "dependencies": {"fd": "1"}},
    \\"node_modules/fd": {"version": "1.0.0", "integrity": "
++ a512 ++
    \\", "optional": true},
    \\"node_modules/m": {"version": "1.0.0", "integrity": "
++ a512 ++
    \\", "libc": ["musl"]},
    \\"node_modules/p": {"version": "1.0.0", "integrity": "
++ a512 ++
    \\"}
);

test "npm_platforms: each platform's choice is plain values, the paths it installs or the refusals of the entries it excludes that are not optional, and one platform's refusal does not fail the load (defect: a darwin-only required package refusing the linux build)" {
    const musl = "package-lock.json: packages[\\\"node_modules/m\\\"]: needs libc [\\\"musl\\\"] and is not optional";
    try refused("fail(repr(npm_platforms(\"package-lock.json\")))\n", &.{.{ "pkg/package-lock.json", platformed }}, "fail: {" ++
        "\"linux-arm64\": struct(paths=[], refused=[\"" ++ musl ++ "\"]), " ++
        "\"linux-x86_64\": struct(paths=[], refused=[\"" ++ musl ++ "\"]), " ++
        "\"macos-arm64\": struct(paths=[\"\", \"node_modules/f\", \"node_modules/fd\", \"node_modules/m\", \"node_modules/p\"], refused=[])}");
    // Without m, linux installs neither the darwin-only f nor fd, which only f depends on; native names it too, and the path may be named.
    const without_m = try std.mem.replaceOwned(u8, t.allocator, platformed, "\"libc\": [\"musl\"]", "\"libc\": [\"glibc\"]");
    defer t.allocator.free(without_m);
    try refused("fail(repr({k: v.paths for k, v in native.npm_platforms(path = \"package-lock.json\").items()}))\n", &.{.{ "pkg/package-lock.json", without_m }}, "fail: {" ++
        "\"linux-arm64\": [\"\", \"node_modules/m\", \"node_modules/p\"], " ++
        "\"linux-x86_64\": [\"\", \"node_modules/m\", \"node_modules/p\"], " ++
        "\"macos-arm64\": [\"\", \"node_modules/f\", \"node_modules/fd\", \"node_modules/m\", \"node_modules/p\"]}");
}

test "npm_platforms: the lockfile is read as npm_lock reads it: through the package's recording, a refusal of the file failing the load, and a failure named npm_platforms" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build = "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"x\", out = \" \".join(npm_platforms(\"package-lock.json\")[\"linux-x86_64\"].paths))\n";
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", build },
        .{ "pkg/package-lock.json", one },
    };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expectEqualStrings(" node_modules/a", p.node("x").?.get("out").?.string);
    try t.expect(recorded(p.validity, .read, "pkg/package-lock.json", .{ .digest = tree.sha256(one) }));
    try t.expect(recorded(p.validity, .stat, "pkg/npm-shrinkwrap.json", .{ .failed = .not_found }));

    try refused(build, &.{ .{ "pkg/package-lock.json", one }, .{ "pkg/npm-shrinkwrap.json", "{}" } }, "npm-shrinkwrap.json is beside package-lock.json; npm ci reads the shrinkwrap, so name it as the lockfile or delete one");
    try refused(build, &.{}, "npm_platforms: cannot read `package-lock.json`: `pkg/package-lock.json` does not exist in the tree");
    try refused("npm_platforms()\n", &.{}, "npm_platforms: missing argument for path");
    try refused("npm_platforms(1)\n", &.{}, "Type of parameter `path` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused("load(\"//rules:b.bzl\", \"b\")\n", &.{.{ "rules/b.bzl", "npm_platforms(\"package-lock.json\")\nb = 1\n" }}, "`npm_platforms()` can only be called from a build file context; current file context is Bzl");

    var broken_repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var broken: Broken = .{ .inner = broken_repo.mem.tree(), .broken = "pkg/npm-shrinkwrap.json" };
    try t.expectError(error.PackageFailed, rule.evalPackage(a, .{ .gpa = t.allocator, .resolver = broken_repo.resolver, .rules = broken_repo.rules, .repository = broken.tree_(), .package = .{ .cell = "root", .path = "pkg" } }, &failure));
    try t.expectEqualStrings("npm_platforms: cannot look for npm-shrinkwrap.json beside `package-lock.json`: cannot stat `pkg/npm-shrinkwrap.json`: AccessDenied", failure.message);
}

test "npm_lock: an empty path names the package's own directory, which is refused as no file" {
    try refused("npm_lock(\"\")\n", &.{}, "npm_lock: cannot read ``: `pkg` is a directory, not a file");
    try refused("npm_script(\"\", \"test\")\n", &.{}, "npm_script: cannot read ``: `pkg` is a directory, not a file");
}
