// SPDX-License-Identifier: Apache-2.0
//! repro_variant: a fixture of the tests of docs_site's `:<name>_repro` (rules/docs/defs.bzl, `docs_repro`), written by hand and never
//! shipped: docsite (cli.zig) with a defect that makes its output depend on something other than the bytes of its tree, chosen by a
//! flag of this program alone. The shipped docsite has no such flag.
//!
//!     repro_variant --fault FAULT <the arguments of docsite>
//!
//! runs docsite with the arguments after FAULT, and when that was a `render` that wrote the site (exit 0), adds to --out:
//!
//!     none           nothing: the site docsite writes, byte for byte
//!     map-order      files.txt, the path of each file of the site one a line, in the order of a hash map keyed by where the file was
//!                    written (its path under --out as given), so the order follows the --out it was given
//!     absolute-path  a comment at the end of index.html, `<!-- rendered into <the absolute path of --out> -->`
//!     clock          a comment at the end of sitemap.xml, `<!-- rendered at <ns> -->`, the clock's time in nanoseconds when the
//!                    program started (main reads it; the tests give `run` a time of their own)
//!
//! Any other verb, and a render that refused, is docsite's outcome unchanged. Exit status: docsite's; 2 when the command line has no
//! `--fault FAULT` first, FAULT is none of the above, or a file of the site cannot be read or written.

const std = @import("std");
const cli = @import("cli.zig");
const Allocator = std.mem.Allocator;

pub const Fault = enum { none, @"map-order", @"absolute-path", clock };

const USAGE = "usage: repro_variant --fault none|map-order|absolute-path|clock <docsite arguments>\n";

fn refused(alloc: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!cli.Outcome {
    return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "repro_variant: " ++ fmt ++ "\n" ++ USAGE, args) };
}

/// The value of --out in docsite's arguments (`--out DIR` or `--out=DIR`); docsite refused a render without one, so it is there.
fn outOf(argv: []const []const u8) []const u8 {
    for (argv, 0..) |a, i| {
        if (std.mem.startsWith(u8, a, "--out=")) return a["--out=".len..];
        if (std.mem.eql(u8, a, "--out") and i + 1 < argv.len) return argv[i + 1];
    }
    unreachable;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Appends `text` to the file `name` of `dir`.
fn append(dir: std.fs.Dir, name: []const u8, text: []const u8) !void {
    var f = try dir.openFile(name, .{ .mode = .write_only });
    defer f.close();
    try f.seekFromEnd(0);
    try f.writeAll(text);
}

/// files.txt in the order of a hash map keyed by `<out>/<path>`: the files sorted first, so the order is the map's alone.
fn mapOrder(alloc: Allocator, dir: std.fs.Dir, out: []const u8) !void {
    var paths = std.ArrayList([]const u8).empty;
    var walker = try dir.walk(alloc);
    defer walker.deinit();
    while (try walker.next()) |e| {
        if (e.kind == .file) try paths.append(alloc, try alloc.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, paths.items, {}, lessThan);
    var written = std.StringHashMap([]const u8).init(alloc);
    for (paths.items) |p| try written.put(try std.fs.path.join(alloc, &.{ out, p }), p);
    var text = std.ArrayList(u8).empty;
    var it = written.iterator();
    while (it.next()) |e| try text.appendSlice(alloc, try std.mem.concat(alloc, u8, &.{ e.value_ptr.*, "\n" }));
    try dir.writeFile(.{ .sub_path = "files.txt", .data = text.items });
}

/// `repro_variant <argv[1..]>` in `cwd`; `now_ns` is the clock's time the clock fault writes.
pub fn run(alloc: Allocator, cwd: std.fs.Dir, argv: []const []const u8, now_ns: i128) !cli.Outcome {
    if (argv.len < 3 or !std.mem.eql(u8, argv[1], "--fault")) return refused(alloc, "the first argument is --fault FAULT", .{});
    const fault = std.meta.stringToEnum(Fault, argv[2]) orelse return refused(alloc, "unknown fault `{s}`", .{argv[2]});
    const docsite = try std.mem.concat(alloc, []const u8, &.{ &.{"docsite"}, argv[3..] });
    const outcome = try cli.run(alloc, cwd, docsite);
    if (outcome.code != 0 or !std.mem.eql(u8, docsite[1], "render")) return outcome;
    const out = outOf(docsite);
    var dir = try cwd.openDir(out, .{ .iterate = true });
    defer dir.close();
    switch (fault) {
        .none => {},
        .@"map-order" => try mapOrder(alloc, dir, out),
        .@"absolute-path" => try append(dir, "index.html", try std.fmt.allocPrint(alloc, "<!-- rendered into {s} -->\n", .{try cwd.realpathAlloc(alloc, out)})),
        .clock => try append(dir, "sitemap.xml", try std.fmt.allocPrint(alloc, "<!-- rendered at {d} -->\n", .{now_ns})),
    }
    return outcome;
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const now_ns = std.time.nanoTimestamp();
    const raw = std.process.argsAlloc(alloc) catch return 2;
    const argv = alloc.alloc([]const u8, raw.len) catch return 2;
    for (raw, argv) |r, *a| a.* = r;
    const out = run(alloc, std.fs.cwd(), argv, now_ns) catch return 2;
    std.fs.File.stdout().writeAll(out.stdout) catch return 2;
    return out.code;
}
