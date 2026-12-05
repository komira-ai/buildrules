// SPDX-License-Identifier: Apache-2.0
//! The commands of docsite (main.zig): their flags, the files they read and write, what they print and their exit status.
//!
//!     docsite render --docs <docs.toml> --page <page> --out <file>
//!         Writes the HTML of the page (render.zig) to --out and prints nothing. --docs is the docs.toml of the tree the page is in: its
//!         directory is the root the page is named from, so --page is a relative path from there that holds no `..`. --docs and --out are
//!         paths from the working directory, relative or absolute. The HTML depends on the page's bytes alone: not on where the tree is,
//!         the order of the flags, the clock or the user. A diagram of the page that cannot be drawn (render.zig, diagram.zig) refuses
//!         the page: its message is printed and nothing is written.
//!
//! A flag is `--name value` or `--name=value`; every flag a verb names is required, non-empty and given once, and any other is refused.
//! Everything goes to stdout. Exit status: 0 when the page was written; 1 when a diagram of the page is refused; 2 on bad usage, a --docs
//! or --page that cannot be read, or an --out that cannot be written. Every setting is a flag; no environment variable is read.
//!
//! `flags` is docblocks' flag parser (tools/docs/docblocks/src/cli.zig), the same grammar and the same messages.

const std = @import("std");
const render = @import("render.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

/// A page larger than this is not read (exit 2).
pub const max_page_bytes = 16 << 20;

const USAGE = "usage: docsite render --docs FILE --page FILE --out FILE\n";

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docsite: ", why, "\n", USAGE }) };
}

fn failed(alloc: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docsite: " ++ fmt ++ "\n", args) };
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

/// `path` is relative and holds no `..` segment.
fn insideTree(path: []const u8) bool {
    if (std.fs.path.isAbsolute(path)) return false;
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |s| {
        if (std.mem.eql(u8, s, "..")) return false;
    }
    return true;
}

fn renderVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{ "docs", "page", "out" })) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const docs, const page, const out = v;
    if (!insideTree(page)) return usage(alloc, try std.fmt.allocPrint(alloc, "--page {s} is not a relative path inside the tree of --docs", .{page}));
    var root = dir.openDir(std.fs.path.dirname(docs) orelse ".", .{}) catch |e| return failed(alloc, "cannot read {s}: {s}", .{ docs, @errorName(e) });
    defer root.close();
    root.access(std.fs.path.basename(docs), .{}) catch |e| return failed(alloc, "cannot read {s}: {s}", .{ docs, @errorName(e) });
    const bytes = root.readFileAlloc(alloc, page, max_page_bytes) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return failed(alloc, "cannot read {s}: {s}", .{ page, @errorName(e) }),
    };
    const html = switch (try render.html(alloc, page, bytes)) {
        .html => |h| h,
        .refused => |why| return .{ .code = 1, .stdout = try std.fmt.allocPrint(alloc, "docsite: {s}\n", .{why}) },
    };
    dir.writeFile(.{ .sub_path = out, .data = html }) catch |e| return failed(alloc, "cannot write {s}: {s}", .{ out, @errorName(e) });
    return .{ .code = 0, .stdout = "" };
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    const verb = argv[1];
    if (std.mem.eql(u8, verb, "render")) return renderVerb(alloc, dir, argv);
    return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{verb}));
}
