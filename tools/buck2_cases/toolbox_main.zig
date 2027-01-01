//! The toolbox program of the harness's Linux sandbox (engine/testdata/toolbox.zig): the process's arguments given to `toolbox.entry`
//! over the real files (disk_fs.zig), its stdout and stderr written and its code the exit status.

const std = @import("std");
const testdata = @import("testdata");
const disk_fs = @import("disk_fs.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return testdata.toolbox.exit_fs;
    const ran = testdata.toolbox.entry(a, disk_fs.fs(), argv[1..]) catch return testdata.toolbox.exit_fs;
    std.fs.File.stdout().writeAll(ran.stdout) catch {};
    std.fs.File.stderr().writeAll(ran.stderr) catch {};
    return ran.code;
}
