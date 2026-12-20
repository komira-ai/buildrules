//! A data directory's `.buckconfig` as the RULES.toml the engine reads (README.md, "The translation"). The data directory is not changed:
//! the harness writes RULES.toml beside the files it copies and copies each build file to `BUCK` (`Translation.rename`), keeping it at its own name.
//!
//! What is translated, and nothing else:
//! - `[cells]` and `[repositories]`: each cell and its path. Buck2 reads a section's keys sorted, so of the cells that share a path the
//!   first name in byte order is the cell and the others are its aliases (`root = .` and `prelude = .` make the cell `prelude`);
//! - `[cell_aliases]` and `[repository_aliases]`: each alias;
//! - `[buildfile] name`: the build file, also copied to `BUCK` (runner.zig keeps both); without it, Buck2's own default `BUCK`;
//! - `[project] ignore`: each of its comma-separated paths, RULES.toml's `ignore`;
//! - `[external_cells]`: a cell (or an alias of one) that is `bundled` is served from the files of Buck2's bundled cell of that name
//!   (buck2/bundled/NAME/, `Translation.bundled`), which the harness copies to the cell's path; one that is `disabled` is a cell as any;
//! - the cell `prelude` (or the alias `prelude`) whose directory holds `prelude.bzl`: Buck2 loads that file into every build file, which is
//!   RULES.toml's `globals`.
//!
//! A `.buckconfig` below the root of the data directory (`Own`) is translated only when it is a cell's own (its directory is a cell's path)
//! and holds nothing but the root's `[buildfile] name`: it changes nothing RULES.toml says. Another is refused with its line.
//!
//! Any other section or key, another origin of an external cell (`git`), a bundled cell that is not copied or has a `.buckconfig` of its
//! own, an include (`<file:...>`), and a line that is none of these are refused with the line: the case fails with that reason, as any case
//! the engine cannot run fails.
//!
//! The file is read as Buck2 reads one: `[section]` lines, `key = value` lines (the value trimmed; a value ending in `\` goes on with the
//! next line, the parts joined by a space), and comment lines starting with `#` or `;`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tables = @import("tables.zig");
const Diag = tables.Diag;
const Error = tables.Error;

/// A `.buckconfig` below the root of the data directory: its path (`DIR/.buckconfig`) and its text.
pub const Own = struct { path: []const u8, text: []const u8 };

/// A cell served from the files of one of Buck2's bundled cells: `buck2/bundled/<name>/` copied to `path`.
pub const Bundled = struct { name: []const u8, path: []const u8 };

pub const Translation = struct {
    rules_toml: []const u8,
    /// The upstream build file's name, `[buildfile] name`.
    build_file: []const u8,
    /// The cells `[external_cells]` makes `bundled`, in the order of the section.
    bundled: []const Bundled = &.{},

    /// `path` (a file of the data directory) at the copy's build file name: a build file is `BUCK` in its directory.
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

fn entryLess(_: void, x: Entry, y: Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// The translation of `text`, the data directory's `.buckconfig`; `paths` are the files of the data directory, `own` its `.buckconfig`
/// files below the root, `bundled` the files of Buck2's bundled cells (`NAME/PATH`, the paths under buck2/bundled/).
pub fn translate(a: Allocator, text: []const u8, paths: []const []const u8, own: []const Own, bundled: []const []const u8, d: *Diag) Error!Translation {
    const entries = try parse(a, text, d);
    // The cells first, in the order Buck2 reads them: by name.
    var cell_entries: std.ArrayList(Entry) = .empty;
    for (entries) |e| {
        if (std.mem.eql(u8, e.section, "cells") or std.mem.eql(u8, e.section, "repositories")) try cell_entries.append(a, e);
    }
    std.mem.sort(Entry, cell_entries.items, {}, entryLess);
    var cells: std.ArrayList(Cell) = .empty;
    var aliases: std.ArrayList(Cell) = .empty;
    for (cell_entries.items) |e| {
        const path = try cellPath(e, d);
        for (cells.items) |c| {
            if (std.mem.eql(u8, c.name, e.key)) return d.fail(".buckconfig:{d}: the cell {s} is given twice", .{ e.line, e.key });
        }
        for (aliases.items) |c| {
            if (std.mem.eql(u8, c.name, e.key)) return d.fail(".buckconfig:{d}: the cell {s} is given twice", .{ e.line, e.key });
        }
        const same = for (cells.items) |c| {
            if (std.mem.eql(u8, c.path, path)) break c.name;
        } else null;
        if (same) |target| {
            try aliases.append(a, .{ .name = e.key, .path = target });
        } else try cells.append(a, .{ .name = e.key, .path = path });
    }
    // The aliases so far are the second names of [cells]; [cell_aliases] adds the others after them.
    const named = aliases.items.len;
    var build_file: []const u8 = "BUCK";
    var ignore: std.ArrayList([]const u8) = .empty;
    var external: std.ArrayList(Entry) = .empty;
    for (entries) |e| {
        if (std.mem.eql(u8, e.section, "cells") or std.mem.eql(u8, e.section, "repositories")) {
            continue;
        } else if (std.mem.eql(u8, e.section, "cell_aliases") or std.mem.eql(u8, e.section, "repository_aliases")) {
            // Buck2 resolves an alias's destination among the names of [cells]: a second name of a cell's path is that cell.
            const to = for (aliases.items[0..named]) |x| {
                if (std.mem.eql(u8, x.name, e.value)) break x.path;
            } else e.value;
            try aliases.append(a, .{ .name = e.key, .path = to });
        } else if (std.mem.eql(u8, e.section, "buildfile") and std.mem.eql(u8, e.key, "name")) {
            if (std.mem.indexOfScalar(u8, e.value, ',') != null) return d.fail(".buckconfig:{d}: [buildfile] name `{s}` is more than one name; RULES.toml has one build file name", .{ e.line, e.value });
            build_file = e.value;
        } else if (std.mem.eql(u8, e.section, "project") and std.mem.eql(u8, e.key, "ignore")) {
            var parts = std.mem.splitScalar(u8, e.value, ',');
            while (parts.next()) |part| {
                const item = std.mem.trim(u8, part, " \t");
                if (item.len > 0) try ignore.append(a, item);
            }
        } else if (std.mem.eql(u8, e.section, "external_cells")) {
            try external.append(a, e);
        } else if (std.mem.eql(u8, e.section, "buildfile") or std.mem.eql(u8, e.section, "project")) {
            return d.fail(".buckconfig:{d}: [{s}] {s} has no RULES.toml translation", .{ e.line, e.section, e.key });
        } else return d.fail(".buckconfig:{d}: [{s}] has no RULES.toml translation", .{ e.line, e.section });
    }
    for (cells.items) |c| {
        if (std.mem.eql(u8, c.path, ".")) break;
    } else return d.fail(".buckconfig: no cell is at `.`, the root", .{});
    for (own) |o| try checkOwn(a, o, cells.items, build_file, d);

    var served: std.ArrayList(Bundled) = .empty;
    for (external.items) |e| {
        if (std.mem.eql(u8, e.value, "disabled")) continue;
        if (!std.mem.eql(u8, e.value, "bundled")) return d.fail(".buckconfig:{d}: [external_cells] {s} = {s} has no RULES.toml translation", .{ e.line, e.key, e.value });
        const cell = resolveCell(cells.items, aliases.items, e.key) orelse return d.fail(".buckconfig:{d}: [external_cells] {s} is not a cell", .{ e.line, e.key });
        if (std.mem.eql(u8, cell.path, ".")) return d.fail(".buckconfig:{d}: [external_cells] {s} is the root cell, which cannot be external", .{ e.line, e.key });
        const dir = try std.mem.concat(a, u8, &.{ cell.name, "/" });
        const has_files = for (bundled) |b| {
            if (std.mem.startsWith(u8, b, dir)) break true;
        } else false;
        if (!has_files) return d.fail(".buckconfig:{d}: the bundled cell {s} is not copied in buck2/bundled/", .{ e.line, cell.name });
        for (bundled) |b| {
            if (std.mem.startsWith(u8, b, dir) and std.mem.eql(u8, b[dir.len..], ".buckconfig")) return d.fail(".buckconfig:{d}: the bundled cell {s} has a .buckconfig of its own, which has no RULES.toml translation", .{ e.line, cell.name });
        }
        try served.append(a, .{ .name = cell.name, .path = cell.path });
    }

    // The file as its pieces, joined once: eight pieces around the entries, two for each ignored path, and four for each entry.
    var out: std.ArrayList([]const u8) = .empty;
    try out.ensureTotalCapacityPrecise(a, 8 + 2 * ignore.items.len + 4 * (cells.items.len + aliases.items.len));
    out.appendAssumeCapacity("build_file_name = \"BUCK\"\n");
    if (try prelude(a, cells.items, aliases.items, paths, served.items, bundled)) |file| out.appendSliceAssumeCapacity(&.{ "globals = ", try quote(a, file), "\n" });
    if (ignore.items.len > 0) {
        out.appendAssumeCapacity("ignore = [");
        for (ignore.items, 0..) |item, i| out.appendSliceAssumeCapacity(&.{ if (i == 0) "" else ", ", try quote(a, item) });
        out.appendAssumeCapacity("]\n");
    }
    out.appendAssumeCapacity("\n[cells]\n");
    for (cells.items) |c| out.appendSliceAssumeCapacity(&.{ try quote(a, c.name), " = ", try quote(a, c.path), "\n" });
    if (aliases.items.len > 0) out.appendAssumeCapacity("\n[cell_aliases]\n");
    for (aliases.items) |c| out.appendSliceAssumeCapacity(&.{ try quote(a, c.name), " = ", try quote(a, c.path), "\n" });
    return .{ .rules_toml = try std.mem.concat(a, u8, out.items), .build_file = build_file, .bundled = served.items };
}

/// Refuses `o` unless its directory is the path of one of `cells` and it holds only `[buildfile] name = <build_file>` (the file comment).
fn checkOwn(a: Allocator, o: Own, cells: []const Cell, build_file: []const u8, d: *Diag) Error!void {
    const dir = o.path[0 .. o.path.len - "/.buckconfig".len];
    for (cells) |c| {
        if (std.mem.eql(u8, c.path, dir)) break;
    } else return d.fail("{s}: a .buckconfig below the root that is no cell's own has no RULES.toml translation", .{o.path});
    for (try parse(a, o.text, d)) |e| {
        if (std.mem.eql(u8, e.section, "buildfile") and std.mem.eql(u8, e.key, "name") and std.mem.eql(u8, e.value, build_file)) continue;
        return d.fail("{s}:{d}: a cell's own .buckconfig has a RULES.toml translation only when it holds nothing but the root's [buildfile] name", .{ o.path, e.line });
    }
}

/// The cell `name` names, itself or through an alias, or null.
fn resolveCell(cells: []const Cell, aliases: []const Cell, name: []const u8) ?Cell {
    var target = name;
    for (aliases) |x| {
        if (std.mem.eql(u8, x.name, name)) target = x.path;
    }
    for (cells) |c| {
        if (std.mem.eql(u8, c.name, target)) return c;
    }
    return null;
}

/// The path of the prelude's `prelude.bzl` when the cell (or alias) `prelude` is a directory holding one: of the data directory, or of
/// the bundled cell it is served from.
fn prelude(a: Allocator, cells: []const Cell, aliases: []const Cell, paths: []const []const u8, served: []const Bundled, bundled: []const []const u8) Allocator.Error!?[]const u8 {
    const cell = resolveCell(cells, aliases, "prelude") orelse return null;
    const file = if (std.mem.eql(u8, cell.path, ".")) "prelude.bzl" else try std.mem.concat(a, u8, &.{ cell.path, "/prelude.bzl" });
    for (served) |b| {
        if (!std.mem.eql(u8, b.name, cell.name)) continue;
        const own = try std.mem.concat(a, u8, &.{ b.name, "/prelude.bzl" });
        for (bundled) |p| {
            if (std.mem.eql(u8, p, own)) return file;
        }
        return null;
    }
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
