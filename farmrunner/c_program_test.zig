//! c_program_builds_and_encodes: a C program (testdata/builds_and_encodes.c), compiled against farmrunner.h and linked with the built
//! libfarmrunner.so by zig's C compiler, calls every function of the header: it checks the version, is refused with another, builds two
//! targets of a repository on a gateway on the loopback interface, reads the counts and the message of a target that is none, and makes an
//! input tree. Its output is compared with what the library answers.
const std = @import("std");
const kit = @import("testkit.zig");
const ck = @import("c_kit.zig");
const t = std.testing;

test "farmrunner c program: a C program linked with the library builds two targets on a farm and makes an input tree" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    var work = t.tmpDir(.{});
    defer work.cleanup();
    const work_path = try work.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(work_path);
    const r = try ck.buildAndRun(work.dir, work_path, @embedFile("testdata/builds_and_encodes.c"), &.{ w.repo_path, w.store_path, try w.endpoint() });
    defer t.allocator.free(r.stdout);
    defer t.allocator.free(r.stderr);
    if (r.term != .Exited or r.term.Exited != 0) {
        std.debug.print("the program ended with {any}; stderr:\n{s}\nstdout:\n{s}\n", .{ r.term, r.stderr, r.stdout });
        return error.ProgramFailed;
    }
    try t.expectEqual(@as(usize, 2), w.gateway.submits.items.len);

    var lines = std.mem.splitScalar(u8, r.stdout, '\n');
    const want = [_][]const u8{
        "abi 1",
        "open with another abi: 11 AbiVersion run 0",
        "begin without an engine: 20",
        "message: the option engine is not set",
        "build //p:: 0",
        "build //q:none: 1",
    };
    for (want) |x| try t.expectEqualStrings(x, lines.next().?);
    const message = lines.next().?;
    try t.expect(std.mem.startsWith(u8, message, "message: "));
    try t.expect(std.mem.indexOf(u8, message, "//q:none: failed: ") != null);
    var rest = lines.next().?;
    // A message ends each target's line, so its print leaves an empty line.
    if (rest.len == 0) rest = lines.next().?;
    try t.expectEqualStrings("jobs 2 cached 0 ran 2 failed 0", rest);

    // The list the program was given is the store's list of the same inputs.
    const list = lines.next().?;
    try t.expect(std.mem.startsWith(u8, list, "list "));
    try t.expect(std.mem.endsWith(u8, list, "TSTREE"));
    try t.expectEqualStrings("close tree 0, again 10", lines.next().?);
    try t.expectEqualStrings("close run 0, build after close 10", lines.next().?);
    try t.expectEqualStrings("", lines.next().?);
    try t.expectEqual(@as(?[]const u8, null), lines.next());
}
