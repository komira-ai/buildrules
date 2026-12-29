//! out: where `--out DIR` puts each output, and the copy. One output goes to DIR itself; several each into DIR under its own name, and two
//! of one name are refused before anything is copied; none is refused; `-` takes one. A file is copied with its mode; a directory's tree
//! is copied into DIR, its links as links, added to what DIR holds; a copy that cannot be made fails with the error of the file system.
const std = @import("std");
const out = @import("out.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

test "out: one output goes to DIR itself, several each into DIR under its own name (defect: one output put under DIR/<name>, or several onto one path)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var message: []const u8 = "";
    const one = try out.plan(a, "dist", &.{.{ .label = "root//p:a", .path = "buck-out/p/a.bin" }}, &message);
    try t.expectEqual(@as(usize, 1), one.len);
    try t.expectEqualStrings("root//p:a", one[0].label);
    try t.expectEqualStrings("buck-out/p/a.bin", one[0].from);
    try t.expectEqualStrings("dist", one[0].to);
    const dash = try out.plan(a, "-", &.{.{ .label = "root//p:a", .path = "a.txt" }}, &message);
    try t.expectEqualStrings("-", dash[0].to);
    const two = try out.plan(a, "dist", &.{ .{ .label = "root//p:a", .path = "buck-out/p/a.bin" }, .{ .label = "root//q:b", .path = "/abs/q/tree" } }, &message);
    try t.expectEqualStrings("dist/a.bin", two[0].to);
    try t.expectEqualStrings("dist/tree", two[1].to);
    try t.expectEqualStrings("root//q:b", two[1].label);
}

test "out: no output, two outputs of one name, or several for - are refused with their message (defect: a copy that overwrites one output with another)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var message: []const u8 = "";
    try t.expectError(error.Refused, out.plan(a, "dist", &.{}, &message));
    try t.expectEqualStrings("--out dist: the targets have no outputs", message);
    const same = [_]out.Item{ .{ .label = "root//p:a", .path = "x/lib.a" }, .{ .label = "root//p:b", .path = "y/z" }, .{ .label = "root//q:c", .path = "y/lib.a" } };
    try t.expectError(error.Refused, out.plan(a, "dist", &same, &message));
    try t.expectEqualStrings("--out dist: two outputs are named lib.a: x/lib.a and y/lib.a", message);
    try t.expectError(error.Refused, out.plan(a, "-", same[0..2], &message));
    try t.expectEqualStrings("--out -: the targets have 2 outputs, and - takes one file", message);
    // Each refusal again with the allocator failing at each allocation in turn.
    const refused = [_]struct { dest: []const u8, items: []const out.Item }{
        .{ .dest = "dist", .items = &.{} },
        .{ .dest = "dist", .items = &same },
        .{ .dest = "-", .items = same[0..2] },
    };
    for (refused) |c| {
        var first: []const u8 = "";
        try t.expectError(error.Refused, out.plan(a, c.dest, c.items, &first));
        var index: usize = 0;
        while (true) : (index += 1) {
            defer kit.betweenRuns();
            var scratch = std.heap.ArenaAllocator.init(t.allocator);
            defer scratch.deinit();
            var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
            const got = out.plan(failing.allocator(), c.dest, c.items, &message);
            if (failing.has_induced_failure) {
                try t.expectError(error.OutOfMemory, got);
                continue;
            }
            try t.expectError(error.Refused, got);
            try t.expectEqualStrings(first, message);
            break;
        }
    }
    var none: [0]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&none);
    try t.expectError(error.OutOfMemory, out.plan(fba.allocator(), "dist", &.{}, &message));
    try t.expectError(error.OutOfMemory, out.plan(fba.allocator(), "dist", same[0..1], &message));
}

test "out: a file is copied with its mode, making the directories above it (defect: an executable copied without its execute bit)" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("buck-out");
    try tmp.dir.writeFile(.{ .sub_path = "buck-out/tool", .data = "#!tool\n", .flags = .{ .mode = 0o755 } });
    try out.copy(t.allocator, tmp.dir, "buck-out/tool", "a/b/tool");
    var buf: [16]u8 = undefined;
    try t.expectEqualStrings("#!tool\n", try tmp.dir.readFile("a/b/tool", &buf));
    const st = try tmp.dir.statFile("a/b/tool");
    try t.expectEqual(@as(std.fs.File.Mode, 0o755), st.mode & 0o777);
    try out.copy(t.allocator, tmp.dir, "buck-out/tool", "here");
    try t.expectEqualStrings("#!tool\n", try tmp.dir.readFile("here", &buf));
}

test "out: a directory output's tree is copied into DIR, links as links, added to what DIR holds (defect: a tree flattened, a link followed, or DIR emptied first)" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("buck-out/tree/sub/deeper");
    try tmp.dir.makePath("buck-out/tree/empty");
    try tmp.dir.writeFile(.{ .sub_path = "buck-out/tree/top.txt", .data = "top" });
    try tmp.dir.writeFile(.{ .sub_path = "buck-out/tree/sub/deeper/leaf.txt", .data = "leaf" });
    try tmp.dir.symLink("sub/deeper/leaf.txt", "buck-out/tree/link", .{});
    try tmp.dir.makePath("dist");
    try tmp.dir.writeFile(.{ .sub_path = "dist/kept.txt", .data = "kept" });
    try tmp.dir.writeFile(.{ .sub_path = "dist/top.txt", .data = "old" });
    try tmp.dir.symLink("elsewhere", "dist/link", .{});
    try out.copy(t.allocator, tmp.dir, "buck-out/tree", "dist");
    var buf: [16]u8 = undefined;
    try t.expectEqualStrings("top", try tmp.dir.readFile("dist/top.txt", &buf));
    try t.expectEqualStrings("leaf", try tmp.dir.readFile("dist/sub/deeper/leaf.txt", &buf));
    try t.expectEqualStrings("kept", try tmp.dir.readFile("dist/kept.txt", &buf));
    var lbuf: [64]u8 = undefined;
    try t.expectEqualStrings("sub/deeper/leaf.txt", try tmp.dir.readLink("dist/link", &lbuf));
    var empty = try tmp.dir.openDir("dist/empty", .{});
    empty.close();
}

test "out: a copy that cannot be made fails with the file system's error (defect: a missing output or an unwritable DIR reported as copied)" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("tree/sub");
    try tmp.dir.writeFile(.{ .sub_path = "tree/sub/f", .data = "f" });
    try tmp.dir.writeFile(.{ .sub_path = "file", .data = "x" });
    try t.expectError(error.FileNotFound, out.copy(t.allocator, tmp.dir, "missing", "dist"));
    // A tree onto a file, and a file below a file.
    try t.expect(std.meta.isError(out.copy(t.allocator, tmp.dir, "tree", "file")));
    try t.expect(std.meta.isError(out.copy(t.allocator, tmp.dir, "file", "file/below")));
    // A file of the tree where DIR holds a directory of its name, and a link where DIR holds a directory.
    try tmp.dir.makePath("dist/sub/f");
    try t.expect(std.meta.isError(out.copy(t.allocator, tmp.dir, "tree", "dist")));
    try tmp.dir.symLink("sub", "tree/l", .{});
    try tmp.dir.makePath("dist2/l/x");
    try t.expect(std.meta.isError(out.copy(t.allocator, tmp.dir, "tree", "dist2")));
    // A directory of the tree where DIR holds a file of its name.
    try tmp.dir.makePath("dist3");
    try tmp.dir.writeFile(.{ .sub_path = "dist3/sub", .data = "a file" });
    try t.expect(std.meta.isError(out.copy(t.allocator, tmp.dir, "tree", "dist3")));
}

test "out: a tree whose walk cannot allocate is out of memory (defect: an allocation failure read as a copy made)" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("tree/a/b");
    try tmp.dir.writeFile(.{ .sub_path = "tree/a/b/f", .data = "f" });
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.betweenRuns();
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = index });
        out.copy(failing.allocator(), tmp.dir, "tree", "dist") catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        break;
    }
    var buf: [4]u8 = undefined;
    try t.expectEqualStrings("f", try tmp.dir.readFile("dist/a/b/f", &buf));
}
