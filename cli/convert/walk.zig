//! The build files below the directories `buildrules convert` is given: every entry named BUCK, PACKAGE, RULES or RULES.defaults, with
//! its kind as the directory listing gives it (a symbolic link is a link, not what it points at).
//!
//! The walk does not follow a symbolic link to a directory, and does not enter a directory named in `pruned` (a version-control store,
//! Buck2's output directory): neither holds a build file of the repository. A DIR given that is a symbolic link is not followed. A
//! directory that cannot be opened or listed, and an entry whose kind the listing does not give, are failures, named; the walk goes on
//! with the others, so one run reports every failure.

const std = @import("std");
const Fs = @import("fs.zig").Fs;
const Allocator = std.mem.Allocator;

/// The name of the copy of each Buck2 file: RULES of BUCK, RULES.defaults of PACKAGE.
pub const pairs = [_]struct { buck2: []const u8, rules: []const u8 }{
    .{ .buck2 = "BUCK", .rules = "RULES" },
    .{ .buck2 = "PACKAGE", .rules = "RULES.defaults" },
};

/// The directories the walk does not enter, wherever they are.
pub const pruned = [_][]const u8{ ".git", ".hg", ".jj", "buck-out" };

/// An entry the walk found: its path from the working directory (`a/BUCK`, `BUCK` at the top), its kind, whether it is the Buck2 file of
/// its pair (BUCK, PACKAGE) or the copy (RULES, RULES.defaults), and the path of the other file of the pair, there or not.
pub const Found = struct { path: []const u8, kind: std.fs.File.Kind, buck2: bool, other: []const u8 };

/// A directory the walk could not open or list, and why.
pub const Failure = struct { path: []const u8, message: []const u8 };

pub const Walked = struct {
    /// Sorted by path, each path once (directories given twice, or one inside another, find an entry once).
    found: []const Found,
    failures: []const Failure,

    /// The kind of the entry at `path`, or null when the walk found none there.
    pub fn kindOf(w: Walked, path: []const u8) ?std.fs.File.Kind {
        const i = std.sort.binarySearch(Found, w.found, path, order) orelse return null;
        return w.found[i].kind;
    }
};

/// The entries named as a build file below each of `roots` (paths from `dir`, `.` for `dir` itself), listed through `fs`, made in `a`.
pub fn find(a: Allocator, fs: Fs, dir: std.fs.Dir, roots: []const []const u8) Allocator.Error!Walked {
    var found: std.ArrayList(Found) = .empty;
    var failures: std.ArrayList(Failure) = .empty;
    var stack: std.ArrayList([]const u8) = .empty;
    for (roots) |root| {
        try stack.append(a, root);
        while (stack.pop()) |path| {
            // A DIR that is a symbolic link is not followed either (`NotDir`): it could lead out of the working directory.
            const entries = fs.list(fs.ctx, a, dir, path) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                try failures.append(a, .{ .path = path, .message = try std.fmt.allocPrint(a, "cannot list the directory: {s}", .{@errorName(e)}) });
                continue;
            };
            for (entries) |entry| {
                // A file system that does not say what an entry is would have the walk pass over a directory without a word.
                if (entry.kind == .unknown) {
                    try failures.append(a, .{ .path = path, .message = try std.fmt.allocPrint(a, "the listing does not say what {s} is", .{entry.name}) });
                    continue;
                }
                // The path of the entry and of its directory, `a/` (nothing at the top).
                const up = if (std.mem.eql(u8, path, ".")) "" else try std.mem.concat(a, u8, &.{ path, "/" });
                const at = try std.mem.concat(a, u8, &.{ up, entry.name });
                for (pairs) |p| {
                    if (std.mem.eql(u8, entry.name, p.buck2)) try found.append(a, .{ .path = at, .kind = entry.kind, .buck2 = true, .other = try std.mem.concat(a, u8, &.{ up, p.rules }) });
                    if (std.mem.eql(u8, entry.name, p.rules)) try found.append(a, .{ .path = at, .kind = entry.kind, .buck2 = false, .other = try std.mem.concat(a, u8, &.{ up, p.buck2 }) });
                }
                if (entry.kind == .directory and !isPruned(entry.name)) try stack.append(a, at);
            }
        }
    }
    std.mem.sort(Found, found.items, {}, lessThan);
    // Equal paths are next to each other once sorted; keep the first of each.
    var kept: usize = 0;
    for (found.items) |f| {
        if (kept > 0 and std.mem.eql(u8, found.items[kept - 1].path, f.path)) continue;
        found.items[kept] = f;
        kept += 1;
    }
    return .{ .found = found.items[0..kept], .failures = failures.items };
}

fn isPruned(name: []const u8) bool {
    for (pruned) |p| if (std.mem.eql(u8, name, p)) return true;
    return false;
}

fn lessThan(_: void, x: Found, y: Found) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

fn order(path: []const u8, f: Found) std.math.Order {
    return std.mem.order(u8, path, f.path);
}
