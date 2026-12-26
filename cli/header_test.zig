//! The three command-line binaries of a release are what their names say, read from the bytes of the files the build made (not from the build's
//! own arguments): an ELF of the machine for the two Linux targets, static; a Mach-O of the cpu for the macOS one. The rules of the header are
//! tools/release/binhdr.zig (tested there); this file feeds them the three built executables, which the test target gets as data.
const std = @import("std");
const binhdr = @import("binhdr");
const t = std.testing;

fn binary(target: []const u8) ![]u8 {
    const work = try std.process.getEnvVarOwned(t.allocator, "BUILDRULES_TEST_WORK");
    defer t.allocator.free(work);
    const path = try std.fs.path.join(t.allocator, &.{ work, target });
    defer t.allocator.free(path);
    return std.fs.cwd().readFileAlloc(t.allocator, path, 1 << 28);
}

test "each built binary has the header of the target it is built for" {
    // The defect: a zig_exe whose `target` is not the one its name says, or that is not the program (a script, an empty file).
    for (binhdr.targets) |target| {
        const bytes = try binary(target);
        defer t.allocator.free(bytes);
        if (binhdr.problem(bytes, target)) |why| {
            std.debug.print("{s}: {s}\n", .{ target, why });
            return error.WrongHeader;
        }
    }
}

test "the three binaries are three different programs: each is refused as every other target" {
    // The defect: two targets built from one attribute, so a "macos-arm64" file that is really the x86_64 build passes only because it is checked against itself.
    for (binhdr.targets) |target| {
        const bytes = try binary(target);
        defer t.allocator.free(bytes);
        for (binhdr.targets) |other| {
            if (std.mem.eql(u8, other, target)) continue;
            try t.expect(binhdr.problem(bytes, other) != null);
        }
    }
}

fn versionFile() ![]u8 {
    const work = try std.process.getEnvVarOwned(t.allocator, "BUILDRULES_TEST_WORK");
    defer t.allocator.free(work);
    const path = try std.fs.path.join(t.allocator, &.{ work, "VERSION" });
    defer t.allocator.free(path);
    return std.fs.cwd().readFileAlloc(t.allocator, path, 64);
}

test "release_binaries holds each target's binary at the path of its target, byte for byte" {
    // The defect: a directory whose names and contents are crossed (the arm64 program under linux-x86_64), which `release package-all` would then package under the
    // wrong name; each file is held to the header of the path it is at, and is the very file the target built.
    for (binhdr.targets) |target| {
        const work = try std.process.getEnvVarOwned(t.allocator, "BUILDRULES_TEST_WORK");
        defer t.allocator.free(work);
        const path = try std.fs.path.join(t.allocator, &.{ work, "release_binaries", target, "buildrules" });
        defer t.allocator.free(path);
        const in_dir = try std.fs.cwd().readFileAlloc(t.allocator, path, 1 << 28);
        defer t.allocator.free(in_dir);
        const built = try binary(target);
        defer t.allocator.free(built);
        if (binhdr.problem(in_dir, target)) |why| {
            std.debug.print("release_binaries/{s}/buildrules: {s}\n", .{ target, why });
            return error.WrongHeader;
        }
        try t.expectEqualSlices(u8, built, in_dir);
    }
}

test "release_binaries holds the release targets and no other, beside the browser modules of the docs tools: there is no Intel macOS binary" {
    // The defect: a target put back into cli/BUCK's `_CROSS` (the Intel macOS one, dropped), which would build and be copied here but never be packaged or tested.
    const work = try std.process.getEnvVarOwned(t.allocator, "BUILDRULES_TEST_WORK");
    defer t.allocator.free(work);
    const path = try std.fs.path.join(t.allocator, &.{ work, "release_binaries" });
    defer t.allocator.free(path);
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    defer dir.close();
    var n: usize = 0;
    var it = dir.iterate();
    while (try it.next()) |entry| {
        // `browser/` holds the browser modules of the docs tools, the same for every target (tools/docs/release.bzl); tools/docs checks what it holds.
        if (std.mem.eql(u8, entry.name, "browser")) continue;
        var known = false;
        for (binhdr.targets) |target| known = known or std.mem.eql(u8, entry.name, target);
        if (!known) {
            std.debug.print("release_binaries/{s}: not a release target\n", .{entry.name});
            return error.NotAReleaseTarget;
        }
        n += 1;
    }
    try t.expectEqual(binhdr.targets.len, n);
}

/// The first way the files of the directory `a` are not those of `b`, as a sentence; null when every file of `a` is in `b` with the same bytes. A link counts as the file it names.
fn missingOrOther(arena: std.mem.Allocator, a: std.fs.Dir, b: std.fs.Dir) !?[]const u8 {
    var files: usize = 0;
    var it = try a.walk(arena);
    while (try it.next()) |entry| {
        if ((try a.statFile(entry.path)).kind == .directory) continue;
        files += 1;
        const want = try a.readFileAlloc(arena, entry.path, 1 << 28);
        const got = b.readFileAlloc(arena, entry.path, 1 << 28) catch |e| switch (e) {
            error.FileNotFound => return try std.fmt.allocPrint(arena, "{s} is missing", .{entry.path}),
            else => return e,
        };
        if (!std.mem.eql(u8, want, got)) return try std.fmt.allocPrint(arena, "{s} has other bytes", .{entry.path});
    }
    return if (files == 0) "there is no file" else null;
}

test "the files the release ships ([ungated]) are the files that exist only behind their tests: the same paths, the same bytes" {
    // The defect: a `[ungated]` that is another compile than the one the tests gate (or lacks a tool, or holds one more), so what ships is not what was tested.
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    var gated = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "release_binaries" }), .{ .iterate = true });
    defer gated.close();
    var ungated = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "release_binaries_ungated" }), .{ .iterate = true });
    defer ungated.close();
    if (try missingOrOther(a, gated, ungated)) |why| {
        std.debug.print("release_binaries[ungated]: {s}\n", .{why});
        return error.NotTheTestedFiles;
    }
    if (try missingOrOther(a, ungated, gated)) |why| {
        std.debug.print("release_binaries, against [ungated]: {s}\n", .{why});
        return error.NotTheTestedFiles;
    }
}

test "the comparison of two directories names a missing file, a file of other bytes and an empty directory" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var one = try tmp.dir.makeOpenPath("one", .{ .iterate = true });
    defer one.close();
    var two = try tmp.dir.makeOpenPath("two", .{ .iterate = true });
    defer two.close();
    try t.expectEqualStrings("there is no file", (try missingOrOther(a, one, two)).?);
    try one.makeDir("d");
    try one.writeFile(.{ .sub_path = "d/f", .data = "bytes" });
    try t.expectEqualStrings("d/f is missing", (try missingOrOther(a, one, two)).?);
    try two.makeDir("d");
    try two.writeFile(.{ .sub_path = "d/f", .data = "other" });
    try t.expectEqualStrings("d/f has other bytes", (try missingOrOther(a, one, two)).?);
    try two.writeFile(.{ .sub_path = "d/f", .data = "bytes" });
    try t.expectEqual(null, try missingOrOther(a, one, two));
}

test "every built binary holds the version it prints as a string of its own" {
    // The defect: a version the stamp never reached, or reached only inside a longer string, which `release package --exec none` could not tell from the real thing on
    // a binary it cannot run. A build that is not a release is stamped `<MAJOR.MINOR>-dev`; the rule is binhdr.holdsVersion, tested on its own in tools/release.
    const text = try versionFile();
    defer t.allocator.free(text);
    const stamp = try std.fmt.allocPrint(t.allocator, "{s}-dev", .{std.mem.trim(u8, text, " \r\n")});
    defer t.allocator.free(stamp);
    for (binhdr.targets) |target| {
        const bytes = try binary(target);
        defer t.allocator.free(bytes);
        if (!binhdr.holdsVersion(bytes, stamp)) {
            std.debug.print("{s}: no string `{s}` of its own (NUL before and after)\n", .{ target, stamp });
            return error.NoVersionString;
        }
    }
}
