//! The cc shim of rustc_launch.zig run as rustc runs its linker (a link named `cc` beside `cc.cfg`), with a stand-in for zig that prints
//! nothing and kills itself (silent_kill.zig): the shim's standard error, which rustc shows in its note, names the signal, the output and
//! each input read again, and its status is 128 + the signal. The helpers it is made of are tested in rustc_launch_test.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const t = std.testing;

fn getenv(a: Allocator, name: []const u8) ![]u8 {
    return std.process.getEnvVarOwned(a, name) catch |e| {
        std.debug.print("{s} is not in the environment (the zig_test's exec_tools)\n", .{name});
        return e;
    };
}

test "the cc shim whose zig is killed and prints nothing says which signal, which output and how each input reads, and exits 128 + the signal" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(a, ".");

    // The zig directory of cc.cfg holds the stand-in as `zig`; the shim is the launcher under the name `cc`, as rustc_launch sets it up.
    try tmp.dir.makePath("zig");
    try tmp.dir.symLink(try getenv(a, "STAND_IN"), "zig/zig", .{});
    try tmp.dir.makePath("cc");
    try tmp.dir.symLink(try getenv(a, "LAUNCH"), "cc/cc", .{});
    try tmp.dir.makePath("home");
    const cfg = try std.fmt.allocPrint(a, "{s}/zig\nx86_64-linux-gnu.2.34\n{s}/home\n{s}\n", .{ dir, dir, dir });
    try tmp.dir.writeFile(.{ .sub_path = "cc/cc.cfg", .data = cfg });

    // A link as rustc hands it over: an object, a response file holding an archive and the output, and an input that is not there.
    try tmp.dir.writeFile(.{ .sub_path = "a.o", .data = "abc" });
    try tmp.dir.writeFile(.{ .sub_path = "lib.rlib", .data = "12345" });
    try tmp.dir.writeFile(.{ .sub_path = "args", .data = "lib.rlib\n-o\nout/prog\n" });

    const cc = try std.fs.path.join(a, &.{ dir, "cc", "cc" });
    const r = try std.process.Child.run(.{ .allocator = a, .argv = &.{ cc, "-m64", "a.o", "@args", "missing.rlib" }, .cwd = dir, .max_output_bytes = 1 << 20 });
    try t.expectEqualStrings(
        "rustc_launch: `zig cc` (output out/prog) was killed by signal 9 (SIGKILL); anything it printed is above. Its inputs, read again after it died:\n" ++
            "  a.o: read 3 of 3 bytes\n" ++
            "  args: read 21 of 21 bytes\n" ++
            "  lib.rlib: read 5 of 5 bytes\n" ++
            "  missing.rlib: cannot be opened: FileNotFound\n",
        r.stderr,
    );
    try t.expectEqualStrings("", r.stdout);
    try t.expectEqual(std.process.Child.Term{ .Exited = 128 + 9 }, r.term);
}
