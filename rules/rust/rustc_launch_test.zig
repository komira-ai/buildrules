//! The refusal of a static link for a glibc target (rustc_launch.zig, `staticGlibcRefusal`), and through `_ = launch` the tests of the launcher
//! itself. Its run through the pinned rustc on the farm is crt_static_test.zig.

const std = @import("std");
const launch = @import("rustc_launch.zig");

test {
    _ = launch;
}

test "a static link for a glibc target is refused, naming the flag and the target; any other link, a compile and a musl target are not" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const tail = " is refused: zig cc cannot link glibc statically, and the link would succeed with a dynamically linked program. Build without +crt-static.";
    try std.testing.expectEqualStrings(
        "a static link (-static-pie, which rustc passes for -C target-feature=+crt-static) for the glibc target x86_64-linux-gnu.2.34" ++ tail,
        (try launch.staticGlibcRefusal(x, "x86_64-linux-gnu.2.34", &.{ "-m64", "a.o", "-static-pie", "-o", "out" })).?,
    );
    try std.testing.expectEqualStrings(
        "a static link (-static, which rustc passes for -C target-feature=+crt-static) for the glibc target aarch64-linux-gnu" ++ tail,
        (try launch.staticGlibcRefusal(x, "aarch64-linux-gnu", &.{ "-static", "-no-pie", "a.o" })).?,
    );
    // A dynamic link, and flags that only start like the static ones (`-static-libgcc` links libgcc into a dynamic program).
    try std.testing.expectEqual(@as(?[]const u8, null), try launch.staticGlibcRefusal(x, "x86_64-linux-gnu.2.34", &.{ "-pie", "a.o", "-o", "out" }));
    try std.testing.expectEqual(@as(?[]const u8, null), try launch.staticGlibcRefusal(x, "x86_64-linux-gnu.2.34", &.{ "-static-libgcc", "-Wl,-Bstatic", "a.o" }));
    try std.testing.expectEqual(@as(?[]const u8, null), try launch.staticGlibcRefusal(x, "x86_64-linux-gnu.2.34", &.{}));
    // musl links statically.
    try std.testing.expectEqual(@as(?[]const u8, null), try launch.staticGlibcRefusal(x, "x86_64-linux-musl", &.{ "-static-pie", "a.o" }));
    // A compile is not a link; the shim asks isCompile first.
    try std.testing.expect(launch.isCompile(&.{ "-static", "-c", "a.c" }));
    try std.testing.expect(launch.isCompile(&.{"-S"}));
    try std.testing.expect(launch.isCompile(&.{"-E"}));
    try std.testing.expect(!launch.isCompile(&.{ "-static-pie", "a.o" }));
    // The refusal that cannot be written is an error, not a link let through.
    var buf: [0]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    try std.testing.expectError(error.OutOfMemory, launch.staticGlibcRefusal(fba.allocator(), "x86_64-linux-gnu.2.34", &.{"-static"}));
}

test "the arguments of a response file are read after it, so a static link rustc put in one is refused too" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "linker-arguments", .data = "-m64\na.o\n-static-pie\n-o\nout" });
    const got = try launch.withResponseFiles(x, tmp.dir, &.{ "-v", "@linker-arguments", "@missing", "@", "b.o" });
    const want = [_][]const u8{ "-v", "@linker-arguments", "-m64", "a.o", "-static-pie", "-o", "out", "@missing", "@", "b.o" };
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try std.testing.expectEqualStrings(w, g);
    try std.testing.expect((try launch.staticGlibcRefusal(x, "x86_64-linux-gnu.2.34", got)) != null);
    // A response file that cannot be held is an error, not a link let through.
    var buf: [0]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    try std.testing.expectError(error.OutOfMemory, launch.withResponseFiles(fba.allocator(), tmp.dir, &.{"@linker-arguments"}));
}

test "a tool killed by a signal is reported: the signal, the output, and each input read again; a tool that exits passes its status on" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a.o", .data = "abc" });
    try tmp.dir.writeFile(.{ .sub_path = "lib.rlib", .data = "12345" });
    // rustc's response file: an input, the output and a library directory, which is not an input.
    try tmp.dir.writeFile(.{ .sub_path = "args", .data = "lib.rlib\n-o\nout/prog\n-L\nsub\n" });
    try tmp.dir.makeDir("sub");
    const args = try launch.withResponseFiles(x, tmp.dir, &.{ "-m64", "a.o", "@args", "missing.rlib", "sub", "-Wl,--as-needed", "-lc", "-u", "sym" });
    var env = try std.process.getEnvMap(x);

    // A tool that aborts and prints nothing (zig cc on the farm): the launcher says which signal, for which output, and how each input reads now.
    // The tool here is `cat` waiting on a pipe that is never written, sent SIGKILL (which writes no core file) before it is waited for;
    // nothing depends on timing. The SIGABRT text is the next test's.
    var tool = std.process.Child.init(&.{"cat"}, x);
    tool.stdin_behavior = .Pipe;
    try tool.spawn();
    try std.posix.kill(tool.id, std.posix.SIG.KILL);
    const killed = try launch.outcome(x, "cc", try tool.wait(), tmp.dir, args);
    try std.testing.expectEqual(@as(u8, 128 + 9), killed.code);
    try std.testing.expectEqualStrings(
        "rustc_launch: `zig cc` (output out/prog) was killed by signal 9 (SIGKILL); anything it printed is above. Its inputs, read again after it died:\n" ++
            "  a.o: read 3 of 3 bytes\n" ++
            "  args: read 28 of 28 bytes\n" ++
            "  lib.rlib: read 5 of 5 bytes\n" ++
            "  missing.rlib: cannot be opened: FileNotFound\n" ++
            "  sub: read failed after 0 bytes: IsDir",
        killed.report orelse "(no report)",
    );

    // A tool that exits, whatever its status, is passed on as it is, with nothing added.
    const exited = try launch.runTool(x, "cc", &.{"false"}, &env, tmp.dir, args);
    try std.testing.expectEqual(@as(u8, 1), exited.code);
    try std.testing.expectEqual(@as(?[]const u8, null), exited.report);

    // A tool that cannot be started is an error (the shim says it cannot run zig), not a status.
    try std.testing.expectError(error.FileNotFound, launch.runTool(x, "cc", &.{"rustc-launch-test-no-such-tool"}, &env, tmp.dir, args));
}

test "a signal with no name is given by number, SIGABRT says zig cc hides its linker's signal, and a tool with no output and no inputs says so" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.testing.expectEqualStrings(
        "rustc_launch: `zig ar` (no -o) was killed by signal 64; anything it printed is above. Its inputs, read again after it died: none named",
        try launch.killedReport(x, "ar", 64, tmp.dir, &.{ "-crs", "", "@" }),
    );
    // A SIGABRT says why it alone tells little: zig cc aborts silently when its linker child is killed by any signal.
    try std.testing.expectEqualStrings(
        "rustc_launch: `zig cc` (no -o) was killed by signal 6 (SIGABRT); anything it printed is above." ++
            " zig cc aborts without a word when its linker child (zig ld.lld) is killed by any signal, so the signal that stopped the linker is not known." ++
            " Its inputs, read again after it died: none named",
        try launch.killedReport(x, "cc", 6, tmp.dir, &.{}),
    );
    try std.testing.expectEqualStrings(
        "rustc_launch: `zig cc` (output o) was killed by signal 7 (SIGBUS); anything it printed is above. Its inputs, read again after it died: none named",
        try launch.killedReport(x, "cc", 7, tmp.dir, &.{ "-o", "o" }),
    );
    // A report that cannot be written is an error.
    var buf: [0]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    try std.testing.expectError(error.OutOfMemory, launch.killedReport(fba.allocator(), "cc", 6, tmp.dir, &.{}));
}
