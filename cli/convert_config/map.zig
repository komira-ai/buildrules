//! A `.buckconfig` mapped to the tree of a RULES.toml (docs/rules-toml.md), and the listing of what did not map.
//!
//! | .buckconfig | RULES.toml |
//! |---|---|
//! | `[cells]` (or `[repositories]`) `name = path` | `[cells]` `name = "path"`, the path with no `./` or trailing `/` (`.` for the root) |
//! | `[cell_aliases]` (or `[repository_aliases]`) `alias = cell` | `[cell_aliases]` |
//! | `[external_cells]` `prelude = bundled` | `[external_cells.prelude]`, pinned to the prelude of the Buck2 release this program is paired with (`bundled_prelude`, docs/prelude-pin.md); listed for review |
//! | `[buildfile]` `includes = FILE` | `globals = "FILE"`; with none, `prelude//prelude.bzl` when a cell or external cell is named `prelude`, as Buck2 gives that file to every build file |
//! | `[buildfile]` `name = BUCK` | nothing: the engine reads RULES, the default of `build_file_name`, which `buildrules convert` copies from each BUCK file; noted |
//! | `[parser]` `target_platform_detector_spec` | `[platforms]` and `[[platform_detectors]]`: each `target:CELL//PATH/...->PLATFORM` a detector of the cell's path joined with PATH, deepest paths first; a later spec of a cell an earlier one of the cell already matches is listed |
//! | `[build]` `execution_platforms = TARGET` | `[platforms]` and `execution_platforms` |
//! | `[project]` `ignore = A, B` | `ignore = ["A", "B"]` |
//! | a key a `read_config` of the repository reads | `[config.KEY]`, typed from the reads (keys.zig), its default the value set |
//!
//! A platform is named by the target name of its label (`linux_x86_64` of `//platforms:linux_x86_64`); a second label with that target
//! name is named `CELL-TARGET`.
//!
//! Every other section and key is listed with the reason and left out: `[buck2]`, `[http]` and `[buck2_re_client]` have no equivalent
//! (docs/rules-toml.md, "Sections of .buckconfig that are gone"); `[buildrules_re]` says where a build runs and is never copied; an
//! external cell of another origin (`git`, whose tree RULES.toml pins by a digest `.buckconfig` does not hold) and its section
//! `[external_cell_NAME]`; a value RULES.toml refuses (a name or path of another shape, an alias that leads to no cell, a second globals file, a
//! detector of an external cell); and a key of any other section that no `read_config` reads. A line of the listing names the section
//! and the key, never the value: a value of a farm's section is an endpoint or a worker property.

const std = @import("std");
const toml = @import("toml");
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const buckconfig = @import("buckconfig.zig");
const scan = @import("scan.zig");
const Chain = @import("chain.zig").Chain;
const keys = @import("keys.zig");
const Allocator = std.mem.Allocator;
pub const Line = keys.Line;
const Named = scan.Named;

/// The prelude Buck2 bundles at the release whose prelude this repository's RULES.toml pins (docs/prelude-pin.md): what
/// `[external_cells] prelude = bundled` stands for. A test holds it to RULES.toml's `[external_cells.prelude]`.
pub const bundled_prelude = struct {
    pub const git = "https://github.com/facebook/buck2.git";
    pub const commit = "5b3b13d3eacefe325bf971369197e33c5f4b3968";
    pub const sha256 = "96131a16b3225163db59426940cb78dbc4fb70342dadb41d086725dfb34c922c";
    pub const subdir = "prelude";
};

/// The sections RULES.toml has no equivalent of, and why (docs/rules-toml.md, "Sections of .buckconfig that are gone").
pub const gone = [_]struct { []const u8, []const u8 }{
    .{ "buck2", "it set options of the buck2 program; RULES.toml describes the build, not one program that runs it" },
    .{ "http", "it set the HTTP client of buck2; each download of the engine is a pinned file, and the engine needs no settings to get it" },
    .{ "buck2_re_client", "it told buck2 where to send actions; the client that runs a build makes that choice, not the repository, so it is never copied into RULES.toml" },
};

/// What the command lists for review, besides the result.
pub const Review = struct {
    /// The `[config]` keys declared from reads, each with how it was typed.
    declared: []const keys.Declared,
    /// Each section, key or read that did not map, and why.
    unmapped: []const Line,
    /// What mapped with a change of meaning to look at.
    notes: []const Line,
    /// The files whose reads are not known (scan.zig, `Skipped`).
    unread: []const Line,
};

pub const Mapped = struct { root: *toml.Table, review: Review };

const Mapper = struct {
    a: Allocator,
    cfg: buckconfig.Config,
    unmapped: Chain(Line) = .{},
    notes: Chain(Line) = .{},
    cells: std.ArrayList(Named) = .empty,
    aliases: std.ArrayList(Named) = .empty,
    /// The external cells of the result: only the bundled prelude maps.
    prelude: bool = false,
    ignore: std.ArrayList([]const u8) = .empty,
    /// The compiled entries of `ignore` (labels.glob), which the scan walks with.
    ignored: std.ArrayList(labels.glob.Entry) = .empty,
    unignored: std.ArrayList(labels.glob.Entry) = .empty,
    globals: ?[]const u8 = null,
    build_files: []const []const u8 = &default_build_files,
    platforms: std.ArrayList(Named) = .empty,
    execution: std.ArrayList([]const u8) = .empty,
    detectors: std.ArrayList(Named) = .empty,
    /// The cell of each detector, in the order of `detectors` before its sort.
    detector_cells: std.ArrayList([]const u8) = .empty,
    /// The keys of mapped sections no mapping reads: `listRest` lists each once the reads are known.
    leftover: Chain(Leftover) = .{},

    const Leftover = struct { section: []const u8, key: buckconfig.Key };

    fn drop(m: *Mapper, comptime what: []const u8, what_values: anytype, comptime why: []const u8, why_values: anytype) Allocator.Error!void {
        try m.unmapped.add(m.a, .{ .what = try std.fmt.allocPrint(m.a, what, what_values), .why = try std.fmt.allocPrint(m.a, why, why_values) });
    }

    fn note(m: *Mapper, comptime what: []const u8, what_values: anytype, comptime why: []const u8, why_values: anytype) Allocator.Error!void {
        try m.notes.add(m.a, .{ .what = try std.fmt.allocPrint(m.a, what, what_values), .why = try std.fmt.allocPrint(m.a, why, why_values) });
    }

    fn dropKey(m: *Mapper, s: []const u8, k: buckconfig.Key, comptime why: []const u8, why_values: anytype) Allocator.Error!void {
        try m.drop("[{s}] {s} (line {d})", .{ s, k.name, k.line }, why, why_values);
    }

    fn isCell(m: *Mapper, name: []const u8) bool {
        if (m.prelude and std.mem.eql(u8, name, "prelude")) return true;
        return find(m.cells.items, name) != null;
    }

    /// The external cells of `[external_cells]`, then the cells of `[cells]` and `[repositories]` that are not external.
    fn mapCells(m: *Mapper) Allocator.Error!void {
        var external: std.ArrayList([]const u8) = .empty;
        if (m.cfg.section("external_cells")) |s| for (s.keys) |k| {
            try external.append(m.a, k.name);
            if (std.mem.eql(u8, k.value, "bundled") and std.mem.eql(u8, k.name, "prelude")) {
                m.prelude = true;
                try m.note("[external_cells] prelude = bundled (line {d})", .{k.line}, "pinned to the prelude of buck2 {s} (docs/prelude-pin.md): if this repository runs another buck2 release, set commit and sha256 to its prelude", .{bundled_prelude.commit});
            } else if (std.mem.eql(u8, k.value, "bundled")) {
                try m.dropKey("external_cells", k, "Buck2 bundles one cell, prelude", .{});
            } else if (std.mem.eql(u8, k.value, "git")) {
                try m.dropKey("external_cells", k, "RULES.toml pins an external cell by the digest of its tree (sha256), which .buckconfig does not hold: write [external_cells.{s}] with git, commit and sha256 by hand (docs/rules-toml.md)", .{k.name});
            } else {
                try m.dropKey("external_cells", k, "an external cell of RULES.toml is a git repository pinned by commit and tree digest; this origin is not one", .{});
            }
        };
        for (m.cfg.sections) |s| {
            if (!std.mem.startsWith(u8, s.name, "external_cell_")) continue;
            for (s.keys) |k| try m.dropKey(s.name, k, "the origin of an external cell, which does not map (see [external_cells])", .{});
        }
        for ([_][]const u8{ "cells", "repositories" }) |section| {
            const s = m.cfg.section(section) orelse continue;
            for (s.keys) |k| try m.mapCell(section, k, external.items);
        }
    }

    fn mapCell(m: *Mapper, section: []const u8, k: buckconfig.Key, external: []const []const u8) Allocator.Error!void {
        if (contains(external, k.name)) {
            if (!(m.prelude and std.mem.eql(u8, k.name, "prelude"))) try m.dropKey(section, k, "its external cell does not map (see [external_cells])", .{});
            return;
        }
        if (!isName(k.name)) return m.dropKey(section, k, "a cell of RULES.toml is named with letters, digits, `_` and `-` only", .{});
        const path = normalPath(k.value) orelse return m.dropKey(section, k, "a path of RULES.toml is relative, with no empty, `.` or `..` part", .{});
        if (labels.pathStartsWith(path, labels.cells.external_mount)) return m.dropKey(section, k, "the engine keeps the files of external cells below {s}/", .{labels.cells.external_mount});
        if (find(m.cells.items, k.name) != null) return m.dropKey(section, k, "the cell is named twice", .{});
        for (m.cells.items) |c| if (std.mem.eql(u8, c.value, path)) return m.dropKey(section, k, "the cell {s} has the same path", .{c.name});
        try m.cells.append(m.a, .{ .name = k.name, .value = path });
    }

    fn mapAliases(m: *Mapper) Allocator.Error!void {
        var candidates: std.ArrayList(struct { section: []const u8, key: buckconfig.Key }) = .empty;
        for ([_][]const u8{ "cell_aliases", "repository_aliases" }) |section| {
            const s = m.cfg.section(section) orelse continue;
            for (s.keys) |k| {
                if (!isName(k.name)) {
                    try m.dropKey(section, k, "an alias of RULES.toml is named with letters, digits, `_` and `-` only", .{});
                } else if (m.isCell(k.name)) {
                    try m.dropKey(section, k, "a cell has this name", .{});
                } else try candidates.append(m.a, .{ .section = section, .key = k });
            }
        }
        const named = try m.a.alloc(Named, candidates.items.len);
        for (candidates.items, named) |c, *n| n.* = .{ .name = c.key.name, .value = c.key.value };
        for (candidates.items) |c| {
            const target = c.key.value;
            // Buck2, as RULES.toml, follows an alias of an alias; the first of two aliases of one name is the one followed.
            if (!m.isCell(scan.resolveAlias(named, target))) {
                try m.dropKey(c.section, c.key, "it names no cell of the result, directly or through other aliases", .{});
                continue;
            }
            if (find(m.aliases.items, c.key.name) != null) {
                try m.dropKey(c.section, c.key, "the alias is named twice", .{});
                continue;
            }
            try m.aliases.append(m.a, .{ .name = c.key.name, .value = target });
        }
    }

    fn mapBuildfile(m: *Mapper) Allocator.Error!void {
        var include: ?[]const u8 = null;
        if (m.cfg.section("buildfile")) |s| for (s.keys) |k| {
            if (std.mem.eql(u8, k.name, "name")) {
                const names = try buckconfig.split(m.a, k.value, ",");
                m.build_files = names;
                if (names.len == 1 and std.mem.eql(u8, names[0], "BUCK")) {
                    try m.note("[buildfile] name (line {d})", .{k.line}, "the engine reads RULES, the default of build_file_name: `buildrules convert` writes a RULES beside each BUCK file", .{});
                } else {
                    try m.dropKey("buildfile", k, "the engine reads a build file named RULES or BUCK only", .{});
                }
            } else if (std.mem.eql(u8, k.name, "includes")) {
                const files = try buckconfig.split(m.a, k.value, " ,");
                for (files) |f| {
                    const g = globalsPath(m.a, f) catch |e| switch (e) {
                        error.OutOfMemory => return error.OutOfMemory,
                        error.NotBzl => {
                            try m.drop("[buildfile] includes `{s}` (line {d})", .{ f, k.line }, "globals is one `.bzl` file, a path or cell//path", .{});
                            continue;
                        },
                    };
                    if (include != null) {
                        try m.drop("[buildfile] includes `{s}` (line {d})", .{ f, k.line }, "RULES.toml has one globals file, the first include", .{});
                        continue;
                    }
                    include = g;
                }
            } else try m.leftover.add(m.a, .{ .section = "buildfile", .key = k });
        };
        const has_prelude = m.isCell("prelude");
        if (include) |g| {
            m.globals = g;
            if (has_prelude) try m.note("globals", .{}, "Buck2 gives each build file prelude//prelude.bzl besides [buildfile] includes; RULES.toml gives one globals file, the include", .{});
        } else if (has_prelude) {
            m.globals = "prelude//prelude.bzl";
            try m.note("globals", .{}, "prelude//prelude.bzl, the file Buck2 gives every build file when a cell is named prelude", .{});
        }
    }

    fn mapIgnore(m: *Mapper) Allocator.Error!void {
        const s = m.cfg.section("project") orelse return;
        for (s.keys) |k| {
            if (!std.mem.eql(u8, k.name, "ignore")) {
                try m.leftover.add(m.a, .{ .section = "project", .key = k });
                continue;
            }
            for (try buckconfig.split(m.a, k.value, ",")) |entry| switch (try ignoreEntry(m.a, entry)) {
                .refused => |why| try m.drop("[project] ignore `{s}` (line {d})", .{ entry, k.line }, "{s}", .{why}),
                .taken => |compiled| {
                    try m.ignore.append(m.a, entry);
                    try m.ignored.appendSlice(m.a, compiled.entries);
                    try m.unignored.appendSlice(m.a, compiled.unignored);
                },
            };
        }
    }

    /// The name of the platform `label` in `[platforms]`, added when it is not there; null when its label gives it no name.
    fn platform(m: *Mapper, label: []const u8) Allocator.Error!?[]const u8 {
        for (m.platforms.items) |p| if (std.mem.eql(u8, p.value, label)) return p.name;
        const slashes = std.mem.indexOf(u8, label, "//") orelse return null;
        const colon = std.mem.lastIndexOfScalar(u8, label, ':') orelse return null;
        if (colon < slashes) return null;
        const target = label[colon + 1 ..];
        if (!isName(target)) return null;
        const cell = if (slashes == 0) "root" else label[0..slashes];
        const name = if (find(m.platforms.items, target) == null) target else try std.fmt.allocPrint(m.a, "{s}-{s}", .{ cell, target });
        if (!isName(name) or find(m.platforms.items, name) != null) return null;
        try m.platforms.append(m.a, .{ .name = name, .value = label });
        return name;
    }

    fn mapParser(m: *Mapper) Allocator.Error!void {
        const s = m.cfg.section("parser") orelse return;
        for (s.keys) |k| {
            if (!std.mem.eql(u8, k.name, "target_platform_detector_spec")) {
                try m.leftover.add(m.a, .{ .section = "parser", .key = k });
                continue;
            }
            for (try buckconfig.split(m.a, k.value, " \t")) |spec| try m.mapSpec(spec, k.line);
        }
        // The engine takes the first detector that matches a package, by its path; Buck2 matches each spec within its cell. A detector
        // of a deeper path comes first, so a cell inside another gets its own; otherwise the order is Buck2's.
        std.mem.sort(Named, m.detectors.items, {}, deeperFirst);
        if (m.detectors.items.len == 0) return;
        for (m.cells.items) |c| {
            if (find(m.detectors.items, c.value) != null) continue;
            for (m.detectors.items) |d| {
                if (!(std.mem.eql(u8, d.name, ".") or labels.pathStartsWith(c.value, d.name))) continue;
                try m.note("platform_detectors: cell {s} ({s})", .{ c.name, c.value }, "its packages that no deeper detector matches get the platform {s} from the detector of {s}, where Buck2 gave them none", .{ d.value, d.name });
                break;
            }
        }
    }

    fn mapSpec(m: *Mapper, spec: []const u8, line: u32) Allocator.Error!void {
        const bad = "a spec RULES.toml maps is target:CELL//PATH/...->PLATFORM";
        if (!std.mem.startsWith(u8, spec, "target:")) return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, bad, .{});
        const arrow = std.mem.indexOf(u8, spec, "->") orelse return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, bad, .{});
        const pattern = spec["target:".len..arrow];
        const label = spec[arrow + 2 ..];
        const slashes = std.mem.indexOf(u8, pattern, "//") orelse return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, bad, .{});
        const rest = pattern[slashes + 2 ..];
        const sub = if (std.mem.eql(u8, rest, "...")) "" else if (std.mem.endsWith(u8, rest, "/...")) rest[0 .. rest.len - 4] else
            return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, bad, .{});
        var cell = pattern[0..slashes];
        if (cell.len == 0) cell = m.rootCell() orelse return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, "no cell of the result is at the root", .{});
        cell = scan.resolveAlias(m.aliases.items, cell);
        if (m.prelude and std.mem.eql(u8, cell, "prelude")) return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, "a detector of RULES.toml matches the packages of the repository by path, not those of an external cell", .{});
        const root = find(m.cells.items, cell) orelse return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, "it names no cell of the result", .{});
        const path = if (sub.len == 0) root else if (std.mem.eql(u8, root, ".")) sub else try std.mem.concat(m.a, u8, &.{ root, "/", sub });
        if (normalPath(path) == null or !std.mem.eql(u8, normalPath(path).?, path)) return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, "a path of RULES.toml is relative, with no empty, `.` or `..` part", .{});
        // Buck2 takes the first spec of a cell that matches a package: an earlier spec of the cell at this path or above it matches
        // every package of this one.
        for (m.detectors.items, m.detector_cells.items) |d, d_cell| {
            const shadows = std.mem.eql(u8, d.name, path) or (std.mem.eql(u8, d_cell, cell) and (std.mem.eql(u8, d.name, ".") or labels.pathStartsWith(path, d.name)));
            if (shadows) return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, "an earlier spec matches the same packages, and Buck2 takes the first", .{});
        }
        const name = try m.platform(label) orelse return m.drop("[parser] target_platform_detector_spec `{s}` (line {d})", .{ spec, line }, "its platform is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml", .{});
        try m.detectors.append(m.a, .{ .name = path, .value = name });
        try m.detector_cells.append(m.a, cell);
    }

    fn rootCell(m: *Mapper) ?[]const u8 {
        for (m.cells.items) |c| if (std.mem.eql(u8, c.value, ".")) return c.name;
        return null;
    }

    fn mapBuild(m: *Mapper) Allocator.Error!void {
        const s = m.cfg.section("build") orelse return;
        for (s.keys) |k| {
            if (!std.mem.eql(u8, k.name, "execution_platforms")) {
                try m.leftover.add(m.a, .{ .section = "build", .key = k });
                continue;
            }
            for (try buckconfig.split(m.a, k.value, " ,")) |label| {
                const name = try m.platform(label) orelse {
                    try m.drop("[build] execution_platforms `{s}` (line {d})", .{ label, k.line }, "it is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml", .{});
                    continue;
                };
                if (!contains(m.execution.items, name)) try m.execution.append(m.a, name);
            }
        }
    }

    /// The key `k` of `section`, which no mapping reads: nothing when a key is declared for it, else listed.
    fn listRest(m: *Mapper, declared: keys.Keys, reads: []const scan.Read, section: []const u8, k: buckconfig.Key) Allocator.Error!void {
        if (declared.declares(section, k.name)) return;
        if (isRead(reads, section, k.name)) return m.dropKey(section, k, "a read_config reads it, but no key is declared for it (see the reads listed above)", .{});
        try m.dropKey(section, k, "no key of RULES.toml maps it, and no read_config of the repository reads it", .{});
    }

    /// Each key of a section no mapping above reads: gone, a farm's, a declared key's, or nothing RULES.toml holds; then the keys the
    /// mappings left over.
    fn mapRest(m: *Mapper, declared: keys.Keys, reads: []const scan.Read) Allocator.Error!void {
        for (try m.leftover.slice(m.a)) |l| try m.listRest(declared, reads, l.section, l.key);
        const mapped = [_][]const u8{ "cells", "repositories", "cell_aliases", "repository_aliases", "external_cells", "buildfile", "project", "parser", "build" };
        for (m.cfg.sections) |s| {
            if (contains(&mapped, s.name) or std.mem.startsWith(u8, s.name, "external_cell_")) continue;
            const reason: ?[]const u8 = for (gone) |g| {
                if (std.mem.eql(u8, g[0], s.name)) break g[1];
            } else if (keys.isFarm(s.name)) keys.farm_why else null;
            if (s.keys.len == 0 and reason != null) try m.drop("[{s}] (line {d})", .{ s.name, s.line }, "{s}", .{reason.?});
            for (s.keys) |k| {
                if (reason) |why| try m.dropKey(s.name, k, "{s}", .{why}) else try m.listRest(declared, reads, s.name, k);
            }
        }
        for (m.cfg.includes) |inc| try m.drop("<file:{s}> (line {d})", .{ inc.path, inc.line }, "an include of another file is not read: .buckconfig.local and its like hold one machine's settings, which RULES.toml does not hold", .{});
    }
};

fn isRead(reads: []const scan.Read, section: []const u8, key: []const u8) bool {
    for (reads) |r| {
        const s = r.section orelse continue;
        const k = r.key orelse continue;
        if (std.mem.eql(u8, s, section) and std.mem.eql(u8, k, key)) return true;
    }
    return false;
}

fn deeperFirst(_: void, x: Named, y: Named) bool {
    return scan.depth(x.name) > scan.depth(y.name);
}

/// Buck2's default build file names, when `[buildfile] name` sets none.
pub const default_build_files = [_][]const u8{ "BUCK.v2", "BUCK" };

fn find(items: []const Named, name: []const u8) ?[]const u8 {
    for (items) |i| if (std.mem.eql(u8, i.name, name)) return i.value;
    return null;
}

fn contains(items: []const []const u8, s: []const u8) bool {
    for (items) |i| if (std.mem.eql(u8, i, s)) return true;
    return false;
}

pub fn isName(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return false;
    return true;
}

/// A path of `.buckconfig` as a path of RULES.toml: no `./` in front, no trailing `/`, `.` for the root; null for an absolute path or
/// one with an empty, `.` (inside) or `..` part.
pub fn normalPath(p: []const u8) ?[]const u8 {
    var s = std.mem.trimEnd(u8, p, "/");
    while (std.mem.startsWith(u8, s, "./")) s = s[2..];
    if (s.len == 0 or std.mem.eql(u8, s, ".")) return if (p.len == 0 or p[0] == '/') null else ".";
    var parts = std.mem.splitScalar(u8, s, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return null;
    }
    return s;
}

/// `[buildfile] includes` entry `f` as `globals`: `//a/b.bzl` and `//a:b.bzl` are `a/b.bzl`, `cell//a:b.bzl` is `cell//a/b.bzl`.
fn globalsPath(a: Allocator, f: []const u8) error{ OutOfMemory, NotBzl }![]const u8 {
    const text = if (std.mem.startsWith(u8, f, "@")) f[1..] else f;
    const slashes = std.mem.indexOf(u8, text, "//") orelse return error.NotBzl;
    const cell = text[0..slashes];
    const rest = try std.mem.replaceOwned(u8, a, text[slashes + 2 ..], ":", "/");
    const path = std.mem.trimStart(u8, rest, "/");
    if (!std.mem.endsWith(u8, path, ".bzl") or normalPath(path) == null or !std.mem.eql(u8, normalPath(path).?, path)) return error.NotBzl;
    if (cell.len == 0) return path;
    if (!isName(cell)) return error.NotBzl;
    return std.mem.concat(a, u8, &.{ cell, "//", path });
}

const Ignored = union(enum) { refused: []const u8, taken: labels.glob.Ignore };

/// The `ignore` entry `entry` compiled for the scan (labels.glob, Buck2's matcher), or why RULES.toml refuses it: the schema's own load
/// decides (rules_toml), and the matcher must take it too.
fn ignoreEntry(a: Allocator, entry: []const u8) Allocator.Error!Ignored {
    const root = try newTable(a);
    _ = try root.put(a, "ignore", .{ .array = try strings(a, &.{entry}) });
    if (try loadRefusal(a, root)) |r| {
        // `RULES.toml:1: ignore[0]: WHY` (rules_toml's `Refusal.message`): the listing names the entry, so WHY alone is kept.
        const prefix = try std.fmt.allocPrint(a, "{s}:{d}: {s}: ", .{ r.file, r.line, r.key });
        return .{ .refused = r.message[@min(prefix.len, r.message.len)..] };
    }
    var failure: labels.Failure = .{};
    const compiled = labels.glob.compile(a, &.{entry}, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return .{ .refused = failure.message },
    };
    return .{ .taken = compiled };
}

/// The refusal `rules_toml.load` gives the canonical text of `root`, or null when it loads.
pub fn loadRefusal(a: Allocator, root: *const toml.Table) Allocator.Error!?rules_toml.Refusal {
    var out = std.Io.Writer.Allocating.init(a);
    toml.emit(&out.writer, a, root) catch |e| switch (e) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
    };
    var refusal: rules_toml.Refusal = .{};
    _ = rules_toml.load(a, "RULES.toml", out.written(), &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return refusal,
    };
    return null;
}

pub fn newTable(a: Allocator) Allocator.Error!*toml.Table {
    const t = try a.create(toml.Table);
    t.* = .{};
    return t;
}

fn strings(a: Allocator, items: []const []const u8) Allocator.Error!*toml.Array {
    const arr = try a.create(toml.Array);
    arr.* = .{};
    for (items) |s| try arr.append(a, .{ .string = s });
    return arr;
}

const Entry = struct { []const u8, toml.Value };

/// A table of `entries`, in their order.
fn tableOf(a: Allocator, entries: []const Entry) Allocator.Error!*toml.Table {
    const t = try newTable(a);
    for (entries) |e| _ = try t.put(a, e[0], e[1]);
    return t;
}

fn namedTable(a: Allocator, items: []const Named) Allocator.Error!*toml.Table {
    const t = try newTable(a);
    for (items) |i| _ = try t.put(a, i.name, .{ .string = i.value });
    return t;
}

fn configValue(a: Allocator, v: rules_toml.ConfigValue) Allocator.Error!toml.Value {
    return switch (v) {
        .string => |s| .{ .string = s },
        .int => |i| .{ .integer = i },
        .bool => |b| .{ .boolean = b },
        .list => |l| .{ .array = try strings(a, l) },
    };
}

/// The tree of the RULES.toml `cfg` maps to, with the reads of the tree `t` (scan.zig), and what to review.
pub fn map(a: Allocator, cfg: buckconfig.Config, t: tree.Tree) Allocator.Error!Mapped {
    var m: Mapper = .{ .a = a, .cfg = cfg };
    try m.mapCells();
    try m.mapAliases();
    try m.mapBuildfile();
    try m.mapIgnore();
    try m.mapParser();
    try m.mapBuild();

    const ignore: labels.glob.Ignore = .{ .entries = m.ignored.items, .unignored = m.unignored.items };
    const scanned = try scan.scan(a, t, .{
        .build_files = m.build_files,
        .cells = m.cells.items,
        .aliases = m.aliases.items,
        .external = if (m.prelude) &.{"prelude"} else &.{},
        .ignore = ignore,
        .globals = m.globals,
    });
    const declared = try keys.declare(a, scanned.reads, cfg, m.rootCell());
    try m.mapRest(declared, scanned.reads);
    for (declared.undeclared) |u| try m.unmapped.add(a, u);
    var unread: Chain(Line) = .{};
    for (scanned.skipped) |s| try unread.add(a, .{ .what = s.path, .why = s.why });
    // Buck2 answers a read_config of a cell's files from that cell's own .buckconfig, which is not read here.
    for (m.cells.items) |c| {
        if (std.mem.eql(u8, c.value, ".")) continue;
        const path = try tree.join(a, c.value, ".buckconfig");
        var failure: tree.Failure = .{};
        _ = t.stat(a, path, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => continue,
        };
        try unread.add(a, .{ .what = path, .why = try std.fmt.allocPrint(a, "the .buckconfig of the cell {s} is not read: the values it sets for the read_config calls of that cell are not known", .{c.name}) });
    }

    // Each table is made in one loop over its entries (`tableOf`), the root's too.
    var entries: std.ArrayList(Entry) = .empty;
    try entries.ensureTotalCapacityPrecise(a, 9);
    if (m.globals) |g| entries.appendAssumeCapacity(.{ "globals", .{ .string = g } });
    if (m.ignore.items.len > 0) entries.appendAssumeCapacity(.{ "ignore", .{ .array = try strings(a, m.ignore.items) } });
    if (m.execution.items.len > 0) entries.appendAssumeCapacity(.{ "execution_platforms", .{ .array = try strings(a, m.execution.items) } });
    if (m.cells.items.len > 0) entries.appendAssumeCapacity(.{ "cells", .{ .table = try namedTable(a, m.cells.items) } });
    if (m.aliases.items.len > 0) entries.appendAssumeCapacity(.{ "cell_aliases", .{ .table = try namedTable(a, m.aliases.items) } });
    if (m.prelude) {
        const p = try tableOf(a, &.{
            .{ "git", .{ .string = bundled_prelude.git } },
            .{ "commit", .{ .string = bundled_prelude.commit } },
            .{ "sha256", .{ .string = bundled_prelude.sha256 } },
            .{ "subdir", .{ .string = bundled_prelude.subdir } },
        });
        entries.appendAssumeCapacity(.{ "external_cells", .{ .table = try tableOf(a, &.{.{ "prelude", .{ .table = p } }}) } });
    }
    if (m.platforms.items.len > 0) entries.appendAssumeCapacity(.{ "platforms", .{ .table = try namedTable(a, m.platforms.items) } });
    if (m.detectors.items.len > 0) {
        const arr = try a.create(toml.Array);
        arr.* = .{};
        for (m.detectors.items) |d| try arr.append(a, .{ .table = try tableOf(a, &.{ .{ "path", .{ .string = d.name } }, .{ "platform", .{ .string = d.value } } }) });
        entries.appendAssumeCapacity(.{ "platform_detectors", .{ .array = arr } });
    }
    if (declared.declared.len > 0) {
        const config = try newTable(a);
        for (declared.declared) |d| _ = try config.put(a, d.name, .{ .table = try tableOf(a, &.{
            .{ "type", .{ .string = @tagName(d.value) } },
            .{ "default", try configValue(a, d.value) },
            .{ "doc", .{ .string = d.doc } },
        }) });
        entries.appendAssumeCapacity(.{ "config", .{ .table = config } });
    }
    const root = try tableOf(a, entries.items);
    return .{ .root = root, .review = .{ .declared = declared.declared, .unmapped = try m.unmapped.slice(a), .notes = try m.notes.slice(a), .unread = try unread.slice(a) } };
}
