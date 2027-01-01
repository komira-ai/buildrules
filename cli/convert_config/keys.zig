//! The `[config]` keys of the result, declared from the reads the scan found (scan.zig), and the reads that declare none.
//!
//! The engine names a key by its `key` alone (RULES.toml keys have no section: engine/rule/package.zig, `read_config`), so the reads of
//! one key are one declaration. Its type and default come from the reads, never silently: each declared key is listed for review with
//! the read it was typed from.
//!
//! - A literal default gives its type and value: a string `string`, an int `int`, `True` or `False` `bool`, a list of strings `list`. The
//!   engine then answers each read what Buck2 answers when nothing sets the key.
//! - With no default, or `None`, Buck2 answers None, which RULES.toml has no value for: a read that is the one argument of `int(...)` is
//!   declared `int` 0, any other `string` "". The listing says so.
//! - A value the root's `.buckconfig` sets for the section and key is the default, read as the type (an int, `true` or `false`), when
//!   Buck2 answers every read of the key from it: a `read_root_config`, or a `read_config` in a file of the root cell.
//!
//! Not declared, each listed with the reason: a read whose section or key is not a string literal; a read of a section that says where a
//! build runs (`[buildrules_re]`, `[buck2_re_client]`: the client that runs a build chooses that, and no worker property or endpoint
//! belongs in RULES.toml); a key that is not a name; a key read from two sections; reads of one key with other types or defaults; a
//! default that is not a literal; a value set in `.buckconfig` that is not of the type, holds a `$(...)`, or is set for a `list` key; a
//! value set in `.buckconfig` for a key a `read_config` outside the root cell reads, which Buck2 answers from that cell's configuration.

const std = @import("std");
const scan = @import("scan.zig");
const Chain = @import("chain.zig").Chain;
const buckconfig = @import("buckconfig.zig");
const rules_toml = @import("rules_toml");
const Allocator = std.mem.Allocator;
const Read = scan.Read;

/// The sections that say where a build runs: their reads are never declared, and their keys never copied.
pub const farm_sections = [_][]const u8{ "buildrules_re", "buck2_re_client" };

pub const farm_why = "it says where a build runs (worker properties, endpoints): the client that runs a build chooses that, so it is never copied into RULES.toml";

pub fn isFarm(section: []const u8) bool {
    for (farm_sections) |f| if (std.mem.eql(u8, f, section)) return true;
    return false;
}

/// A key of the result.
pub const Declared = struct {
    name: []const u8,
    value: rules_toml.ConfigValue,
    /// The section its reads name.
    section: []const u8,
    /// How it was typed, and from where, for the listing.
    why: []const u8,
    /// The `doc` of its declaration.
    doc: []const u8,
};

/// A read, or a key, that declares nothing: what it is and why.
pub const Line = struct { what: []const u8, why: []const u8 };

pub const Keys = struct {
    /// Sorted by name.
    declared: []const Declared,
    undeclared: []const Line,

    /// Whether a declared key is `section`.`key` of the `.buckconfig`.
    pub fn declares(k: Keys, section: []const u8, key: []const u8) bool {
        for (k.declared) |d| if (std.mem.eql(u8, d.name, key) and std.mem.eql(u8, d.section, section)) return true;
        return false;
    }
};

/// `read_config("section", "key")` at file:line, the words a line of the listing names a read with.
pub fn site(a: Allocator, r: Read) Allocator.Error![]const u8 {
    if (r.section == null or r.key == null) return std.fmt.allocPrint(a, "{s}(...) at {s}:{d}", .{ r.func, r.file, r.line });
    return std.fmt.allocPrint(a, "{s}(\"{s}\", \"{s}\") at {s}:{d}", .{ r.func, r.section.?, r.key.?, r.file, r.line });
}

const Typed = struct { value: rules_toml.ConfigValue, why: []const u8 };

/// The type and the default the read `r` gives its key, or null when its default is not a literal.
fn typed(r: Read) ?Typed {
    return switch (r.default) {
        .string => |s| .{ .value = .{ .string = s }, .why = "its default" },
        .int => |i| .{ .value = .{ .int = i }, .why = "its default" },
        .bool => |b| .{ .value = .{ .bool = b }, .why = "its default" },
        .list => |l| .{ .value = .{ .list = l }, .why = "its default" },
        .absent, .none => if (r.int_use)
            .{ .value = .{ .int = 0 }, .why = "no default, read as int(...)" }
        else
            .{ .value = .{ .string = "" }, .why = "no default (Buck2 gives None when nothing sets the key, and RULES.toml has no None)" },
        .other => null,
    };
}

pub fn sameValue(x: rules_toml.ConfigValue, y: rules_toml.ConfigValue) bool {
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .string => |s| std.mem.eql(u8, s, y.string),
        .int => |i| i == y.int,
        .bool => |b| b == y.bool,
        .list => |l| l.len == y.list.len and for (l, y.list) |p, q| {
            if (!std.mem.eql(u8, p, q)) break false;
        } else true,
    };
}

/// A value as the listing and a `doc` write it.
pub fn render(a: Allocator, v: rules_toml.ConfigValue) Allocator.Error![]const u8 {
    return switch (v) {
        .string => |s| std.fmt.allocPrint(a, "string \"{s}\"", .{s}),
        .int => |i| std.fmt.allocPrint(a, "int {d}", .{i}),
        .bool => |b| std.fmt.allocPrint(a, "bool {s}", .{if (b) "true" else "false"}),
        .list => |l| blk: {
            const quoted = try a.alloc([]const u8, l.len);
            for (l, quoted) |item, *q| q.* = try std.fmt.allocPrint(a, "\"{s}\"", .{item});
            break :blk std.fmt.allocPrint(a, "list [{s}]", .{try std.mem.join(a, ", ", quoted)});
        },
    };
}

/// The value `text` (set in `.buckconfig`) as the type of `like`, or null with the reason in `why` when it is not one.
fn fromConfig(text: []const u8, like: rules_toml.ConfigValue, why: *[]const u8) ?rules_toml.ConfigValue {
    if (std.mem.indexOf(u8, text, "$(") != null) {
        why.* = "the value set in .buckconfig holds a $(...), which convert-config does not expand";
        return null;
    }
    switch (like) {
        .string => return .{ .string = text },
        .int => {
            const i = std.fmt.parseInt(i64, text, 10) catch {
                why.* = "the value set in .buckconfig is not an int, the type its reads give the key";
                return null;
            };
            return .{ .int = i };
        },
        .bool => {
            if (std.ascii.eqlIgnoreCase(text, "true")) return .{ .bool = true };
            if (std.ascii.eqlIgnoreCase(text, "false")) return .{ .bool = false };
            why.* = "the value set in .buckconfig is not true or false, and its reads give the key the type bool";
            return null;
        },
        .list => {
            why.* = "its reads give the key the type list, and Buck2 answers them the text set in .buckconfig, not a list";
            return null;
        },
    }
}

fn isName(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return false;
    return true;
}

fn nameLess(_: void, x: Read, y: Read) bool {
    return std.mem.lessThan(u8, x.key.?, y.key.?);
}

/// The keys the reads `reads` declare, the values `cfg` (the root's .buckconfig) sets included, and each read that declares none.
/// `root_cell` is the cell at the root of the tree: Buck2 answers a `read_config` of its files, and every `read_root_config`, from `cfg`.
pub fn declare(a: Allocator, reads: []const Read, cfg: buckconfig.Config, root_cell: ?[]const u8) Allocator.Error!Keys {
    var undeclared: Chain(Line) = .{};
    var keyed: std.ArrayList(Read) = .empty;
    for (reads) |r| {
        if (r.section == null or r.key == null) {
            try undeclared.add(a, .{ .what = try site(a, r), .why = "its section or key is not a string literal, so no key can be declared from it: declare the key in [config] by hand if the build reads it" });
        } else if (isFarm(r.section.?)) {
            try undeclared.add(a, .{ .what = try site(a, r), .why = farm_why });
        } else if (!isName(r.key.?)) {
            try undeclared.add(a, .{ .what = try site(a, r), .why = "a key of RULES.toml is a name: letters, digits, `_` and `-`" });
        } else try keyed.append(a, r);
    }
    // Stable: the reads of one key stay in the order of their files and lines.
    std.mem.sort(Read, keyed.items, {}, nameLess);
    var declared: std.ArrayList(Declared) = .empty;
    var i: usize = 0;
    while (i < keyed.items.len) {
        var j = i + 1;
        while (j < keyed.items.len and std.mem.eql(u8, keyed.items[j].key.?, keyed.items[i].key.?)) j += 1;
        if (try declareOne(a, keyed.items[i..j], cfg, root_cell, &undeclared)) |d| try declared.append(a, d);
        i = j;
    }
    return .{ .declared = declared.items, .undeclared = try undeclared.slice(a) };
}

/// The declaration of one key from its reads `group`, or null with a line in `undeclared`.
fn declareOne(a: Allocator, group: []const Read, cfg: buckconfig.Config, root_cell: ?[]const u8, undeclared: *Chain(Line)) Allocator.Error!?Declared {
    const first = group[0];
    const key = first.key.?;
    const section = first.section.?;
    const what = try std.fmt.allocPrint(a, "key `{s}`, read at {s}", .{ key, try sites(a, group) });
    for (group[1..]) |r| if (!std.mem.eql(u8, r.section.?, section)) {
        try undeclared.add(a, .{ .what = what, .why = try std.fmt.allocPrint(a, "it is read from the sections [{s}] and [{s}], and a key of RULES.toml has no section: one key cannot give both", .{ section, r.section.? }) });
        return null;
    };
    var t: Typed = typed(first) orelse {
        try undeclared.add(a, .{ .what = what, .why = try std.fmt.allocPrint(a, "the default of {s} is not a literal, so it gives the key no type: declare it in [config] by hand", .{try site(a, first)}) });
        return null;
    };
    for (group[1..]) |r| {
        const other = typed(r) orelse {
            try undeclared.add(a, .{ .what = what, .why = try std.fmt.allocPrint(a, "the default of {s} is not a literal, so it gives the key no type: declare it in [config] by hand", .{try site(a, r)}) });
            return null;
        };
        if (!sameValue(t.value, other.value)) {
            try undeclared.add(a, .{ .what = what, .why = try std.fmt.allocPrint(a, "its reads give it two values, {s} ({s}) and {s} ({s}): declare it in [config] by hand", .{ try render(a, t.value), try site(a, first), try render(a, other.value), try site(a, r) }) });
            return null;
        }
    }
    var why = try std.fmt.allocPrint(a, "{s}, typed from {s}: {s}", .{ try render(a, t.value), t.why, try site(a, first) });
    if (cfg.get(section, key)) |set| {
        for (group) |r| if (!answeredByRoot(r, root_cell)) {
            const cell: []const u8 = if (r.cell) |c| try std.fmt.allocPrint(a, "it is in the cell `{s}`", .{c}) else "no cell holds it";
            try undeclared.add(a, .{ .what = what, .why = try std.fmt.allocPrint(a, "{s} is not in the root cell ({s}), and Buck2 answers a read_config from the configuration of its own cell, not from the value the root .buckconfig sets at line {d}: declare it in [config] by hand", .{ try site(a, r), cell, set.line }) });
            return null;
        };
        var refused: []const u8 = "";
        const v = fromConfig(set.value, t.value, &refused) orelse {
            try undeclared.add(a, .{ .what = what, .why = refused });
            return null;
        };
        t.value = v;
        why = try std.fmt.allocPrint(a, "{s}, the value .buckconfig sets at line {d}, typed from {s}: {s}", .{ try render(a, v), set.line, t.why, try site(a, first) });
    }
    if (group.len > 1) why = try std.fmt.allocPrint(a, "{s} (and {d} more reads)", .{ why, group.len - 1 });
    const doc = try std.fmt.allocPrint(a, "Read as [{s}] {s} at {s}; typed by buildrules convert-config ({s}). Say here what the key does.", .{ section, key, try sites(a, group), why });
    return .{ .name = key, .value = t.value, .section = section, .why = why, .doc = doc };
}

/// Buck2 answers the read `r` from the root's .buckconfig: it is a `read_root_config`, or a `read_config` of a file of the root cell.
fn answeredByRoot(r: Read, root_cell: ?[]const u8) bool {
    if (std.mem.eql(u8, r.func, "read_root_config")) return true;
    const cell = r.cell orelse return false;
    const root = root_cell orelse return false;
    return std.mem.eql(u8, cell, root);
}

/// `file:line, file:line` for each read of `group`.
fn sites(a: Allocator, group: []const Read) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (group, 0..) |r, i| try out.print(a, "{s}{s}:{d}", .{ if (i == 0) "" else ", ", r.file, r.line });
    return out.items;
}
