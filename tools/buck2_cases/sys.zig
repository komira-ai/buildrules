//! The machine the program (main.zig) gives the harness: a directory opened as a tree (`tree.DirTree`), and the report written to a file.
//! Paths are relative to the working directory or absolute.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testdata = @import("testdata");
const tree = testdata.tree;

var no_state: u8 = 0;

pub fn real() testdata.Sys {
    return .{ .ctx = &no_state, .openTree = openTree, .writeFile = writeFile };
}

/// The directory `path` as a tree. The directory stays open for the life of the program.
pub fn openTree(_: *anyopaque, a: Allocator, path: []const u8) anyerror!tree.Tree {
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    errdefer dir.close();
    const d = try a.create(tree.DirTree);
    d.* = tree.DirTree.init(dir);
    return d.tree();
}

/// Writes `bytes` to the file `path`, making its directory first.
pub fn writeFile(_: *anyopaque, path: []const u8, bytes: []const u8) anyerror!void {
    if (std.fs.path.dirname(path)) |dir| try std.fs.cwd().makePath(dir);
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = bytes });
}
