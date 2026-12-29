//! `RULES.toml` read into the typed values of rules_toml.zig, and every malformed shape refused (docs/rules-toml.md is the schema).
//!
//! `load` parses the text with the `toml` module, then reads each key of the schema into `Rules`. The first fault ends the load with
//! `error.InvalidRules`, and the `Refusal` it is handed holds the class of the fault, the file, the line, the key and a message that
//! names all three. A caller matches on the class, never on the text.
//!
//! Everything `load` returns, and every message, is allocated from the allocator it is handed, which is meant to be an arena that is freed
//! as a whole. A message is put together in one place (`refuse`), from parts the checks hand it, so that every check fails the same way.

const std = @import("std");
const toml = @import("toml");
const rt = @import("rules_toml.zig");
const Allocator = std.mem.Allocator;
const Class = rt.Class;
const Refusal = rt.Refusal;
const Error = rt.Error;
const Rules = rt.Rules;
const BuildFileName = rt.BuildFileName;
const ConfigType = rt.ConfigType;
const ConfigValue = rt.ConfigValue;
const Cell = rt.Cell;
const ExternalCell = rt.ExternalCell;
const Named = rt.Named;
const ConfigKey = rt.ConfigKey;
const PlatformDetector = rt.PlatformDetector;
const Npm = rt.Npm;

/// Parses `src`, the text of the file `file`, and reads it into `Rules`, all allocated from `arena`. A fault fails with
/// `error.InvalidRules` and fills `refusal`.
pub fn load(arena: Allocator, file: []const u8, src: []const u8, refusal: *Refusal) Error!Rules {
    var report: toml.Report = .{};
    const root = toml.parse(arena, src, .{}, &report) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidToml => {
            const f = report.failure.?;
            const column = std.fmt.allocPrint(arena, "{d}", .{f.column}) catch return error.OutOfMemory;
            return refuse(arena, refusal, .toml_syntax, file, f.line, &.{}, &.{ f.class.message(), " (column ", column, ")" });
        },
    };
    var l: Loader = .{ .a = arena, .file = file, .refusal = refusal };
    return l.rules(root);
}

/// Fills `refusal` and answers `error.InvalidRules`. The key is the concatenation of `key` (empty for a fault of the TOML syntax), the
/// reason the concatenation of `why`.
pub fn refuse(a: Allocator, refusal: *Refusal, class: Class, file: []const u8, line: u32, key: []const []const u8, why: []const []const u8) Error {
    const k = std.mem.concat(a, u8, key) catch return error.OutOfMemory;
    const reason = std.mem.concat(a, u8, why) catch return error.OutOfMemory;
    const sep = if (k.len == 0) "" else ": ";
    const message = std.fmt.allocPrint(a, "{s}:{d}: {s}{s}{s}", .{ file, line, k, sep, reason }) catch return error.OutOfMemory;
    refusal.* = .{ .class = class, .file = file, .line = line, .key = k, .message = message };
    return error.InvalidRules;
}

/// The keys of the top level.
const Section = enum {
    build_file_name,
    globals,
    ignore,
    execution_platforms,
    cells,
    external_cells,
    cell_aliases,
    platforms,
    toolchains,
    config,
    npm,
    platform_detectors,
};

fn listOf(comptime names: anytype) []const u8 {
    var s: []const u8 = names[0];
    for (names[1..]) |n| s = s ++ ", " ++ n;
    return s;
}

const sections_list = listOf(std.meta.fieldNames(Section));

/// The sections of .buckconfig with no equivalent, and why each is gone.
const gone = [_]struct { []const u8, []const u8 }{
    .{ "buck2", "it set options of the buck2 program; RULES.toml describes the build, not one program that runs it" },
    .{ "http", "it set the HTTP client of buck2; each download of the engine is a pinned file, and the engine needs no settings to get it" },
    .{ "buck2_re_client", "it told buck2 where to send actions; the client that runs a build makes that choice, not the repository" },
};

/// The sections of .buckconfig that a key of RULES.toml replaces, and that key.
const moved = [_]struct { []const u8, []const u8 }{
    .{ "repositories", "[cells]" },
    .{ "repository_aliases", "[cell_aliases]" },
    .{ "buildfile", "build_file_name" },
    .{ "project", "ignore" },
};

const external_fields = [_][]const u8{ "git", "commit", "sha256", "subdir" };
const config_fields = [_][]const u8{ "type", "default", "doc" };
const detector_fields = [_][]const u8{ "path", "platform" };
const npm_fields = [_][]const u8{ "registry", "max_download_bytes" };

/// A value of a table and the line of its key.
const Found = struct { v: toml.Value, line: u32 };

fn find(t: *const toml.Table, key: []const u8) ?Found {
    for (t.keys.items, t.values.items, t.lines.items) |k, v, line| {
        if (std.mem.eql(u8, k, key)) return .{ .v = v, .line = line };
    }
    return null;
}

fn isName(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return false;
    }
    return true;
}

fn isPath(s: []const u8) bool {
    if (std.mem.eql(u8, s, ".")) return true;
    var parts = std.mem.splitScalar(u8, s, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

/// Whether `s` is an https URL: `https://`, a host, an optional port, and an optional path, with no user, query or fragment, and no byte
/// that is a space, a control or not ASCII. (A password comes only after a user, and a host the parser gives is never empty.)
fn isRegistry(s: []const u8) bool {
    if (!std.mem.startsWith(u8, s, "https://")) return false;
    for (s) |c| if (c <= ' ' or c >= 0x7f) return false;
    const uri = std.Uri.parse(s) catch return false;
    if (uri.host == null) return false;
    return uri.user == null and uri.query == null and uri.fragment == null;
}

fn isHex(s: []const u8, len: usize) bool {
    if (s.len != len) return false;
    for (s) |c| {
        if (!std.ascii.isDigit(c) and (c < 'a' or c > 'f')) return false;
    }
    return true;
}

fn typeName(v: toml.Value) []const u8 {
    return switch (v) {
        .string => "a string",
        .integer => "an integer",
        .float => "a float",
        .boolean => "a boolean",
        .datetime => "a date-time",
        .array => "an array",
        .table => "a table",
    };
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

fn namedLine(list: []const Named, n: []const u8) ?u32 {
    for (list) |x| {
        if (std.mem.eql(u8, x.name, n)) return x.line;
    }
    return null;
}

fn cellLine(known: []const Cell, external: []const ExternalCell, n: []const u8) ?u32 {
    for (known) |c| {
        if (std.mem.eql(u8, c.name, n)) return c.line;
    }
    for (external) |c| {
        if (std.mem.eql(u8, c.name, n)) return c.line;
    }
    return null;
}

fn aliasTarget(aliases: []const Named, n: []const u8) ?Named {
    for (aliases) |x| {
        if (std.mem.eql(u8, x.name, n)) return x;
    }
    return null;
}

const Loader = struct {
    a: Allocator,
    file: []const u8,
    refusal: *Refusal,

    fn fail(l: *Loader, class: Class, line: u32, key: []const []const u8, why: []const []const u8) Error {
        return refuse(l.a, l.refusal, class, l.file, line, key, why);
    }

    fn join(l: *Loader, parent: []const u8, key: []const u8) Error![]const u8 {
        return std.mem.concat(l.a, u8, &.{ parent, ".", key });
    }

    fn index(l: *Loader, parent: []const u8, i: usize) Error![]const u8 {
        return std.fmt.allocPrint(l.a, "{s}[{d}]", .{ parent, i });
    }

    fn wrongType(l: *Loader, v: toml.Value, line: u32, key: []const u8, want: []const u8) Error {
        return l.fail(.wrong_type, line, &.{key}, &.{ "the value is ", typeName(v), "; it must be ", want });
    }

    fn string(l: *Loader, v: toml.Value, line: u32, key: []const u8) Error![]const u8 {
        return switch (v) {
            .string => |s| s,
            else => return l.wrongType(v, line, key, "a string"),
        };
    }

    /// A string that is not empty.
    fn text(l: *Loader, v: toml.Value, line: u32, key: []const u8) Error![]const u8 {
        const s = try l.string(v, line, key);
        if (s.len == 0) return l.fail(.bad_value, line, &.{key}, &.{"the value is empty"});
        return s;
    }

    fn table(l: *Loader, v: toml.Value, line: u32, key: []const u8) Error!*toml.Table {
        return switch (v) {
            .table => |t| t,
            else => return l.wrongType(v, line, key, "a table"),
        };
    }

    fn array(l: *Loader, v: toml.Value, line: u32, key: []const u8) Error![]const toml.Value {
        return switch (v) {
            .array => |x| x.items.items,
            else => return l.wrongType(v, line, key, "an array"),
        };
    }

    fn name(l: *Loader, s: []const u8, line: u32, key: []const u8) Error!void {
        if (!isName(s)) return l.fail(.bad_value, line, &.{key}, &.{ "`", s, "` is not a name: a name holds only letters, digits, `_` and `-`" });
    }

    fn path(l: *Loader, s: []const u8, line: u32, key: []const u8) Error![]const u8 {
        if (!isPath(s)) return l.fail(.bad_value, line, &.{key}, &.{ "`", s, "` is not a path: a path is relative, has `/` between its parts, and has no empty, `.` or `..` part (the root is `.`)" });
        return s;
    }

    /// Refuses a key of the entry `t` (`key`) other than `fields`; `list` names them.
    fn onlyFields(l: *Loader, t: *const toml.Table, key: []const u8, fields: []const []const u8, list: []const u8) Error!void {
        for (t.keys.items, t.lines.items) |k, line| {
            if (!contains(fields, k)) return l.fail(.unknown_key, line, &.{ key, ".", k }, &.{ "`", k, "` is not a key of ", key, " (the keys: ", list, ")" });
        }
    }

    const Field = struct { v: toml.Value, line: u32, key: []const u8 };

    /// The field `field_name` of the entry `t` (`key`): its value, its line and its key, or a refusal that it is missing.
    fn field(l: *Loader, t: *const toml.Table, key: []const u8, field_name: []const u8) Error!Field {
        const f = find(t, field_name) orelse return l.fail(.missing_key, t.line, &.{ key, ".", field_name }, &.{ "the entry has no `", field_name, "`" });
        return .{ .v = f.v, .line = f.line, .key = try l.join(key, field_name) };
    }

    fn rules(l: *Loader, root: *const toml.Table) Error!Rules {
        var found = std.EnumArray(Section, ?Found).initFill(null);
        for (root.keys.items, root.values.items, root.lines.items) |k, v, line| {
            for (gone) |g| {
                if (std.mem.eql(u8, k, g[0])) return l.fail(.gone_section, line, &.{k}, &.{ "[", k, "] of .buckconfig is gone: ", g[1] });
            }
            for (moved) |m| {
                if (std.mem.eql(u8, k, m[0])) return l.fail(.moved_section, line, &.{k}, &.{ "[", k, "] of .buckconfig is ", m[1], " in RULES.toml" });
            }
            const section = std.meta.stringToEnum(Section, k) orelse
                return l.fail(.unknown_key, line, &.{k}, &.{ "`", k, "` is not a key of RULES.toml (the keys: ", sections_list, ")" });
            found.set(section, .{ .v = v, .line = line });
        }
        var r: Rules = .{ .file = l.file };
        if (found.get(.build_file_name)) |f| r.build_file_name = try l.buildFileName(f.v, f.line);
        if (found.get(.globals)) |f| r.globals = try l.globals(f.v, f.line);
        if (found.get(.ignore)) |f| r.ignore = try l.ignore(f.v, f.line);
        if (found.get(.cells)) |f| r.cells = try l.cells(f.v, f.line);
        if (found.get(.external_cells)) |f| r.external_cells = try l.externalCells(f.v, f.line, r.cells);
        if (found.get(.cell_aliases)) |f| r.cell_aliases = try l.cellAliases(f.v, f.line, r.cells, r.external_cells);
        if (found.get(.platforms)) |f| r.platforms = try l.namedTargets(f.v, f.line, "platforms");
        if (found.get(.execution_platforms)) |f| r.execution_platforms = try l.executionPlatforms(f.v, f.line, r.platforms);
        if (found.get(.toolchains)) |f| r.toolchains = try l.namedTargets(f.v, f.line, "toolchains");
        if (found.get(.config)) |f| r.config = try l.config(f.v, f.line);
        if (found.get(.npm)) |f| r.npm = try l.npm(f.v, f.line);
        if (found.get(.platform_detectors)) |f| r.platform_detectors = try l.detectors(f.v, f.line, r.platforms);
        return r;
    }

    fn buildFileName(l: *Loader, v: toml.Value, line: u32) Error!BuildFileName {
        const s = try l.string(v, line, "build_file_name");
        return std.meta.stringToEnum(BuildFileName, s) orelse
            return l.fail(.bad_value, line, &.{"build_file_name"}, &.{ "`", s, "` is not a build file name: it is `RULES` (the default) or `BUCK`" });
    }

    fn globals(l: *Loader, v: toml.Value, line: u32) Error![]const u8 {
        const written = try l.string(v, line, "globals");
        // `cell//path` names a file of a cell (a name or an alias, as the cells of `[cells]`, `[external_cells]` and `[cell_aliases]` are written);
        // any other value is a path of the repository.
        const s = if (std.mem.indexOf(u8, written, "//")) |at| blk: {
            try l.name(written[0..at], line, "globals");
            _ = try l.path(written[at + 2 ..], line, "globals");
            break :blk written;
        } else try l.path(written, line, "globals");
        if (!std.mem.endsWith(u8, s, ".bzl")) return l.fail(.bad_value, line, &.{"globals"}, &.{ "`", s, "` is not a `.bzl` file" });
        return s;
    }

    fn ignore(l: *Loader, v: toml.Value, line: u32) Error![]const []const u8 {
        const items = try l.array(v, line, "ignore");
        const out = try l.a.alloc([]const u8, items.len);
        for (items, out, 0..) |item, *o, i| {
            const k = try l.index("ignore", i);
            o.* = try l.path(try l.string(item, line, k), line, k);
        }
        return out;
    }

    fn cells(l: *Loader, v: toml.Value, line: u32) Error![]const Cell {
        const t = try l.table(v, line, "cells");
        const out = try l.a.alloc(Cell, t.count());
        for (t.keys.items, t.values.items, t.lines.items, out, 0..) |k, x, kl, *o, i| {
            const key = try l.join("cells", k);
            try l.name(k, kl, key);
            const p = try l.path(try l.string(x, kl, key), kl, key);
            for (out[0..i]) |earlier| {
                if (std.mem.eql(u8, earlier.path, p)) return l.fail(.duplicate_path, kl, &.{key}, &.{ "the path `", p, "` is the path of the cell `", earlier.name, "` too" });
            }
            o.* = .{ .name = k, .path = p, .line = kl };
        }
        return out;
    }

    fn externalCells(l: *Loader, v: toml.Value, line: u32, known: []const Cell) Error![]const ExternalCell {
        const t = try l.table(v, line, "external_cells");
        const out = try l.a.alloc(ExternalCell, t.count());
        for (t.keys.items, t.values.items, t.lines.items, out) |k, x, kl, *o| {
            const key = try l.join("external_cells", k);
            try l.name(k, kl, key);
            if (cellLine(known, &.{}, k) != null) return l.fail(.duplicate_name, kl, &.{key}, &.{ "`", k, "` is the name of a cell too" });
            const e = try l.table(x, kl, key);
            try l.onlyFields(e, key, &external_fields, comptime listOf(external_fields));
            const git = try l.field(e, key, "git");
            const commit = try l.field(e, key, "commit");
            const sha = try l.field(e, key, "sha256");
            o.* = .{
                .name = k,
                .git = try l.text(git.v, git.line, git.key),
                .commit = try l.string(commit.v, commit.line, commit.key),
                .sha256 = try l.string(sha.v, sha.line, sha.key),
                .line = kl,
                .sha256_line = sha.line,
            };
            if (!isHex(o.commit, 40)) return l.fail(.bad_value, commit.line, &.{commit.key}, &.{ "`", o.commit, "` is not a commit: a commit is 40 lowercase hexadecimal digits" });
            if (!isHex(o.sha256, 64)) return l.fail(.bad_value, sha.line, &.{sha.key}, &.{ "`", o.sha256, "` is not a SHA-256: it is 64 lowercase hexadecimal digits" });
            if (find(e, "subdir")) |sub| {
                const sub_key = try l.join(key, "subdir");
                const p = try l.path(try l.string(sub.v, sub.line, sub_key), sub.line, sub_key);
                o.subdir = if (std.mem.eql(u8, p, ".")) "" else p;
            }
        }
        return out;
    }

    fn cellAliases(l: *Loader, v: toml.Value, line: u32, known: []const Cell, external: []const ExternalCell) Error![]const Named {
        const t = try l.table(v, line, "cell_aliases");
        const out = try l.a.alloc(Named, t.count());
        for (t.keys.items, t.values.items, t.lines.items, out) |k, x, kl, *o| {
            const key = try l.join("cell_aliases", k);
            try l.name(k, kl, key);
            if (cellLine(known, external, k) != null) return l.fail(.duplicate_name, kl, &.{key}, &.{ "`", k, "` is the name of a cell too" });
            o.* = .{ .name = k, .target = try l.string(x, kl, key), .line = kl };
        }
        for (out) |alias| {
            if (cellLine(known, external, alias.target) == null and aliasTarget(out, alias.target) == null) {
                return l.fail(.unknown_name, alias.line, &.{ "cell_aliases.", alias.name }, &.{ "`", alias.target, "` is not a cell, an external cell or an alias" });
            }
        }
        // Each alias leads to a cell or into a cycle, and each cycle holds an alias whose walk comes back to it: the walk from every alias
        // finds every cycle. A walk of more steps than there are aliases has gone round a cycle that does not hold its start. `why` holds
        // the message of a cycle: its head, the start, then ` -> ` and an alias for each step.
        const why = try l.a.alloc([]const u8, 2 + 2 * out.len);
        why[0] = "the aliases make a cycle: ";
        for (out) |start| {
            why[1] = start.name;
            var n: usize = 2;
            var at = start;
            for (0..out.len) |_| {
                const next = aliasTarget(out, at.target) orelse break;
                why[n] = " -> ";
                why[n + 1] = next.name;
                n += 2;
                if (std.mem.eql(u8, next.name, start.name)) return l.fail(.alias_cycle, start.line, &.{ "cell_aliases.", start.name }, why[0..n]);
                at = next;
            }
        }
        return out;
    }

    /// `[platforms]` or `[toolchains]` (`section`): names and target labels.
    fn namedTargets(l: *Loader, v: toml.Value, line: u32, section: []const u8) Error![]const Named {
        const t = try l.table(v, line, section);
        const out = try l.a.alloc(Named, t.count());
        for (t.keys.items, t.values.items, t.lines.items, out) |k, x, kl, *o| {
            const key = try l.join(section, k);
            try l.name(k, kl, key);
            o.* = .{ .name = k, .target = try l.text(x, kl, key), .line = kl };
        }
        return out;
    }

    fn platformName(l: *Loader, platforms: []const Named, s: []const u8, line: u32, key: []const u8) Error!void {
        if (namedLine(platforms, s) == null) return l.fail(.unknown_name, line, &.{key}, &.{ "`", s, "` is not a platform of [platforms]" });
    }

    fn executionPlatforms(l: *Loader, v: toml.Value, line: u32, platforms: []const Named) Error![]const []const u8 {
        const items = try l.array(v, line, "execution_platforms");
        const out = try l.a.alloc([]const u8, items.len);
        for (items, out, 0..) |item, *o, i| {
            const k = try l.index("execution_platforms", i);
            const s = try l.string(item, line, k);
            try l.platformName(platforms, s, line, k);
            if (contains(out[0..i], s)) return l.fail(.duplicate_name, line, &.{k}, &.{ "`", s, "` is in the list two times" });
            o.* = s;
        }
        return out;
    }

    fn config(l: *Loader, v: toml.Value, line: u32) Error![]const ConfigKey {
        const t = try l.table(v, line, "config");
        const out = try l.a.alloc(ConfigKey, t.count());
        for (t.keys.items, t.values.items, t.lines.items, out) |k, x, kl, *o| {
            const key = try l.join("config", k);
            try l.name(k, kl, key);
            const e = try l.table(x, kl, key);
            try l.onlyFields(e, key, &config_fields, comptime listOf(config_fields));
            const ty = try l.field(e, key, "type");
            const def = try l.field(e, key, "default");
            const doc = try l.field(e, key, "doc");
            const type_name = try l.string(ty.v, ty.line, ty.key);
            const declared = std.meta.stringToEnum(ConfigType, type_name) orelse
                return l.fail(.bad_value, ty.line, &.{ty.key}, &.{ "`", type_name, "` is not a config type: it is `string`, `int`, `bool` or `list`" });
            o.* = .{
                .name = k,
                .type = declared,
                .default = try l.configValue(declared, def),
                .doc = try l.text(doc.v, doc.line, doc.key),
                .line = kl,
            };
        }
        std.mem.sort(ConfigKey, out, {}, struct {
            fn less(_: void, x: ConfigKey, y: ConfigKey) bool {
                return std.mem.lessThan(u8, x.name, y.name);
            }
        }.less);
        return out;
    }

    fn mismatch(l: *Loader, declared: ConfigType, got: toml.Value, line: u32, key: []const u8) Error {
        return l.fail(.config_type_mismatch, line, &.{key}, &.{ "the value is ", typeName(got), ", and the declared type is `", @tagName(declared), "`" });
    }

    fn configValue(l: *Loader, declared: ConfigType, def: Field) Error!ConfigValue {
        const v = def.v;
        switch (declared) {
            .string => if (v == .string) return .{ .string = v.string },
            .int => if (v == .integer) return .{ .int = v.integer },
            .bool => if (v == .boolean) return .{ .bool = v.boolean },
            .list => if (v == .array) {
                const items = v.array.items.items;
                const out = try l.a.alloc([]const u8, items.len);
                for (items, out, 0..) |item, *o, i| {
                    if (item != .string) return l.mismatch(declared, item, def.line, try l.index(def.key, i));
                    o.* = item.string;
                }
                return .{ .list = out };
            },
        }
        return l.mismatch(declared, v, def.line, def.key);
    }

    /// `[npm]`: `registry`, an https URL (`isRegistry`), and `max_download_bytes`, at least 1; each absent key keeps its default.
    fn npm(l: *Loader, v: toml.Value, line: u32) Error!Npm {
        const t = try l.table(v, line, "npm");
        try l.onlyFields(t, "npm", &npm_fields, comptime listOf(npm_fields));
        var out: Npm = .{};
        if (find(t, "registry")) |f| {
            const s = try l.string(f.v, f.line, "npm.registry");
            if (!isRegistry(s)) return l.fail(.bad_value, f.line, &.{"npm.registry"}, &.{ "`", s, "` is not an https URL: one is `https://`, a host and its port if any, and a path if any, with no user, query or fragment, in visible ASCII" });
            if (std.mem.endsWith(u8, s, "/")) return l.fail(.bad_value, f.line, &.{"npm.registry"}, &.{ "`", s, "` ends with `/`: write it without, as each package's path is joined to it with a `/`" });
            out.registry = s;
        }
        if (find(t, "max_download_bytes")) |f| {
            const n = switch (f.v) {
                .integer => |i| i,
                else => return l.wrongType(f.v, f.line, "npm.max_download_bytes", "an integer"),
            };
            if (n < 1) return l.fail(.bad_value, f.line, &.{"npm.max_download_bytes"}, &.{ "`", try std.fmt.allocPrint(l.a, "{d}", .{n}), "` is not a number of bytes a download may have: it is 1 or more" });
            out.max_download_bytes = @intCast(n);
        }
        return out;
    }

    fn detectors(l: *Loader, v: toml.Value, line: u32, platforms: []const Named) Error![]const PlatformDetector {
        const items = try l.array(v, line, "platform_detectors");
        const out = try l.a.alloc(PlatformDetector, items.len);
        for (items, out, 0..) |item, *o, i| {
            const key = try l.index("platform_detectors", i);
            const e = try l.table(item, line, key);
            try l.onlyFields(e, key, &detector_fields, comptime listOf(detector_fields));
            const p = try l.field(e, key, "path");
            const pf = try l.field(e, key, "platform");
            const platform = try l.string(pf.v, pf.line, pf.key);
            o.* = .{ .path = try l.path(try l.string(p.v, p.line, p.key), p.line, p.key), .platform = platform, .line = e.line };
            try l.platformName(platforms, platform, pf.line, pf.key);
        }
        return out;
    }
};
