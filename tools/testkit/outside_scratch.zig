//! The scratch directory of a test that makes a file name that is not UTF-8, a symbolic link loop, or a path the owner may not read or
//! search: outside the checkout, in the system's directory for temporary files.
//!
//! A local buck2 build runs a zig test in the project root, so `std.testing.tmpDir` puts its directory under `./.zig-cache/tmp`, and the
//! zig_test launcher points TMPDIR at the action's scratch directory under `buck-out` (rules/zig/zig_launch.zig): both are below the
//! root. buck2's file watcher fails the next command once a name below the root is not UTF-8, or a link below it loops, `.zig-cache`
//! and `buck-out` included, whether or not the file is still there. It fails it too when, while it adds its watches, it meets a
//! directory below the root that it may not list, or one whose entries it may not stat. A test that makes such a name or link makes it
//! in `tmpDir()` instead, and a test that takes the owner's read or search away does it with `lock`, which refuses a path below the
//! working directory: on a real file system as before, only not where buck2 watches.
const std = @import("std");

/// The system's directory for temporary files, outside every checkout. Not TMPDIR, which a zig_test's launcher points below the root.
pub const system_tmp = "/tmp";

/// The name of a scratch directory in its parent, as `std.testing.TmpDir` holds it.
pub const Name = @FieldType(std.testing.TmpDir, "sub_path");

/// A new directory `<system_tmp>/<random name>`, opened to be iterated, as `std.testing.tmpDir` gives one: `cleanup` removes it and
/// everything in it, once every mode the test took away is given back.
pub fn tmpDir() !std.testing.TmpDir {
    var name: Name = undefined;
    var random: [name.len / 4 * 3]u8 = undefined;
    std.crypto.random.bytes(&random);
    _ = std.fs.base64_encoder.encode(&name, &random);
    return dirNamed(system_tmp, name);
}

/// The directory `name` in the directory at the absolute path `parent_path`, made when it is not there, opened to be iterated.
pub fn dirNamed(parent_path: []const u8, name: Name) !std.testing.TmpDir {
    var parent = try std.fs.openDirAbsolute(parent_path, .{});
    errdefer parent.close();
    const dir = try parent.makeOpenPath(&name, .{ .iterate = true });
    return .{ .dir = dir, .parent_dir = parent, .sub_path = name };
}

/// Whether `path` is `dir` or below it; both are absolute and resolved, as `realpath` gives them.
pub fn below(dir: []const u8, path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, dir)) return false;
    return path.len == dir.len or std.mem.endsWith(u8, dir, "/") or path[dir.len] == '/';
}

/// Gives the file or directory `sub_path` below `dir` the mode `mode`, as `fchmodat` does, following a link. A mode that takes the owner's
/// read or search away from a directory is what buck2's watcher cannot pass, so `lock` refuses, with `error.InsideWorkingDirectory` and
/// changing nothing, a path whose real path is the working directory's or below it: the checkout, in a local run. The path is resolved
/// first, so a path that is not there is that error (`error.FileNotFound`).
pub fn lock(dir: std.fs.Dir, sub_path: []const u8, mode: std.posix.mode_t) !void {
    var bufs: [2][std.fs.max_path_bytes]u8 = undefined;
    var real: [2][]u8 = undefined;
    // The working directory and the path, resolved alike.
    for ([2]std.fs.Dir{ std.fs.cwd(), dir }, [2][]const u8{ ".", sub_path }, &bufs, &real) |d, p, *buf, *out| out.* = try d.realpath(p, buf);
    if (below(real[0], real[1])) return error.InsideWorkingDirectory;
    return std.posix.fchmodat(dir.fd, sub_path, mode, 0);
}
