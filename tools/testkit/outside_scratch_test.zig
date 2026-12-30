const std = @import("std");
const t = std.testing;
const outside = @import("outside_scratch.zig");

const below = outside.below;

/// Whether `dir` is the directory the test runs in or below it.
fn belowCwd(dir: std.fs.Dir) !bool {
    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    return below(try std.fs.cwd().realpath(".", &cwd_buf), try dir.realpath(".", &dir_buf));
}

test "a path is below a directory when it is the directory or under it, not when it only shares a prefix" {
    try t.expect(below("/w/p", "/w/p"));
    try t.expect(below("/w/p", "/w/p/.zig-cache/tmp/x"));
    try t.expect(below("/", "/tmp/x"));
    try t.expect(!below("/w/p", "/w/pq"));
    try t.expect(!below("/w/p", "/w"));
    try t.expect(!below("/w/p", "/tmp/x"));
}

test "std.testing.tmpDir is below the working directory, which a build runs in the checkout; tmpDir is not" {
    var inside = t.tmpDir(.{});
    defer inside.cleanup();
    try t.expect(try belowCwd(inside.dir));
    var tmp = try outside.tmpDir();
    defer tmp.cleanup();
    try t.expect(!try belowCwd(tmp.dir));
}

test "tmpDir holds a name that is not UTF-8, and its cleanup removes it" {
    var tmp = try outside.tmpDir();
    var cleaned = false;
    defer if (!cleaned) tmp.cleanup();
    try tmp.dir.makePath("d");
    try tmp.dir.writeFile(.{ .sub_path = "d/bad\xff", .data = "name" });
    var buf: [8]u8 = undefined;
    try t.expectEqualStrings("name", try tmp.dir.readFile("d/bad\xff", &buf));
    var parent = try std.fs.openDirAbsolute(outside.system_tmp, .{});
    defer parent.close();
    const name = tmp.sub_path;
    try parent.access(&name, .{});
    cleaned = true;
    tmp.cleanup();
    try t.expectError(error.FileNotFound, parent.access(&name, .{}));
}

test "two tmpDir calls give two directories" {
    var one = try outside.tmpDir();
    defer one.cleanup();
    var two = try outside.tmpDir();
    defer two.cleanup();
    try t.expect(!std.mem.eql(u8, &one.sub_path, &two.sub_path));
}

test "dirNamed makes the directory, takes one that is there, and is refused in a parent that is missing or a file, or on a file" {
    var tmp = try outside.tmpDir();
    defer tmp.cleanup();
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    const name: outside.Name = "dddddddddddddddd".*;
    var made = try outside.dirNamed(base, name);
    try made.dir.writeFile(.{ .sub_path = "kept", .data = "" });
    made.dir.close();
    made.parent_dir.close();
    var again = try outside.dirNamed(base, name);
    try again.dir.access("kept", .{});
    again.cleanup();
    try t.expectError(error.FileNotFound, tmp.dir.access(&name, .{}));

    const missing = try std.fs.path.join(t.allocator, &.{ base, "missing" });
    defer t.allocator.free(missing);
    try t.expectError(error.FileNotFound, outside.dirNamed(missing, name));
    try tmp.dir.writeFile(.{ .sub_path = "file", .data = "" });
    const file = try std.fs.path.join(t.allocator, &.{ base, "file" });
    defer t.allocator.free(file);
    try t.expectError(error.NotDir, outside.dirNamed(file, name));
    const taken: outside.Name = "ffffffffffffffff".*;
    try tmp.dir.writeFile(.{ .sub_path = &taken, .data = "" });
    try t.expectError(error.NotDir, outside.dirNamed(base, taken));
}

/// The permission bits of `sub_path` below `dir`, following a link.
fn modeOf(dir: std.fs.Dir, sub_path: []const u8) !std.posix.mode_t {
    return (try dir.statFile(sub_path)).mode & 0o7777;
}

test "lock gives a directory and a file outside the working directory the mode, one with no permissions at all included, and gives it back" {
    var tmp = try outside.tmpDir();
    defer tmp.cleanup();
    try tmp.dir.makePath("d/inner");
    try tmp.dir.writeFile(.{ .sub_path = "f", .data = "f" });
    try outside.lock(tmp.dir, "d", 0o000);
    try t.expectEqual(@as(std.posix.mode_t, 0o000), try modeOf(tmp.dir, "d"));
    try outside.lock(tmp.dir, "d", 0o700);
    try t.expectEqual(@as(std.posix.mode_t, 0o700), try modeOf(tmp.dir, "d"));
    try outside.lock(tmp.dir, "f", 0o000);
    try t.expectEqual(@as(std.posix.mode_t, 0o000), try modeOf(tmp.dir, "f"));
    try outside.lock(tmp.dir, "f", 0o600);
    try t.expectEqual(@as(std.posix.mode_t, 0o600), try modeOf(tmp.dir, "f"));
}

test "lock refuses a path below the working directory, and the working directory itself, and changes nothing" {
    var inside = t.tmpDir(.{});
    defer inside.cleanup();
    try inside.dir.makeDir("d");
    const before = try modeOf(inside.dir, "d");
    try t.expectError(error.InsideWorkingDirectory, outside.lock(inside.dir, "d", 0o000));
    try t.expectEqual(before, try modeOf(inside.dir, "d"));
    // The working directory, with the mode it has: were it not refused, nothing would change.
    const cwd_mode = try modeOf(std.fs.cwd(), ".");
    try t.expectError(error.InsideWorkingDirectory, outside.lock(std.fs.cwd(), ".", cwd_mode));
}

test "lock follows a link: to a directory outside it changes that directory, to one below the working directory it is refused" {
    var tmp = try outside.tmpDir();
    defer tmp.cleanup();
    try tmp.dir.makeDir("d");
    try tmp.dir.symLink("d", "to_d", .{ .is_directory = true });
    try outside.lock(tmp.dir, "to_d", 0o500);
    try t.expectEqual(@as(std.posix.mode_t, 0o500), try modeOf(tmp.dir, "d"));
    try outside.lock(tmp.dir, "d", 0o700);
    var inside = t.tmpDir(.{});
    defer inside.cleanup();
    try inside.dir.makeDir("in");
    const before = try modeOf(inside.dir, "in");
    const target = try inside.dir.realpathAlloc(t.allocator, "in");
    defer t.allocator.free(target);
    try tmp.dir.symLink(target, "to_in", .{ .is_directory = true });
    try t.expectError(error.InsideWorkingDirectory, outside.lock(tmp.dir, "to_in", 0o000));
    try t.expectEqual(before, try modeOf(inside.dir, "in"));
}

test "lock of a path that is not there is FileNotFound" {
    var tmp = try outside.tmpDir();
    defer tmp.cleanup();
    try t.expectError(error.FileNotFound, outside.lock(tmp.dir, "missing", 0o000));
}
