//! The agreement of package.json and package-lock.json (docs/design/npm-from-package-lock.md, section 7, check 1), npm ci's rule: the
//! four dependency maps and `bundleDependencies` of package.json equal those of the lockfile's root entry, and those of each workspace
//! member's package.json equal those of the member's entry; each direct dependency has an entry where Node finds it; and each `overrides`
//! of a name to an exact version holds for every entry of that name. Bytes and a read lock in, the first difference out.

const std = @import("std");
const npm = @import("npm_lock.zig");
const source = @import("source.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Pair = npm.Pair;

/// The package.json of a workspace member.
pub const Manifest = struct {
    /// The member's directory relative to the directory of the lockfile: the key of its entry in `packages`.
    path: []const u8,
    /// The bytes of its package.json.
    bytes: []const u8,
};

/// Holds `lock` to `package_json`, the bytes of the package.json beside the lockfile, and to `members`, the package.json of each
/// workspace member. Null when they agree, else the message of the first difference: the root's maps, then each member's in the order of
/// `members`, then the lockfile's members that `members` lacks, then `overrides`. Everything is allocated with `a`: pass an arena.
pub fn agree(a: Allocator, lock: npm.Lock, package_json: []const u8, members: []const Manifest) Allocator.Error!?[]const u8 {
    var c: Check = .{ .a = a, .lock = lock };
    const root = switch (try c.parse("package.json", "", package_json)) {
        .manifest => |m| m,
        .refused => |message| return message,
    };
    if (try c.compare(root, entryAt(lock, "", .root) orelse .{ .path = "", .kind = .root, .name = "", .version = "" })) |message| return message;
    for (members) |member| {
        const file = try std.fmt.allocPrint(a, "{s}/package.json", .{member.path});
        const m = switch (try c.parse(file, member.path, member.bytes)) {
            .manifest => |m| m,
            .refused => |message| return message,
        };
        const e = entryAt(lock, member.path, .member) orelse
            return try disagree(a, &.{ file, " is a workspace member, and the lockfile has no entry packages[\"", member.path, "\"]" });
        if (try c.compare(m, e)) |message| return message;
    }
    for (lock.entries) |e| {
        if (e.kind != .member) continue;
        for (members) |member| {
            if (std.mem.eql(u8, member.path, e.path)) break;
        } else return try disagree(a, &.{ "the lockfile has the workspace member packages[\"", e.path, "\"], and package.json's workspaces do not" });
    }
    return try c.overrides(root.overrides);
}

/// The fix every disagreement names.
const fix = "; run npm install and commit package-lock.json";

/// The message of a disagreement whose difference is `parts`, joined.
fn disagree(a: Allocator, parts: []const []const u8) Allocator.Error![]const u8 {
    const body = try std.mem.concat(a, u8, parts);
    return try std.mem.concat(a, u8, &.{ "package.json and package-lock.json disagree: ", body, fix });
}

/// The entry of `kind` at `path`, or null.
fn entryAt(lock: npm.Lock, path: []const u8, kind: npm.Kind) ?npm.Entry {
    for (lock.entries) |e| {
        if (e.kind == kind and std.mem.eql(u8, e.path, path)) return e;
    }
    return null;
}

/// Whether the lockfile has an entry, of any kind, at `path`.
fn hasEntry(lock: npm.Lock, path: []const u8) bool {
    for (lock.entries) |e| {
        if (std.mem.eql(u8, e.path, path)) return true;
    }
    return false;
}

/// The value of `key` in `pairs`, or null.
fn find(pairs: []const Pair, key: []const u8) ?[]const u8 {
    for (pairs) |p| {
        if (std.mem.eql(u8, p.key, key)) return p.value;
    }
    return null;
}

/// The dependency maps, by their names in package.json and the lockfile, in the order they are compared.
const map_names = [_][]const u8{ "dependencies", "devDependencies", "optionalDependencies", "peerDependencies" };

/// The maps whose names need an entry where Node finds them: a peer dependency may be optional (`peerDependenciesMeta`), and then npm
/// does not install it.
const installed_maps = [_]bool{ true, true, true, false };

fn entryMaps(e: npm.Entry) [map_names.len][]const Pair {
    return .{ e.dependencies, e.dev_dependencies, e.optional_dependencies, e.peer_dependencies };
}

/// What the check reads of a package.json.
const Package = struct {
    /// Its file, as messages name it: `package.json` or `<member>/package.json`.
    file: []const u8,
    /// The directory of the package relative to the lockfile's: `""` for the root.
    dir: []const u8,
    maps: [map_names.len][]const Pair,
    /// `bundleDependencies` as npm normalizes it: `true` is the names of `dependencies`, an object its keys, `false` none.
    bundle: []const []const u8,
    /// `overrides`, or null; read of the root only.
    overrides: ?std.json.ObjectMap,
};

const Parsed = union(enum) { manifest: Package, refused: []const u8 };

const Check = struct {
    a: Allocator,
    lock: npm.Lock,

    /// Reads the package.json `bytes` of the package at `dir`, named `file` in messages.
    fn parse(c: *Check, file: []const u8, dir: []const u8, bytes: []const u8) Allocator.Error!Parsed {
        const a = c.a;
        const top = std.json.parseFromSliceLeaky(Value, a, bytes, .{}) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .refused = try std.mem.concat(a, u8, &.{ file, " is not JSON (", @errorName(e), ")" }) },
        };
        const object = switch (top) {
            .object => |o| o,
            else => return .{ .refused = try std.mem.concat(a, u8, &.{ file, " is not a JSON object" }) },
        };
        var p: Package = .{
            .file = file,
            .dir = dir,
            .maps = undefined,
            .bundle = &.{},
            .overrides = null,
        };
        for (map_names, &p.maps) |name, *m| {
            m.* = try readMap(a, object.get(name)) orelse return .{ .refused = try wrong(a, file, name, "an object of strings") };
        }
        const bundle = object.get("bundleDependencies") orelse object.get("bundledDependencies");
        p.bundle = try bundleNames(a, bundle, p.maps[0]) orelse return .{ .refused = try wrong(a, file, "bundleDependencies", "true, false, a list of strings or an object") };
        // npm reads `overrides` of the root package.json only.
        if (dir.len == 0) {
            if (object.get("overrides")) |o| switch (o) {
                .object => |m| p.overrides = m,
                else => return .{ .refused = try wrong(a, file, "overrides", "an object") },
            };
        }
        return .{ .manifest = p };
    }

    /// The first difference of `p` and its entry `e`, or null.
    fn compare(c: *Check, p: Package, e: npm.Entry) Allocator.Error!?[]const u8 {
        const a = c.a;
        const locked = entryMaps(e);
        for (map_names, p.maps, locked) |name, mine, theirs| {
            for (mine) |d| {
                const range = find(theirs, d.key) orelse
                    return try disagree(a, &.{ p.file, " has \"", name, "\" {\"", d.key, "\": \"", d.value, "\"}, the lockfile has no \"", d.key, "\"" });
                if (!std.mem.eql(u8, range, d.value))
                    return try disagree(a, &.{ p.file, " has \"", name, "\" {\"", d.key, "\": \"", d.value, "\"}, the lockfile has \"", range, "\"" });
            }
            for (theirs) |d| {
                if (find(mine, d.key) == null)
                    return try disagree(a, &.{ "the lockfile has \"", name, "\" {\"", d.key, "\": \"", d.value, "\"}, ", p.file, " has no \"", d.key, "\"" });
            }
        }
        if (!eqlNames(p.bundle, e.bundle_dependencies)) {
            return try disagree(a, &.{ p.file, " has \"bundleDependencies\" ", try names(a, p.bundle), ", the lockfile has ", try names(a, e.bundle_dependencies) });
        }
        for (map_names, p.maps, installed_maps) |name, mine, installed| {
            if (!installed) continue;
            for (mine) |d| {
                if (try c.found(p.dir, d.key)) continue;
                const at = try modulePath(a, p.dir, d.key);
                const above = if (p.dir.len == 0) "" else " or in a node_modules above it";
                return try disagree(a, &.{ p.file, " has \"", name, "\" {\"", d.key, "\": \"", d.value, "\"}, and the lockfile has no entry at ", at, above });
            }
        }
        return null;
    }

    /// Whether the lockfile has an entry where Node finds `name` from the package at `dir`: `<dir>/node_modules/<name>`, or the same in a
    /// directory above it, up to the lockfile's.
    fn found(c: *Check, dir: []const u8, name: []const u8) Allocator.Error!bool {
        var d = dir;
        while (true) {
            if (hasEntry(c.lock, try modulePath(c.a, d, name))) return true;
            if (d.len == 0) return false;
            d = if (std.mem.lastIndexOfScalar(u8, d, '/')) |slash| d[0..slash] else "";
        }
    }

    /// The first `overrides` that is not of a name to an exact version, or that an entry breaks; null when there is none.
    fn overrides(c: *Check, map: ?std.json.ObjectMap) Allocator.Error!?[]const u8 {
        const a = c.a;
        const o = map orelse return null;
        for (o.keys(), o.values()) |name, value| {
            const version = switch (value) {
                .string => |s| s,
                else => "",
            };
            // A key is a name alone: `<name>@<range>` selects some versions of a name, which needs a semver reader.
            const plain = source.isPackageName(name) and std.mem.indexOfScalarPos(u8, name, 1, '@') == null;
            if (!plain or !isExactVersion(version)) {
                return try std.mem.concat(a, u8, &.{ "overrides[\"", name, "\"] is not an exact version; these rules check only exact-version overrides" });
            }
            // npm matches an override to a dependency by the name it is installed under, so an alias (`"b": "npm:semver@5"`) at
            // node_modules/b is not held to an override of semver. A bundled entry comes from its parent's tarball, where an override
            // does not reach.
            for (c.lock.entries) |e| {
                if (e.kind != .registry or std.mem.eql(u8, e.version, version)) continue;
                if (!std.mem.eql(u8, source.nameOfPath(e.path).?, name)) continue;
                return try std.mem.concat(a, u8, &.{ "overrides sets ", name, " to ", version, ", and ", e.path, " is ", e.version, "; run npm install" });
            }
        }
        return null;
    }
};

/// `<dir>/node_modules/<name>`, or `node_modules/<name>` when `dir` is the lockfile's directory.
fn modulePath(a: Allocator, dir: []const u8, name: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ dir, if (dir.len == 0) "" else "/", "node_modules/", name });
}

/// The message of a field of the wrong type.
fn wrong(a: Allocator, file: []const u8, key: []const u8, what: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ file, ": \"", key, "\" is not ", what });
}

/// A dependency map: absent is empty; null when it is not an object of strings.
fn readMap(a: Allocator, value: ?Value) Allocator.Error!?[]const Pair {
    const o = switch (value orelse return &.{}) {
        .object => |o| o,
        else => return null,
    };
    const out = try a.alloc(Pair, o.count());
    for (o.keys(), o.values(), out) |k, v, *p| switch (v) {
        .string => |s| p.* = .{ .key = k, .value = s },
        else => return null,
    };
    return out;
}

/// `bundleDependencies` as npm normalizes it, given `dependencies`; null when it has another type.
fn bundleNames(a: Allocator, value: ?Value, dependencies: []const Pair) Allocator.Error!?[]const []const u8 {
    switch (value orelse return &.{}) {
        .bool => |all| {
            if (!all) return &.{};
            const out = try a.alloc([]const u8, dependencies.len);
            for (dependencies, out) |d, *o| o.* = d.key;
            return out;
        },
        .object => |o| return o.keys(),
        .array => |items| {
            const out = try a.alloc([]const u8, items.items.len);
            for (items.items, out) |item, *o| switch (item) {
                .string => |s| o.* = s,
                else => return null,
            };
            return out;
        },
        else => return null,
    }
}

fn eqlNames(x: []const []const u8, y: []const []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |m, n| {
        if (!std.mem.eql(u8, m, n)) return false;
    }
    return true;
}

/// `["a", "b"]`.
fn names(a: Allocator, list: []const []const u8) Allocator.Error![]const u8 {
    if (list.len == 0) return "[]";
    return std.mem.concat(a, u8, &.{ "[\"", try std.mem.join(a, "\", \"", list), "\"]" });
}

/// Whether `v` is an exact version: `<major>.<minor>.<patch>`, each digits, and an optional `-<prerelease>` of letters, digits, `.` and
/// `-`. A range, a tag, an `npm:` alias and a `$` reference are not.
fn isExactVersion(v: []const u8) bool {
    const dash = std.mem.indexOfScalar(u8, v, '-') orelse v.len;
    var parts = std.mem.splitScalar(u8, v[0..dash], '.');
    var count: usize = 0;
    while (parts.next()) |part| : (count += 1) {
        if (part.len == 0 or std.mem.indexOfNone(u8, part, "0123456789") != null) return false;
    }
    if (count != 3) return false;
    if (dash == v.len) return true;
    const prerelease = v[dash + 1 ..];
    if (prerelease.len == 0) return false;
    for (prerelease) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '.' and ch != '-') return false;
    }
    return true;
}
