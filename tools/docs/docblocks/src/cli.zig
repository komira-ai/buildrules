// SPDX-License-Identifier: Apache-2.0
//! The commands of docblocks (main.zig): their flags, the files they write, what they print and their exit status.
//!
//!     docblocks manifest
//!     docblocks links
//!     docblocks run
//!         Not implemented yet: each prints so and exits 2.
//!     docblocks selftest-refuse --report <file>
//!         Writes to --report the report (report.zig) of one fixed refusal, `selftest_refusal`, prints it as
//!         `<file>:<line>:<code>: <message>` and exits 1: the report path end to end, for the tests of the tool.
//!     docblocks selftest-pass --report <file>
//!         Writes to --report the report of no refusal, `{"refusals":[]}`, prints nothing and exits 0: the same path with nothing found,
//!         for the tests of the tool and for a build that checks that the docblocks it pins runs where its actions run
//!         (`docs_check`, rules/docs/defs.bzl).
//!
//! A flag is `--name value` or `--name=value`; every flag a verb names is required, non-empty and given once, and any other is refused.
//! Everything goes to stdout.
//! Exit status: 0 when the report holds no refusal; 1 when it holds one; 2 on bad usage, a verb not implemented yet, or a report that
//! cannot be written.
//!
//! `flags` is ported from the argument parser of the README examples tool of the project this repository grew out of
//! (tools/build/readme_examples/cli.zig there, Apache-2.0, as this file is): the same grammar, with its allocations returned as
//! `error.OutOfMemory` instead of a panic, and without the optional flags no verb here has.

const std = @import("std");
const report = @import("report.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

const USAGE = "usage: docblocks manifest\n" ++
    "       docblocks links\n" ++
    "       docblocks run\n" ++
    "       docblocks selftest-refuse --report FILE\n" ++
    "       docblocks selftest-pass --report FILE\n";

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docblocks: ", why, "\n", USAGE }) };
}

fn Flags(comptime n: usize) type {
    return union(enum) { values: [n][]const u8, refused: Outcome };
}

/// The value of each flag in `names` (from argv[2]), every one required and non-empty, none twice; or the usage outcome that refuses
/// them.
fn flags(alloc: Allocator, argv: []const []const u8, comptime names: []const []const u8) Allocator.Error!Flags(names.len) {
    var values: [names.len][]const u8 = .{""} ** names.len;
    var seen: [names.len]bool = .{false} ** names.len;
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        var name = a;
        var value: []const u8 = "";
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            name = a[0..eq];
            value = a[eq + 1 ..];
        } else if (i + 1 < argv.len) {
            value = argv[i + 1];
            i += 1;
        } else {
            return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} needs a value", .{a})) };
        }
        const found: ?usize = blk: {
            inline for (names, 0..) |n, k| {
                if (std.mem.startsWith(u8, name, "--") and std.mem.eql(u8, name[2..], n)) break :blk k;
            }
            break :blk null;
        };
        const k = found orelse return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "unknown flag {s}", .{name})) };
        if (seen[k]) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} given twice", .{name})) };
        seen[k] = true;
        values[k] = value;
    }
    inline for (names, 0..) |n, k| {
        if (!seen[k] or values[k].len == 0) return .{ .refused = try usage(alloc, "--" ++ n ++ " is required") };
    }
    return .{ .values = values };
}

/// The refusal `selftest-refuse` writes.
pub const selftest_refusal = report.Refusal{
    .file = "tools/docs/docblocks/selftest.md",
    .line = 1,
    .code = "selftest",
    .message = "the refusal selftest-refuse writes",
};

/// Writes the report of `refusals` to `path` (relative to `dir`) and returns the outcome of a verb that found them: their lines and exit 1,
/// or exit 0 and nothing printed when there are none. Sorts `refusals` (report.render). A refusal that names a file by an absolute path,
/// or a file that cannot be written, is exit 2 and no report.
pub fn writeReport(alloc: Allocator, dir: std.fs.Dir, path: []const u8, refusals: []report.Refusal) Allocator.Error!Outcome {
    const bytes = report.render(alloc, refusals) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        error.AbsolutePath => return .{ .code = 2, .stdout = "docblocks: a refusal names its file by an absolute path; a report names files relative to the repository\n" },
        error.InvalidUtf8 => return .{ .code = 2, .stdout = "docblocks: a refusal holds text that is not UTF-8; a report is JSON, which is UTF-8\n" },
    };
    dir.writeFile(.{ .sub_path = path, .data = bytes }) catch |e| {
        return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: cannot write {s}: {s}\n", .{ path, @errorName(e) }) };
    };
    return .{ .code = report.exitCode(refusals), .stdout = try report.lines(alloc, refusals) };
}

fn selftestRefuse(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{"report"})) {
        .values => |v| v,
        .refused => |o| return o,
    };
    var refusals = [_]report.Refusal{selftest_refusal};
    return writeReport(alloc, dir, v[0], &refusals);
}

fn selftestPass(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{"report"})) {
        .values => |v| v,
        .refused => |o| return o,
    };
    var none = [_]report.Refusal{};
    return writeReport(alloc, dir, v[0], &none);
}

fn notImplemented(alloc: Allocator, verb: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: {s} is not implemented\n", .{verb}) };
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    const verb = argv[1];
    if (std.mem.eql(u8, verb, "manifest") or std.mem.eql(u8, verb, "links") or std.mem.eql(u8, verb, "run")) return notImplemented(alloc, verb);
    if (std.mem.eql(u8, verb, "selftest-refuse")) return selftestRefuse(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "selftest-pass")) return selftestPass(alloc, dir, argv);
    return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{verb}));
}
