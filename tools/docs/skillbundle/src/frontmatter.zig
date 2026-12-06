// SPDX-License-Identifier: Apache-2.0
//! The front matter of a SKILL.md: the YAML block between a first line `---` and the next line `---`, and the body after it.
//!
//! It reads the part of YAML a skill's front matter needs, and refuses the rest rather than guess what a YAML reader would make of it:
//!
//!     ---
//!     name: pdf-tools                      a top-level key, `: `, a value
//!     description: "Text: with a colon."   a value is plain, "double-quoted" (escapes \" \\ \n \t) or 'single-quoted' ('' is ')
//!     metadata:                            the one map: each line under it is two spaces, a key, `: `, a value
//!       source: https://host/owner/name
//!     ---
//!
//! The keys are those of the Agent Skills specification: `name`, `description`, `license`, `compatibility`, `allowed-tools` and `metadata`;
//! a blank line and a line starting with `#` are skipped. Refused, each as one `Bad` with its line: no first line `---`; no closing line
//! `---`; a line that is not `key: value`; a key the specification does not have, or one given twice; `metadata` with a value or with no key
//! under it; an indented line not under `metadata`; a plain value that YAML would read as something else (one that starts with an
//! indicator, holds `: ` or ` #`, ends in `:`, or reads as a null, a boolean or a number) or that holds a control character; a quoted
//! value never closed, with text after its closing quote, or with an escape this reader does not take; text that is not UTF-8. A key with
//! no value is there with the empty value.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A value and the line of SKILL.md its key is on.
pub const Field = struct { value: []const u8, line: u32 };

/// A key of `metadata` and its value.
pub const Meta = struct { key: []const u8, value: []const u8, line: u32 };

pub const FrontMatter = struct {
    name: ?Field = null,
    description: ?Field = null,
    license: ?Field = null,
    compatibility: ?Field = null,
    allowed_tools: ?Field = null,
    metadata: []const Meta = &.{},
    /// The text after the closing line `---`.
    body: []const u8 = "",
    /// The line of SKILL.md the body starts on.
    body_line: u32 = 1,
};

/// Why the front matter cannot be read, and the line of SKILL.md where.
pub const Bad = struct { line: u32, message: []const u8 };

pub const Parsed = union(enum) { ok: FrontMatter, bad: Bad };

const keys = [_][]const u8{ "name", "description", "license", "compatibility", "allowed-tools", "metadata" };

/// A `Bad` at `line` whose message is `parts` joined. One function for every message, so the one allocation is one branch.
fn bad(alloc: Allocator, line: u32, parts: []const []const u8) Allocator.Error!Parsed {
    return .{ .bad = .{ .line = line, .message = try std.mem.concat(alloc, u8, parts) } };
}

/// The value of `raw` (the text after `key:`), or why it is refused.
pub const Scalar = union(enum) { ok: []const u8, bad: []const u8 };

/// The front matter and body of `text`, the bytes of a SKILL.md.
pub fn parse(alloc: Allocator, text: []const u8) Allocator.Error!Parsed {
    var lines = std.mem.splitScalar(u8, text, '\n');
    const first = lines.next().?;
    if (!std.mem.eql(u8, first, "---")) return bad(alloc, 1, &.{"SKILL.md starts with its front matter: a line `---`, the keys, and a line `---`"});
    var fm: FrontMatter = .{};
    var meta: std.ArrayList(Meta) = .empty;
    var seen = [_]bool{false} ** keys.len;
    // The line of a `metadata:` that has no key under it yet.
    var open_meta: ?u32 = null;
    var in_meta = false;
    var n: u32 = 1;
    while (lines.next()) |line| {
        n += 1;
        if (std.mem.eql(u8, line, "---")) {
            if (open_meta) |at| return bad(alloc, at, &.{"metadata holds no key; under `metadata:` each line is two spaces and `key: value`"});
            fm.metadata = meta.items;
            fm.body = text[@min(text.len, lines.index orelse text.len)..];
            fm.body_line = n + 1;
            return .{ .ok = fm };
        }
        if (!std.unicode.utf8ValidateSlice(line)) return bad(alloc, n, &.{"the front matter is not UTF-8"});
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == ' ') {
            if (!in_meta) return bad(alloc, n, &.{"an indented line not under `metadata:`"});
            if (line.len < 3 or line[1] != ' ' or line[2] == ' ') return bad(alloc, n, &.{"a line under `metadata:` is two spaces and `key: value`"});
            const kv = line[2..];
            const colon = std.mem.indexOfScalar(u8, kv, ':') orelse return bad(alloc, n, &.{"a line under `metadata:` is two spaces and `key: value`"});
            const key = kv[0..colon];
            if (!keyOk(key)) return bad(alloc, n, &.{"a metadata key is letters, digits, `_`, `.` and `-`"});
            for (meta.items) |m| {
                if (std.mem.eql(u8, m.key, key)) return bad(alloc, n, &.{ "metadata key `", key, "` given twice" });
            }
            const value = switch (try scalar(alloc, kv[colon + 1 ..])) {
                .ok => |v| v,
                .bad => |why| return bad(alloc, n, &.{ "metadata ", key, ": ", why }),
            };
            try meta.append(alloc, .{ .key = key, .value = value, .line = n });
            open_meta = null;
            continue;
        }
        in_meta = false;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return bad(alloc, n, &.{"a line of the front matter is `key: value`"});
        const key = line[0..colon];
        const k = for (keys, 0..) |name, i| {
            if (std.mem.eql(u8, name, key)) break i;
        } else return bad(alloc, n, &.{ "unknown key `", key, "`; the keys are name, description, license, compatibility, allowed-tools and metadata" });
        if (seen[k]) return bad(alloc, n, &.{ "key `", key, "` given twice" });
        seen[k] = true;
        const rest = line[colon + 1 ..];
        if (std.mem.eql(u8, key, "metadata")) {
            if (std.mem.trim(u8, rest, " ").len != 0) return bad(alloc, n, &.{"metadata is a map: a line `metadata:`, then two spaces and `key: value` a line"});
            in_meta = true;
            open_meta = n;
            continue;
        }
        const value = switch (try scalar(alloc, rest)) {
            .ok => |v| v,
            .bad => |why| return bad(alloc, n, &.{ key, ": ", why }),
        };
        const field: Field = .{ .value = value, .line = n };
        switch (k) {
            0 => fm.name = field,
            1 => fm.description = field,
            2 => fm.license = field,
            3 => fm.compatibility = field,
            else => fm.allowed_tools = field,
        }
    }
    return bad(alloc, 1, &.{"the front matter is never closed by a line `---`"});
}

fn keyOk(key: []const u8) bool {
    if (key.len == 0) return false;
    for (key) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.' and c != '-') return false;
    }
    return true;
}

/// The value written after `key:` in `raw`: empty, plain, double-quoted or single-quoted.
pub fn scalar(alloc: Allocator, raw: []const u8) Allocator.Error!Scalar {
    if (raw.len == 0) return .{ .ok = "" };
    if (raw[0] != ' ') return .{ .bad = "write a space after the `:`" };
    const v = std.mem.trim(u8, raw, " ");
    if (v.len == 0) return .{ .ok = "" };
    return switch (v[0]) {
        '"' => doubleQuoted(alloc, v),
        '\'' => singleQuoted(alloc, v),
        else => plain(v),
    };
}

/// What follows a closing quote: nothing, or spaces and a comment.
fn tailOk(tail: []const u8) bool {
    return tail.len == 0 or (tail[0] == ' ' and std.mem.startsWith(u8, std.mem.trimLeft(u8, tail, " "), "#"));
}

fn doubleQuoted(alloc: Allocator, v: []const u8) Allocator.Error!Scalar {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 1;
    while (i < v.len) : (i += 1) {
        const c = v[i];
        if (c == '"') {
            if (!tailOk(v[i + 1 ..])) return .{ .bad = "text after the closing quote" };
            return .{ .ok = out.items };
        }
        if (c < 0x20 or c == 0x7f) return .{ .bad = "a control character; write it as an escape" };
        if (c != '\\') {
            try out.append(alloc, c);
            continue;
        }
        i += 1;
        if (i == v.len) break;
        const escaped: u8 = switch (v[i]) {
            '"' => '"',
            '\\' => '\\',
            'n' => '\n',
            't' => '\t',
            else => return .{ .bad = "an escape other than \\\", \\\\, \\n and \\t" },
        };
        try out.append(alloc, escaped);
    }
    return .{ .bad = "the quote is never closed" };
}

fn singleQuoted(alloc: Allocator, v: []const u8) Allocator.Error!Scalar {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 1;
    while (i < v.len) : (i += 1) {
        const c = v[i];
        if (c < 0x20 or c == 0x7f) return .{ .bad = "a control character in a quoted value" };
        if (c != '\'') {
            try out.append(alloc, c);
            continue;
        }
        if (i + 1 < v.len and v[i + 1] == '\'') {
            try out.append(alloc, '\'');
            i += 1;
            continue;
        }
        if (!tailOk(v[i + 1 ..])) return .{ .bad = "text after the closing quote" };
        return .{ .ok = out.items };
    }
    return .{ .bad = "the quote is never closed" };
}

/// The YAML 1.1 words for null and the booleans, which a YAML reader does not read as text.
const words = [_][]const u8{
    "~",    "null", "Null", "NULL", "true", "True", "TRUE", "false", "False", "FALSE", "yes", "Yes", "YES",
    "no",   "No",   "NO",   "on",   "On",   "ON",   "off",  "Off",   "OFF",   "y",     "Y",   "n",   "N",
};

/// Whether YAML would read `v` as a number: after an optional sign, a `0x`, `0o` or `0b` integer; `.inf` or `.nan` in any of their
/// spellings; digits and `_` with at most one `.` and an optional exponent (`e`, an optional sign, digits); or digits and `_` parted by
/// `:` (a YAML 1.1 sexagesimal). A version such as `1.0.0` is none of these, and is text.
fn numberLike(v: []const u8) bool {
    // `plain` calls this with a value that is not empty.
    const s = if (v[0] == '+' or v[0] == '-') v[1..] else v;
    if (s.len > 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'o' or s[1] == 'b')) {
        for (s[2..]) |c| {
            if (!std.ascii.isHex(c) and c != '_') return false;
        }
        return true;
    }
    for ([_][]const u8{ ".inf", ".Inf", ".INF", ".nan", ".NaN", ".NAN" }) |w| {
        if (std.mem.eql(u8, s, w)) return true;
    }
    var digits: usize = 0;
    var dots: usize = 0;
    var colons: usize = 0;
    var i: usize = 0;
    while (i < s.len and s[i] != 'e' and s[i] != 'E') : (i += 1) {
        switch (s[i]) {
            '0'...'9' => digits += 1,
            '_' => {},
            '.' => dots += 1,
            ':' => colons += 1,
            else => return false,
        }
    }
    if (digits == 0 or dots > 1) return false;
    // A sexagesimal (`1:20`, `190:20:30.15`); `plain` has refused a value ending in `:` already.
    if (colons > 0) return i == s.len and s[0] != ':';
    if (i == s.len) return true;
    i += 1;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
    if (i == s.len) return false;
    for (s[i..]) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

fn plain(v: []const u8) Scalar {
    const c = v[0];
    if (std.mem.indexOfScalar(u8, ",[]{}#&*!|>%@`", c) != null) return .{ .bad = "a value starting with this character is not plain text in YAML; quote it" };
    if ((c == '-' or c == '?' or c == ':') and (v.len == 1 or v[1] == ' ')) return .{ .bad = "a value starting with this character is not plain text in YAML; quote it" };
    if (std.mem.indexOf(u8, v, ": ") != null or v[v.len - 1] == ':') return .{ .bad = "a plain value holding `: ` or ending in `:` is not text in YAML; quote it" };
    if (std.mem.indexOf(u8, v, " #") != null) return .{ .bad = "` #` starts a comment in YAML; quote the value" };
    for (v) |b| {
        if ((b < 0x20 and b != '\t') or b == 0x7f) return .{ .bad = "a control character; quote the value and write it as an escape" };
    }
    for (words) |w| {
        if (std.mem.eql(u8, v, w)) return .{ .bad = "YAML reads this value as a null or a boolean, not text; quote it" };
    }
    if (numberLike(v)) return .{ .bad = "YAML reads this value as a number, not text; quote it" };
    return .{ .ok = v };
}
