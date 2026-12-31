//! The `ignore` entries of RULES.toml, matched the way Buck2 matches `project.ignore` (app/buck2_common/src/ignores/ignore_set.rs; labels.zig
//! names the upstream commit). An entry with none of `* ? [ {` is a path: it ignores itself and everything below it. Any other entry is a
//! glob over the whole path, `/` between its parts:
//!
//! - `*` is any run of bytes within one part, `?` one byte within one part, and `[...]` one byte of a class (`[ab]`, `[a-z]`, `[!a]` or
//!   `[^a]` for the bytes not listed) within one part: none of them matches `/` (Buck2 builds its globs with `literal_separator`);
//! - `[` or `[!` followed by `]` takes that `]` as a member (`[]a]` is `]` or `a`), and a `-` first or last is a member (`[a-]`);
//! - `**` is a whole part: `**/x` is `x` in any directory, `x/**/y` is `y` in `x` or any directory below it, `x/**` everything below `x`
//!   (not `x` itself), `**` everything; parts of `**` may follow one another (`x/**/**/y` is `x/**/y`);
//! - `{a,b}` is either text; the texts hold no unescaped `{`;
//! - `\` makes the byte after it plain (`\*` is `*`, `\{` is `{`, `\]` in a class is `]`); an entry may not end in it. In a path entry (no
//!   `* ? [ {` at all) a `\` is a plain byte.
//!
//! An entry that starts with `!` (then any whitespace, after its trailing `/` is dropped) un-ignores what its text matches, read as above
//! (a plain `!name` covers `name` and everything below it). It wins wherever in the list it stands: a path is ignored when an ignored entry
//! matches it and no `!` entry matches it. A `!` with no path after it is refused.
//!
//! A glob matches the path it names only; `Ignore.match` tries each directory above a path too, as Buck2's walk never enters an ignored
//! directory, and a `!` entry un-ignores a directory only where it matches that directory itself.

const std = @import("std");
const labels = @import("labels.zig");
const Allocator = std.mem.Allocator;

const Bytes = std.StaticBitSet(256);

const Token = union(enum) {
    byte: u8,
    /// `*`
    run,
    /// `?`
    one,
    /// `[...]`: the bytes of `set` (`negated`: the bytes not in it).
    class: struct { set: Bytes, negated: bool },
    /// `**/` at the start of a part: no directory, or any directories, each with its `/`.
    any_dirs,
    /// `**` as the last part: the rest of the path, at least one byte.
    rest,
};

/// One compiled entry: a path, or the globs its `{a,b}` groups expand to.
pub const Entry = struct {
    /// The entry as RULES.toml writes it.
    text: []const u8,
    /// null for a path.
    globs: ?[]const []const Token,

    /// Whether the entry matches `path` itself (not a directory above it).
    pub fn matchesPath(self: Entry, path: []const u8) bool {
        const globs = self.globs orelse return labels.pathStartsWith(path, self.text);
        for (globs) |g| {
            if (matchAt(g, path, 0)) return true;
        }
        return false;
    }
};

pub const Ignore = struct {
    /// The entries that ignore, in their order.
    entries: []const Entry = &.{},
    /// The `!` entries, in their order, each with its text less the `!`.
    unignored: []const Entry = &.{},

    /// The first entry that ignores `path` (a path of the repository): one that matches it or a directory above it, where no `!` entry
    /// matches that same path. Null when none does.
    pub fn match(self: Ignore, path: []const u8) ?[]const u8 {
        for (self.entries) |e| {
            var end: usize = 0;
            while (end < path.len) {
                end = if (std.mem.indexOfScalarPos(u8, path, end + 1, '/')) |i| i else path.len;
                if (e.matchesPath(path[0..end]) and !self.unignores(path[0..end])) return e.text;
            }
        }
        return null;
    }

    /// Whether a `!` entry matches `path` itself.
    fn unignores(self: Ignore, path: []const u8) bool {
        for (self.unignored) |u| {
            if (u.matchesPath(path)) return true;
        }
        return false;
    }
};

/// Compiles the `ignore` entries. An entry that is not a glob of the forms above fails with `bad_ignore`, and so does a `!` entry that
/// names no path.
pub fn compile(a: Allocator, entries: []const []const u8, failure: *labels.Failure) labels.Error!Ignore {
    var ignored: std.ArrayList(Entry) = .empty;
    var unignored: std.ArrayList(Entry) = .empty;
    for (entries) |text| {
        const trimmed = std.mem.trimEnd(u8, text, "/");
        if (std.mem.startsWith(u8, trimmed, "!")) {
            const body = std.mem.trimStart(u8, trimmed[1..], &std.ascii.whitespace);
            if (body.len == 0) return labels.fail(a, failure, .bad_ignore, text, &.{"`project.ignore` has a `!` entry that names no path"});
            try unignored.append(a, try compileEntry(a, body, failure));
        } else {
            try ignored.append(a, try compileEntry(a, text, failure));
        }
    }
    return .{ .entries = ignored.items, .unignored = unignored.items };
}

fn compileEntry(a: Allocator, text: []const u8, failure: *labels.Failure) labels.Error!Entry {
    if (std.mem.indexOfAny(u8, text, "*?[{") == null) return .{ .text = text, .globs = null };
    var alternatives: std.ArrayList([]const u8) = .empty;
    try expand(a, text, &alternatives, failure);
    const globs = try a.alloc([]const Token, alternatives.items.len);
    for (alternatives.items, globs) |alt, *g| g.* = try tokens(a, text, alt, failure);
    return .{ .text = text, .globs = globs };
}

fn bad(a: Allocator, failure: *labels.Failure, text: []const u8, why: []const u8) labels.Error {
    return labels.fail(a, failure, .bad_ignore, text, &.{ "ignore entry `", text, "`: ", why });
}

/// The first byte of `chars` in `text` from `from` on that no `\` makes plain.
fn unescaped(text: []const u8, from: usize, chars: []const u8) ?usize {
    var i = from;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\\') {
            i += 1;
        } else if (std.mem.indexOfScalar(u8, chars, text[i]) != null) return i;
    }
    return null;
}

/// The texts of `text` with each `{a,b}` group replaced by one of its texts, in order.
fn expand(a: Allocator, text: []const u8, out: *std.ArrayList([]const u8), failure: *labels.Failure) labels.Error!void {
    const open = unescaped(text, 0, "{") orelse return out.append(a, text);
    const close = unescaped(text, open + 1, "{}") orelse return bad(a, failure, text, "a `{` with no `}`");
    if (text[close] == '{') return bad(a, failure, text, "a `{` inside a `{...}` group");
    var start = open + 1;
    while (true) {
        const end = unescaped(text[0..close], start, ",") orelse close;
        const one = try std.mem.concat(a, u8, &.{ text[0..open], text[start..end], text[close + 1 ..] });
        try expand(a, one, out, failure);
        if (end == close) return;
        start = end + 1;
    }
}

fn tokens(a: Allocator, text: []const u8, g: []const u8, failure: *labels.Failure) labels.Error![]const Token {
    // At most one token per byte.
    var out = try std.ArrayList(Token).initCapacity(a, g.len);
    var i: usize = 0;
    while (i < g.len) {
        const rest = g[i..];
        if (std.mem.startsWith(u8, rest, "**")) {
            if (i > 0 and g[i - 1] != '/') return bad(a, failure, text, whole_part);
            if (rest.len == 2) {
                out.appendAssumeCapacity(.rest);
            } else if (rest[2] == '/') {
                out.appendAssumeCapacity(.any_dirs);
            } else return bad(a, failure, text, whole_part);
            i += 3;
        } else if (rest[0] == '*') {
            out.appendAssumeCapacity(.run);
            i += 1;
        } else if (rest[0] == '?') {
            out.appendAssumeCapacity(.one);
            i += 1;
        } else if (rest[0] == '\\') {
            if (rest.len == 1) return bad(a, failure, text, "a `\\` at the end, with no byte to make plain");
            out.appendAssumeCapacity(.{ .byte = rest[1] });
            i += 2;
        } else if (rest[0] == '[') {
            const negated = rest.len > 1 and (rest[1] == '!' or rest[1] == '^');
            const start: usize = if (negated) 2 else 1;
            // A `]` first in the class is a member, not its end.
            const first = if (start < rest.len and rest[start] == ']') start + 1 else start;
            const close = unescaped(rest, first, "]") orelse return bad(a, failure, text, "a `[` with no `]`");
            const set = classSet(rest[start..close]);
            if (set.count() == 0) return bad(a, failure, text, "an empty `[]` class");
            out.appendAssumeCapacity(.{ .class = .{ .set = set, .negated = negated } });
            i += close + 1;
        } else {
            out.appendAssumeCapacity(.{ .byte = rest[0] });
            i += 1;
        }
    }
    return out.items;
}

const whole_part = "`**` is a whole part of the path (`**/x`, `x/**/y`, `x/**`)";

/// The bytes of a class body: each byte, and each range `x-y` as the bytes from `x` to `y`. A `\` makes the byte after it plain; a body
/// never ends in one, as `tokens` ends the class at the first `]` no `\` makes plain.
fn classSet(body: []const u8) Bytes {
    var set = Bytes.initEmpty();
    var i: usize = 0;
    while (i < body.len) {
        const lo = member(body, i);
        if (lo.next + 1 < body.len and body[lo.next] == '-') {
            const hi = member(body, lo.next + 1);
            if (lo.byte <= hi.byte) set.setRangeValue(.{ .start = lo.byte, .end = @as(usize, hi.byte) + 1 }, true);
            i = hi.next;
        } else {
            set.set(lo.byte);
            i = lo.next;
        }
    }
    return set;
}

/// The member of a class body at `i`, and where the next one starts.
fn member(body: []const u8, i: usize) struct { byte: u8, next: usize } {
    if (body[i] == '\\') return .{ .byte = body[i + 1], .next = i + 2 };
    return .{ .byte = body[i], .next = i + 1 };
}

/// Whether the tokens `g` match `s` from byte `at` to its end.
fn matchAt(g: []const Token, s: []const u8, at: usize) bool {
    if (g.len == 0) return at == s.len;
    const rest = g[1..];
    switch (g[0]) {
        .byte => |c| return at < s.len and s[at] == c and matchAt(rest, s, at + 1),
        .one => return at < s.len and s[at] != '/' and matchAt(rest, s, at + 1),
        .class => |k| {
            if (at == s.len or s[at] == '/') return false;
            const in = k.set.isSet(s[at]);
            return in != k.negated and matchAt(rest, s, at + 1);
        },
        .run => {
            var j = at;
            while (true) : (j += 1) {
                if (matchAt(rest, s, j)) return true;
                if (j == s.len or s[j] == '/') return false;
            }
        },
        .any_dirs => {
            if (matchAt(rest, s, at)) return true;
            var j = at;
            while (std.mem.indexOfScalarPos(u8, s, j, '/')) |slash| : (j = slash + 1) {
                if (matchAt(rest, s, slash + 1)) return true;
            }
            return false;
        },
        .rest => return at < s.len,
    }
}
