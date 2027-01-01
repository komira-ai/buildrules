//! A `.buckconfig` read as Buck2 reads one (app/buck2_common/src/legacy_configs, at the commit docs/prelude-pin.md names): sections and
//! their keys, each key with its value and the line it is set on.
//!
//! - A line that is empty, or whose first character that is not a space or a tab is `#` or `;`, is a comment.
//! - `[name]` opens the section `name` (spaces inside the brackets are dropped). A section opened twice is one section: its keys add up.
//! - `key = value` sets a key of the section open above it: the text before the first `=` is the key and the text after it the value,
//!   each with the spaces and tabs around it dropped. A key set twice in one section has the value of the last line that sets it, and
//!   keeps the place of the first.
//! - A value whose line ends in `\` goes on on the next line: the `\` is dropped and the next line, less its leading spaces and tabs,
//!   follows, as many lines as end so.
//! - `<file:PATH>` and `<?file:PATH>` include another file. It is not read here: the line is kept as an include (`Config.includes`), for
//!   the command to list, since the usual one, `.buckconfig.local`, holds one machine's settings and not the repository's.
//!
//! A key set before any section, and a line that is none of the above, is refused with its line.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Key = struct { name: []const u8, value: []const u8, line: u32 };

pub const Section = struct { name: []const u8, line: u32, keys: []const Key };

/// An include line: the path it names, and its line.
pub const Include = struct { path: []const u8, line: u32 };

pub const Config = struct {
    /// In the order each was first opened.
    sections: []const Section,
    includes: []const Include,

    /// The value of `key` in `section`, or null when the file does not set it.
    pub fn get(c: Config, name: []const u8, key: []const u8) ?Key {
        const s = c.section(name) orelse return null;
        for (s.keys) |k| if (std.mem.eql(u8, k.name, key)) return k;
        return null;
    }

    pub fn section(c: Config, name: []const u8) ?Section {
        for (c.sections) |s| if (std.mem.eql(u8, s.name, name)) return s;
        return null;
    }
};

/// What `parse` gives: the config, or the line of the first fault and why.
pub const Parsed = union(enum) {
    config: Config,
    fault: struct { line: u32, message: []const u8 },
};

const Building = struct {
    name: []const u8,
    line: u32,
    keys: std.ArrayList(Key) = .empty,
};

/// Reads `src`, the text of a `.buckconfig`. Everything it gives is allocated in `a` (an arena suits it).
pub fn parse(a: Allocator, src: []const u8) Allocator.Error!Parsed {
    var sections: std.ArrayList(Building) = .empty;
    var includes: std.ArrayList(Include) = .empty;
    var current: ?usize = null;
    var lines = std.mem.splitScalar(u8, src, '\n');
    var number: u32 = 0;
    while (lines.next()) |raw| {
        number += 1;
        const at = number;
        const line = std.mem.trim(u8, stripCr(raw), " \t");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;
        if (line[0] == '[') {
            if (line[line.len - 1] != ']') return fault(at, "a section header has no closing `]`");
            const name = std.mem.trim(u8, line[1 .. line.len - 1], " \t");
            if (name.len == 0) return fault(at, "a section header names no section");
            current = for (sections.items, 0..) |s, i| {
                if (std.mem.eql(u8, s.name, name)) break i;
            } else blk: {
                try sections.append(a, .{ .name = name, .line = at });
                break :blk sections.items.len - 1;
            };
            continue;
        }
        if (line[0] == '<') {
            const body = if (std.mem.startsWith(u8, line, "<?file:")) line[7..] else if (std.mem.startsWith(u8, line, "<file:")) line[6..] else "";
            if (body.len < 2 or body[body.len - 1] != '>') return fault(at, try std.fmt.allocPrint(a, "`{s}` is not an include: an include is <file:PATH> or <?file:PATH>", .{line}));
            try includes.append(a, .{ .path = body[0 .. body.len - 1], .line = at });
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse
            return fault(at, try std.fmt.allocPrint(a, "`{s}` is not a section header, a comment, an include or `key = value`", .{line}));
        const name = std.mem.trim(u8, line[0..eq], " \t");
        if (name.len == 0) return fault(at, "a line sets a value with no key");
        var value: []const u8 = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.endsWith(u8, value, "\\")) {
            value = value[0 .. value.len - 1];
            while (lines.next()) |next| {
                number += 1;
                const more = std.mem.trimStart(u8, stripCr(next), " \t");
                const goes_on = std.mem.endsWith(u8, more, "\\");
                const piece = if (goes_on) more[0 .. more.len - 1] else std.mem.trimEnd(u8, more, " \t");
                value = try std.mem.concat(a, u8, &.{ value, piece });
                if (!goes_on) break;
            }
        }
        const s = &sections.items[current orelse return fault(at, try std.fmt.allocPrint(a, "`{s}` is set before any section", .{name}))];
        for (s.keys.items) |*k| {
            if (std.mem.eql(u8, k.name, name)) {
                k.value = value;
                k.line = at;
                break;
            }
        } else try s.keys.append(a, .{ .name = name, .value = value, .line = at });
    }
    const out = try a.alloc(Section, sections.items.len);
    for (sections.items, out) |s, *o| o.* = .{ .name = s.name, .line = s.line, .keys = s.keys.items };
    return .{ .config = .{ .sections = out, .includes = includes.items } };
}

fn stripCr(line: []const u8) []const u8 {
    return std.mem.trimEnd(u8, line, "\r");
}

fn fault(line: u32, message: []const u8) Parsed {
    return .{ .fault = .{ .line = line, .message = message } };
}

/// The parts of a list value: split at each of `separators`, each part with the spaces and tabs around it dropped, empty parts dropped.
pub fn split(a: Allocator, value: []const u8, separators: []const u8) Allocator.Error![]const []const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, value, separators);
    while (it.next()) |p| {
        const part = std.mem.trim(u8, p, " \t");
        if (part.len != 0) try parts.append(a, part);
    }
    return parts.items;
}
