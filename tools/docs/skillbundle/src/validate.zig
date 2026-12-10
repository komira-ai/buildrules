// SPDX-License-Identifier: Apache-2.0
//! `skillbundle validate`: holds a skill bundle, its directory and its tarball, to the Agent Skills specification and to the design's
//! rules, and gives a refusal for each rule it breaks (code.zig names the codes; tools/docs/README.md says what each refuses).
//!
//! The directory's name is the last part of its path, and it names the files of the report: `<name>/SKILL.md`, `<name>/references/x.md`.
//! A refusal of the tarball names the tarball by the last part of its path. A line is the line of SKILL.md (or of the page) the rule
//! points at, and 1 when there is none (a key that is absent, a tarball).
//!
//! The order of the checks: SKILL.md and its front matter (a front matter that cannot be read stops the checks of SKILL.md there); the
//! name and its directory; description and compatibility; the body's length; its links; the description written whole in a page; then the
//! tarball against the tree, against what makes two builds differ, and against the second build's tarball. Nothing in a result depends on
//! the machine or the order the file system lists a directory in.

const std = @import("std");
const report = @import("docblocks_lib").report;
const Code = @import("code.zig").Code;
const frontmatter = @import("frontmatter.zig");
const links = @import("links.zig");
const tarball = @import("tarball.zig");
const tree = @import("tree.zig");
const Allocator = std.mem.Allocator;

/// The most characters of `name`, `description` and `compatibility`, and the most lines of the body.
pub const max_name = 64;
pub const max_description = 1024;
pub const max_compatibility = 500;
pub const max_body_lines = 400;

pub const Input = struct {
    /// The bundle directory, `.../<name>`.
    dir: []const u8,
    /// The bundle's tarball.
    tarball: []const u8,
    /// The tarball a second build of the same inputs wrote.
    again: []const u8,
};

pub const Result = union(enum) {
    checked: []report.Refusal,
    /// Why an input cannot be read: a directory that cannot be opened or listed, a symbolic link in it, a file that cannot be read.
    unreadable: []const u8,
};

const Out = struct {
    alloc: Allocator,
    list: std.ArrayList(report.Refusal) = .empty,

    fn add(self: *Out, file: []const u8, line: u32, code: Code, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try self.list.append(self.alloc, .{ .file = file, .line = line, .code = @tagName(code), .message = try std.fmt.allocPrint(self.alloc, fmt, args) });
    }
};

/// The number of characters of `s`, which the front matter reader holds to UTF-8: its bytes that are not continuation bytes.
fn chars(s: []const u8) usize {
    var n: usize = 0;
    for (s) |b| n += @intFromBool(b & 0xc0 != 0x80);
    return n;
}

/// Why `v` is not a name of the Agent Skills specification, or null when it is one.
pub fn nameProblem(alloc: Allocator, v: []const u8) Allocator.Error!?[]const u8 {
    if (v.len == 0) return "it is empty";
    for (v, 0..) |c, i| {
        if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-')) {
            // The whole character, not its first byte: a message is UTF-8, and the front matter reader took only UTF-8.
            var end = i + 1;
            while (end < v.len and v[end] & 0xc0 == 0x80) end += 1;
            return try std.fmt.allocPrint(alloc, "it holds `{s}`; a name is a-z, 0-9 and -", .{v[i..end]});
        }
    }
    if (v.len > max_name) return try std.fmt.allocPrint(alloc, "it has {d} characters; at most {d}", .{ v.len, max_name });
    if (v[0] == '-' or v[v.len - 1] == '-') return "it starts or ends with -";
    if (std.mem.indexOf(u8, v, "--") != null) return "it holds --";
    return null;
}

/// The number of lines of `body`: its newlines, and one more when it does not end in one.
pub fn lineCount(body: []const u8) usize {
    const n = std.mem.count(u8, body, "\n");
    return if (body.len == 0 or body[body.len - 1] == '\n') n else n + 1;
}

fn space(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

/// Where `needle` is written whole in `text`, white space compared as one space: the offset in `text` of its first character, or null.
pub fn findCopy(alloc: Allocator, text: []const u8, needle: []const u8) Allocator.Error!?usize {
    const want = try squeeze(alloc, std.mem.trim(u8, needle, " \t\n\r"), null);
    if (want.len == 0) return null;
    const at = try alloc.alloc(usize, text.len);
    const got = try squeeze(alloc, text, at);
    const i = std.mem.indexOf(u8, got, want) orelse return null;
    return at[i];
}

/// `s` with each run of white space as one space; `at`, when given, gets the offset in `s` of each byte of the result.
fn squeeze(alloc: Allocator, s: []const u8, at: ?[]usize) Allocator.Error![]u8 {
    const out = try alloc.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (at) |a| a[n] = i;
        if (space(s[i])) {
            out[n] = ' ';
            while (i < s.len and space(s[i])) i += 1;
        } else {
            out[n] = s[i];
            i += 1;
        }
    }
    return out[0..n];
}

/// The checks of SKILL.md (`bytes`) in the bundle directory `name`.
fn skillMd(out: *Out, name: []const u8, t: tree.Tree, bytes: []const u8) Allocator.Error!void {
    const a = out.alloc;
    const file = try std.mem.concat(a, u8, &.{ name, "/SKILL.md" });
    const fm = switch (try frontmatter.parse(a, bytes)) {
        .ok => |f| f,
        .bad => |b| return out.add(file, b.line, .@"front-matter-bad", "{s}", .{b.message}),
    };
    if (fm.name) |n| {
        if (try nameProblem(a, n.value)) |why| {
            try out.add(file, n.line, .@"name-bad", "name `{s}`: {s}", .{ n.value, why });
        } else if (!std.mem.eql(u8, n.value, name)) {
            try out.add(file, n.line, .@"name-dir-mismatch", "name `{s}` is not the name of its directory, `{s}`", .{ n.value, name });
        }
    } else {
        try out.add(file, 1, .@"name-bad", "the front matter has no name", .{});
    }
    const use_when: ?[]const u8 = if (fm.description) |d| blk: {
        const n = chars(d.value);
        if (n == 0) {
            try out.add(file, d.line, .@"description-bad", "description is empty; it is 1 to {d} characters", .{max_description});
        } else if (n > max_description) {
            try out.add(file, d.line, .@"description-bad", "description has {d} characters; at most {d}", .{ n, max_description });
        }
        break :blk d.value;
    } else blk: {
        try out.add(file, 1, .@"description-bad", "the front matter has no description; it is 1 to {d} characters", .{max_description});
        break :blk null;
    };
    if (fm.compatibility) |c| {
        const n = chars(c.value);
        if (n == 0 or n > max_compatibility) try out.add(file, c.line, .@"compatibility-bad", "compatibility has {d} characters; it is 1 to {d}", .{ n, max_compatibility });
    }
    const lines = lineCount(fm.body);
    if (lines > max_body_lines) {
        try out.add(file, fm.body_line + max_body_lines, .@"body-long", "the body has {d} lines; at most {d}", .{ lines, max_body_lines });
    }
    for (try links.find(a, fm.body, fm.body_line)) |l| {
        switch (try links.place(a, l.dest)) {
            .skip => {},
            .outside => |why| try out.add(file, l.line, .@"link-outside", "`{s}`: {s}", .{ l.dest, why }),
            .target => |path| if (t.get(path) == null) try out.add(file, l.line, .@"link-dead", "`{s}`: the bundle has no file {s}", .{ l.dest, path }),
        }
    }
    const uw = use_when orelse return;
    try copyIn(out, file, fm.body, fm.body_line, uw);
    for (t.files) |f| {
        if (!std.mem.endsWith(u8, f.path, ".md") or std.mem.eql(u8, f.path, "SKILL.md")) continue;
        try copyIn(out, try std.mem.concat(a, u8, &.{ name, "/", f.path }), f.bytes, 1, uw);
    }
}

/// A `use-when-copy` refusal when `text`, whose first line is `first`, holds `use_when` whole.
fn copyIn(out: *Out, file: []const u8, text: []const u8, first: u32, use_when: []const u8) Allocator.Error!void {
    const off = try findCopy(out.alloc, text, use_when) orelse return;
    const line = first + @as(u32, @intCast(std.mem.count(u8, text[0..off], "\n")));
    try out.add(file, line, .@"use-when-copy", "this page holds the description whole; the front matter is its one home", .{});
}

/// The checks of the tarball (`gz`) and of the second build's (`again`), named `file` in the report.
fn tarballs(out: *Out, name: []const u8, t: tree.Tree, file: []const u8, gz: []const u8, again: []const u8) Allocator.Error!void {
    const a = out.alloc;
    if (tarball.firstDifference(gz, again)) |at| {
        try out.add(file, 1, .@"tarball-nondeterministic", "a second build gave other bytes, from byte {d} on", .{at});
    }
    const tar = switch (try tarball.gunzip(a, gz)) {
        .tar => |x| x,
        .bad => |why| return out.add(file, 1, .@"tarball-tree", "{s}", .{why}),
    };
    const entries = switch (try tarball.parse(a, tar)) {
        .entries => |e| e,
        .bad => |why| return out.add(file, 1, .@"tarball-tree", "{s}", .{why}),
    };
    var tree_findings: tarball.Findings = .empty;
    try tarball.unpacksTo(a, &tree_findings, name, entries, t);
    for (tree_findings.items) |m| try out.add(file, 1, .@"tarball-tree", "{s}", .{m});
    var stable_findings: tarball.Findings = .empty;
    try tarball.stable(a, &stable_findings, entries);
    for (stable_findings.items) |m| try out.add(file, 1, .@"tarball-nondeterministic", "{s}", .{m});
}

fn readAll(alloc: Allocator, cwd: std.fs.Dir, path: []const u8, max: usize) Allocator.Error!union(enum) { bytes: []const u8, unreadable: []const u8 } {
    const bytes = cwd.readFileAlloc(alloc, path, max) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .unreadable = try std.fmt.allocPrint(alloc, "cannot read {s}: {s}", .{ path, @errorName(e) }) },
    };
    return .{ .bytes = bytes };
}

/// The refusals of the bundle `input` names, paths relative to `cwd`; or why an input cannot be read.
pub fn run(alloc: Allocator, cwd: std.fs.Dir, input: Input) Allocator.Error!Result {
    const name = std.fs.path.basename(input.dir);
    var dir = cwd.openDir(input.dir, .{ .iterate = true }) catch |e| {
        return .{ .unreadable = try std.fmt.allocPrint(alloc, "cannot open {s}: {s}", .{ input.dir, @errorName(e) }) };
    };
    defer dir.close();
    const t = switch (try tree.read(alloc, dir, input.dir)) {
        .tree => |x| x,
        .unreadable => |why| return .{ .unreadable = why },
    };
    const gz = switch (try readAll(alloc, cwd, input.tarball, tarball.max_tar)) {
        .bytes => |b| b,
        .unreadable => |why| return .{ .unreadable = why },
    };
    const again = switch (try readAll(alloc, cwd, input.again, tarball.max_tar)) {
        .bytes => |b| b,
        .unreadable => |why| return .{ .unreadable = why },
    };
    var out: Out = .{ .alloc = alloc };
    if (t.get("SKILL.md")) |bytes| {
        try skillMd(&out, name, t, bytes);
    } else {
        try out.add(try std.mem.concat(alloc, u8, &.{ name, "/SKILL.md" }), 1, .@"skill-md-missing", "the bundle has no SKILL.md", .{});
    }
    try tarballs(&out, name, t, std.fs.path.basename(input.tarball), gz, again);
    return .{ .checked = out.list.items };
}
