//! The loader's interface: what the host gives the evaluator so that `load` can find a module, and how the module string of a `load` names
//! a file (../README.md, "Modules and load").
//!
//! The evaluator reads no file, no clock, no network and starts no process: every byte of a module comes from the host's `Loader`, a
//! function from a path to the file's bytes (a tree in the build engine, a directory on the command line, a table in the tests). The
//! host also gives, per file type, the dialect and the injected globals (`Kinds`), as Buck2's interpreter does: a `.bzl` file, a `BUCK`
//! file and a `PACKAGE` file see different names.
//!
//! `resolveSpec` turns the module string of a `load` into a path as Buck2 parses a load's import (facebook/buck2
//! `app/buck2_interpreter/src/parse_import.rs`, `parse_import`, at the commit ../README.md pins for the dialects):
//!
//! - `@cell//package:file.bzl` and `//package:file.bzl` (the cell of the loading file), and the same without the `:`
//!   (`//package/file.bzl`);
//! - `:file.bzl`, in the package (directory) of the loading file;
//! - a path with no `:` and no cell (`file.bzl`, `sub/file.bzl`), relative to the directory of the loading file.
//!
//! A cell is named as it is written: the host maps a cell name to its files. A refused module string is refused with Buck2's message.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");
const Dialect = syntax.dialect.Dialect;
const resolve = @import("resolve.zig");
const Predeclared = resolve.Predeclared;

/// The types of file Buck2 evaluates with Starlark that `load` and the injected globals tell apart.
pub const FileType = enum { bzl, buck, package };

/// What a file of one type is evaluated with: its dialect, and the names the host injects into it.
pub const Kind = struct {
    dialect: Dialect,
    predeclared: Predeclared,
};

/// The host's table of file types: a file of each type is evaluated with its `Kind`. A module `load` reads is a `.bzl` file.
pub const Kinds = struct {
    bzl: Kind,
    buck: Kind,
    package: Kind,

    /// The same kind for every type of file.
    pub fn all(kind: Kind) Kinds {
        return .{ .bzl = kind, .buck = kind, .package = kind };
    }

    pub fn of(k: Kinds, file_type: FileType) Kind {
        return switch (file_type) {
            .bzl => k.bzl,
            .buck => k.buck,
            .package => k.package,
        };
    }
};

/// A file of the host's tree: the cell it is in (empty for the host's one tree when it has no cells) and its path in the cell, its
/// directories separated by `/`.
pub const Path = struct {
    cell: []const u8 = "",
    path: []const u8,

    /// Written as Buck2 writes a cell path, `cell//path`; a path in no cell is written as it is.
    pub fn format(p: Path, w: *Writer) Writer.Error!void {
        if (p.cell.len != 0) try w.print("{s}//", .{p.cell});
        try w.writeAll(p.path);
    }

    /// The directory of the file: its path up to the last `/`, empty at the top of the cell.
    pub fn dir(p: Path) []const u8 {
        const slash = std.mem.lastIndexOfScalar(u8, p.path, '/') orelse return "";
        return p.path[0..slash];
    }
};

/// A file the host read: its text, the names it predeclares when they are not those of its type (null: its type's), and its place when
/// the host names it otherwise than the module string did (null: the place the string resolved to). A host whose cells have aliases gives
/// the file's place in its cell, so that `@alias//x.bzl` and `@cell//x.bzl` are one module, evaluated once.
pub const File = struct {
    text: []const u8,
    predeclared: ?Predeclared = null,
    at: ?Path = null,
};

/// The host's files: the file at `path`, or null when there is none. What it returns lives as long as the session (it allocates from
/// `arena`).
pub const Loader = struct {
    ctx: *anyopaque,
    read: *const fn (ctx: *anyopaque, arena: Allocator, path: Path) Allocator.Error!?File,
};

/// The path a module string names, or the message it is refused with.
pub const Resolved = union(enum) {
    path: Path,
    refused: []const u8,
};

/// The file the module string `spec` of a `load` in the file `from` names, as Buck2's `parse_import` resolves it (with relative imports
/// allowed and no directory from which parent directories are allowed).
pub fn resolveSpec(arena: Allocator, spec: []const u8, from: Path) Allocator.Error!Resolved {
    const colon = std.mem.indexOfScalar(u8, spec, ':') orelse {
        if (cellPrefixed(spec)) return cellPath(arena, spec, from);
        // A path relative to the loading file's directory: a forward relative path, else refused.
        if (relativePathError(spec) != null) return refuse(arena, "Invalid path `{s}` for file relative import path. Should be a forward relative path.", spec);
        return .{ .path = .{ .cell = from.cell, .path = try join(arena, from.dir(), spec) } };
    };
    const package = spec[0..colon];
    const file = spec[colon + 1 ..];
    if (file.len == 0) return refuse(arena, "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`, but got an empty filename. Got `{s}`", spec);
    if (!isFileName(file)) return refuse(arena, "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`, but got a path. Got `{s}`", spec);
    if (package.len == 0) return .{ .path = .{ .cell = from.cell, .path = try join(arena, from.dir(), file) } };
    if (!cellPrefixed(package)) return refuse(arena, "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`. Got `{s}`", spec);
    return switch (try cellPath(arena, package, from)) {
        .path => |p| .{ .path = .{ .cell = p.cell, .path = try join(arena, p.path, file) } },
        .refused => |m| .{ .refused = m },
    };
}

/// Whether `s` starts with a cell: `//` or `@<alias>//` (a `load` needs the `@`; Buck2's `has_cell_alias_prefix` with
/// `allow_missing_at_symbol` false).
fn cellPrefixed(s: []const u8) bool {
    const slashes = std.mem.indexOf(u8, s, "//") orelse return false;
    return slashes == 0 or s[0] == '@';
}

/// `[@]cell//path` (Buck2's `parse_cell_path`): the cell (the loading file's for none) and the path in it, a forward relative path.
fn cellPath(arena: Allocator, s: []const u8, from: Path) Allocator.Error!Resolved {
    const slashes = std.mem.indexOf(u8, s, "//").?;
    const alias = if (slashes > 0) s[1..slashes] else "";
    const rest = s[slashes + 2 ..];
    if (relativePathError(rest)) |kind| return .{ .refused = try std.fmt.allocPrint(arena, "{s}: `{s}`", .{ kind, rest }) };
    return .{ .path = .{ .cell = if (alias.len == 0) from.cell else alias, .path = rest } };
}

/// Why `p` is not a forward relative path, in Buck2's words (`verify_relative_path`, `PathErrorKind`); null when it is one. The empty path
/// is one.
fn relativePathError(p: []const u8) ?[]const u8 {
    if (p.len == 0) return null;
    if (p[0] == '/') return "expected a relative path but got an absolute path instead";
    if (std.mem.indexOfScalar(u8, p, '\\') != null) return "Relative path contains a backslash";
    var it = std.mem.splitScalar(u8, p, '/');
    while (it.next()) |c| {
        if (c.len == 0) return "Relative path contains an empty path component";
        if (std.mem.eql(u8, c, ".") or std.mem.eql(u8, c, "..")) return "expected a normalized path but got an un-normalized path instead";
    }
    return null;
}

/// Whether `s` is a file name (Buck2's `FileName::new`): not empty, not `.` or `..`, and no `/` or `\`.
fn isFileName(s: []const u8) bool {
    if (std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) return false;
    return std.mem.indexOfAny(u8, s, "/\\") == null;
}

fn join(arena: Allocator, dir: []const u8, rest: []const u8) Allocator.Error![]const u8 {
    if (dir.len == 0) return rest;
    if (rest.len == 0) return dir;
    return std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, rest });
}

fn refuse(arena: Allocator, comptime fmt: []const u8, spec: []const u8) Allocator.Error!Resolved {
    return .{ .refused = try std.fmt.allocPrint(arena, fmt, .{spec}) };
}
