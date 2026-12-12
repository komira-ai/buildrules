// SPDX-License-Identifier: Apache-2.0
//! The skills of a built site, for check-dist (check_dist.zig). A skill an agent installs is published twice under `skills/`: as the
//! tree `skills/<name>/` (SKILL.md, and the `references/` and `examples/` it links), which an agent reads file by file, and as its
//! tarball `skills/<name>.tar.gz`, which an agent downloads and unpacks (tools/docs/README.md, "docsite render"). The two must be one
//! skill:
//!
//! - `skill-tree`: a tree without `SKILL.md`; a file of a tree that no chain of links from its `SKILL.md` reaches (a link is followed
//!   through each Markdown file of the tree it reaches, so `references/api/index.md` reaches the API pages it lists); a file directly in
//!   `skills/` that is not a tarball, `<name>.tar.gz`.
//! - `skill-tarball`: a tree without its tarball; a tarball without its tree; a tarball that is not a gzip'd ustar archive, or that does
//!   not unpack to its tree byte for byte (an entry not below `<name>/`, one the tree does not hold or holds other bytes for, a file of
//!   the tree it does not hold).
//!
//! It is written from the rules and not from the writer (dist.zig) or the assembler (skillbundle's assemble.zig and tar.zig): the
//! tarball is read with the reader of `skillbundle validate` (src/tarball.zig there, the module :skill_tarball), and the links of a
//! Markdown file are found with its finder (src/links.zig, :skill_links), which skips code. A link is followed as a reader of the file
//! would follow it: its `#` fragment and `?` query dropped, percent-decoded, from the directory of the file it is in. One that is empty,
//! an anchor, a URL with a scheme, an absolute path, one with a `%` not followed by two hex digits or one that climbs out of the tree
//! reaches no file of it, and is no refusal here: `skillbundle validate` holds where the links of SKILL.md go.
//!
//! Pure: no I/O.

const std = @import("std");
const tarball = @import("skill_tarball");
const skill_links = @import("skill_links");
const out = @import("check_out.zig");
const File = @import("llms_lint.zig").File;
const Allocator = std.mem.Allocator;

/// Where dist holds the skills.
pub const dir = "skills/";

/// The end of the name of a skill's tarball.
const tgz = ".tar.gz";

/// The file of a tree an agent reads first.
const skill_md: []const u8 = "SKILL.md";

/// A tarball of dist: the skill it is named for, its path and its bytes.
const Tarball = struct { name: []const u8, path: []const u8, bytes: []const u8 };

/// Adds to `o` the refusals of the skills of the dist holding `files`, which are sorted by path.
pub fn check(o: *out.Out, files: []const File) Allocator.Error!void {
    const a = o.alloc;
    var names: std.ArrayList([]const u8) = .empty;
    var tarballs: std.ArrayList(Tarball) = .empty;
    for (files) |f| {
        if (!std.mem.startsWith(u8, f.path, dir)) continue;
        const rest = f.path[dir.len..];
        if (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
            // The files of one tree are next to each other: they share the start `skills/<name>/`.
            const name = rest[0..slash];
            if (names.items.len == 0 or !std.mem.eql(u8, names.getLast(), name)) try names.append(a, name);
        } else if (rest.len > tgz.len and std.mem.endsWith(u8, rest, tgz)) {
            try tarballs.append(a, .{ .name = rest[0 .. rest.len - tgz.len], .path = f.path, .bytes = f.bytes });
        } else {
            try o.add(.@"skill-tree", f.path, 0, std.fmt.allocPrint(a, "a file directly in skills/ that is no skill's tarball: skills/ holds each skill's tree <name>/ " ++
                "and its tarball <name>.tar.gz", .{}));
        }
    }
    for (names.items) |name| {
        const t = try treeOf(a, files, name);
        try reach(o, name, t);
        const tb = for (tarballs.items) |candidate| {
            if (std.mem.eql(u8, candidate.name, name)) break candidate;
        } else {
            const path = try std.mem.concat(a, u8, &.{ dir, name, tgz });
            try o.add(.@"skill-tarball", path, 0, std.fmt.allocPrint(a, "dist holds the skill tree skills/{s}/ but not its tarball, which an agent downloads", .{name}));
            continue;
        };
        try unpack(o, tb, t);
    }
    for (tarballs.items) |tb| {
        if (!contains(names.items, tb.name)) try o.add(.@"skill-tarball", tb.path, 0, std.fmt.allocPrint(a, "the tarball of no skill tree: dist holds no skills/{s}/", .{tb.name}));
    }
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn pathBefore(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The tree `skills/<name>/` of `files` (sorted by path): each file by its path below the tree, in order, and each directory that holds
/// one, in order.
fn treeOf(a: Allocator, files: []const File, name: []const u8) Allocator.Error!tarball.Tree {
    const prefix = try std.mem.concat(a, u8, &.{ dir, name, "/" });
    var list: std.ArrayList(tarball.TreeFile) = .empty;
    var dirs: std.ArrayList([]const u8) = .empty;
    for (files) |f| {
        if (!std.mem.startsWith(u8, f.path, prefix)) continue;
        const rel = f.path[prefix.len..];
        try list.append(a, .{ .path = rel, .bytes = f.bytes });
        for (rel, 0..) |c, i| {
            if (c == '/' and !contains(dirs.items, rel[0..i])) try dirs.append(a, rel[0..i]);
        }
    }
    std.mem.sort([]const u8, dirs.items, {}, pathBefore);
    return .{ .files = list.items, .dirs = dirs.items };
}

fn cmpFile(key: []const u8, f: tarball.TreeFile) std.math.Order {
    return std.mem.order(u8, key, f.path);
}

/// `skill-tree` for a tree `t` of the skill `name` with no SKILL.md, or for each file of it no chain of links from its SKILL.md reaches.
fn reach(o: *out.Out, name: []const u8, t: tarball.Tree) Allocator.Error!void {
    const a = o.alloc;
    const start = std.sort.binarySearch(tarball.TreeFile, t.files, skill_md, cmpFile) orelse {
        const path = try std.mem.concat(a, u8, &.{ dir, name, "/", skill_md });
        return o.add(.@"skill-tree", path, 0, std.fmt.allocPrint(a, "the skill tree skills/{s}/ has no SKILL.md, the file an agent reads first", .{name}));
    };
    const reached = try a.alloc(bool, t.files.len);
    @memset(reached, false);
    reached[start] = true;
    // Each file is queued at most once (when it is first reached), so the queue never holds more than the tree has files.
    var queue = try std.ArrayList([]const u8).initCapacity(a, t.files.len);
    queue.appendAssumeCapacity(skill_md);
    while (queue.pop()) |from| {
        const bytes = t.files[std.sort.binarySearch(tarball.TreeFile, t.files, from, cmpFile).?].bytes;
        for (try skill_links.find(a, bytes, 1)) |l| {
            const to = try resolve(a, from, l.dest) orelse continue;
            const i = std.sort.binarySearch(tarball.TreeFile, t.files, to, cmpFile) orelse continue;
            if (reached[i]) continue;
            reached[i] = true;
            if (std.mem.endsWith(u8, to, ".md")) queue.appendAssumeCapacity(to);
        }
    }
    for (t.files, reached) |f, r| {
        if (r) continue;
        const path = try std.mem.concat(a, u8, &.{ dir, name, "/", f.path });
        try o.add(.@"skill-tree", path, 0, std.fmt.allocPrint(a, "no chain of links from skills/{s}/SKILL.md reaches the file: each file of a skill is linked from " ++
            "SKILL.md or from a page it links", .{name}));
    }
}

/// Whether `dest` starts with a scheme (`https:`, `mailto:`): a letter, then letters, digits, `+`, `.` and `-`, then `:`.
fn hasScheme(dest: []const u8) bool {
    const colon = std.mem.indexOfScalar(u8, dest, ':') orelse return false;
    if (colon == 0 or !std.ascii.isAlphabetic(dest[0])) return false;
    for (dest[1..colon]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '.' and c != '-') return false;
    }
    return true;
}

/// `s` with each `%XX` decoded; null when a `%` is not followed by two hex digits.
fn decode(a: Allocator, s: []const u8) Allocator.Error!?[]const u8 {
    const bytes = try a.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (s[i] != '%') {
            bytes[n] = s[i];
            i += 1;
            continue;
        }
        if (i + 3 > s.len) return null;
        const hi = std.fmt.charToDigit(s[i + 1], 16) catch return null;
        const lo = std.fmt.charToDigit(s[i + 2], 16) catch return null;
        bytes[n] = hi * 16 + lo;
        i += 3;
    }
    return bytes[0..n];
}

/// The path in the tree of the file the link `dest` of the file `from` names, or null when it names none (see the file comment).
fn resolve(a: Allocator, from: []const u8, dest: []const u8) Allocator.Error!?[]const u8 {
    if (dest.len == 0 or dest[0] == '#' or hasScheme(dest)) return null;
    const end = std.mem.indexOfAny(u8, dest, "#?") orelse dest.len;
    const path = try decode(a, dest[0..end]) orelse return null;
    if (path.len == 0 or path[0] == '/') return null;
    // At most every segment of `from` and of the path.
    var parts = try std.ArrayList([]const u8).initCapacity(a, std.mem.count(u8, from, "/") + std.mem.count(u8, path, "/") + 2);
    var up = std.mem.splitScalar(u8, from, '/');
    while (up.next()) |p| parts.appendAssumeCapacity(p);
    _ = parts.pop();
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |p| {
        if (p.len == 0 or std.mem.eql(u8, p, ".")) continue;
        if (std.mem.eql(u8, p, "..")) {
            _ = parts.pop() orelse return null;
            continue;
        }
        parts.appendAssumeCapacity(p);
    }
    return try std.mem.join(a, "/", parts.items);
}

/// `skill-tarball` for the tarball `tb` when it is not a gzip'd ustar archive, or for each way it does not unpack to the tree `t`.
fn unpack(o: *out.Out, tb: Tarball, t: tarball.Tree) Allocator.Error!void {
    const a = o.alloc;
    const tar = switch (try tarball.gunzip(a, tb.bytes)) {
        .tar => |x| x,
        .bad => |why| return o.add(.@"skill-tarball", tb.path, 0, std.fmt.allocPrint(a, "not a tarball an agent can unpack: {s}", .{why})),
    };
    const entries = switch (try tarball.parse(a, tar)) {
        .entries => |e| e,
        .bad => |why| return o.add(.@"skill-tarball", tb.path, 0, std.fmt.allocPrint(a, "not a tarball an agent can unpack: {s}", .{why})),
    };
    var findings: tarball.Findings = .empty;
    try tarball.unpacksTo(a, &findings, tb.name, entries, t);
    for (findings.items) |f| {
        try o.add(.@"skill-tarball", tb.path, 0, std.fmt.allocPrint(a, "the tarball does not unpack to the tree skills/{s}/ byte for byte: {s}", .{ tb.name, f }));
    }
}
