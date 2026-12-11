// SPDX-License-Identifier: Apache-2.0
//! The `aws` of the tests of the publish script (publish_bash_test.zig): a bucket and a distribution kept in files of the directory the
//! program is called from, so each test's copy (a link to this program, named by the script's --aws) has its own. It reads no
//! environment variable and touches nothing outside that directory but the file an upload names.
//!
//! In the directory `<dir>` of argv[0]:
//!
//!     log          each call appended as one line, its arguments joined by a space, before it does anything
//!     s3/<b>/<k>   the object <k> of the bucket <b>
//!     fail-upload  when there, a number n: the n-th upload this directory has seen fails, exit 1, and writes nothing
//!     uploads      how many uploads this directory has seen
//!
//! The calls it answers, the ones the script makes; any other is exit 2:
//!
//!     s3 cp s3://<b>/<k> -                  prints the object, or exit 1 when there is none
//!     s3 cp <file> s3://<b>/<k> [<opt>...]  an upload: the object becomes the bytes of <file>
//!     s3 rm s3://<b>/<k> [<opt>...]         deletes the object (none there is not a failure, as with S3)
//!     cloudfront create-invalidation ...    prints `I1`
//!
//! The options are written to the log and otherwise ignored. Not a test of its own: fake_aws_test.zig is its test, and main() only
//! hands the arguments to `run` and prints what that returns.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Ran = struct { code: u8, stdout: []const u8 = "", stderr: []const u8 = "" };

/// What the fake does with `args` (argv without argv[0]), its state in `dir` and a local file named from `cwd`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, cwd: std.fs.Dir, args: []const []const u8) !Ran {
    try appendLog(alloc, dir, args);
    if (args.len >= 4 and eql(args[0], "s3") and eql(args[1], "cp") and eql(args[3], "-")) {
        const at = object(alloc, args[2]) orelse return usage();
        const bytes = dir.readFileAlloc(alloc, at, 1 << 30) catch |e| switch (e) {
            error.FileNotFound => return .{ .code = 1, .stderr = try std.fmt.allocPrint(alloc, "fake aws: {s}: no such object\n", .{args[2]}) },
            else => return e,
        };
        return .{ .code = 0, .stdout = bytes };
    }
    if (args.len >= 4 and eql(args[0], "s3") and eql(args[1], "cp")) {
        const at = object(alloc, args[3]) orelse return usage();
        const n = try count(alloc, dir);
        if (try failAt(alloc, dir)) |k| {
            if (k == n) return .{ .code = 1, .stderr = try std.fmt.allocPrint(alloc, "fake aws: upload {d} fails, as the test asked\n", .{n}) };
        }
        const bytes = try cwd.readFileAlloc(alloc, args[2], 1 << 30);
        try dir.makePath(std.fs.path.dirname(at).?);
        try dir.writeFile(.{ .sub_path = at, .data = bytes });
        return .{ .code = 0 };
    }
    if (args.len >= 3 and eql(args[0], "s3") and eql(args[1], "rm")) {
        const at = object(alloc, args[2]) orelse return usage();
        dir.deleteFile(at) catch |e| switch (e) {
            error.FileNotFound => {},
            else => return e,
        };
        return .{ .code = 0 };
    }
    if (args.len >= 2 and eql(args[0], "cloudfront") and eql(args[1], "create-invalidation")) return .{ .code = 0, .stdout = "I1\n" };
    return usage();
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn usage() Ran {
    return .{ .code = 2, .stderr = "fake aws: not a call this fake answers\n" };
}

/// `s3://<b>/<k>` as the path `s3/<b>/<k>` of the fake's directory, or null when `url` is not that.
fn object(alloc: Allocator, url: []const u8) ?[]const u8 {
    const prefix = "s3://";
    if (!std.mem.startsWith(u8, url, prefix)) return null;
    const rest = url[prefix.len..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    if (slash == 0 or slash + 1 == rest.len) return null;
    return std.fmt.allocPrint(alloc, "s3/{s}", .{rest}) catch null;
}

fn appendLog(alloc: Allocator, dir: std.fs.Dir, args: []const []const u8) !void {
    const old = dir.readFileAlloc(alloc, "log", 1 << 30) catch |e| switch (e) {
        error.FileNotFound => "",
        else => return e,
    };
    const line = try std.mem.join(alloc, " ", args);
    try dir.writeFile(.{ .sub_path = "log", .data = try std.mem.concat(alloc, u8, &.{ old, line, "\n" }) });
}

/// The number of this upload: one more than the uploads seen before, written back.
fn count(alloc: Allocator, dir: std.fs.Dir) !u64 {
    const n = (try number(alloc, dir, "uploads") orelse 0) + 1;
    try dir.writeFile(.{ .sub_path = "uploads", .data = try std.fmt.allocPrint(alloc, "{d}\n", .{n}) });
    return n;
}

fn failAt(alloc: Allocator, dir: std.fs.Dir) !?u64 {
    return number(alloc, dir, "fail-upload");
}

/// The number in the file `name` of `dir`, or null when there is no such file.
fn number(alloc: Allocator, dir: std.fs.Dir, name: []const u8) !?u64 {
    const text = dir.readFileAlloc(alloc, name, 64) catch |e| switch (e) {
        error.FileNotFound => return null,
        else => return e,
    };
    return try std.fmt.parseInt(u64, std.mem.trim(u8, text, " \n"), 10);
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const argv = std.process.argsAlloc(alloc) catch return 3;
    var dir = std.fs.cwd().openDir(std.fs.path.dirname(argv[0]) orelse ".", .{}) catch return 3;
    defer dir.close();
    const args = alloc.alloc([]const u8, argv.len - 1) catch return 3;
    for (argv[1..], args) |a, *b| b.* = a;
    const got = run(alloc, dir, std.fs.cwd(), args) catch |e| {
        std.fs.File.stderr().writeAll(@errorName(e)) catch {};
        return 3;
    };
    std.fs.File.stdout().writeAll(got.stdout) catch return 3;
    std.fs.File.stderr().writeAll(got.stderr) catch return 3;
    return got.code;
}
