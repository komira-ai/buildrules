//! The cell resolver: built from a loaded RULES.toml, it maps cell aliases to cells, a path of the repository to its cell, package or
//! ignore entry, and a written pattern, label, configured label or load string (label.zig) to the cell names of labels.zig. A label and
//! a load string go through the same resolver, so `//` and an alias mean the same cell in both. labels.zig names the upstream Buck2
//! commit whose behaviour each part follows.
//!
//! - Cells. Each cell of `[cells]` is at its path (`.` is the root, the empty path here). Each external cell is mounted at
//!   `.external/<name>`: the path of the repository its files have in the paths and keys the engine writes, as Buck2 gives an external
//!   cell a path in the repository. A path belongs to the cell with the longest root that is a whole-part prefix of it, so the files of a
//!   cell nested in another belong to the nested cell (Buck2's `CellResolver::find`), and a recursive pattern of the outer cell does not
//!   cross into it.
//! - Aliases. Every cell and external cell name is an alias of itself. A `[cell_aliases]` entry names a cell, or an alias that names a
//!   cell; a longer chain is refused (below).
//! - Ignore. A path matched by an `ignore` entry (glob.zig), or below a directory matched by one, belongs to no package, and a recursive
//!   pattern lists no package there.
//!
//! The resolver is independent of where the repository is checked out: it holds paths relative to the root of the repository only, and
//! `relativize` turns an absolute path into one, so two checkouts give equal cells, packages and labels.

const std = @import("std");
const rules_toml = @import("rules_toml");
const labels = @import("labels.zig");
const grammar = @import("label.zig");
const glob = @import("glob.zig");
const Allocator = std.mem.Allocator;
const Failure = labels.Failure;
const Error = labels.Error;
const CellPath = labels.CellPath;

/// The directory of the repository below which external cells are mounted, one directory per cell.
pub const external_mount = ".external";

pub const Cell = struct {
    name: []const u8,
    /// The root of the cell, relative to the root of the repository; empty for the root cell.
    path: []const u8,
    external: bool = false,
};

pub const Alias = struct { name: []const u8, cell: []const u8 };

/// Where a text is read: its cell (what `//` means) and its package (what a relative pattern or `:name` is relative to; for a load
/// string, the directory of the loading file), relative to the root of the cell.
pub const Context = struct {
    cell: []const u8,
    package: []const u8 = "",
};

fn fail(a: Allocator, failure: *Failure, class: labels.Class, input: []const u8, parts: []const []const u8) Error {
    return labels.fail(a, failure, class, input, parts);
}

fn byPathLengthDescending(_: void, x: Cell, y: Cell) bool {
    return x.path.len > y.path.len;
}

fn byName(_: void, x: Alias, y: Alias) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

pub const Resolver = struct {
    /// The name of the cell at the root of the repository.
    root: []const u8,
    /// Every cell and external cell, the longest root first.
    cells: []const Cell,
    /// Every name a cell is known by, sorted by name: each cell's own name and each `[cell_aliases]` entry.
    aliases: []const Alias,
    ignore: glob.Ignore,

    /// The resolver of `rules`, allocated from `a`. It fails (with the input of the failure the file of `rules`, or the alias or entry
    /// at fault) when RULES.toml has no cell at `.`, a cell at or below the mount point of an external cell, an alias that names an alias
    /// of an alias, or an `ignore` entry that is not a glob glob.zig reads.
    pub fn init(a: Allocator, rules: *const rules_toml.Rules, failure: *Failure) Error!Resolver {
        const all = try a.alloc(Cell, rules.cells.len + rules.external_cells.len);
        var root: ?[]const u8 = null;
        for (rules.cells, all[0..rules.cells.len]) |c, *out| {
            const path = if (std.mem.eql(u8, c.path, ".")) "" else c.path;
            if (path.len == 0) root = c.name;
            out.* = .{ .name = c.name, .path = path };
        }
        for (rules.external_cells, all[rules.cells.len..]) |e, *out| {
            const mount = try std.mem.concat(a, u8, &.{ external_mount, "/", e.name });
            for (rules.cells) |c| {
                if (std.mem.eql(u8, c.path, mount))
                    return fail(a, failure, .duplicate_paths, c.name, &.{ "Two cells, `", c.name, "` and `", e.name, "`, share the same path `", mount, "`" });
                if (labels.pathStartsWith(c.path, mount))
                    return fail(a, failure, .nested_in_external_cell, c.name, &.{ "External cell `", e.name, "` cannot have a nested cell `", c.name, "`" });
            }
            out.* = .{ .name = e.name, .path = mount, .external = true };
        }
        const root_name = root orelse return fail(a, failure, .no_root_cell, rules.file, &.{"No cell name for the root path, add an entry for `.`"});
        std.mem.sort(Cell, all, {}, byPathLengthDescending);

        const aliases = try a.alloc(Alias, all.len + rules.cell_aliases.len);
        for (all, aliases[0..all.len]) |c, *out| out.* = .{ .name = c.name, .cell = c.name };
        for (rules.cell_aliases, aliases[all.len..]) |x, *out| {
            const cell = cellNamed(all, x.target) orelse for (rules.cell_aliases) |y| {
                if (std.mem.eql(u8, y.name, x.target)) break cellNamed(all, y.target);
            } else null;
            out.* = .{ .name = x.name, .cell = cell orelse
                return fail(a, failure, .alias_only_cell, x.name, &.{ "Cell name `", x.name, "` should be an alias for an existing cell, but `", x.target, "` isn't a known alias" }) };
        }
        std.mem.sort(Alias, aliases, {}, byName);

        return .{ .root = root_name, .cells = all, .aliases = aliases, .ignore = try glob.compile(a, rules.ignore, failure) };
    }

    /// The cell an alias names: `""` (written `//`) is the context's cell. An unknown alias fails with Buck2's message, which lists the
    /// names there are.
    pub fn cellOf(self: *const Resolver, a: Allocator, alias: []const u8, ctx: Context, input: []const u8, failure: *Failure) Error![]const u8 {
        if (alias.len == 0) return ctx.cell;
        for (self.aliases) |x| {
            if (std.mem.eql(u8, x.name, alias)) return x.cell;
        }
        var names: std.ArrayList([]const u8) = .empty;
        for (self.aliases, 0..) |x, i| try names.appendSlice(a, &.{ if (i == 0) "" else ", ", x.name });
        const known = try std.mem.concat(a, u8, names.items);
        return fail(a, failure, .unknown_cell_alias, input, &.{ "unknown cell alias: `", alias, "`. In cell `", ctx.cell, "`, known aliases are: `", known, "`" });
    }

    /// A written pattern (`grammar.lexPattern`) resolved in `ctx`: its cell alias to a cell, then, in Buck2's order, its package path
    /// checked (`grammar.checkPattern`), a relative package below the context's package.
    pub fn resolve(self: *const Resolver, a: Allocator, w: grammar.Written, ctx: Context, input: []const u8, failure: *Failure) Error!labels.Pattern {
        const cell = if (w.cell) |c| try self.cellOf(a, c, ctx, input, failure) else ctx.cell;
        try grammar.checkPattern(a, input, w, failure);
        const package = if (w.cell == null) try join(a, ctx.package, w.package) else w.package;
        return switch (w.kind) {
            .target => |t| .{ .target = .{ .cell = cell, .package = package, .name = t.name, .sub = t.sub } },
            .package => .{ .package = .{ .cell = cell, .path = package } },
            .recursive => .{ .recursive = .{ .cell = cell, .path = package } },
        };
    }

    /// Parses and resolves a target pattern read in `mode` in `ctx`.
    pub fn pattern(self: *const Resolver, a: Allocator, input: []const u8, mode: grammar.Mode, ctx: Context, failure: *Failure) Error!labels.Pattern {
        return self.resolve(a, try grammar.lexPattern(a, input, mode, failure), ctx, input, failure);
    }

    /// Parses and resolves a label: a pattern that names one target. A package or recursive pattern fails with Buck2's
    /// `TargetLiteralRequired`.
    pub fn label(self: *const Resolver, a: Allocator, input: []const u8, mode: grammar.Mode, ctx: Context, failure: *Failure) Error!labels.Label {
        return switch (try self.pattern(a, input, mode, ctx, failure)) {
            .target => |t| t,
            else => fail(a, failure, .literal_required, input, &.{ "Required a target literal, but got a non-literal pattern `", input, "`" }),
        };
    }

    /// Parses and resolves a configured label.
    pub fn configured(self: *const Resolver, a: Allocator, input: []const u8, mode: grammar.Mode, ctx: Context, failure: *Failure) Error!labels.ConfiguredLabel {
        const w = try grammar.lexConfigured(a, input, mode, failure);
        const p = try self.resolve(a, w.target, ctx, input, failure);
        try grammar.checkConfigured(a, input, w, failure);
        return .{ .label = p.target, .cfg = w.cfg, .exec = w.exec };
    }

    /// Parses and resolves a load string read in `ctx` (its package is the directory of the loading file): the file it names.
    pub fn load(self: *const Resolver, a: Allocator, input: []const u8, relative: grammar.Relative, ctx: Context, failure: *Failure) Error!CellPath {
        const w = try grammar.lexLoad(a, input, relative, failure);
        if (w.cell) |c| {
            const cell = try self.cellOf(a, c, ctx, input, failure);
            try grammar.checkLoad(a, input, w, failure);
            return .{ .cell = cell, .path = w.path };
        }
        return .{ .cell = ctx.cell, .path = try join(a, ctx.package, w.path) };
    }

    /// The cell and the path in it of `path`, a path relative to the root of the repository: the cell with the longest root above it.
    pub fn locate(self: *const Resolver, path: []const u8) CellPath {
        const c = self.cellAt(path);
        const rest = if (c.path.len == 0) path else if (path.len == c.path.len) "" else path[c.path.len + 1 ..];
        return .{ .cell = c.name, .path = rest };
    }

    /// The cell of `path`: the cell with the longest root above it. The root cell, last in `cells`, is above every path.
    fn cellAt(self: *const Resolver, path: []const u8) Cell {
        for (self.cells[0 .. self.cells.len - 1]) |c| {
            if (labels.pathStartsWith(path, c.path)) return c;
        }
        return self.cells[self.cells.len - 1];
    }

    /// The path relative to the root of the repository of `cp`. A cell RULES.toml does not declare fails with Buck2's
    /// `UnknownCellName`, which lists the cells there are.
    pub fn projectPath(self: *const Resolver, a: Allocator, cp: CellPath, failure: *Failure) Error![]const u8 {
        for (self.cells) |c| {
            if (!std.mem.eql(u8, c.name, cp.cell)) continue;
            return join(a, c.path, cp.path);
        }
        const names = try a.alloc([]const u8, self.cells.len);
        for (self.cells, names) |c, *n| n.* = c.name;
        std.mem.sort([]const u8, names, {}, lessThan);
        var parts: std.ArrayList([]const u8) = .empty;
        for (names, 0..) |n, i| try parts.appendSlice(a, &.{ if (i == 0) "" else ", ", n });
        const known = try std.mem.concat(a, u8, parts.items);
        return fail(a, failure, .unknown_cell_name, cp.cell, &.{ "unknown cell name: `", cp.cell, "`. known cell names are `", known, "`" });
    }

    /// The `ignore` entry that ignores `path` (relative to the root of the repository) or a directory above it; null when none does.
    pub fn ignored(self: *const Resolver, path: []const u8) ?[]const u8 {
        return self.ignore.match(path);
    }

    /// The package of the file `path` (relative to the root of the repository): the nearest directory above it, in its cell, that is in
    /// `package_dirs` (the directories of the repository that hold a build file). Null when the file is ignored, or no directory up to
    /// the root of its cell is a package.
    pub fn packageOf(self: *const Resolver, path: []const u8, package_dirs: []const []const u8) ?CellPath {
        if (self.ignored(path) != null) return null;
        const root = self.cellAt(path).path;
        var dir = path;
        while (dir.len > root.len) {
            dir = dir[0 .. std.mem.lastIndexOfScalar(u8, dir, '/') orelse 0];
            if (contains(package_dirs, dir)) return self.locate(dir);
        }
        return null;
    }

    /// The packages of the recursive pattern `under` (`cell//path/...`) among `package_dirs` (the directories of the repository that
    /// hold a build file), in their order: those in its cell at or below its path, not ignored. A directory of a nested cell is a package
    /// of the nested cell, so the pattern of the outer cell does not list it.
    pub fn packagesUnder(self: *const Resolver, a: Allocator, under: CellPath, package_dirs: []const []const u8) Allocator.Error![]const CellPath {
        var out: std.ArrayList(CellPath) = .empty;
        for (package_dirs) |d| {
            if (self.ignored(d) != null) continue;
            const cp = self.locate(d);
            if (cp.startsWith(under)) try out.append(a, cp);
        }
        return out.items;
    }
};

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn cellNamed(all: []const Cell, name: []const u8) ?[]const u8 {
    for (all) |c| {
        if (std.mem.eql(u8, c.name, name)) return c.name;
    }
    return null;
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

/// `dir/path`, or the one that is not empty.
fn join(a: Allocator, dir: []const u8, path: []const u8) Allocator.Error![]const u8 {
    if (dir.len == 0) return path;
    if (path.len == 0) return dir;
    return std.mem.concat(a, u8, &.{ dir, "/", path });
}

/// `abs` relative to `root`, both absolute paths: the root of a checkout and a path in it. A path outside the root, or one that is not
/// a forward relative path below it (an empty, `.` or `..` part), fails with `outside_root`.
pub fn relativize(a: Allocator, root: []const u8, abs: []const u8, failure: *Failure) Error![]const u8 {
    const r = std.mem.trimRight(u8, root, "/");
    const rest = if (std.mem.eql(u8, abs, r))
        ""
    else if (std.mem.startsWith(u8, abs, r) and abs.len > r.len and abs[r.len] == '/')
        abs[r.len + 1 ..]
    else
        return fail(a, failure, .outside_root, abs, &.{ "`", abs, "` is not below the root `", root, "` of the checkout" });
    if (grammar.pathFault(rest)) |why| return fail(a, failure, .outside_root, abs, &.{ why, ": `", rest, "`" });
    return rest;
}
