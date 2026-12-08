// SPDX-License-Identifier: Apache-2.0
//! The command line of skillbundle (main.zig): its verbs, their flags, the report each writes, what it prints and its exit status.
//!
//!     skillbundle assemble --docs FILE --out DIR --report FILE [--page FILE...] [--example-root DIR...] [--cli FILE] [--api DIR]
//!         Writes a skill's bundle and its tarball from docs.toml and the pages (cli_assemble.zig, which says its flags and exits).
//!
//!     skillbundle validate DIR --tarball FILE --tarball-again FILE --report FILE
//!         Holds the bundle directory DIR (`.../<name>`) and its tarball to the rules (validate.zig), writes the report to --report and
//!         prints its lines. --tarball is the bundle's tarball; --tarball-again is the tarball a second build of the same inputs wrote, so
//!         that the check of equal bytes is the build's, not this tool's.
//!
//! For `validate`: DIR is the first argument after the verb and does not start with `-`; its last part is the bundle's name, so it is not
//! `.` or `..`. Each flag is `--name value` or `--name=value`, required, not empty and given once; any other is refused. Everything goes to
//! stdout. The report of either verb is the one of docblocks (tools/docs/docblocks/src/report.zig): one line of JSON, sorted, files named
//! relative to the directory that holds the bundle (`validate`) or to the repository (`assemble`). A usage error of either verb prints the
//! usage of both. Exit status: 0 when the report holds no refusal; 1 when it holds one; 2 on bad usage, an input that cannot be read, or a
//! report that cannot be written (a run that exits 2 before the report writes nothing).

const std = @import("std");
const report = @import("docblocks_lib").report;
const cli_assemble = @import("cli_assemble.zig");
const validate = @import("validate.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

const USAGE = "usage: skillbundle assemble --docs FILE --out DIR --report FILE [--page FILE...] [--example-root DIR...] [--cli FILE] [--api DIR]\n" ++
    "       skillbundle validate DIR --tarball FILE --tarball-again FILE --report FILE\n";

/// Bad usage: exit 2, and `why` (its parts joined) and the usage printed. One function for every message, so its one allocation is one
/// branch.
pub fn usage(alloc: Allocator, why: []const []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "skillbundle: ", try std.mem.concat(alloc, u8, why), "\n", USAGE }) };
}

const names = [_][]const u8{ "tarball", "tarball-again", "report" };

/// What the tool does with `argv`, paths read and written relative to `cwd`.
pub fn run(alloc: Allocator, cwd: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, &.{"no verb"});
    if (std.mem.eql(u8, argv[1], "assemble")) return cli_assemble.run(alloc, cwd, argv);
    if (!std.mem.eql(u8, argv[1], "validate")) return usage(alloc, &.{ "unknown verb ", argv[1] });
    if (argv.len < 3 or argv[2].len == 0 or argv[2][0] == '-') return usage(alloc, &.{"validate needs the bundle directory DIR first"});
    const dir = argv[2];
    const base = std.fs.path.basename(dir);
    if (base.len == 0 or std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..")) return usage(alloc, &.{ "DIR ", dir, " does not end in the bundle's name" });
    var values: [names.len]?[]const u8 = .{null} ** names.len;
    var i: usize = 3;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        var name = a;
        var value: ?[]const u8 = null;
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            name = a[0..eq];
            value = a[eq + 1 ..];
        } else if (i + 1 < argv.len) {
            i += 1;
            value = argv[i];
        }
        const k = for (names, 0..) |n, j| {
            if (std.mem.startsWith(u8, name, "--") and std.mem.eql(u8, name[2..], n)) break j;
        } else return usage(alloc, &.{ "unknown flag ", name });
        if (values[k] != null) return usage(alloc, &.{ name, " given twice" });
        const v = value orelse return usage(alloc, &.{ name, " needs a value" });
        if (v.len == 0) return usage(alloc, &.{ name, " needs a value" });
        values[k] = v;
    }
    for (names, values) |n, v| {
        if (v == null) return usage(alloc, &.{ "--", n, " is required" });
    }
    const input: validate.Input = .{ .dir = dir, .tarball = values[0].?, .again = values[1].? };
    const refusals = switch (try validate.run(alloc, cwd, input)) {
        .checked => |r| r,
        .unreadable => |why| return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "skillbundle: ", why, "\n" }) },
    };
    return writeReport(alloc, cwd, values[2].?, refusals);
}

/// Writes the report of `refusals` to `path` and returns the outcome: their lines and exit 1, or nothing printed and exit 0 when there
/// are none. A file that cannot be written is exit 2.
pub fn writeReport(alloc: Allocator, cwd: std.fs.Dir, path: []const u8, refusals: []report.Refusal) Allocator.Error!Outcome {
    const bytes = report.render(alloc, refusals) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        // Both verbs name every file by a relative path, but a file name (of the bundle, or the --docs of assemble) or a link in a body
        // need not be UTF-8.
        error.AbsolutePath, error.InvalidUtf8 => return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "skillbundle: the report cannot be written: {s}\n", .{@errorName(e)}) },
    };
    cwd.writeFile(.{ .sub_path = path, .data = bytes }) catch |e| {
        return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "skillbundle: cannot write {s}: {s}\n", .{ path, @errorName(e) }) };
    };
    return .{ .code = report.exitCode(refusals), .stdout = try report.lines(alloc, refusals) };
}
