// SPDX-License-Identifier: Apache-2.0
//! The bundle `docsite publish-script` writes from a site render wrote (cli.zig): everything the owner needs to publish it, and nothing
//! that names where.
//!
//!     <out>/site/<path>          each file of the site, byte for byte
//!     <out>/manifest.tsv         a line `<path>\t<size>\t<sha256>` for each, in the order of the paths' bytes
//!     <out>/publish_<name>.sh    the held script (publish_script.zig), mode 0755
//!
//! The script reads the bucket and the distribution from a target file the owner gives it by flag; the bundle holds neither, nor any
//! endpoint or key. A bundle kept is a rollback: its manifest given to a later script publishes its site again.
//!
//! Every file under the site is read before anything is written. A path the script and S3 would not read alike (a byte other than a
//! letter, a digit or `._~-/`), a path under `_publish/` (where the script keeps the live manifest) and a site of no file are refused,
//! and nothing is written. What is written depends on the bytes of the site alone: not on where it or `out` is, the order the
//! directory lists its files in, the clock or the user.

const std = @import("std");
const script = @import("publish_script.zig");
const Allocator = std.mem.Allocator;

/// A file larger than this is not read: the site's own are at most a page or an example file (dist.zig, `max_page_bytes`).
pub const max_file = 256 << 20;

/// The directory of the bucket the script keeps the live manifest in, which no path of a site may be under.
pub const reserved = "_publish/";

pub const Outcome = union(enum) {
    written,
    /// The site cannot be published, one line per refusal (exit 1); nothing is written.
    refused: []const []const u8,
    /// A file cannot be read or written (exit 2). Every file is read before anything is written; what was written before a file
    /// that cannot be written stays.
    failed: []const u8,
};

const File = struct { path: []const u8, bytes: []const u8 };

/// Reads every file under `dist` (opened with `.iterate = true`, named `dist_name` in a message) and writes the bundle of the site
/// `name` into `out` (named `out_name`). Allocates from `alloc` and frees nothing: give it an arena.
pub fn write(alloc: Allocator, dist: std.fs.Dir, dist_name: []const u8, out: std.fs.Dir, out_name: []const u8, name: []const u8) Allocator.Error!Outcome {
    var doing: []const u8 = "";
    var files: std.ArrayList(File) = .empty;
    read(alloc, dist, dist_name, &doing, &files) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .failed = try std.fmt.allocPrint(alloc, "{s}: {s}", .{ doing, @errorName(e) }) },
    };
    std.mem.sort(File, files.items, {}, lessThan);
    var refused: std.ArrayList([]const u8) = .empty;
    for (files.items) |f| {
        if (try refusal(alloc, f.path)) |why| try refused.append(alloc, why);
    }
    if (files.items.len == 0) try refused.append(alloc, try std.fmt.allocPrint(alloc, "publish-empty: {s} holds no file", .{dist_name}));
    if (refused.items.len > 0) return .{ .refused = refused.items };
    const tsv = try manifest(alloc, files.items);
    const sh = try script.text(alloc, name);
    put(alloc, out, out_name, files.items, tsv, name, sh, &doing) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .failed = try std.fmt.allocPrint(alloc, "{s}: {s}", .{ doing, @errorName(e) }) },
    };
    return .written;
}

/// The manifest of `files` (in the order given): `<path>\t<size>\t<sha256>\n` each.
fn manifest(alloc: Allocator, files: []const File) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (files) |f| {
        var sum: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(f.bytes, &sum, .{});
        try out.print(alloc, "{s}\t{d}\t{s}\n", .{ f.path, f.bytes.len, &std.fmt.bytesToHex(sum, .lower) });
    }
    return out.items;
}

/// Every file under `dist` into `files`, read whole; a link is read as the file it names. `doing` holds what was being done when an
/// error is returned, the start of the message: `cannot read <dist>` while the walk steps on, `cannot read <dist>/<path>` while a
/// file is read.
fn read(alloc: Allocator, dist: std.fs.Dir, dist_name: []const u8, doing: *[]const u8, files: *std.ArrayList(File)) !void {
    var walker = try dist.walk(alloc);
    defer walker.deinit();
    const walking = try std.fmt.allocPrint(alloc, "cannot read {s}", .{dist_name});
    while (true) {
        doing.* = walking;
        const entry = try walker.next() orelse return;
        if (entry.kind == .directory) continue;
        const path = try alloc.dupe(u8, entry.path);
        doing.* = try std.fmt.allocPrint(alloc, "cannot read {s}/{s}", .{ dist_name, path });
        const bytes = try entry.dir.readFileAlloc(alloc, entry.basename, max_file);
        try files.append(alloc, .{ .path = path, .bytes = bytes });
    }
}

/// Why the script cannot publish `path`, or null.
fn refusal(alloc: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
    for (path) |c| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '_', '~', '-', '/' => {},
        else => return try std.fmt.allocPrint(alloc, "publish-path: {s}: holds a byte other than a letter, a digit or ._~-/, which a URL, an S3 key and the script would not read alike", .{path}),
    };
    if (std.mem.startsWith(u8, path, reserved)) return try std.fmt.allocPrint(alloc, "publish-reserved: {s}: is under {s}, where the script keeps the live manifest", .{ path, reserved });
    return null;
}

/// Writes the bundle into `out`: the files under site/, then manifest.tsv, then the script. `doing` as for `read`.
fn put(alloc: Allocator, out: std.fs.Dir, out_name: []const u8, files: []const File, tsv: []const u8, name: []const u8, sh: []const u8, doing: *[]const u8) !void {
    for (files) |f| {
        const sub = try std.fmt.allocPrint(alloc, "site/{s}", .{f.path});
        doing.* = try std.fmt.allocPrint(alloc, "cannot write {s}/{s}", .{ out_name, sub });
        try out.makePath(std.fs.path.dirname(sub).?);
        try out.writeFile(.{ .sub_path = sub, .data = f.bytes });
    }
    doing.* = try std.fmt.allocPrint(alloc, "cannot write {s}/manifest.tsv", .{out_name});
    try out.writeFile(.{ .sub_path = "manifest.tsv", .data = tsv });
    const file = try std.fmt.allocPrint(alloc, "publish_{s}.sh", .{name});
    doing.* = try std.fmt.allocPrint(alloc, "cannot write {s}/{s}", .{ out_name, file });
    try out.writeFile(.{ .sub_path = file, .data = sh, .flags = .{ .mode = 0o755 } });
}

fn lessThan(_: void, a: File, b: File) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}
