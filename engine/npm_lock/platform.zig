//! The platform choice (docs/design/npm-from-package-lock.md, section 4, Platforms): the entries of a read lockfile that one target
//! platform installs, chosen by each entry's `os`, `cpu` and `libc` with npm's rules.
//!
//! - A value matches a list when it matches none of the list's `!name` items and, if the list has plain names, one of them; a list that is
//!   `["any"]` matches every value, as in npm. `libc` is checked on Linux only.
//! - A package from a tarball (a registry or bundled entry) the platform excludes is left out when it is `optional`, and refused when it is
//!   not. The root, the workspace members and the links to them are not checked and never left out: npm installs them on every platform.
//! - The entries reachable only through left-out entries go too. An edge goes from an entry to each name of its dependency maps, resolved
//!   as Node resolves it from the entry's path (its own `node_modules`, then each directory above it), and from a package from a tarball to
//!   each package below its directory. An entry reached from a left-out entry is left out unless an entry that is kept depends on it, or,
//!   for an entry nothing depends on, the package it is below is kept.

const std = @import("std");
const npm = @import("npm_lock.zig");
const Allocator = std.mem.Allocator;

/// A target platform in npm's names.
const Platform = struct {
    /// npm's `os`.
    system: []const u8,
    cpu: []const u8,
    /// null where npm does not check `libc`: every os but Linux.
    libc: ?[]const u8,
};

/// The platforms of this repository (docs/design/npm-from-package-lock.md, section 4), by name.
const platforms = [_]struct { name: []const u8, platform: Platform }{
    .{ .name = "linux-arm64", .platform = .{ .system = "linux", .cpu = "arm64", .libc = "glibc" } },
    .{ .name = "linux-x86_64", .platform = .{ .system = "linux", .cpu = "x64", .libc = "glibc" } },
    .{ .name = "macos-arm64", .platform = .{ .system = "darwin", .cpu = "arm64", .libc = null } },
};

/// The names of the platforms `choose` knows, in the order of their table: what it can be asked for without the refusal of a platform
/// with no row.
pub const names = blk: {
    var out: [platforms.len][]const u8 = undefined;
    for (platforms, &out) |p, *n| n.* = p.name;
    const done = out;
    break :blk done;
};

/// What `choose` gives: the entries the platform installs, or every refusal.
pub const Choice = union(enum) {
    /// The entries chosen, the root and the members among them, in the order of the lock.
    entries: []const npm.Entry,
    /// The messages: the refusal of a platform with no row, or of each excluded entry that is not optional, in the order of the lock. One
    /// that names an entry starts with `package-lock.json: packages["<path>"]: `.
    refused: []const []const u8,
};

/// The entries of `lock` that the target platform named `platform_name` installs. Everything is allocated with `a` and freed by its owner
/// as one: pass an arena.
pub fn choose(a: Allocator, lock: npm.Lock, platform_name: []const u8) Allocator.Error!Choice {
    const platform = for (platforms) |p| {
        if (std.mem.eql(u8, p.name, platform_name)) break p.platform;
    } else {
        const message = try std.mem.concat(a, u8, &.{ "npm_modules: the target platform ", platform_name, " has no npm os, cpu and libc" });
        return .{ .refused = try a.dupe([]const u8, &.{message}) };
    };
    const entries = lock.entries;
    var refusals: std.ArrayList([]const u8) = .empty;
    // `fixed`: excluded by the platform, left out whatever else holds. `out`: left out.
    const fixed = try a.alloc(bool, entries.len);
    const out = try a.alloc(bool, entries.len);
    for (entries, fixed) |e, *f| {
        f.* = false;
        if (!downloaded(e.kind)) continue;
        const fields = [_]struct { name: []const u8, list: []const []const u8, value: ?[]const u8 }{
            .{ .name = "os", .list = e.os_list, .value = platform.system },
            .{ .name = "cpu", .list = e.cpu_list, .value = platform.cpu },
            .{ .name = "libc", .list = e.libc_list, .value = platform.libc },
        };
        for (fields) |field| {
            const value = field.value orelse continue;
            if (matches(value, field.list)) continue;
            f.* = true;
            if (!e.optional) try refusals.append(a, try needs(a, e.path, field.name, field.list));
        }
    }
    if (refusals.items.len > 0) return .{ .refused = refusals.items };
    @memcpy(out, fixed);

    const edges = try edgesOf(a, entries);
    // Whether an entry has an edge from a dependency map: then only a dependency keeps it, not the package it is below.
    const depended = try a.alloc(bool, entries.len);
    @memset(depended, false);
    for (edges) |edge| {
        if (!edge.below) depended[edge.to] = true;
    }
    // The entries reached from the left-out ones.
    var changed = true;
    while (changed) {
        changed = false;
        for (edges) |edge| {
            if (out[edge.from] and !out[edge.to] and downloaded(entries[edge.to].kind)) {
                out[edge.to] = true;
                changed = true;
            }
        }
    }
    // Then each reached entry that a kept entry depends on, or that nothing depends on and is below a kept package, is kept, until none is.
    changed = true;
    while (changed) {
        changed = false;
        for (edges) |edge| {
            if (out[edge.to] and !fixed[edge.to] and !out[edge.from] and !(edge.below and depended[edge.to])) {
                out[edge.to] = false;
                changed = true;
            }
        }
    }
    var chosen: std.ArrayList(npm.Entry) = .empty;
    for (entries, out) |e, o| {
        if (!o) try chosen.append(a, e);
    }
    return .{ .entries = chosen.items };
}

/// Whether `value` matches `list`, by npm's rule (npm-install-checks' `checkList`).
fn matches(value: []const u8, list: []const []const u8) bool {
    if (list.len == 1 and std.mem.eql(u8, list[0], "any")) return true;
    var plain = false;
    var match = false;
    for (list) |item| {
        if (std.mem.startsWith(u8, item, "!")) {
            if (std.mem.eql(u8, item[1..], value)) return false;
        } else {
            plain = true;
            match = match or std.mem.eql(u8, item, value);
        }
    }
    return match or !plain;
}

/// The refusal of the entry at `path`, which is not optional and whose `field` excludes the platform.
fn needs(a: Allocator, path: []const u8, field: []const u8, list: []const []const u8) Allocator.Error![]const u8 {
    const items = try std.mem.join(a, "\", \"", list);
    return std.mem.concat(a, u8, &.{ "package-lock.json: packages[\"", path, "\"]: needs ", field, " [\"", items, "\"] and is not optional" });
}

/// Whether an entry of `kind` is a package from a tarball, which can go with the entries it is reachable through: not the root, a member
/// or a link to a member.
fn downloaded(kind: npm.Kind) bool {
    return kind == .registry or kind == .bundled;
}

const Edge = struct {
    from: usize,
    to: usize,
    /// From a package to a package below its directory, not from a dependency map.
    below: bool = false,
};

/// The edges between the entries: from each entry to the entry each name of its dependency maps resolves to (a name that resolves to none
/// gives no edge), and from each package from a tarball to each package directly below its directory.
fn edgesOf(a: Allocator, entries: []const npm.Entry) Allocator.Error![]const Edge {
    var at: std.StringHashMapUnmanaged(usize) = .empty;
    for (entries, 0..) |e, i| try at.put(a, e.path, i);
    var edges: std.ArrayList(Edge) = .empty;
    for (entries, 0..) |e, i| {
        for ([_][]const npm.Pair{ e.dependencies, e.optional_dependencies, e.peer_dependencies, e.dev_dependencies }) |deps| {
            for (deps) |dep| {
                if (try resolve(a, at, e.path, dep.key)) |to| try edges.append(a, .{ .from = i, .to = to });
            }
        }
        if (std.mem.lastIndexOf(u8, e.path, "/node_modules/")) |end| {
            const parent = at.get(e.path[0..end]) orelse continue;
            if (downloaded(entries[parent].kind)) try edges.append(a, .{ .from = parent, .to = i, .below = true });
        }
    }
    return edges.items;
}

/// The entry `name` resolves to from the entry at `from`, as Node resolves it: `<dir>/node_modules/<name>` for `from` and each directory
/// above it up to the lockfile's, skipping a directory named `node_modules`.
fn resolve(a: Allocator, at: std.StringHashMapUnmanaged(usize), from: []const u8, name: []const u8) Allocator.Error!?usize {
    var dir = from;
    while (true) {
        const slash = std.mem.lastIndexOfScalar(u8, dir, '/');
        const last = if (slash) |s| dir[s + 1 ..] else dir;
        if (!std.mem.eql(u8, last, "node_modules")) {
            const key = try std.mem.concat(a, u8, &.{ dir, if (dir.len > 0) "/" else "", "node_modules/", name });
            if (at.get(key)) |i| return i;
        }
        if (dir.len == 0) return null;
        dir = dir[0 .. slash orelse 0];
    }
}
