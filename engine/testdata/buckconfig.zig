//! A data directory's `.buckconfig` as the RULES.toml the engine reads (README.md, "The translation"). The data directory is not changed:
//! the harness writes RULES.toml beside the files it copies and gives each build file the name `BUCK` (`Translation.rename`).
//!
//! What is translated, and nothing else:
//! - `[cells]` and `[repositories]`: each cell and its path; a cell whose path an earlier cell has (`prelude = .`) is an alias of that cell;
//! - `[cell_aliases]` and `[repository_aliases]`: each alias;
//! - `[buildfile] name`: the build file, renamed `BUCK`; without it, Buck2's own default `BUCK`;
//! - the cell `prelude` (or the alias `prelude`) whose directory holds `prelude.bzl`: Buck2 loads that file into every build file, which is
//!   RULES.toml's `globals`.
//!
//! Any other section or key, an include (`<file:...>`), a line that is none of these, and a `.buckconfig` below the root of the data
//! directory (a cell's own) are refused with the line: the case fails with that reason, as any case the engine cannot run fails.
//!
//! The file is read as Buck2 reads one: `[section]` lines, `key = value` lines (the value trimmed; a value ending in `\` goes on with the
//! next line, the parts joined by a space), and comment lines starting with `#` or `;`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tables = @import("tables.zig");
const Diag = tables.Diag;
const Error = tables.Error;

pub const Translation = struct {
    rules_toml: []const u8,
    /// The upstream build file's name, `[buildfile] name`.
    build_file: []const u8,

    /// `path` (a file of the data directory) as the harness copies it: a build file is `BUCK` in its directory.
    pub fn rename(t: Translation, a: Allocator, path: []const u8) Allocator.Error![]const u8 {
        const slash = std.mem.lastIndexOfScalar(u8, path, '/');
        const base = if (slash) |s| path[s + 1 ..] else path;
        if (!std.mem.eql(u8, base, t.build_file)) return path;
        const s = slash orelse return "BUCK";
        return std.mem.concat(a, u8, &.{ path[0 .. s + 1], "BUCK" });
    }
};

const Entry = struct { line: usize, section: []const u8, key: []const u8, value: []const u8 };

/// The `key = value` lines of `text`, each with its section.
fn parse(a: Allocator, text: []const u8, d: *Diag) Error![]Entry {
    var out: std.ArrayList(Entry) = .empty;
    var section: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;
        if (line[0] == '[') {
            if (line[line.len - 1] != ']') return d.fail(".buckconfig:{d}: `{s}` is not a section", .{ number, line });
            section = std.mem.trim(u8, line[1 .. line.len - 1], " \t");
            continue;
        }
        if (line[0] == '<') return d.fail(".buckconfig:{d}: the include `{s}` has no RULES.toml translation", .{ number, line });
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse return d.fail(".buckconfig:{d}: `{s}` is not a section, a key or a comment", .{ number, line });
        const in = section orelse return d.fail(".buckconfig:{d}: the key `{s}` is in no section", .{ number, line });
        const first = number;
        var value: []const u8 = std.mem.trim(u8, line[eq + 1 ..], " \t");
        while (std.mem.endsWith(u8, value, "\\")) {
            value = value[0 .. value.len - 1];
            const next = lines.next() orelse break;
            number += 1;
            value = try std.mem.concat(a, u8, &.{ value, " ", std.mem.trim(u8, next, " \t\r") });
        }
        const v = std.mem.trim(u8, value, " \t");
        try out.append(a, .{ .line = first, .section = in, .key = std.mem.trim(u8, line[0..eq], " \t"), .value = v });
    }
    return out.toOwnedSlice(a);
}

const Cell = struct { name: []const u8, path: []const u8 };

/// A cell's path as RULES.toml writes it: `.` for the root, else relative with no `./` before it and no `/` after it.
fn cellPath(e: Entry, d: *Diag) Error![]const u8 {
    if (std.mem.eql(u8, e.value, ".") or std.mem.eql(u8, e.value, "./")) return ".";
    var p = e.value;
    if (std.mem.startsWith(u8, p, "./")) p = p[2..];
    p = std.mem.trimEnd(u8, p, "/");
    if (!tables.isPath(p)) return d.fail(".buckconfig:{d}: the cell path `{s}` is not a directory below the root", .{ e.line, e.value });
    return p;
}

/// The translation of `text`, the data directory's `.buckconfig`; `paths` are the files of the data directory.
pub fn translate(a: Allocator, text: []const u8, paths: []const []const u8, d: *Diag) Error!Translation {
    for (paths) |p| {
        if (std.mem.endsWith(u8, p, "/.buckconfig")) return d.fail("{s}: a .buckconfig below the root has no RULES.toml translation", .{p});
    }
    var cells: std.ArrayList(Cell) = .empty;
    var aliases: std.ArrayList(Cell) = .empty;
    var build_file: []const u8 = "BUCK";
    for (try parse(a, text, d)) |e| {
        if (std.mem.eql(u8, e.section, "cells") or std.mem.eql(u8, e.section, "repositories")) {
            const path = try cellPath(e, d);
            for (cells.items) |c| {
                if (std.mem.eql(u8, c.name, e.key)) return d.fail(".buckconfig:{d}: the cell {s} is given twice", .{ e.line, e.key });
            }
            const same = for (cells.items) |c| {
                if (std.mem.eql(u8, c.path, path)) break c.name;
            } else null;
            if (same) |target| {
                try aliases.append(a, .{ .name = e.key, .path = target });
            } else try cells.append(a, .{ .name = e.key, .path = path });
        } else if (std.mem.eql(u8, e.section, "cell_aliases") or std.mem.eql(u8, e.section, "repository_aliases")) {
            try aliases.append(a, .{ .name = e.key, .path = e.value });
        } else if (std.mem.eql(u8, e.section, "buildfile") and std.mem.eql(u8, e.key, "name")) {
            if (std.mem.indexOfScalar(u8, e.value, ',') != null) return d.fail(".buckconfig:{d}: [buildfile] name `{s}` is more than one name; RULES.toml has one build file name", .{ e.line, e.value });
            build_file = e.value;
        } else if (std.mem.eql(u8, e.section, "buildfile")) {
            return d.fail(".buckconfig:{d}: [buildfile] {s} has no RULES.toml translation", .{ e.line, e.key });
        } else return d.fail(".buckconfig:{d}: [{s}] has no RULES.toml translation", .{ e.line, e.section });
    }
    for (cells.items) |c| {
        if (std.mem.eql(u8, c.path, ".")) break;
    } else return d.fail(".buckconfig: no cell is at `.`, the root", .{});

    // The file as its pieces, joined once: six pieces around the entries, and four for each entry.
    var out: std.ArrayList([]const u8) = .empty;
    try out.ensureTotalCapacityPrecise(a, 6 + 4 * (cells.items.len + aliases.items.len));
    out.appendAssumeCapacity("build_file_name = \"BUCK\"\n");
    if (try prelude(a, cells.items, aliases.items, paths)) |file| out.appendSliceAssumeCapacity(&.{ "globals = ", try quote(a, file), "\n" });
    out.appendAssumeCapacity("\n[cells]\n");
    for (cells.items) |c| out.appendSliceAssumeCapacity(&.{ try quote(a, c.name), " = ", try quote(a, c.path), "\n" });
    if (aliases.items.len > 0) out.appendAssumeCapacity("\n[cell_aliases]\n");
    for (aliases.items) |c| out.appendSliceAssumeCapacity(&.{ try quote(a, c.name), " = ", try quote(a, c.path), "\n" });
    return .{ .rules_toml = try std.mem.concat(a, u8, out.items), .build_file = build_file };
}

/// The path of the prelude's `prelude.bzl` when the cell (or alias) `prelude` is a directory of the data directory holding one.
fn prelude(a: Allocator, cells: []const Cell, aliases: []const Cell, paths: []const []const u8) Allocator.Error!?[]const u8 {
    var name: []const u8 = "prelude";
    for (aliases) |x| {
        if (std.mem.eql(u8, x.name, "prelude")) name = x.path;
    }
    const dir = for (cells) |c| {
        if (std.mem.eql(u8, c.name, name)) break c.path;
    } else return null;
    const file = if (std.mem.eql(u8, dir, ".")) "prelude.bzl" else try std.mem.concat(a, u8, &.{ dir, "/prelude.bzl" });
    for (paths) |p| {
        if (std.mem.eql(u8, p, file)) return file;
    }
    return null;
}

/// `s` as a TOML basic string: `"` and `\` escaped, a tab as `\t`. A name is written as a quoted key, so a name RULES.toml refuses is
/// refused there, with its line.
fn quote(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var escaped: usize = 0;
    for (s) |c| escaped += @intFromBool(c == '"' or c == '\\' or c == '\t');
    const out = try a.alloc(u8, s.len + escaped + 2);
    out[0] = '"';
    var i: usize = 1;
    for (s) |c| {
        const code: u8 = switch (c) {
            '"', '\\' => c,
            '\t' => 't',
            else => {
                out[i] = c;
                i += 1;
                continue;
            },
        };
        out[i] = '\\';
        out[i + 1] = code;
        i += 2;
    }
    out[i] = '"';
    return out;
}
