//! The test of the fake kernel's `forward` mode (fake_test.zig), which passes each call to the Linux kernel: it lists a real directory
//! in the test's scratch directory (BUILDRULES_TEST_WORK). It is a test on the kernel itself, so it runs on Linux only (sandbox_test.zig);
//! the fake's tests in `simulate` mode, in fake_test.zig, run on every system.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("os.zig");
const Fake = @import("fake_test.zig").Fake;
const Allocator = std.mem.Allocator;

/// The names of the entries of the directory open at `fd`, listed through `f`, `.` and `..` left out, in the order given.
fn listed(a: Allocator, f: *Fake, fd: i32) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var buf: [2048]u8 align(8) = undefined;
    while (true) {
        const got = sys.getdents64(f.os(), fd, &buf);
        try std.testing.expect(!sys.failed(got));
        if (got == 0) return names.items;
        var off: usize = 0;
        while (off < got) : (off += std.mem.readInt(u16, buf[off + 16 ..][0..2], .little)) {
            const n = std.mem.span(@as([*:0]const u8, @ptrCast(&buf[off + 19])));
            if (!std.mem.eql(u8, n, ".") and !std.mem.eql(u8, n, "..")) try names.append(a, try a.dupe(u8, n));
        }
    }
}

test "fake: forward mode lists a directory in reverse when asked, and fails the call about a path, a listing by its descriptor's path" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const dir = try std.fs.path.join(a, &.{ work, "fake", "listing" });
    try std.fs.cwd().makePath(dir);
    defer std.fs.cwd().deleteTree(dir) catch {};
    for ([_][]const u8{ "a", "b", "c" }) |n| try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ dir, n }));
    const dir_z = try a.dupeZ(u8, dir);
    const flags: linux.O = .{ .DIRECTORY = true, .CLOEXEC = true };

    var f = Fake{ .gpa = std.testing.allocator, .forward = true };
    defer f.deinit();
    const fd: i32 = @intCast(sys.openat(f.os(), sys.AT_FDCWD, dir_z, flags, 0));
    const kernel = try listed(a, &f, fd);
    try std.testing.expectEqual(@as(usize, 3), kernel.len);
    try std.testing.expectEqual(@as(usize, 1), f.dirs.items.len);
    try std.testing.expectEqualStrings(dir, f.dirs.items[0].path);
    try std.testing.expectEqual(@as(usize, 0), sys.close(f.os(), fd));
    try std.testing.expectEqual(@as(usize, 0), f.dirs.items.len);

    var g = Fake{ .gpa = std.testing.allocator, .forward = true, .reverse_dirents = true };
    defer g.deinit();
    const gd: i32 = @intCast(sys.openat(g.os(), sys.AT_FDCWD, dir_z, flags, 0));
    const reversed = try listed(a, &g, gd);
    try std.testing.expectEqual(kernel.len, reversed.len);
    for (kernel, 0..) |n, i| try std.testing.expectEqualStrings(n, reversed[reversed.len - 1 - i]);
    _ = sys.close(g.os(), gd);

    // The second listing of `dir` fails; a listing of another descriptor and a call with no path are not counted.
    var h = Fake{ .gpa = std.testing.allocator, .forward = true, .fail_nr = .getdents64, .fail_path = dir, .fail_nth = 1 };
    defer h.deinit();
    const sub_z = try a.dupeZ(u8, try std.fs.path.join(a, &.{ dir, "a" }));
    const other: i32 = @intCast(sys.openat(h.os(), sys.AT_FDCWD, sub_z, flags, 0));
    var buf: [2048]u8 align(8) = undefined;
    try std.testing.expect(!sys.failed(sys.getdents64(h.os(), other, &buf)));
    try std.testing.expectEqual(@as(usize, 0), sys.close(h.os(), other));
    const hd: i32 = @intCast(sys.openat(h.os(), sys.AT_FDCWD, dir_z, flags, 0));
    try std.testing.expect(!sys.failed(sys.getdents64(h.os(), hd, &buf)));
    try std.testing.expectEqual(sys.errRc(.IO), sys.getdents64(h.os(), hd, &buf));
    try std.testing.expectEqual(@as(usize, 2), h.path_calls);
    _ = sys.close(h.os(), hd);
    // A failed openat keeps no descriptor; a getdents64 of a descriptor no openat made has no path, and is not counted.
    var k = Fake{ .gpa = std.testing.allocator, .forward = true, .fail_nr = .openat, .fail_path = dir };
    defer k.deinit();
    try std.testing.expectEqual(sys.errRc(.IO), sys.openat(k.os(), sys.AT_FDCWD, dir_z, flags, 0));
    try std.testing.expectEqual(@as(usize, 0), k.dirs.items.len);
    var m = Fake{ .gpa = std.testing.allocator, .forward = true, .fail_nr = .getdents64, .fail_path = dir };
    defer m.deinit();
    try std.testing.expectEqual(sys.errRc(.BADF), sys.getdents64(m.os(), -1, &buf));
    try std.testing.expectEqual(@as(usize, 0), m.path_calls);
}
