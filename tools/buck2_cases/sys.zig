//! The machine the program (main.zig) gives the harness: a directory opened as a tree (`tree.DirTree`), the report written to a file, and
//! the Linux sandbox of its builds (linux_sandbox.zig) over the toolbox program and a scratch directory. Paths are relative to the
//! working directory or absolute.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testdata = @import("testdata");
const sandbox = @import("sandbox");
const tree = testdata.tree;
const linux_sandbox = @import("linux_sandbox.zig");

var no_state: u8 = 0;

pub fn real() testdata.Sys {
    return .{ .ctx = &no_state, .openTree = openTree, .writeFile = writeFile, .linux = linux };
}

/// The directory `path` as a tree. The directory stays open for the life of the program.
pub fn openTree(_: *anyopaque, a: Allocator, path: []const u8) anyerror!tree.Tree {
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    errdefer dir.close();
    const d = try a.create(tree.DirTree);
    d.* = tree.DirTree.init(dir);
    return d.tree();
}

/// Writes `bytes` to the file `path`, whose directory exists (Buck2 makes the directory of an action's output).
pub fn writeFile(_: *anyopaque, path: []const u8, bytes: []const u8) anyerror!void {
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = bytes });
}

/// The Linux sandbox whose program is the toolbox `toolbox` (a file) and whose runs each work in a directory below `scratch`, both made
/// absolute: the sandbox's runner changes its working directory. `scratch` is made first, when it is not there, whatever comes after: it
/// is a declared output of the run (tools/buck2_cases/defs.bzl), which each run leaves as it found it (it removes only its own directory
/// below). `error.NoUserNamespaces` when this machine does not let an unprivileged process make a user namespace (linux_sandbox.zig's
/// `userNamespacesOn`).
pub fn linux(_: *anyopaque, a: Allocator, toolbox: []const u8, scratch: []const u8) anyerror!testdata.build.Opener {
    return linuxWith(a, toolbox, scratch, sandbox.os.kernel);
}

/// `linux` over the machine `os`: the one asked whether an unprivileged process may make a user namespace, and the one the sandbox runs
/// each spec on.
pub fn linuxWith(a: Allocator, toolbox: []const u8, scratch: []const u8, os: sandbox.os.Os) anyerror!testdata.build.Opener {
    try std.fs.cwd().makePath(scratch);
    if (!linux_sandbox.userNamespacesOn(os)) return error.NoUserNamespaces;
    const l = try a.create(linux_sandbox.Linux);
    l.* = .{ .toolbox = try std.fs.cwd().realpathAlloc(a, toolbox), .scratch = try std.fs.cwd().realpathAlloc(a, scratch), .os = os };
    return l.opener();
}
