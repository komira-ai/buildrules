// SPDX-License-Identifier: Apache-2.0
//! The tests of langs.zig: the rows of the language runners and their flags, word for word, the names a tool may be bound as, every
//! allocation failing, and every_language_has_pass_syntax_error_and_run_error_fixtures, which holds the table to the fixtures of
//! testdata/langs (the writable directory BUILDRULES_TEST_WORK, `data` in the BUCK file): a language with no page that passes, none with
//! a syntax error or none with a run error fails it, and so does a directory there that is no language. langs_os_test.zig runs those
//! fixtures.

const std = @import("std");
const langs = @import("langs.zig");
const run = @import("run.zig");
const t = std.testing;

fn expectArgv(want: []const []const u8, got: ?[]const []const u8) !void {
    try t.expectEqual(want.len, got.?.len);
    for (want, got.?) |w, g| try t.expectEqualStrings(w, g);
}

test "the runner of sh runs `sh -eu FILE` and checks `sh -n FILE`; python runs `python3 -I FILE` and compiles with `python3 -I -c`, through their links" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The table, sorted by name.
    const names = [_][]const u8{ "python", "rust", "sh", "typescript", "zig" };
    try t.expectEqual(names.len, langs.table.len);
    for (names, langs.table, 0..) |n, l, k| {
        try t.expectEqualStrings(n, l.name);
        try t.expectEqual(@as(?usize, k), langs.byName(n));
    }
    const py = try langs.runner(a, langs.table[0], "/w");
    try t.expectEqualStrings("python", py.lang);
    try t.expectEqual(@as(usize, 1), langs.table[0].binds.len);
    try t.expectEqualStrings("--python", langs.table[0].binds[0].flag);
    try expectArgv(&.{ "/w/lang/python3", "-I" }, py.run);
    try expectArgv(&.{ "/w/lang/python3", "-I", "-c", "import sys; compile(open(sys.argv[1], 'rb').read(), sys.argv[1], 'exec')" }, py.check);
    try t.expectEqualStrings("lang/python3", try langs.linkPath(a, langs.table[0].binds[0]));
    try t.expectEqual(run.Wrap.none, py.wrap);
    try t.expectEqual(@as(?[]const u8, null), py.ext);
    try t.expectEqual(@as(?[]const []const u8, null), py.build);
    try t.expectEqual(@as(?[]const u8, null), py.built);
    try t.expectEqual(@as(?[]const []const u8, null), py.no_main);
    const sh = try langs.runner(a, langs.table[2], "/w");
    try t.expectEqualStrings(names[2], sh.lang);
    try t.expectEqualStrings("--sh", langs.table[2].binds[0].flag);
    try expectArgv(&.{ "/w/lang/sh", "-eu" }, sh.run);
    try expectArgv(&.{ "/w/lang/sh", "-n" }, sh.check);
    try t.expectEqualStrings("lang/sh", try langs.linkPath(a, langs.table[2].binds[0]));
}

test "rust is built by `rustc` into docblocks-run.out, which runs, and checked as a library's metadata; a block with no main is wrapped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = langs.table[1];
    try t.expectEqual(@as(usize, 1), l.binds.len);
    try t.expectEqualStrings("--rustc", l.binds[0].flag);
    try t.expectEqualStrings("lang/rustc", try langs.linkPath(a, l.binds[0]));
    const r = try langs.runner(a, l, "/w");
    try t.expectEqualStrings("rust", r.lang);
    try t.expectEqual(run.Wrap.rust, r.wrap);
    try t.expectEqualStrings("rs", r.ext.?);
    try expectArgv(&.{ "fn main(", "pub fn main(" }, r.mains);
    try expectArgv(&.{ "/w/lang/rustc", "--edition", "2024", "--crate-name", "docblocks_block", "-o", "docblocks-run.out" }, r.build);
    try t.expectEqualStrings("docblocks-run.out", r.built.?);
    try t.expectEqualStrings(langs.rust_out, r.built.?);
    try expectArgv(&.{}, r.run);
    try expectArgv(&.{ "/w/lang/rustc", "--edition", "2024", "--crate-name", "docblocks_block", "--crate-type", "lib", "--emit=metadata=docblocks-check.rmeta" }, r.check);
    try t.expectEqual(@as(?[]const []const u8, null), r.no_main);
}

test "typescript is type-checked by `node lang/tsc` and run by `node`; a block is never wrapped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = langs.table[3];
    try t.expectEqual(@as(usize, 2), l.binds.len);
    try t.expectEqualStrings("--node", l.binds[0].flag);
    try t.expectEqualStrings("lang/node", try langs.linkPath(a, l.binds[0]));
    try t.expectEqualStrings("--tsc", l.binds[1].flag);
    try t.expectEqualStrings("lang/tsc", try langs.linkPath(a, l.binds[1]));
    const r = try langs.runner(a, l, "/w");
    try t.expectEqualStrings("typescript", r.lang);
    try t.expectEqual(run.Wrap.lines, r.wrap);
    try t.expectEqualStrings("ts", r.ext.?);
    try t.expectEqual(@as(usize, 0), r.mains.len);
    const tsc = [_][]const u8{ "/w/lang/node", "/w/lang/tsc", "--noEmit", "--strict", "--target", "es2022", "--erasableSyntaxOnly" };
    try expectArgv(&tsc, r.build);
    try expectArgv(&tsc, r.check);
    try expectArgv(&.{ "/w/lang/node", "--disable-warning=ExperimentalWarning" }, r.run);
    try t.expectEqual(@as(?[]const u8, null), r.built);
    try t.expectEqual(@as(?[]const []const u8, null), r.no_main);
}

test "zig runs `zig run FILE`, a block with no `pub fn main(` `zig test FILE`, and checks `zig ast-check FILE`" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = langs.table[4];
    try t.expectEqualStrings("--zig", l.binds[0].flag);
    try t.expectEqualStrings("lang/zig", try langs.linkPath(a, l.binds[0]));
    const r = try langs.runner(a, l, "/w");
    try t.expectEqualStrings("zig", r.lang);
    try t.expectEqual(run.Wrap.lines, r.wrap);
    try t.expectEqualStrings("zig", r.ext.?);
    try expectArgv(&.{"pub fn main("}, r.mains);
    try expectArgv(&.{ "/w/lang/zig", "run" }, r.run);
    try expectArgv(&.{ "/w/lang/zig", "test" }, r.no_main);
    try expectArgv(&.{ "/w/lang/zig", "ast-check" }, r.check);
    try t.expectEqual(@as(?[]const []const u8, null), r.build);
    try t.expectEqual(@as(?[]const u8, null), r.built);
}

test "the flags of the language runners are every bind of the table, in its order, each naming its language" {
    const want = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "python", "--python", "python3" },
        .{ "rust", "--rustc", "rustc" },
        .{ "sh", "--sh", "sh" },
        .{ "typescript", "--node", "node" },
        .{ "typescript", "--tsc", "tsc" },
        .{ "zig", "--zig", "zig" },
    };
    try t.expectEqual(want.len, langs.flags.len);
    for (want, langs.flags) |w, f| {
        try t.expectEqualStrings(w[0], langs.table[f.lang].name);
        try t.expectEqualStrings(w[1], f.bind.flag);
        try t.expectEqualStrings(w[2], f.bind.link);
    }
}

test "a language the table does not have has no index" {
    try t.expectEqual(@as(?usize, null), langs.byName("bash-like"));
    try t.expectEqual(@as(?usize, null), langs.byName("py"));
    try t.expectEqual(@as(?usize, null), langs.byName(""));
}

test "a tool name is 1 to 64 letters, digits, `_`, `-`, `.` and `+`, not starting with `.` or `-`" {
    const long = "a" ** langs.max_tool_name;
    for ([_][]const u8{ "keycheck", "k", "g++", "x86_64-gcc", "a.b_c", "_x", "9", long }) |name| try t.expect(langs.toolNameOk(name));
    for ([_][]const u8{ "", long ++ "a", ".hidden", "..", "-x", "a/b", "a b", "a=b", "caf\xc3\xa9", "a\x00" }) |name| try t.expect(!langs.toolNameOk(name));
}

test "every allocation of a runner's row that fails is OutOfMemory" {
    for (langs.table) |l| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (langs.runner(failing.allocator(), l, "/w")) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

/// The cases every language runner has a fixture of, each a directory `<lang>/<case>/` holding `page.md` and `expect.txt`.
const required = [_][]const u8{ "pass", "syntax_error", "run_error" };

/// What the fixtures under `root` lack for the languages `names`, sorted: `<lang>/<case>/<file>` for each file of a required case that
/// is not there, and `<dir>: no language of the table` for each directory of `root` that is none of `names`.
fn faults(a: std.mem.Allocator, root: std.fs.Dir, names: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (names) |name| {
        for (required) |case| {
            for ([_][]const u8{ "page.md", "expect.txt" }) |file| {
                const path = try std.fs.path.join(a, &.{ name, case, file });
                root.access(path, .{}) catch try out.append(a, path);
            }
        }
    }
    var it = root.iterate();
    while (try it.next()) |entry| {
        if (entry.kind != .directory) continue;
        const known = for (names) |name| {
            if (std.mem.eql(u8, name, entry.name)) break true;
        } else false;
        if (!known) try out.append(a, try std.fmt.allocPrint(a, "{s}: no language of the table", .{entry.name}));
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn f(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.f);
    return out.items;
}

test "every_language_has_pass_syntax_error_and_run_error_fixtures" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    var root = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "langs" }), .{ .iterate = true });
    defer root.close();
    var names: [langs.table.len][]const u8 = undefined;
    for (langs.table, &names) |l, *n| n.* = l.name;
    const got = try faults(a, root, &names);
    for (got) |f| std.debug.print("fixture fault: {s}\n", .{f});
    try t.expectEqual(@as(usize, 0), got.len);
}

test "a language with a fixture missing, and a fixture directory of no language, are each a fault" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for (required) |case| {
        for ([_][]const u8{ "page.md", "expect.txt" }) |file| {
            try tmp.dir.makePath(try std.fs.path.join(a, &.{ "ruby", case }));
            try tmp.dir.writeFile(.{ .sub_path = try std.fs.path.join(a, &.{ "ruby", case, file }), .data = "" });
        }
    }
    // python has a page that passes and one with a syntax error, without its expect.txt, and no run error; cobol is no language.
    try tmp.dir.makePath("python/pass");
    try tmp.dir.writeFile(.{ .sub_path = "python/pass/page.md", .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = "python/pass/expect.txt", .data = "" });
    try tmp.dir.makePath("python/syntax_error");
    try tmp.dir.writeFile(.{ .sub_path = "python/syntax_error/page.md", .data = "" });
    try tmp.dir.makePath("cobol/pass");
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = "" });
    const got = try faults(a, tmp.dir, &.{ "python", "ruby" });
    const want = [_][]const u8{
        "cobol: no language of the table",
        "python/run_error/expect.txt",
        "python/run_error/page.md",
        "python/syntax_error/expect.txt",
    };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
    // The complete fixtures of ruby alone are no fault.
    try tmp.dir.deleteTree("python");
    try tmp.dir.deleteTree("cobol");
    try t.expectEqual(@as(usize, 0), (try faults(a, tmp.dir, &.{"ruby"})).len);
}
