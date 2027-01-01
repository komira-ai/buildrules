//! The file system the command is given (`convert.Fs.real`): a copy is created new and never over a file that is there, a read gives
//! the whole file, and each names the failure it meets.
const std = @import("std");
const convert = @import("convert.zig");
const t = std.testing;

test "fs: write creates the file with the bytes, read gives them back, remove takes it away" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const fs = convert.Fs.real;
    try fs.write(null, tmp.dir, "RULES", "x = 1\r\n");
    const got = try fs.read(null, t.allocator, tmp.dir, "RULES");
    defer t.allocator.free(got);
    try t.expectEqualStrings("x = 1\r\n", got);
    try fs.remove(null, tmp.dir, "RULES");
    try t.expectError(error.FileNotFound, tmp.dir.access("RULES", .{}));
}

test "fs: write refuses a file that is there and leaves it as it was (defect: a copy written over a file that appeared since it was checked)" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "RULES", .data = "mine" });
    try t.expectError(error.PathAlreadyExists, convert.Fs.real.write(null, tmp.dir, "RULES", "theirs"));
    const got = try tmp.dir.readFileAlloc(t.allocator, "RULES", 100);
    defer t.allocator.free(got);
    try t.expectEqualStrings("mine", got);
}

test "fs: write into a directory that is not there, read and remove of a file that is not there, each fail by name" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const fs = convert.Fs.real;
    try t.expectError(error.FileNotFound, fs.write(null, tmp.dir, "gone/RULES", "x"));
    try t.expectError(error.FileNotFound, fs.read(null, t.allocator, tmp.dir, "RULES"));
    try t.expectError(error.FileNotFound, fs.remove(null, tmp.dir, "RULES"));
}

test "fs: a write cut short (the file size limit) leaves no file behind (defect: a partial RULES file left by a failed run)" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const posix = std.posix;
    // A write past the limit fails with EFBIG; the signal it also raises is ignored for the length of the case.
    const ign = posix.Sigaction{ .handler = .{ .handler = posix.SIG.IGN }, .mask = std.mem.zeroes(posix.sigset_t), .flags = 0 };
    var old_act: posix.Sigaction = undefined;
    posix.sigaction(posix.SIG.XFSZ, &ign, &old_act);
    defer posix.sigaction(posix.SIG.XFSZ, &old_act, null);
    const old = try posix.getrlimit(.FSIZE);
    try posix.setrlimit(.FSIZE, .{ .cur = 4, .max = old.max });
    const got = convert.Fs.real.write(null, tmp.dir, "RULES", "lib(name = \"longer than the limit\")\n");
    try posix.setrlimit(.FSIZE, old);
    try t.expectError(error.FileTooBig, got);
    try t.expectError(error.FileNotFound, tmp.dir.access("RULES", .{}));
}

test "fs: list gives each entry with its kind, a link as a link, and refuses a path that is a link to a directory" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("d/sub");
    try tmp.dir.writeFile(.{ .sub_path = "d/BUCK", .data = "x" });
    try tmp.dir.symLink("sub", "d/link", .{});
    try tmp.dir.symLink("d", "top", .{});
    const entries = try convert.Fs.real.list(null, ar.allocator(), tmp.dir, "d");
    var seen: [3]?std.fs.File.Kind = .{ null, null, null };
    for (entries) |e| {
        for ([_][]const u8{ "BUCK", "link", "sub" }, &seen) |name, *s| if (std.mem.eql(u8, e.name, name)) {
            s.* = e.kind;
        };
    }
    try t.expectEqual(@as(usize, 3), entries.len);
    try t.expectEqual(@as(?std.fs.File.Kind, .file), seen[0]);
    try t.expectEqual(@as(?std.fs.File.Kind, .sym_link), seen[1]);
    try t.expectEqual(@as(?std.fs.File.Kind, .directory), seen[2]);
    try t.expectError(error.NotDir, convert.Fs.real.list(null, ar.allocator(), tmp.dir, "top"));
}
