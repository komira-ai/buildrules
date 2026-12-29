const std = @import("std");
const t = std.testing;
const chk = @import("locks_check.zig");
const Entry = chk.Entry;

fn expectRun(entries: []const Entry, read: usize, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rep = try chk.run(arena.allocator(), entries);
    try t.expectEqual(read, rep.read);
    try t.expectEqualDeep(want, rep.errors);
}

test "a test source is a .zig file whose name ends in _test.zig or holds kit; a kit directory or another file is not one" {
    for ([_][]const u8{ "engine/tree/dir_tree_test.zig", "cli/src/testkit.zig", "kit_test.zig", "graphstore/capi_c_kit.zig", "cli/src/sandbox_bridge_kit_test.zig" }) |p| try t.expect(chk.isTestSource(p));
    for ([_][]const u8{ "cli/src/sandbox_bridge.zig", "tools/testkit/outside_scratch.zig", "tools/testkit/README.md", "engine/tree/dir_tree_test.c", "a/kit_test.zig.txt", "test.zig" }) |p| try t.expect(!chk.isTestSource(p));
}

test "a mode whose owner may not read, or may only read, is locked; read and search, or read and write, is not" {
    for ([_]u64{ 0, 0o000, 0o100, 0o200, 0o300, 0o400, 0o444, 0o4400, 0o477 }) |m| try t.expect(chk.isLocked(m));
    for ([_]u64{ 0o500, 0o555, 0o600, 0o644, 0o700, 0o755, 0o4750, 0o1777 }) |m| try t.expect(!chk.isLocked(m));
}

test "the three tests that locked a directory in std.testing.tmpDir are red, each call with its file and line, and the calls that give a mode back are not" {
    try expectRun(&.{
        .{ .path = "engine/tree/dir_tree_test.zig", .text =
        \\test "dir tree" {
        \\    var tmp = t.tmpDir(.{});
        \\    try locked.chmod(0o000);
        \\    defer locked.chmod(0o755) catch {};
        \\    try unsearchable.chmod(0o400);
        \\    defer unsearchable.chmod(0o755) catch {};
        \\}
        },
        .{ .path = "cli/src/sandbox_bridge_fail_test.zig", .text =
        \\fn lockPath(out: std.fs.Dir, name: []const u8, mode: std.posix.mode_t) !void {
        \\    try std.posix.fchmodat(out.fd, name, mode, 0);
        \\}
        \\fn writeUnreadable(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
        \\    try lockPath(out, "nodir", 0);
        \\    try lockPath(out, "p", 0o640);
        \\}
        },
    }, 2, &.{
        "engine/tree/dir_tree_test.zig:3: chmod gives mode 0o000",
        "engine/tree/dir_tree_test.zig:5: chmod gives mode 0o400",
        "cli/src/sandbox_bridge_fail_test.zig:5: lockPath gives mode 0o000",
    });
}

test "a helper of a test kit is followed into the tests that call it, under the name they import it by, and a helper of a helper too" {
    try expectRun(&.{
        .{ .path = "cli/src/sandbox_bridge_test.zig", .text =
        \\const chmodPath = kit.chmodPath;
        \\test "removal" {
        \\    try chmodPath(c.scratch, 0o500);
        \\    try chmodPath(out_dir, 0o400);
        \\    try outer(0o200);
        \\}
        },
        // The helper of the helper is declared first, so it is found on the round after its helper.
        .{ .path = "cli/src/sandbox_bridge_kit_test.zig", .text =
        \\pub fn outer(m: std.posix.mode_t) !void {
        \\    try chmodPath("x", m);
        \\}
        \\pub fn chmodPath(path: []const u8, mode: std.posix.mode_t) !void {
        \\    try std.posix.fchmodat(std.posix.AT.FDCWD, path, mode, 0);
        \\}
        },
    }, 2, &.{
        "cli/src/sandbox_bridge_test.zig:4: chmodPath gives mode 0o400",
        "cli/src/sandbox_bridge_test.zig:5: outer gives mode 0o200",
    });
}

test "the same tests moved outside the checkout are green: outside_scratch.lock gives the mode, and a helper over it is not one that gives a mode" {
    try expectRun(&.{
        .{ .path = "engine/tree/dir_tree_test.zig", .text =
        \\test "dir tree" {
        \\    var tmp = try outside_scratch.tmpDir();
        \\    try outside_scratch.lock(tmp.dir, "locked", 0o000);
        \\    defer locked.chmod(0o755) catch {};
        \\}
        },
        .{ .path = "cli/src/sandbox_bridge_fail_test.zig", .text =
        \\fn lockPath(out: std.fs.Dir, name: []const u8, mode: std.posix.mode_t) !void {
        \\    try outside_scratch.lock(out, name, mode);
        \\}
        \\fn writeUnreadable(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
        \\    try lockPath(out, "nodir", 0);
        \\}
        },
    }, 2, &.{});
}

test "a file that is not a test source is not read, and code in a comment or a string is not code" {
    try expectRun(&.{
        .{ .path = "cli/src/sandbox_bridge.zig", .text = "fn f() void { try d.chmod(0); }\n" },
        .{ .path = "engine/tree/x_test.zig", .text =
        \\// try d.chmod(0);
        \\/// try d.chmod(0);
        \\const s = "try d.chmod(0)";
        \\const m =
        \\    \\try d.chmod(0);
        \\;
        },
    }, 1, &.{});
}

test "each call of the standard library that gives a mode is read at its mode argument, a call over several lines at the line of its name" {
    try expectRun(&.{
        .{ .path = "a_test.zig", .text =
        \\chmod(0);
        \\test "calls" {
        \\    try f.chmod(0o444);
        \\    try std.posix.fchmod(fd, 0o100);
        \\    try std.os.linux.chmod("p", 0o000);
        \\    try std.posix.mkdir("p", 0o300);
        \\    try std.posix.mkdirat(fd, .{ a, b }, 0o000);
        \\    try std.posix.fchmodat(
        \\        dir.fd,
        \\        "x",
        \\        0,
        \\        0,
        \\    );
        \\}
        },
    }, 1, &.{
        "a_test.zig:1: chmod gives mode 0o000",
        "a_test.zig:3: chmod gives mode 0o444",
        "a_test.zig:4: fchmod gives mode 0o100",
        "a_test.zig:5: chmod gives mode 0o000",
        "a_test.zig:6: mkdir gives mode 0o300",
        "a_test.zig:7: mkdirat gives mode 0o000",
        "a_test.zig:8: fchmodat gives mode 0o000",
    });
}

test "a mode that is not one number at the call, a call with no mode argument, and a helper called with another count of arguments are not read" {
    try expectRun(&.{
        .{ .path = "a_test.zig", .text =
        \\fn lockPath(out: std.fs.Dir, name: []const u8, mode: std.posix.mode_t) !void {
        \\    try std.posix.fchmodat(out.fd, name, mode, 0);
        \\}
        \\test "not read" {
        \\    try d.chmod(mode);
        \\    try d.chmod(st.mode | 0o200);
        \\    try d.chmod(@as(u32, 0));
        \\    try d.chmod(0.5);
        \\    try d.chmod(0x1_0000_0000_0000_0000);
        \\    try d.chmod();
        \\    try std.posix.fchmodat(fd, "x");
        \\    try lockPath(out, 0);
        \\    try d.chmod(0o755);
        \\    try other(0);
        \\    try d.chmod(st.mode
        },
    }, 1, &.{});
}

test "a helper declared in a container and called as a method is read at its mode, its first parameter being the value before the dot; with another count of arguments, or declared at the top of a file, it is not" {
    try expectRun(&.{
        .{ .path = "a_test.zig", .text =
        \\const Case = struct {
        \\    fn lockIn(c: *Case, p: []const u8, m: u32) !void {
        \\        try fchmodat(c.fd, p, m, 0);
        \\    }
        \\    fn first(m: u32, p: []const u8) !void {
        \\        try fchmodat(0, p, m, 0);
        \\    }
        \\};
        \\pub fn write(d: Dir, p: []const u8, b: []const u8, m: u32) !void {
        \\    try fchmodat(d.fd, p, m, 0);
        \\}
        \\test "methods" {
        \\    try c.lockIn("x", 0);
        \\    try lockIn(c, "x", 0o400);
        \\    try c.lockIn("x", 0o700);
        \\    try c.lockIn(0);
        \\    try lockIn("x", 0);
        \\    try c.first("x");
        \\    try write(d, "p", "", 0o400);
        \\    _ = linux.write(fd, "deny", 4);
        \\}
        },
        // A call that is the first token is no method.
        .{ .path = "b_test.zig", .text = "lockIn(\"x\", 0);\nconst C = struct {\n    fn lockIn(c: *Case, p: []const u8, m: u32) !void {\n        try fchmodat(c.fd, p, m, 0);\n    }\n};\n" },
    }, 2, &.{
        "a_test.zig:13: lockIn gives mode 0o000",
        "a_test.zig:14: lockIn gives mode 0o400",
        "a_test.zig:19: write gives mode 0o400",
    });
}

test "a function is a helper only when a parameter of its own is the mode it gives, in a body it has" {
    try expectRun(&.{
        .{ .path = "a_test.zig", .text =
        \\const C = struct { make: ?*const fn (c: *Case) anyerror!void = null };
        \\fn noParens;
        \\extern fn declared(m: u32) void;
        \\fn chmod(x: u32) void {
        \\    fchmod(0, x);
        \\}
        \\fn worked(m: u32) !void {
        \\    try fchmod(0, m | 1);
        \\}
        \\fn notMine(m: u32) !void {
        \\    try fchmod(0, other);
        \\}
        \\fn varargs(x: u32, ...) callconv(.c) void {
        \\    fchmod(0, y);
        \\}
        \\fn typed(comptime T: type, m: T) !void {
        \\    try fchmod(0, m);
        \\    try fchmod(1, m);
        \\}
        \\test "calls" {
        \\    noParens(0);
        \\    declared(0);
        \\    worked(0);
        \\    notMine(0);
        \\    varargs(0, 0);
        \\    try typed(u32, 0);
        \\    try chmod(0);
        \\    lone
        \\}
        \\fn atTheEnd(m: u32) void
        },
    }, 1, &.{
        "a_test.zig:26: typed gives mode 0o000",
        "a_test.zig:27: chmod gives mode 0o000",
    });
}

test "a helper whose return type holds braces is read in its body, not in the braces of the type" {
    try expectRun(&.{
        .{ .path = "a_test.zig", .text =
        \\fn errSet(d: Dir, p: []const u8, m: u32) error{AccessDenied}!void {
        \\    try fchmodat(d.fd, p, m, 0);
        \\}
        \\fn tagged(m: u32) union(enum) { a: u8 } {
        \\    fchmod(0, m);
        \\}
        \\fn plain(m: u32) error.Bad {
        \\    fchmod(0, m);
        \\}
        \\test "types" {
        \\    try errSet(d, "x", 0);
        \\    _ = tagged(0o400);
        \\    _ = plain(0);
        \\}
        \\fn open(m: u32) struct { a: u8
        },
    }, 1, &.{
        "a_test.zig:11: errSet gives mode 0o000",
        "a_test.zig:12: tagged gives mode 0o400",
        "a_test.zig:13: plain gives mode 0o000",
    });
}

fn fakeRead(a: std.mem.Allocator, file: []const u8) anyerror![]const u8 {
    if (std.mem.eql(u8, file, "missing")) return error.FileNotFound;
    if (std.mem.eql(u8, file, "red")) return "try d.chmod(0);\n";
    if (std.mem.eql(u8, file, "kit")) return "fn lockPath(d: Dir, p: []const u8, m: u32) !void {\n    try fchmodat(d.fd, p, m, 0);\n}\ntest \"t\" {\n    try lockPath(d, \"x\", 0);\n}\n";
    return a.dupe(u8, "try d.chmod(0o755);\n");
}

fn expectCli(args: []const []const u8, code: u8, out: ?[]const u8, text: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try chk.cli(arena.allocator(), args, fakeRead);
    try t.expectEqual(code, o.code);
    try t.expectEqualDeep(out, o.out);
    try t.expectEqualStrings(text, o.text);
}

test "the command line: a green tree writes its report, a red one names each call and the fix" {
    try expectCli(&.{ "r.txt", "--require", "a_test.zig", "a_test.zig", "green", "README.md", "red" }, 0, "r.txt", "locks: 1 test sources read, 0 red\n");
    try expectCli(&.{ "r.txt", "a_test.zig", "red" }, 1, "r.txt", "locks: 1 test sources read, 1 red\nRED: a_test.zig:1: chmod gives mode 0o000, which takes the owner's read or search away: make the path outside the checkout and give the mode with outside_scratch.lock (tools/testkit/README.md)\n");
}

test "the command line: no test source read is red, so a rule whose packages came up empty cannot pass" {
    try expectCli(&.{"r.txt"}, 1, "r.txt", "locks: 0 test sources read, 0 red\nRED: no test source was read\n");
    try expectCli(&.{ "r.txt", "README.md", "red" }, 1, "r.txt", "locks: 0 test sources read, 0 red\nRED: no test source was read\n");
}

test "the command line: no <out>, an odd argument, an unreadable file or a required path that is absent is refused" {
    try expectCli(&.{}, 2, null, "locks: " ++ chk.usage ++ "\n");
    try expectCli(&.{ "r.txt", "a_test.zig" }, 2, null, "locks: the arguments after <out> are pairs: " ++ chk.usage ++ "\n");
    try expectCli(&.{ "r.txt", "--require" }, 2, null, "locks: the arguments after <out> are pairs: " ++ chk.usage ++ "\n");
    try expectCli(&.{ "r.txt", "a_test.zig", "missing" }, 2, null, "locks: cannot read a_test.zig (missing): FileNotFound\n");
    try expectCli(&.{ "r.txt", "--require", "b_test.zig", "a_test.zig", "green" }, 2, null, "locks: the required file b_test.zig is not among the inputs: a package is missing its scrub_files\n");
}

/// Runs the command line once for each of its allocations, that one failing (over an arena, so every allocation of the check is one the
/// sweep reaches): each fails it with OutOfMemory, and the run with none failing succeeds.
fn sweepOom(args: []const []const u8) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        if (chk.cli(failing.allocator(), args, fakeRead)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "an allocation that fails, whichever it is, fails the check with OutOfMemory: of a red tree, a helper followed, no test source, an unreadable file and a required path that is absent" {
    try sweepOom(&.{ "r.txt", "--require", "a_test.zig", "a_test.zig", "red", "b_test.zig", "kit" });
    try sweepOom(&.{"r.txt"});
    try sweepOom(&.{ "r.txt", "a_test.zig", "missing" });
    try sweepOom(&.{ "r.txt", "--require", "b_test.zig", "a_test.zig", "red" });
}
