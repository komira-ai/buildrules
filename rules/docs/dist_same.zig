//! dist_same: the check of `:<name>_repro` (defs.bzl, `docs_repro`; README.md, "docs_site"): the site rendered twice, from two copies
//! of its tree at two paths into two directories, is the same both times.
//!
//!     dist_same --first DIR --second DIR --out FILE
//!
//! Walks both directories and holds them to each other: the same paths, each a file in both or a directory in both, and each file the
//! same bytes. When they are, FILE is written: the path of each file, sorted, one a line. When they are not, nothing is written, and
//! each difference is one line on stderr, in the order of the paths, then one line that says what it means:
//!
//!     docs_repro: <path>: in the first render only
//!     docs_repro: <path>: in the second render only
//!     docs_repro: <path>: a directory in the first render and a file in the second
//!     docs_repro: <path>: the two renders differ at byte <n> (<a> and <b> bytes)
//!     docs_repro: <path>: a sym_link in both renders; a site holds files and directories alone
//!
//! A path is relative to the directory, `/` between its parts, and paths are in the order of their bytes. Byte <n> counts from 1; a
//! file that is the start of the other differs at the byte after its end. The kind of an entry is the one the directory listing gives.
//!
//! Exit status: 0 the same (FILE written); 1 a difference; 2 bad usage, a directory that cannot be opened or a FILE that cannot be
//! written, and an error of the system (out of memory, a directory or file that cannot be read), which `main` names. Every setting is
//! a flag; no environment variable is read.
//!
//! `main` gathers the arguments and calls `entry` with the working directory, which holds everything else; the tests call `entry` as
//! main does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Kind = std.fs.Dir.Entry.Kind;

const usage_text = "usage: dist_same --first DIR --second DIR --out FILE\n";

/// What the run comes to: the exit status and what to write to stderr (empty when it passed).
pub const Outcome = struct { code: u8, message: []const u8 };

fn usage(a: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = 2, .message = try std.fmt.allocPrint(a, "dist_same: " ++ fmt ++ "\n" ++ usage_text, args) };
}

fn fail(a: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = 2, .message = try std.fmt.allocPrint(a, "dist_same: " ++ fmt ++ "\n", args) };
}

const flag_names = [_][]const u8{ "--first", "--second", "--out" };

const Flags = struct { first: []const u8, second: []const u8, out: []const u8 };

const Parsed = union(enum) { flags: Flags, refused: Outcome };

/// `--first`, `--second` and `--out`, each given once with a value that is not empty; nothing else.
fn parse(a: Allocator, args: []const []const u8) Allocator.Error!Parsed {
    var values: [flag_names.len]?[]const u8 = .{null} ** flag_names.len;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const flag = args[i];
        const at = for (flag_names, 0..) |n, k| {
            if (std.mem.eql(u8, flag, n)) break k;
        } else return .{ .refused = try usage(a, "unknown argument `{s}`", .{flag}) };
        if (i + 1 == args.len) return .{ .refused = try usage(a, "`{s}` has no value", .{flag}) };
        if (values[at] != null) return .{ .refused = try usage(a, "`{s}` is given twice", .{flag}) };
        if (args[i + 1].len == 0) return .{ .refused = try usage(a, "`{s}` is empty", .{flag}) };
        values[at] = args[i + 1];
    }
    for (flag_names, values) |n, v| {
        if (v == null) return .{ .refused = try usage(a, "`{s}` is required", .{n}) };
    }
    return .{ .flags = .{ .first = values[0].?, .second = values[1].?, .out = values[2].? } };
}

/// An entry under a render: its path from the render's directory and its kind.
const Item = struct { path: []const u8, kind: Kind };

fn byPath(_: void, x: Item, y: Item) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

/// Every entry under `dir`, sorted by path (the listing's own order is the file system's).
fn collect(a: Allocator, dir: std.fs.Dir) ![]Item {
    var items = std.ArrayList(Item).empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| try items.append(a, .{ .path = try a.dupe(u8, e.path), .kind = e.kind });
    std.mem.sort(Item, items.items, {}, byPath);
    return items.items;
}

fn kindName(k: Kind) []const u8 {
    return switch (k) {
        .file => "file",
        .directory => "directory",
        else => @tagName(k),
    };
}

/// The differences found, one line each, and the files that are the same in both renders, one path a line. Each list has room for
/// one line per entry of both renders, made once (`reserve`), so adding a line allocates only its text.
const Report = struct {
    a: Allocator,
    lines: std.ArrayList([]const u8) = .empty,
    listing: std.ArrayList([]const u8) = .empty,

    fn reserve(r: *Report, n: usize) Allocator.Error!void {
        try r.lines.ensureTotalCapacity(r.a, n);
        try r.listing.ensureTotalCapacity(r.a, n);
    }

    fn add(r: *Report, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        r.lines.appendAssumeCapacity(try std.fmt.allocPrint(r.a, "docs_repro: " ++ fmt ++ "\n", args));
    }

    fn same(r: *Report, path: []const u8) Allocator.Error!void {
        r.listing.appendAssumeCapacity(try std.mem.concat(r.a, u8, &.{ path, "\n" }));
    }
};

/// The bytes of `path` in each render, held to each other.
fn compareFile(r: *Report, first: std.fs.Dir, second: std.fs.Dir, path: []const u8) !void {
    const x = try first.readFileAlloc(r.a, path, std.math.maxInt(usize));
    const y = try second.readFileAlloc(r.a, path, std.math.maxInt(usize));
    if (std.mem.indexOfDiff(u8, x, y)) |at| {
        try r.add("{s}: the two renders differ at byte {d} ({d} and {d} bytes)", .{ path, at + 1, x.len, y.len });
    } else {
        try r.same(path);
    }
}

/// The two sorted listings walked side by side: a path in one alone, a path of two kinds, and each file in both, compared.
fn compare(r: *Report, first: std.fs.Dir, second: std.fs.Dir, xs: []const Item, ys: []const Item) !void {
    try r.reserve(xs.len + ys.len);
    var i: usize = 0;
    var j: usize = 0;
    while (i < xs.len or j < ys.len) {
        if (j == ys.len or (i < xs.len and std.mem.lessThan(u8, xs[i].path, ys[j].path))) {
            try r.add("{s}: in the first render only", .{xs[i].path});
            i += 1;
            continue;
        }
        if (i == xs.len or std.mem.lessThan(u8, ys[j].path, xs[i].path)) {
            try r.add("{s}: in the second render only", .{ys[j].path});
            j += 1;
            continue;
        }
        const x = xs[i];
        const y = ys[j];
        i += 1;
        j += 1;
        if (x.kind != y.kind) {
            try r.add("{s}: a {s} in the first render and a {s} in the second", .{ x.path, kindName(x.kind), kindName(y.kind) });
            continue;
        }
        switch (x.kind) {
            .directory => {},
            .file => try compareFile(r, first, second, x.path),
            else => try r.add("{s}: a {s} in both renders; a site holds files and directories alone", .{ x.path, kindName(x.kind) }),
        }
    }
}

/// The run, with the arguments after the program's name; `--first`, `--second` and `--out` are paths from `cwd`. Allocates from `a`
/// and frees nothing: `main` gives it an arena. An error is one of the system's (out of memory, a directory or file that cannot be
/// read): `main` reports it and exits 2.
pub fn entry(a: Allocator, cwd: std.fs.Dir, args: []const []const u8) !Outcome {
    const flags = switch (try parse(a, args)) {
        .flags => |f| f,
        .refused => |o| return o,
    };
    var first = cwd.openDir(flags.first, .{ .iterate = true }) catch |e| return fail(a, "cannot open the first render `{s}`: {s}", .{ flags.first, @errorName(e) });
    defer first.close();
    var second = cwd.openDir(flags.second, .{ .iterate = true }) catch |e| return fail(a, "cannot open the second render `{s}`: {s}", .{ flags.second, @errorName(e) });
    defer second.close();
    var r = Report{ .a = a };
    try compare(&r, first, second, try collect(a, first), try collect(a, second));
    if (r.lines.items.len > 0) {
        const why = try std.fmt.allocPrint(a, "docs_repro: {d} path(s) differ between two renders of the same tree at two paths: the site must depend on the bytes of its tree alone, not on a path, the clock or the order of a map\n", .{r.lines.items.len});
        return .{ .code = 1, .message = try std.mem.concat(a, u8, &.{ try std.mem.concat(a, u8, r.lines.items), why }) };
    }
    cwd.writeFile(.{ .sub_path = flags.out, .data = try std.mem.concat(a, u8, r.listing.items) }) catch |e| return fail(a, "cannot write `{s}`: {s}", .{ flags.out, @errorName(e) });
    return .{ .code = 0, .message = "" };
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    var err_buf: [0]u8 = undefined;
    var err = std.fs.File.stderr().writer(&err_buf);
    const argv = std.process.argsAlloc(a) catch return 2;
    const outcome = entry(a, std.fs.cwd(), argv[1..]) catch |e| {
        err.interface.print("dist_same: {s}\n", .{@errorName(e)}) catch {};
        return 2;
    };
    err.interface.writeAll(outcome.message) catch {};
    return outcome.code;
}
