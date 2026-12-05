//! Where a package-lock.json entry comes from (docs/design/npm-from-package-lock.md, section 3): the kind of its `resolved`, the registry
//! layout of a tarball URL, the path of a package below the registry, and the paths of the lockfile (its keys and the target of a link),
//! which must stay inside the directory of the lockfile.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The kind of a `resolved` that is not a link's.
pub const Resolved = enum {
    /// `http://` or `https://`: a tarball URL, a registry package when it is in the registry layout (`inRegistryLayout`).
    url,
    /// `file:`, a tarball or a directory.
    file,
    /// A git dependency: `git+<scheme>:`, `git:` or a hosted git shortcut (`github:`, `gitlab:`, `bitbucket:`, `gist:`).
    git,
    /// Anything else.
    other,
};

const git_prefixes = [_][]const u8{ "git+", "git:", "github:", "gitlab:", "bitbucket:", "gist:" };

pub fn kindOf(resolved: []const u8) Resolved {
    if (std.mem.startsWith(u8, resolved, "https://") or std.mem.startsWith(u8, resolved, "http://")) return .url;
    if (std.mem.startsWith(u8, resolved, "file:")) return .file;
    for (git_prefixes) |p| {
        if (std.mem.startsWith(u8, resolved, p)) return .git;
    }
    return .other;
}

/// `name` without its scope: the base of its tarball's file name.
fn base(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@")) {
        if (std.mem.indexOfScalar(u8, name, '/')) |slash| return name[slash + 1 ..];
    }
    return name;
}

/// The path of the tarball of `name@version` below the registry: `<name>/-/<base>-<version>.tgz`.
pub fn tarball(a: Allocator, name: []const u8, version: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{s}/-/{s}-{s}.tgz", .{ name, base(name), version });
}

/// Whether the URL `resolved` (of kind `.url`) is in the registry layout of `name@version`: its path, after a host, ends with
/// `/<name>/-/<base>-<version>.tgz`, a scope's slash written `/`, `%2f` or `%2F`. The scheme, the host, what is before the name and a `?`
/// query or `#` fragment are not read.
pub fn inRegistryLayout(a: Allocator, resolved: []const u8, name: []const u8, version: []const u8) Allocator.Error!bool {
    const scheme_end = (std.mem.indexOf(u8, resolved, "://") orelse return false) + 3;
    var url = resolved;
    if (std.mem.indexOfAny(u8, url, "?#")) |end| url = url[0..end];
    const path = std.mem.indexOfScalarPos(u8, url, scheme_end, '/') orelse return false;
    if (path == scheme_end) return false;
    const b = base(name);
    const scope = name[0 .. name.len - b.len];
    for ([_][]const u8{ "/", "%2f", "%2F" }) |slash| {
        if (slash.len > 1 and scope.len == 0) break;
        const want = try std.fmt.allocPrint(a, "/{s}{s}{s}/-/{s}-{s}.tgz", .{ scope[0..scope.len -| 1], if (scope.len == 0) "" else slash, b, b, version });
        if (std.mem.endsWith(u8, url[path..], want)) return true;
    }
    return false;
}

/// Whether `path` is the key of a package below the directory of the lockfile: not empty, no leading `/`, no backslash, no segment that is
/// empty, `.` or `..`, and not ending with a `node_modules` segment.
pub fn isPackagePath(path: []const u8) bool {
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    var last: []const u8 = "";
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |s| {
        if (s.len == 0 or std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) return false;
        last = s;
    }
    return !std.mem.eql(u8, last, "node_modules");
}

/// The package name the path of a package (`isPackagePath`) installs: the text after its last `node_modules` segment; null when it has no
/// `node_modules` segment, the path of a workspace member.
pub fn nameOfPath(path: []const u8) ?[]const u8 {
    var start: ?usize = null;
    var at: usize = 0;
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |s| {
        at += s.len + 1;
        if (std.mem.eql(u8, s, "node_modules")) start = at;
    }
    return if (start) |s| path[s..] else null;
}

/// Whether `name` can be the name of an npm package, and so a path below the registry and below `node_modules`: `<pkg>` or
/// `@<scope>/<pkg>`, each part not empty, `.` or `..`, with no `/` in a part, and none of `\\`, `%`, `?`, `#`, `:` or a space.
pub fn isPackageName(name: []const u8) bool {
    if (std.mem.indexOfAny(u8, name, "\\%?#: ") != null) return false;
    const pkg = if (name.len > 0 and name[0] == '@') blk: {
        const slash = std.mem.indexOfScalar(u8, name, '/') orelse return false;
        if (slash == 1) return false;
        break :blk name[slash + 1 ..];
    } else name;
    return pkg.len > 0 and std.mem.indexOfScalar(u8, pkg, '/') == null and !std.mem.eql(u8, pkg, ".") and !std.mem.eql(u8, pkg, "..");
}

/// The target of a link, `resolved` relative to the directory of the lockfile, with `.` segments and a `..` after a name folded away; null
/// when it is absolute, leaves that directory, or is not a path (a segment with a `:`, as in a URL or a `file:` source). An empty result is
/// the directory itself.
pub fn linkTarget(a: Allocator, resolved: []const u8) Allocator.Error!?[]const u8 {
    if (resolved.len > 0 and resolved[0] == '/') return null;
    if (std.mem.indexOfAny(u8, resolved, "\\:") != null) return null;
    var kept: std.ArrayList([]const u8) = .empty;
    var segments = std.mem.splitScalar(u8, resolved, '/');
    while (segments.next()) |s| {
        if (s.len == 0 or std.mem.eql(u8, s, ".")) continue;
        if (std.mem.eql(u8, s, "..")) {
            if (kept.pop() == null) return null;
        } else try kept.append(a, s);
    }
    return try std.mem.join(a, "/", kept.items);
}
