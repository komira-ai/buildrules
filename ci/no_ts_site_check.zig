//! The check that the TypeScript site is gone (`//ci:no_typescript_site_files_remain`). The documentation site is made by the docs tools from
//! README.md and docs/*.md (the docs_site `docs` of the root BUCK, docs/docs.toml); the TypeScript generator that lived in site/ was deleted.
//! This holds the tree to that, from the path of every file of every package (the `scrub_files` of each, as the no-shell lint reads them):
//!
//!   - under site/, the old site's directory, no TypeScript file and none of the files of an npm program (`package.json`, `package-lock.json`,
//!     `tsconfig*.json`, `jest.config.*`, the npm pins `pins.toml` and `pins.lock.bzl`, a `.js` script);
//!   - anywhere else, a TypeScript file only under a directory of `allowed`, each with its reason;
//!   - each directory of `allowed` holds at least one TypeScript file, so an entry that no longer applies is red: delete it.
//!
//! A directory with no BUCK file is a part of the package above it, so a file put under site/ is a file of the root package (`//:scrub_files`).
const std = @import("std");

/// A directory TypeScript may live in, with its reason.
pub const Allowed = struct { dir: []const u8, why: []const u8 };

pub const allowed = [_]Allowed{
    .{ .dir = "tools/docs/browser/", .why = "the browser scripts of every docs site (copy.js, docs-menu.js), compiled by the pinned tsc, tested in jsdom and shipped in each release" },
    .{ .dir = "infra/site/", .why = "the hosting stack of buildrules.dev (CDK), whose held steps a person runs; it makes no page" },
};

/// The directory of the deleted TypeScript site.
pub const old_site = "site/";

pub const Report = struct {
    scanned: usize,
    errors: std.ArrayList([]const u8),
};

const ts_exts = [_][]const u8{ ".ts", ".tsx", ".mts", ".cts" };
const js_exts = [_][]const u8{ ".js", ".mjs", ".cjs" };
const npm_names = [_][]const u8{ "package.json", "package-lock.json", "pins.toml", "pins.lock.bzl" };

fn endsWithAny(name: []const u8, exts: []const []const u8) bool {
    for (exts) |e| if (std.ascii.endsWithIgnoreCase(name, e)) return true;
    return false;
}

fn baseName(path: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
}

/// A TypeScript source, a declaration file (`.d.ts`) among them.
pub fn isTypeScript(path: []const u8) bool {
    return endsWithAny(baseName(path), &ts_exts);
}

/// A file of an npm program: its manifest and lock, a TypeScript or Jest configuration, the npm pins, or a script.
pub fn isNpmFile(path: []const u8) bool {
    const base = baseName(path);
    for (npm_names) |n| if (std.mem.eql(u8, base, n)) return true;
    if (std.mem.startsWith(u8, base, "tsconfig") and std.ascii.endsWithIgnoreCase(base, ".json")) return true;
    if (std.mem.startsWith(u8, base, "jest.config.")) return true;
    return endsWithAny(base, &js_exts);
}

fn allowedDir(path: []const u8) ?usize {
    for (allowed, 0..) |d, i| if (std.mem.startsWith(u8, path, d.dir)) return i;
    return null;
}

/// Reads the paths, from the repository's root, and reports each one that breaks a rule of the file comment, then each entry of `allowed` that
/// holds no TypeScript file. Nothing is red when `errors` is empty.
pub fn run(a: std.mem.Allocator, paths: []const []const u8) !Report {
    var rep = Report{ .scanned = paths.len, .errors = std.ArrayList([]const u8).init(a) };
    var used = [_]bool{false} ** allowed.len;
    for (paths) |p| {
        if (std.mem.startsWith(u8, p, old_site)) {
            if (isTypeScript(p) or isNpmFile(p)) try rep.errors.append(try std.fmt.allocPrint(a, "{s}: a file of the TypeScript site under {s}, which was deleted; the docs site is //:docs (docs/docs.toml), made from README.md and docs/*.md", .{ p, old_site }));
            continue;
        }
        if (!isTypeScript(p)) continue;
        if (allowedDir(p)) |i| {
            used[i] = true;
            continue;
        }
        try rep.errors.append(try std.fmt.allocPrint(a, "{s}: a TypeScript file outside the directories ci/no_ts_site_check.zig allows (tools/docs/browser/, infra/site/)", .{p}));
    }
    for (allowed, used) |d, u| if (!u) try rep.errors.append(try std.fmt.allocPrint(a, "allowed directory {s} holds no TypeScript file: delete its entry in ci/no_ts_site_check.zig", .{d.dir}));
    return rep;
}

/// What one run of the command line comes to: its exit status, the file to write the report to (none for a usage error) and the text it prints.
pub const Outcome = struct { code: u8, out: ?[]const u8, text: []const u8 };

pub const usage = "usage: no_ts_site <out> [--require <path>]... <path>...";

/// The command line of ci/no_ts_site_main.zig, without the program's name: `<out> [--require <path>]... <path>...`. A usage error, a
/// `--require` without its path, or a required path that is not among the paths is status 2 with the reason and no report; otherwise the
/// report, and status 0 when nothing is red or 1 when something is.
pub fn cli(a: std.mem.Allocator, args: []const []const u8) !Outcome {
    if (args.len < 1) return .{ .code = 2, .out = null, .text = "no_ts_site: " ++ usage ++ "\n" };
    var required = std.ArrayList([]const u8).init(a);
    var paths = std.ArrayList([]const u8).init(a);
    var k: usize = 1;
    while (k < args.len) : (k += 1) {
        if (std.mem.eql(u8, args[k], "--require")) {
            if (k + 1 >= args.len) return .{ .code = 2, .out = null, .text = "no_ts_site: --require takes a path\n" };
            try required.append(args[k + 1]);
            k += 1;
            continue;
        }
        try paths.append(args[k]);
    }
    for (required.items) |r| {
        const found = for (paths.items) |p| {
            if (std.mem.eql(u8, p, r)) break true;
        } else false;
        if (!found) return .{ .code = 2, .out = null, .text = try std.fmt.allocPrint(a, "no_ts_site: the required file {s} is not among the inputs: a package is missing its scrub_files\n", .{r}) };
    }
    const rep = try run(a, paths.items);
    var text = std.ArrayList(u8).init(a);
    try text.writer().print("no_ts_site: {d} files scanned, {d} red\n", .{ rep.scanned, rep.errors.items.len });
    for (rep.errors.items) |e| try text.writer().print("RED: {s}\n", .{e});
    return .{ .code = if (rep.errors.items.len == 0) 0 else 1, .out = args[0], .text = text.items };
}

// ---- tests ---------------------------------------------------------------------------------------------------------------------------------

const t = std.testing;

/// The files the allowed directories hold, so that a test about one path is not red for an empty entry.
const base_tree = [_][]const u8{ "tools/docs/browser/src/copy.ts", "infra/site/lib/config.ts", "BUCK", "README.md" };

fn runOn(a: std.mem.Allocator, extra: []const []const u8) !Report {
    var all = std.ArrayList([]const u8).init(a);
    try all.appendSlice(&base_tree);
    try all.appendSlice(extra);
    return run(a, all.items);
}

fn expectOnly(extra: []const []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rep = try runOn(arena.allocator(), extra);
    try t.expectEqual(base_tree.len + extra.len, rep.scanned);
    try t.expectEqual(want.len, rep.errors.items.len);
    for (want, rep.errors.items) |w, got| try t.expectEqualStrings(w, got);
}

fn underSite(comptime p: []const u8) []const u8 {
    return p ++ ": a file of the TypeScript site under site/, which was deleted; the docs site is //:docs (docs/docs.toml), made from README.md and docs/*.md";
}

fn outside(comptime p: []const u8) []const u8 {
    return p ++ ": a TypeScript file outside the directories ci/no_ts_site_check.zig allows (tools/docs/browser/, infra/site/)";
}

test "no_typescript_site_files_remain: the tree without site/ and with TypeScript only in the allowed directories is green" {
    try expectOnly(&.{ "tools/docs/browser/test/copy.test.ts", "infra/site/bin/site.ts", "examples/node/package.json", "beta/node/web/package-lock.json", "tools/install/install.sh" }, &.{});
}

test "a TypeScript file under site/ is red, at any depth and with any TypeScript extension" {
    try expectOnly(&.{"site/tools/build.ts"}, &.{underSite("site/tools/build.ts")});
    try expectOnly(&.{ "site/x.tsx", "site/a/b/c.mts", "site/test/helpers.cts", "site/types.d.ts", "site/UPPER.TS" }, &.{ underSite("site/x.tsx"), underSite("site/a/b/c.mts"), underSite("site/test/helpers.cts"), underSite("site/types.d.ts"), underSite("site/UPPER.TS") });
}

test "the files of an npm program under site/ are red: manifest, lock, tsc and jest configuration, npm pins and scripts" {
    try expectOnly(&.{ "site/package.json", "site/package-lock.json", "site/tsconfig.json", "site/tsconfig.tools.json", "site/jest.config.js", "site/pins.toml", "site/pins.lock.bzl", "site/serve.js", "site/x.mjs", "site/y.cjs" }, &.{
        underSite("site/package.json"),
        underSite("site/package-lock.json"),
        underSite("site/tsconfig.json"),
        underSite("site/tsconfig.tools.json"),
        underSite("site/jest.config.js"),
        underSite("site/pins.toml"),
        underSite("site/pins.lock.bzl"),
        underSite("site/serve.js"),
        underSite("site/x.mjs"),
        underSite("site/y.cjs"),
    });
}

test "GREEN control: under site/, a file that is no TypeScript and no npm file is not judged; a name that only ends alike is not TypeScript" {
    try expectOnly(&.{ "site/static/site.css", "site/static/icon.svg", "site/README.md", "site/x.tsv", "site/x.ts.txt", "site/tsconfig.txt" }, &.{});
}

test "GREEN control: a path that only starts like site/ is not under it" {
    try expectOnly(&.{ "sites/x.ts", "website/x.ts", "infra/site2/x.ts", "docs/site/x.ts" }, &.{ outside("sites/x.ts"), outside("website/x.ts"), outside("infra/site2/x.ts"), outside("docs/site/x.ts") });
    try expectOnly(&.{ "sites/package.json", "website/tsconfig.json" }, &.{});
}

test "a TypeScript file outside the allowed directories is red, wherever it is" {
    try expectOnly(&.{ "tools/docs/docsite/x.ts", "docs/x.ts", "x.ts", "tools/docs/browserx/y.ts" }, &.{ outside("tools/docs/docsite/x.ts"), outside("docs/x.ts"), outside("x.ts"), outside("tools/docs/browserx/y.ts") });
}

test "an allowed directory that holds no TypeScript file is red: its entry no longer applies" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = try run(a, &.{ "BUCK", "tools/docs/browser/README.md", "infra/site/package.json" });
    try t.expectEqual(@as(usize, 2), none.errors.items.len);
    try t.expectEqualStrings("allowed directory tools/docs/browser/ holds no TypeScript file: delete its entry in ci/no_ts_site_check.zig", none.errors.items[0]);
    try t.expectEqualStrings("allowed directory infra/site/ holds no TypeScript file: delete its entry in ci/no_ts_site_check.zig", none.errors.items[1]);
    const one = try run(a, &.{"infra/site/lib/config.ts"});
    try t.expectEqual(@as(usize, 1), one.errors.items.len);
    try t.expectEqualStrings("allowed directory tools/docs/browser/ holds no TypeScript file: delete its entry in ci/no_ts_site_check.zig", one.errors.items[0]);
}

test "an empty tree is red for every entry of allowed, so a check given no package is never green" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rep = try run(arena.allocator(), &.{});
    try t.expectEqual(@as(usize, 0), rep.scanned);
    try t.expectEqual(@as(usize, allowed.len), rep.errors.items.len);
}

test "every entry of allowed ends with a slash, so that a directory never matches another that only starts alike" {
    for (allowed) |d| try t.expect(std.mem.endsWith(u8, d.dir, "/") and d.why.len > 0);
}

test "cli: a required path among the paths passes, with the report and status 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try cli(arena.allocator(), &.{ "report.txt", "--require", "BUCK", "BUCK", "tools/docs/browser/src/copy.ts", "infra/site/lib/config.ts" });
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("report.txt", o.out.?);
    try t.expectEqualStrings("no_ts_site: 3 files scanned, 0 red\n", o.text);
}

test "cli: a required path that is not among the paths is status 2, names it, and writes no report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try cli(arena.allocator(), &.{ "report.txt", "--require", "BUCK", "--require", "tools/docs/browser/src/copy.ts", "BUCK", "infra/site/lib/config.ts" });
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expect(o.out == null);
    try t.expectEqualStrings("no_ts_site: the required file tools/docs/browser/src/copy.ts is not among the inputs: a package is missing its scrub_files\n", o.text);
}

test "cli: a red tree is status 1 with each finding; --require without a path and no arguments are status 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const red = try cli(a, &.{ "out", "tools/docs/browser/src/copy.ts", "infra/site/lib/config.ts", "site/tools/build.ts" });
    try t.expectEqual(@as(u8, 1), red.code);
    try t.expectEqualStrings("no_ts_site: 3 files scanned, 1 red\nRED: " ++ comptime underSite("site/tools/build.ts") ++ "\n", red.text);
    const dangling = try cli(a, &.{ "out", "BUCK", "--require" });
    try t.expectEqual(@as(u8, 2), dangling.code);
    try t.expect(dangling.out == null);
    try t.expectEqualStrings("no_ts_site: --require takes a path\n", dangling.text);
    const none = try cli(a, &.{});
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expectEqualStrings("no_ts_site: usage: no_ts_site <out> [--require <path>]... <path>...\n", none.text);
}
