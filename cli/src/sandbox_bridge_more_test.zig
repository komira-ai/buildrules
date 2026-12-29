//! The tests of the sandbox bridge (sandbox_bridge.zig) for the messages it cannot keep: each refusal of the bridge formats its message into
//! a buffer of its own, and one that names a path longer than the buffer says so instead, with the error unchanged. Each runs the bridge's
//! own code against the fake runner of `Case` (sandbox_bridge_kit_test.zig), so none needs the real sandbox.

const std = @import("std");
const t = std.testing;
const executor = @import("job").executor;
const store_mod = @import("store");
const tstr = store_mod.tstr;
const sandbox_bridge = @import("sandbox_bridge.zig");
const kit = @import("sandbox_bridge_kit_test.zig");

const Case = kit.Case;
const file = kit.file;

/// What the bridge says of a message that does not fit its buffer.
const too_long = "(the message is longer than the bridge keeps)";

/// A name of `n` bytes, longer than the 1024 the bridge keeps for a message.
fn longName(c: *Case, n: usize) ![]u8 {
    const name = try c.a().alloc(u8, n);
    @memset(name, 'x');
    return name;
}

/// A path of six names of 200 bytes each, below the project's root: longer than a message, and every name one a file system keeps.
fn longPath(c: *Case) ![]const u8 {
    const name = try longName(c, 200);
    return std.mem.join(c.a(), "/", &.{ name, name, name, name, name, name });
}

test "sandbox bridge: a scratch directory or a project's root too long for the message is refused as it is, with the message that says so (defect: a message cut off mid-path, or an overflow of the message's buffer)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")});
    c.bridge.scratch = try longName(c, 2000);
    try t.expectError(error.ScratchNotAbsolute, c.run(req));
    try t.expectEqualStrings(too_long, c.bridge.why());
    c.bridge.scratch = c.scratch;
    c.bridge.project_root = try longName(c, 2000);
    try t.expectError(error.ProjectRootNotAbsolute, c.run(req));
    try t.expectEqualStrings(too_long, c.bridge.why());
    try t.expectEqual(@as(usize, 0), c.calls);
    try c.expectScratchEmpty();
}

test "sandbox bridge: an input that is not a path below the project's root, is a link, or is in the outputs directory, with a path too long for the message, is refused by its error and the message that says so (defect: a refusal whose message fails the refusal itself)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const long = try longName(c, 1100);

    const up = try c.fileIn(try std.fmt.allocPrint(c.a(), "../{s}", .{long}), 0o644, "x");
    try c.expectRefused(error.InputPathBad, too_long, c.request(&.{"tools/act"}, &.{ tool, up }, &.{file("out/o")}));

    const link: executor.Input = .{ .path = long, .mode = 0o777, .what = .{ .symlink = "tools/act" } };
    try c.expectRefused(error.InputIsSymlink, too_long, c.request(&.{"tools/act"}, &.{ tool, link }, &.{file("out/o")}));

    const inside = try c.fileIn(try std.fmt.allocPrint(c.a(), "out/{s}", .{long}), 0o644, "x");
    try c.expectRefused(error.InputInOutputDir, too_long, c.request(&.{"tools/act"}, &.{ tool, inside }, &.{file("out/o")}));

    // The same requests with names that fit are refused all the same: the message is the only thing that changes.
    const short: executor.Input = .{ .path = "l", .mode = 0o777, .what = .{ .symlink = "tools/act" } };
    try c.expectRefused(error.InputIsSymlink, "the input `l` is a symbolic link, and the sandbox mounts files and directories", c.request(&.{"tools/act"}, &.{ tool, short }, &.{file("out/o")}));
}

test "sandbox bridge: what the sandbox's check refuses about an input with a path too long for the message is refused as SandboxRefused with the message that says so (defect: the sandbox's refusal lost when its message does not fit)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const long = try longName(c, 1100);
    const outer = try c.fileIn(long, 0o644, "x");
    const inner = try c.fileIn(try std.fmt.allocPrint(c.a(), "{s}/x", .{long}), 0o644, "x");
    try c.expectRefused(error.SandboxRefused, too_long, c.request(&.{"tools/act"}, &.{ tool, outer, inner }, &.{file("out/o")}));
}

test "sandbox bridge: an input the store lacks, a folder record that is not its digest's and one nested too deep, at a path too long for the message, are refused by their errors and the message that says so, and the run directory is removed (defect: a failed message hiding the refusal, a directory left behind)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const where = try longPath(c);

    const absent = executor.Blob{ .size = 3, .sha256 = tstr.digestOf("not stored") };
    const lacking: executor.Input = .{ .path = where, .mode = 0o644, .what = .{ .file = absent } };
    try t.expectError(error.InputMissing, c.run(c.request(&.{"tools/act"}, &.{ tool, lacking }, &.{file("out/o")})));
    try t.expectEqualStrings(too_long, c.bridge.why());
    try c.expectScratchEmpty();

    // A record stored under the key of another's digest: the digest says what the bytes must be.
    const other = try c.tree(0o755, &.{.{ .file = .{ .name = "g", .bytes = "g" } }});
    const swapped = tstr.digestOf("swapped");
    const key = tstr.keyOf(swapped);
    const other_key = tstr.keyOf(other);
    const other_bytes = try c.ds.store().get(c.a(), &other_key);
    try c.ds.store().put_create_only(&key, other_bytes);
    try t.expectError(error.TreeWrongDigest, c.run(c.request(&.{"tools/act"}, &.{ tool, Case.dirIn(where, swapped) }, &.{file("out/o")})));
    try t.expectEqualStrings(too_long, c.bridge.why());
    try c.expectScratchEmpty();

    var digest = try c.tree(0o755, &.{});
    for (0..sandbox_bridge.max_input_depth + 2) |_| digest = try c.tree(0o755, &.{.{ .dir = .{ .name = "d", .digest = digest } }});
    try t.expectError(error.InputTooDeep, c.run(c.request(&.{"tools/act"}, &.{ tool, Case.dirIn(where, digest) }, &.{file("out/o")})));
    try t.expectEqualStrings(too_long, c.bridge.why());
    try c.expectScratchEmpty();
    try t.expectEqual(@as(usize, 0), c.calls);
}

test "sandbox bridge: a working directory, or a writable directory of an npm_scripts request, with a path too long for the message is refused by its error and the message that says so (defect: a refusal whose message fails the refusal itself)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const long = try longPath(c);
    var req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")});
    req.cwd = try std.fmt.allocPrint(c.a(), "../{s}", .{long});
    try c.expectRefused(error.CwdBad, too_long, req);
    req.cwd = "";
    const pkg = try c.tree(0o755, &.{.{ .file = .{ .name = ".tmp", .bytes = "{}" } }});
    const at = try std.fmt.allocPrint(c.a(), "tree/{s}", .{long});
    req.writable = .{ .at = at, .start = pkg };
    try c.expectRefused(error.WritableNotInInput, too_long, req);
    req.inputs = &.{ tool, Case.dirIn("tree", pkg) };
    try c.expectRefused(error.WritableNotOutput, too_long, req);
    req.outputs = &.{kit.dir(at)};
    try t.expectError(error.WritableReserved, c.run(req));
    try t.expectEqualStrings(too_long, c.bridge.why());
    try t.expectEqual(@as(usize, 0), c.calls);
    try c.expectScratchEmpty();
}
