//! The tests of outputs.zig. `check` reads real directories made in the test's scratch directory (BUILDRULES_TEST_WORK; the case with a
//! link loop in one outside the checkout, tools/testkit/README.md), through the
//! fake kernel in `forward` mode, which passes every call on except the one a test makes fail or answer otherwise.

const std = @import("std");
const linux = std.os.linux;
const spec = @import("spec.zig");
const outputs = @import("outputs.zig");
const sys = @import("os.zig");
const Fake = @import("fake_test.zig").Fake;
const outside_scratch = @import("outside_scratch");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// A new directory `outputs/<name>` of the test's scratch directory. Each test deletes its own when it ends (`deleteTree`, which removes
/// a link, never what it leads to): the scratch lives on in the build's own directory, where the next buck2 command walks it following
/// links. The test of links out of the outputs directory and of a loop makes them outside the checkout instead (`outside_scratch`).
fn scratch(a: Allocator, name: []const u8) ![]const u8 {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const p = try std.fs.path.join(a, &.{ work, "outputs", name });
    try std.fs.cwd().makePath(p);
    return p;
}

fn fifo(dir: []const u8, name: []const u8) !void {
    var buf: [4096]u8 = undefined;
    const p = try std.fmt.bufPrintZ(&buf, "{s}/{s}", .{ dir, name });
    try t.expectEqual(@as(usize, 0), linux.mknodat(linux.AT.FDCWD, p, linux.S.IFIFO | 0o644, 0));
}

/// What `check` gives: the states, or the failure.
const Checked = union(enum) { states: []spec.OutputState, failed: outputs.Failure };

/// `outputs.check` of `outs` in `dir` through `f`; the states, or the failure.
fn check(a: Allocator, f: *Fake, dir: []const u8, outs: []const spec.Output) !Checked {
    const paths = try a.alloc([*:0]const u8, outs.len);
    for (outs, paths) |o, *p| p.* = (try a.dupeZ(u8, o.path)).ptr;
    const states = try a.alloc(spec.OutputState, outs.len);
    if (outputs.check(f.os(), (try a.dupeZ(u8, dir)).ptr, outs, paths, states)) |failure| return .{ .failed = failure };
    return .{ .states = states };
}

fn expectStates(a: Allocator, dir: []const u8, outs: []const spec.Output, want: []const spec.OutputState) !void {
    var f = Fake{ .gpa = t.allocator, .forward = true };
    defer f.deinit();
    const got = try check(a, &f, dir, outs);
    try t.expectEqualSlices(spec.OutputState, want, got.states);
}

test "outputs: a file and a directory are present as declared, with links that stay inside the directory output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "present");
    defer std.fs.cwd().deleteTree(dir) catch {};
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try d.writeFile(.{ .sub_path = "a.o", .data = "o" });
    try d.makePath("lib/x/y");
    try d.writeFile(.{ .sub_path = "lib/x/y/f", .data = "f" });
    try d.symLink("../x/y/f", "lib/x/up", .{});
    try d.makePath("lib/x/w");
    try d.symLink("../../x/./y", "lib/x/w/upup", .{});
    try d.symLink("y/./f", "lib/x/down", .{});
    try d.makePath("lib/empty");
    try expectStates(a, dir, &.{
        .{ .path = "a.o", .kind = .file },
        .{ .path = "lib", .kind = .directory },
        .{ .path = "lib/x/y", .kind = .directory },
    }, &.{ .present, .present, .present });
}

test "outputs: a missing path, and a path through a file, are missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "missing");
    defer std.fs.cwd().deleteTree(dir) catch {};
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try d.writeFile(.{ .sub_path = "f", .data = "" });
    try expectStates(a, dir, &.{
        .{ .path = "none", .kind = .file },
        .{ .path = "f/x", .kind = .file },
        .{ .path = "none/x", .kind = .directory },
    }, &.{ .missing, .missing, .missing });
}

test "outputs: a file declared a directory, a directory declared a file, and a link that stays inside are the wrong kind" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "kind");
    defer std.fs.cwd().deleteTree(dir) catch {};
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try d.writeFile(.{ .sub_path = "f", .data = "" });
    try d.makePath("d");
    try d.symLink("f", "inside", .{});
    try d.symLink("../f", "d/inside", .{});
    try expectStates(a, dir, &.{
        .{ .path = "f", .kind = .directory },
        .{ .path = "d", .kind = .file },
        .{ .path = "inside", .kind = .file },
        .{ .path = "d/inside", .kind = .file },
    }, &.{ .wrong_kind, .wrong_kind, .wrong_kind, .wrong_kind });
}

test "outputs: a link out of the outputs directory escapes, at the output, on the way to it, or anywhere inside a directory output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Outside the checkout (tools/testkit/README.md): `out4/self` is a link loop, and buck2's file watcher fails the next command on one below
    // the root, BUILDRULES_TEST_WORK included.
    var tmp = try outside_scratch.tmpDir();
    defer tmp.cleanup();
    const dir = try std.fs.path.join(a, &.{ outside_scratch.system_tmp, &tmp.sub_path });
    const d = tmp.dir;
    try d.symLink("/etc/passwd", "absolute", .{});
    try d.symLink("../x", "up", .{});
    try d.makePath("sub/deep");
    try d.symLink("../../x", "sub/up2", .{});
    try d.symLink("sub", "via", .{});
    try d.makePath("out/a/b");
    try d.symLink("../../../../x", "out/a/b/far", .{});
    try d.makePath("out2");
    try d.symLink("/", "out2/root", .{});
    // Inside the outputs directory, but out of the directory output.
    try d.makePath("out3");
    try d.symLink("../up", "out3/side", .{});
    // Two links each inside by their depth: `y` is `self/..`, the parent of out4 itself.
    try d.makePath("out4");
    try d.symLink(".", "out4/self", .{});
    try d.symLink("self/..", "out4/y", .{});
    try expectStates(a, dir, &.{
        .{ .path = "absolute", .kind = .file },
        .{ .path = "up", .kind = .file },
        .{ .path = "sub/up2", .kind = .file },
        .{ .path = "via/deep", .kind = .directory },
        .{ .path = "out", .kind = .directory },
        .{ .path = "out2", .kind = .directory },
        .{ .path = "out3", .kind = .directory },
        .{ .path = "out4", .kind = .directory },
    }, &.{ .escapes, .escapes, .escapes, .escapes, .escapes, .escapes, .escapes, .escapes });
}

test "outputs: a fifo at an output or inside a directory output is special" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "special");
    defer std.fs.cwd().deleteTree(dir) catch {};
    try fifo(dir, "p");
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try d.makePath("d/e");
    try fifo(dir, "d/e/p");
    try expectStates(a, dir, &.{
        .{ .path = "p", .kind = .file },
        .{ .path = "d", .kind = .directory },
    }, &.{ .special, .special });
}

test "outputs: a directory output deeper than the walk goes is too deep, and one as deep as it goes is present" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "deep");
    defer std.fs.cwd().deleteTree(dir) catch {};
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    for ([_][]const u8{ "d", "e" }, [_]usize{ outputs.max_depth + 1, outputs.max_depth }) |name, levels| {
        var sub = try d.makeOpenPath(name, .{});
        for (0..levels) |_| {
            const next = try sub.makeOpenPath("n", .{});
            sub.close();
            sub = next;
        }
        sub.close();
    }
    try expectStates(a, dir, &.{ .{ .path = "d", .kind = .directory }, .{ .path = "e", .kind = .directory } }, &.{ .too_deep, .present });
}

test "outputs: a link text that fills the read buffer is not judged on a part, and escapes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "long_link");
    defer std.fs.cwd().deleteTree(dir) catch {};
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try d.symLink("x", "l", .{});
    var f = Fake{ .gpa = t.allocator, .forward = true, .answer_nr = .readlinkat, .answer_rc = 4096 };
    defer f.deinit();
    const got = try check(a, &f, dir, &.{.{ .path = "l", .kind = .file }});
    try t.expectEqualSlices(spec.OutputState, &.{.escapes}, got.states);
}

test "outputs: openat2 refusing a path that left the directory (EXDEV) is an escape, and any other refusal a failure" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "openat2");
    defer std.fs.cwd().deleteTree(dir) catch {};
    var f = Fake{ .gpa = t.allocator, .forward = true, .fail_nr = .openat2, .fail_errno = .XDEV };
    defer f.deinit();
    const got = try check(a, &f, dir, &.{.{ .path = "x", .kind = .file }});
    try t.expectEqualSlices(spec.OutputState, &.{.escapes}, got.states);
    var g = Fake{ .gpa = t.allocator, .forward = true, .fail_nr = .openat2, .fail_errno = .ACCES };
    defer g.deinit();
    const failed = try check(a, &g, dir, &.{.{ .path = "x", .kind = .file }});
    try t.expectEqual(outputs.Failure{ .what = .open, .errno = @intFromEnum(linux.E.ACCES) }, failed.failed);
}

/// The tree of `expectFailure`'s cases, made in `dir`: an output `l`, a link that stays inside the outputs directory, and an output `d`
/// holding a directory `sub` and a link `l` that stays inside `d`. No link in `d` ends the walk, so every entry of `d` is judged whatever
/// order the file system lists them in.
fn failureTree(dir: []const u8) !void {
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try d.makePath("d/sub");
    d.symLink("x", "l", .{}) catch |e| if (e != error.PathAlreadyExists) return e;
    d.symLink("sub", "d/l", .{}) catch |e| if (e != error.PathAlreadyExists) return e;
}

/// What `check` gives over `failureTree` through `f`.
fn checkTree(a: Allocator, f: *Fake, dir: []const u8) !Checked {
    return check(a, f, dir, &.{ .{ .path = "l", .kind = .file }, .{ .path = "d", .kind = .directory } });
}

/// The failure `check` returns over `failureTree` when the first call of `nr` about `path` fails (`Fake.fail_path`: the path argument of an
/// openat, statx or readlinkat, the path a getdents64's descriptor was opened at; null, the outputs directory itself), with `d` listed in
/// the order the file system gives and in the reverse order. Each call is named by what it is about, never by how many calls came before.
fn expectFailure(nr: linux.SYS, path: ?[]const u8, what: outputs.Failure.What) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "failure_tree");
    defer std.fs.cwd().deleteTree(dir) catch {};
    try failureTree(dir);
    for ([_]bool{ false, true }) |reverse| {
        var f = Fake{ .gpa = t.allocator, .forward = true, .fail_nr = nr, .fail_path = path orelse dir, .fail_errno = .IO, .reverse_dirents = reverse };
        defer f.deinit();
        switch (try checkTree(a, &f, dir)) {
            .failed => |got| try t.expectEqual(outputs.Failure{ .what = what, .errno = @intFromEnum(linux.E.IO) }, got),
            .states => |s| {
                std.debug.print("no failure from {s} of {?s}, d listed in reverse: {}; states {any}\n", .{ @tagName(nr), path, reverse, s });
                return error.TestExpectedFailure;
            },
        }
        try t.expectEqual(@as(usize, 1), f.path_calls);
    }
}

test "outputs: each call that fails while the outputs are read is named, whatever order a directory is listed in" {
    try expectFailure(.openat, null, .open_out_dir);
    // The statx and readlinkat of an output open with openat2 have the empty path: the first is the output `l`'s.
    try expectFailure(.statx, "", .stat);
    try expectFailure(.readlinkat, "", .read_link);
    try expectFailure(.openat, ".", .open_dir);
    try expectFailure(.getdents64, ".", .read_dir);
    try expectFailure(.statx, "sub", .stat);
    try expectFailure(.statx, "l", .stat);
    try expectFailure(.openat, "sub", .open_dir);
    try expectFailure(.getdents64, "sub", .read_dir);
    try expectFailure(.readlinkat, "l", .read_link);
}

test "outputs: the tree of the failure cases is judged whole in either listing order, so each case's call is made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "failures_whole");
    defer std.fs.cwd().deleteTree(dir) catch {};
    try failureTree(dir);
    for ([_]bool{ false, true }) |reverse| {
        var f = Fake{ .gpa = t.allocator, .forward = true, .reverse_dirents = reverse };
        defer f.deinit();
        try t.expectEqualSlices(spec.OutputState, &.{ .wrong_kind, .present }, (try checkTree(a, &f, dir)).states);
        // d and sub: each listed until the end (two calls each); every descriptor closed.
        try t.expectEqual(@as(usize, 4), f.count(.getdents64));
        try t.expectEqual(@as(usize, 2), f.count(.readlinkat));
        try t.expectEqual(@as(usize, 0), f.dirs.items.len);
    }
}

test "outputs: leaves judges a link's text against its depth, and refuses a .. after a name" {
    try t.expect(outputs.leaves("/abs", 5));
    try t.expect(outputs.leaves("", 5));
    try t.expect(outputs.leaves("..", 0));
    try t.expect(!outputs.leaves("..", 1));
    try t.expect(!outputs.leaves(".././/../b/c", 2));
    try t.expect(outputs.leaves("../../..", 2));
    try t.expect(!outputs.leaves("a//./b", 0));
    try t.expect(outputs.leaves("a/..", 3));
    try t.expect(outputs.leaves("../a/..", 1));
    try t.expect(outputs.leaves("a/./b/../c", 5));
}
