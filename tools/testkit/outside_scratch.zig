//! The scratch directory of a test that makes a file name that is not UTF-8, or a symbolic link loop: outside the checkout, in the
//! system's directory for temporary files.
//!
//! A local buck2 build runs a zig test in the project root, so `std.testing.tmpDir` puts its directory under `./.zig-cache/tmp`, and the
//! zig_test launcher points TMPDIR at the action's scratch directory under `buck-out` (rules/zig/zig_launch.zig): both are below the
//! root. buck2's file watcher fails the next command once a name below the root is not UTF-8, or a link below it loops, `.zig-cache`
//! and `buck-out` included, whether or not the file is still there. A test that makes such a name or link makes it in `tmpDir()`
//! instead: on a real file system as before, only not where buck2 watches.
const std = @import("std");

/// The system's directory for temporary files, outside every checkout. Not TMPDIR, which a zig_test's launcher points below the root.
pub const system_tmp = "/tmp";

/// The name of a scratch directory in its parent, as `std.testing.TmpDir` holds it.
pub const Name = @FieldType(std.testing.TmpDir, "sub_path");

/// A new directory `<system_tmp>/<random name>`, opened to be iterated, as `std.testing.tmpDir` gives one: `cleanup` removes it and
/// everything in it.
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
