// SPDX-License-Identifier: Apache-2.0
//! validate.zig: a fixture for each code and the check that every code has one, the bundles that must pass, each limit at its value and
//! one past it, inputs that cannot be read, a tarball that is not one, and every allocation failing on every fixture.
//!
//! The fixtures are in testdata/validate (tools/docs/skillbundle/BUCK copies the directory to `validate/` of BUILDRULES_TEST_WORK, the
//! directory the build rule hands a test; skillbundle itself reads no environment variable). `refused/<code>/<case>/` holds one bundle
//! directory with one defect and `expect.json`, the report it gives, written by hand. The test writes the bundle's two tarballs with the
//! kit (kit_test.zig), as the assembler is to write them, from the bundle directory, or from these when the case has them:
//!
//!     tar/<name>/     the tree the tarball is written from, in place of the bundle directory
//!     again/<name>/   the tree the second build's tarball is written from, in place of the first's
//!     mtime           the time of every entry of both tarballs, in place of 0
//!
//! `accepted/<name>/` is a bundle that gives no refusal.

const std = @import("std");
const validate = @import("validate.zig");
const Code = @import("code.zig").Code;
const report = @import("docblocks_lib").report;
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn work(a: Allocator, parts: []const []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, try std.mem.concat(a, []const u8, &.{ &.{w}, parts }));
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The names of the entries of the directory at `path`, sorted.
fn namesIn(a: Allocator, path: []const u8) ![]const []const u8 {
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    defer dir.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |e| try names.append(a, try a.dupe(u8, e.name));
    std.mem.sort([]const u8, names.items, {}, lessThan);
    return names.items;
}

fn exists(path: []const u8) bool {
    std.fs.cwd().access(path, .{}) catch return false;
    return true;
}

/// The input of the case at `case` (a path), its tarballs written under `out` (a path).
fn caseInput(a: Allocator, case: []const u8, out: []const u8) !validate.Input {
    var name: ?[]const u8 = null;
    for (try namesIn(a, case)) |n| {
        const skip = [_][]const u8{ "again", "expect.json", "mtime", "tar" };
        for (skip) |s| {
            if (std.mem.eql(u8, n, s)) break;
        } else {
            if (name != null) return error.TwoBundlesInOneCase;
            name = n;
        }
    }
    const n = name orelse return error.NoBundleInCase;
    const tar_dir = try std.fs.path.join(a, &.{ case, "tar" });
    const again_dir = try std.fs.path.join(a, &.{ case, "again" });
    const first = try std.fs.path.join(a, &.{ if (exists(tar_dir)) tar_dir else case, n });
    const second = if (exists(again_dir)) try std.fs.path.join(a, &.{ again_dir, n }) else first;
    const mtime_text = std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ case, "mtime" }), 64) catch |e| switch (e) {
        error.FileNotFound => "0",
        else => return e,
    };
    const mtime = try std.fmt.parseInt(u64, std.mem.trim(u8, mtime_text, "\n"), 10);
    try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ out, "again" }));
    const file = try std.mem.concat(a, u8, &.{ n, ".tar.gz" });
    const tarball = try std.fs.path.join(a, &.{ out, file });
    const again = try std.fs.path.join(a, &.{ out, "again", file });
    try std.fs.cwd().writeFile(.{ .sub_path = tarball, .data = try kit.tarballOf(a, first, mtime) });
    try std.fs.cwd().writeFile(.{ .sub_path = again, .data = try kit.tarballOf(a, second, mtime) });
    return .{ .dir = try std.fs.path.join(a, &.{ case, n }), .tarball = tarball, .again = again };
}

fn checked(r: validate.Result) ![]report.Refusal {
    return switch (r) {
        .checked => |c| c,
        .unreadable => |why| {
            std.debug.print("unreadable: {s}\n", .{why});
            return error.Unreadable;
        },
    };
}

/// The input of `validate/<kind>/<sub...>`, its tarballs under `out/<kind>/<sub...>`.
fn fixture(a: Allocator, parts: []const []const u8) !validate.Input {
    const case = try work(a, try std.mem.concat(a, []const u8, &.{ &.{"validate"}, parts }));
    const out = try work(a, try std.mem.concat(a, []const u8, &.{ &.{"out"}, parts }));
    return caseInput(a, case, out);
}

/// What is wrong with the fixture directories in `dir`: a line for each code with no directory or an empty one, in the order of `Code`,
/// then one for each directory that is no code, in byte order. Empty when each code has a case and each directory is a code.
fn fixtureGaps(a: Allocator, dir: std.fs.Dir) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (std.enums.values(Code)) |code| {
        var sub = dir.openDir(@tagName(code), .{ .iterate = true }) catch |e| switch (e) {
            error.FileNotFound => {
                try out.print(a, "{s}: no fixture directory\n", .{@tagName(code)});
                continue;
            },
            else => return e,
        };
        defer sub.close();
        var it = sub.iterate();
        if (try it.next() == null) try out.print(a, "{s}: no case in its fixture directory\n", .{@tagName(code)});
    }
    var stray: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |entry| {
        if (std.meta.stringToEnum(Code, entry.name) == null) try stray.append(a, try a.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, stray.items, {}, lessThan);
    for (stray.items) |name| try out.print(a, "{s}: a fixture directory of no code\n", .{name});
    return out.items;
}

test "validate_every_code_has_a_fixture" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dir = try std.fs.cwd().openDir(try work(a, &.{ "validate", "refused" }), .{ .iterate = true });
    defer dir.close();
    try t.expectEqualStrings("", try fixtureGaps(a, dir));
}

test "validate_every_code_has_a_fixture names a code whose directory is gone or empty and a directory of no code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for (std.enums.values(Code)) |code| {
        if (code == .@"link-dead") continue;
        try tmp.dir.makePath(try std.fmt.allocPrint(a, "{s}/case", .{@tagName(code)}));
    }
    try tmp.dir.deleteDir("body-long/case");
    try tmp.dir.makeDir("link-gone");
    try t.expectEqualStrings("body-long: no case in its fixture directory\nlink-dead: no fixture directory\nlink-gone: a fixture directory of no code\n", try fixtureGaps(a, tmp.dir));
}

test "validate_fixtures_refuse_as_expect_json: each case gives its expect.json, and only its own code" {
    var whole = std.heap.ArenaAllocator.init(t.allocator);
    defer whole.deinit();
    for (std.enums.values(Code)) |code| {
        for (try namesIn(whole.allocator(), try work(whole.allocator(), &.{ "validate", "refused", @tagName(code) }))) |case| {
            errdefer std.debug.print("fixture: {s}/{s}\n", .{ @tagName(code), case });
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const input = try fixture(a, &.{ "refused", @tagName(code), case });
            const refusals = try checked(try validate.run(a, std.fs.cwd(), input));
            const got = try report.render(a, refusals);
            errdefer std.debug.print("got: {s}", .{got});
            try t.expect(refusals.len > 0);
            for (refusals) |r| try t.expectEqualStrings(@tagName(code), r.code);
            const want = try std.fs.cwd().readFileAlloc(a, try work(a, &.{ "validate", "refused", @tagName(code), case, "expect.json" }), 1 << 20);
            try t.expectEqualStrings(want, got);
        }
    }
}

/// The input of `accepted/<name>`: its tarball written from it, under `out/accepted`, and given as both builds.
fn acceptedInput(a: Allocator, name: []const u8) !validate.Input {
    const dir = try work(a, &.{ "validate", "accepted", name });
    const out = try work(a, &.{ "out", "accepted" });
    try std.fs.cwd().makePath(out);
    const tarball = try std.fs.path.join(a, &.{ out, try std.mem.concat(a, u8, &.{ name, ".tar.gz" }) });
    try std.fs.cwd().writeFile(.{ .sub_path = tarball, .data = try kit.tarballOf(a, dir, 0) });
    return .{ .dir = dir, .tarball = tarball, .again = tarball };
}

test "accepted_bundles_give_no_refusal: the design's tierstore bundle, and a minimal one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try namesIn(a, try work(a, &.{ "validate", "accepted" }));
    try t.expectEqual(@as(usize, 2), names.len);
    for (names) |name| {
        errdefer std.debug.print("bundle: {s}\n", .{name});
        const refusals = try checked(try validate.run(a, std.fs.cwd(), try acceptedInput(a, name)));
        const got = try report.render(a, refusals);
        errdefer std.debug.print("got: {s}", .{got});
        try t.expectEqual(@as(usize, 0), refusals.len);
    }
}

/// A bundle `name` in `dir`: SKILL.md of `front` and `body`, and the files `extra` (path, bytes), and its tarball `name.tar.gz` beside it.
fn makeBundle(a: Allocator, dir: std.fs.Dir, name: []const u8, front: []const u8, body: []const u8, extra: []const [2][]const u8) !validate.Input {
    try dir.makePath(name);
    var b = try dir.openDir(name, .{ .iterate = true });
    defer b.close();
    try b.writeFile(.{ .sub_path = "SKILL.md", .data = try std.mem.concat(a, u8, &.{ "---\n", front, "---\n", body }) });
    for (extra) |x| {
        if (std.fs.path.dirname(x[0])) |d| try b.makePath(d);
        try b.writeFile(.{ .sub_path = x[0], .data = x[1] });
    }
    const tarball = try std.mem.concat(a, u8, &.{ name, ".tar.gz" });
    try dir.writeFile(.{ .sub_path = tarball, .data = try kit.gzipStored(a, try kit.tarOf(a, b, name, 0)) });
    return .{ .dir = name, .tarball = tarball, .again = tarball };
}

/// The report of `input` in `dir`, as `line code message` lines.
fn lines(a: Allocator, dir: std.fs.Dir, input: validate.Input) ![]const u8 {
    const refusals = try checked(try validate.run(a, dir, input));
    std.mem.sort(report.Refusal, refusals, {}, report.before);
    var out: std.ArrayList(u8) = .empty;
    for (refusals) |r| try out.print(a, "{d} {s} {s}\n", .{ r.line, r.code, r.message });
    return out.items;
}

test "limits_hold_at_the_value_and_refuse_one_past: name 64, description 1024 (characters, not bytes), compatibility 500, body 400 lines" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const n64 = "a" ** 63 ++ "b";
    const desc = "\u{e9}" ** 1024;
    const compat = "c" ** 500;
    const body = "# x\n" ++ "line\n" ** 399;
    const refs = [_][2][]const u8{ .{ "references/api/index.md", "# API\n" }, .{ "references/a.md", "# A\n" } };
    const links = "[api](references/api/index.md) [a](references/a.md#top)\n";
    const at = try makeBundle(a, tmp.dir, n64, "name: " ++ n64 ++ "\ndescription: " ++ desc ++ "\ncompatibility: " ++ compat ++ "\n", links ++ body[0 .. body.len - 5], &refs);
    try t.expectEqualStrings("", try lines(a, tmp.dir, at));

    const over = try makeBundle(a, tmp.dir, "over", "name: over\ndescription: " ++ desc ++ "\u{e9}\ncompatibility: " ++ compat ++ "c\n", body ++ "one more\n", &.{});
    try t.expectEqualStrings("3 description-bad description has 1025 characters; at most 1024\n" ++
        "4 compatibility-bad compatibility has 501 characters; it is 1 to 500\n" ++
        "406 body-long the body has 401 lines; at most 400\n", try lines(a, tmp.dir, over));

    const unended = try makeBundle(a, tmp.dir, "unended", "name: unended\ndescription: d\n", "line\n" ** 400 ++ "no newline", &.{});
    try t.expectEqualStrings("405 body-long the body has 401 lines; at most 400\n", try lines(a, tmp.dir, unended));
}

test "skill_md_checks_together: a bad name with its directory, a link of each kind, and the description in the body" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const body = "# x\n\n[a](references/a.md) [b](examples/none.toml) [c](scripts/x.sh) [d](https://example.org)\n\nIt says: Use   when\nasked.\n";
    const input = try makeBundle(a, tmp.dir, "x", "name: Pdf\ndescription: Use when asked.\n", body, &.{ .{ "references/a.md", "# A\n" }, .{ "examples/a.toml", "# Use when asked.\n" } });
    try t.expectEqualStrings("2 name-bad name `Pdf`: it holds `P`; a name is a-z, 0-9 and -\n" ++
        "7 link-dead `examples/none.toml`: the bundle has no file examples/none.toml\n" ++
        "7 link-outside `scripts/x.sh`: not under references/ or examples/; a link points at references/<file>, examples/<file> or references/<directory>/index.md\n" ++
        "9 use-when-copy this page holds the description whole; the front matter is its one home\n", try lines(a, tmp.dir, input));
}

test "tarball_that_is_not_one: not gzip, and gzip of what is not a tar, refused as tarball-tree" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const input = try makeBundle(a, tmp.dir, "x", "name: x\ndescription: d\n", "# x\n", &.{});
    try tmp.dir.writeFile(.{ .sub_path = "x.tar.gz", .data = "not a tarball at all" });
    try t.expectEqualStrings("1 tarball-tree not a gzip stream\n", try lines(a, tmp.dir, input));
    try tmp.dir.writeFile(.{ .sub_path = "x.tar.gz", .data = try kit.gzipStored(a, "x" ** 600) });
    try t.expectEqualStrings("1 tarball-tree the header at byte 0 has a wrong checksum\n", try lines(a, tmp.dir, input));
    try tmp.dir.writeFile(.{ .sub_path = "again.tar.gz", .data = "other" });
    const twice: validate.Input = .{ .dir = "x", .tarball = "x.tar.gz", .again = "again.tar.gz" };
    try t.expectEqualStrings("1 tarball-nondeterministic a second build gave other bytes, from byte 0 on\n" ++
        "1 tarball-tree the header at byte 0 has a wrong checksum\n", try lines(a, tmp.dir, twice));
}

fn unreadable(a: Allocator, dir: std.fs.Dir, input: validate.Input) ![]const u8 {
    return switch (try validate.run(a, dir, input)) {
        .checked => error.Readable,
        .unreadable => |why| why,
    };
}

test "inputs_that_cannot_be_read: no directory, no tarball, no second tarball, a symbolic link in the bundle" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const input = try makeBundle(a, tmp.dir, "x", "name: x\ndescription: d\n", "# x\n", &.{});
    try t.expectEqualStrings("cannot open nowhere/x: FileNotFound", try unreadable(a, tmp.dir, .{ .dir = "nowhere/x", .tarball = input.tarball, .again = input.again }));
    try t.expectEqualStrings("cannot read none.tar.gz: FileNotFound", try unreadable(a, tmp.dir, .{ .dir = "x", .tarball = "none.tar.gz", .again = input.again }));
    try t.expectEqualStrings("cannot read again.tar.gz: FileNotFound", try unreadable(a, tmp.dir, .{ .dir = "x", .tarball = input.tarball, .again = "again.tar.gz" }));
    try tmp.dir.symLink("SKILL.md", "x/link.md", .{});
    try t.expectEqualStrings("x/link.md is a sym_link; a bundle holds files and directories", try unreadable(a, tmp.dir, input));
}

test "name_problem_line_count_and_find_copy" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(?[]const u8, null), try validate.nameProblem(a, "pdf-2x"));
    try t.expectEqualStrings("it is empty", (try validate.nameProblem(a, "")).?);
    try t.expectEqualStrings("it holds `_`; a name is a-z, 0-9 and -", (try validate.nameProblem(a, "a_b")).?);
    try t.expectEqualStrings("it starts or ends with -", (try validate.nameProblem(a, "pdf-")).?);
    try t.expectEqualStrings("it holds `\u{e9}`; a name is a-z, 0-9 and -", (try validate.nameProblem(a, "caf\u{e9}s")).?);
    try t.expectEqualStrings("it holds `\u{1f600}`; a name is a-z, 0-9 and -", (try validate.nameProblem(a, "x\u{1f600}")).?);
    try t.expectEqual(@as(usize, 0), validate.lineCount(""));
    try t.expectEqual(@as(usize, 1), validate.lineCount("a"));
    try t.expectEqual(@as(usize, 1), validate.lineCount("a\n"));
    try t.expectEqual(@as(usize, 2), validate.lineCount("a\n\n"));
    try t.expectEqual(@as(?usize, 4), try validate.findCopy(a, "say Use\t when \r\n asked. x", "  Use when asked. "));
    try t.expectEqual(@as(?usize, null), try validate.findCopy(a, "Use when", "Use when asked."));
    try t.expectEqual(@as(?usize, null), try validate.findCopy(a, "anything", " \n "));
}

/// Runs `input` (paths under `cwd`) to its end: what `everyAllocationFails` calls.
fn runAll(a: Allocator, cwd: std.fs.Dir, inputs: []const validate.Input) !void {
    for (inputs) |input| _ = try validate.run(a, cwd, input);
}

test "every allocation failing in turn, on every fixture and every input that cannot be read, returns OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var inputs: std.ArrayList(validate.Input) = .empty;
    for (std.enums.values(Code)) |code| {
        for (try namesIn(a, try work(a, &.{ "validate", "refused", @tagName(code) }))) |case| {
            try inputs.append(a, try fixture(a, &.{ "refused", @tagName(code), case }));
        }
    }
    for (try namesIn(a, try work(a, &.{ "validate", "accepted" }))) |name| try inputs.append(a, try acceptedInput(a, name));
    const good = inputs.items[0];
    try inputs.append(a, .{ .dir = "nowhere/x", .tarball = good.tarball, .again = good.again });
    try inputs.append(a, .{ .dir = good.dir, .tarball = "none.tar.gz", .again = good.again });
    try inputs.append(a, .{ .dir = good.dir, .tarball = good.tarball, .again = "none.tar.gz" });
    // One input at a time: a sweep over all of them at once would run every input once for each allocation of all of them.
    for (inputs.items) |input| try kit.everyAllocationFails(runAll, .{ std.fs.cwd(), @as([]const validate.Input, &.{input}) });

    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const bad_gz = try makeBundle(a, tmp.dir, "x", "name: x\ndescription: d\n", "# x\n", &.{});
    try tmp.dir.writeFile(.{ .sub_path = "x.tar.gz", .data = try kit.gzipStored(a, "x" ** 600) });
    const linked = try makeBundle(a, tmp.dir, "y", "name: y\ndescription: d\n", "# y\n", &.{});
    try tmp.dir.symLink("SKILL.md", "y/link.md", .{});
    try kit.everyAllocationFails(runAll, .{ tmp.dir, @as([]const validate.Input, &.{bad_gz}) });
    try kit.everyAllocationFails(runAll, .{ tmp.dir, @as([]const validate.Input, &.{linked}) });
}
