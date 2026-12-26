//! The C side of the C ABI's driver test: builds a C program against farmrunner.h and the built shared library with the pinned zig's C
//! compiler, and runs it. The test target hands the zig distribution in `ZIG` (env_tools) and the library in `FARMRUNNER_LIB` (exec_tools,
//! an absolute path); without them the test fails naming the one that is missing.
const std = @import("std");
const t = std.testing;

/// The target of the program: the library's (linux x86_64, glibc 2.34 floor).
const target = "x86_64-linux-gnu.2.34";

/// Writes farmrunner.h and `source` into `dir` (at `dir_path`), compiles and links the program against the library with every warning an
/// error, and runs it with `args`. The caller frees the result's stdout and stderr.
pub fn buildAndRun(dir: std.fs.Dir, dir_path: []const u8, source: []const u8, args: []const []const u8) !std.process.Child.RunResult {
    const zig_dir = std.posix.getenv("ZIG") orelse return error.ZigNotInEnvironment;
    const lib = std.posix.getenv("FARMRUNNER_LIB") orelse return error.LibraryNotInEnvironment;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try dir.writeFile(.{ .sub_path = "farmrunner.h", .data = @embedFile("farmrunner.h") });
    try dir.writeFile(.{ .sub_path = "prog.c", .data = source });
    const exe = try std.fs.path.join(a, &.{ dir_path, "prog" });
    const rpath = try std.fmt.allocPrint(a, "-Wl,-rpath,{s}", .{std.fs.path.dirname(lib) orelse return error.LibraryPathHasNoDirectory});
    const cc = try std.process.Child.run(.{
        .allocator = a,
        .argv = &.{ try std.fs.path.join(a, &.{ zig_dir, "zig" }), "cc", "-target", target, "-std=c11", "-Wall", "-Wextra", "-Werror", "-I", dir_path, try std.fs.path.join(a, &.{ dir_path, "prog.c" }), lib, rpath, "-o", exe },
    });
    if (cc.term != .Exited or cc.term.Exited != 0) {
        std.debug.print("zig cc failed:\n{s}\n", .{cc.stderr});
        return error.CompileFailed;
    }
    return std.process.Child.run(.{ .allocator = t.allocator, .argv = try std.mem.concat(a, []const u8, &.{ &.{exe}, args }), .max_output_bytes = 1 << 20 });
}
