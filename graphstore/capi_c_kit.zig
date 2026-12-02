//! The C side of the C ABI's driver tests: builds a C program against graphstore.h and the built shared library with the pinned zig's C
//! compiler, and runs it. The test target hands the zig distribution in `ZIG` (env_tools) and the library in `GRAPHSTORE_LIB` (exec_tools,
//! an absolute path); without them the test fails naming the one that is missing.
const std = @import("std");
const t = std.testing;

/// The target of the program: the library's (linux x86_64, glibc 2.34 floor).
const target = "x86_64-linux-gnu.2.34";

/// Writes graphstore.h and `source` into `dir` (at `dir_path`), compiles and links the program against the library with every warning an
/// error, and runs it with `args`. The caller frees the result's stdout and stderr.
pub fn buildAndRun(dir: std.fs.Dir, dir_path: []const u8, source: []const u8, args: []const []const u8) !std.process.Child.RunResult {
    const a = t.allocator;
    const zig_dir = std.posix.getenv("ZIG") orelse return error.ZigNotInEnvironment;
    const lib = std.posix.getenv("GRAPHSTORE_LIB") orelse return error.LibraryNotInEnvironment;
    const lib_dir = std.fs.path.dirname(lib) orelse return error.LibraryPathHasNoDirectory;
    try dir.writeFile(.{ .sub_path = "graphstore.h", .data = @embedFile("graphstore.h") });
    try dir.writeFile(.{ .sub_path = "prog.c", .data = source });
    const zig = try std.fs.path.join(a, &.{ zig_dir, "zig" });
    defer a.free(zig);
    const src = try std.fs.path.join(a, &.{ dir_path, "prog.c" });
    defer a.free(src);
    const exe = try std.fs.path.join(a, &.{ dir_path, "prog" });
    defer a.free(exe);
    const rpath = try std.fmt.allocPrint(a, "-Wl,-rpath,{s}", .{lib_dir});
    defer a.free(rpath);
    const cc = try std.process.Child.run(.{
        .allocator = a,
        .argv = &.{ zig, "cc", "-target", target, "-std=c11", "-Wall", "-Wextra", "-Werror", "-I", dir_path, src, lib, rpath, "-o", exe },
    });
    defer a.free(cc.stdout);
    defer a.free(cc.stderr);
    if (cc.term != .Exited or cc.term.Exited != 0) {
        std.debug.print("zig cc failed:\n{s}\n", .{cc.stderr});
        return error.CompileFailed;
    }
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(a);
    try argv.append(a, exe);
    try argv.appendSlice(a, args);
    return std.process.Child.run(.{ .allocator = a, .argv = argv.items, .max_output_bytes = 1 << 20 });
}

/// Expects the program to have exited 0 and printed exactly `want`.
pub fn expectOutput(r: std.process.Child.RunResult, want: []const u8) !void {
    if (r.term != .Exited or r.term.Exited != 0) {
        std.debug.print("the program ended with {any}; stderr:\n{s}\nstdout:\n{s}\n", .{ r.term, r.stderr, r.stdout });
        return error.ProgramFailed;
    }
    try t.expectEqualStrings(want, r.stdout);
}
