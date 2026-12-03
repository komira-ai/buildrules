//! Which paths of a working tree a capture leaves out: those the `ignore` entries of RULES.toml name (docs/rules-toml.md, "ignore"), and
//! those the `.gitignore` files of the tree name, read as git reads them.
//!
//! A path is matched as its names, from the root. A pattern is compiled to parts: `**`, any number of names, or the pattern of one name,
//! where `*` is any run of characters, `?` one character, `[...]` one character of a class and `\` makes the next character plain. A `**`
//! that is the last part matches one name or more (`x/**` is what is below `x`, not `x`); elsewhere it matches none or more.
//!
//! An entry of RULES.toml with none of `*`, `?`, `[` and `{` is a path, matched name for name. Any other is a glob, refused at `init` unless
//! it has the form the schema gives: no `\` at its end, every class closed, every `{a,b}` group closed and without a `{` in it, `**` only as
//! a whole part, no empty part. A group is expanded first, so `x/{a,b}` is the two globs `x/a` and `x/b`. The entry `.` is the root, so it
//! matches every path.
//!
//! A `.gitignore` is read line by line as git reads it (a byte order mark at its start and a `\r` at the end of a line are dropped): a blank line or one that starts with `#` holds no pattern; trailing spaces are
//! dropped unless a `\` comes before them; a leading `!` makes the pattern bring back what an earlier one left out; a trailing `/` makes it
//! match directories only; a pattern with a `/` before its end is anchored to the directory of its file (a leading `/` is dropped), and one
//! without is matched at every depth below it. In a class `[^...]` negates as `[!...]` does, and `[:alpha:]` and the other POSIX classes
//! name their characters. A malformed class matches nothing. The patterns of a deeper file come before those of the files above it, and the
//! last pattern of a file before the ones above it in the file: the first of them that matches a path decides.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// How the pattern of one name reads a class: git's `[^a]` negates and `[:alpha:]` names a POSIX class; the globs of RULES.toml do neither.
pub const Flavor = enum { git, rules };

/// One part of a compiled pattern.
pub const Part = union(enum) {
    /// Any number of names (see the file comment for the last part).
    any,
    /// One name, by a pattern.
    glob: []const u8,
    /// One name, as it is.
    literal: []const u8,
};

/// Why an entry of RULES.toml is not a glob of the form the schema gives.
pub const GlobError = error{
    /// The glob ends with `\`.
    EndsWithEscape,
    /// A `[` with no `]` to close its class.
    UnclosedClass,
    /// A `{` with no `}` to close its group.
    UnclosedGroup,
    /// A `{` inside a group.
    NestedGroup,
    /// A `**` that is not a whole part, as in `a**` or `**.o`.
    StarsInPart,
    /// An empty part: the glob starts or ends with `/`, or has `//`.
    EmptyPart,
    /// Its groups expand to more than `max_alternatives` globs.
    TooManyAlternatives,
};

/// The most globs the groups of one entry may expand to.
pub const max_alternatives = 4096;

/// Whether the parts match the names, every name (see the file comment for `**`).
pub fn matchParts(parts: []const Part, names: []const []const u8, flavor: Flavor) bool {
    if (parts.len == 0) return names.len == 0;
    switch (parts[0]) {
        .any => {
            if (parts.len == 1) return names.len > 0;
            var skip: usize = 0;
            while (skip <= names.len) : (skip += 1) {
                if (matchParts(parts[1..], names[skip..], flavor)) return true;
            }
            return false;
        },
        .literal => |l| return names.len > 0 and std.mem.eql(u8, l, names[0]) and matchParts(parts[1..], names[1..], flavor),
        .glob => |g| return names.len > 0 and matchName(g, names[0], flavor) and matchParts(parts[1..], names[1..], flavor),
    }
}

/// Whether the pattern `pat` matches the whole of `name`.
pub fn matchName(pat: []const u8, name: []const u8, flavor: Flavor) bool {
    var p: usize = 0;
    var n: usize = 0;
    // Where the last `*` was, and the first character of the name it does not cover yet: on a mismatch it covers one more.
    var star: ?usize = null;
    var star_n: usize = 0;
    while (p < pat.len or n < name.len) {
        if (p < pat.len and pat[p] == '*') {
            star = p;
            star_n = n;
            p += 1;
            continue;
        }
        if (p < pat.len and n < name.len) {
            if (step(pat[p..], name[n], flavor)) |len| {
                p += len;
                n += 1;
                continue;
            }
        }
        const s = star orelse return false;
        if (star_n == name.len) return false;
        star_n += 1;
        p = s + 1;
        n = star_n;
    }
    return true;
}

/// The length of the start of `pat` (not a `*`) when it matches the character `c`; null when it does not.
fn step(pat: []const u8, c: u8, flavor: Flavor) ?usize {
    switch (pat[0]) {
        '?' => return 1,
        '[' => {
            const k = class(pat, c, flavor) orelse return null;
            return if (k.hit) k.len else null;
        },
        '\\' => return if (pat.len > 1 and pat[1] == c) 2 else null,
        else => return if (pat[0] == c) 1 else null,
    }
}

/// A class at the start of a pattern: its length and whether `c` is of it.
const Class = struct { len: usize, hit: bool };

/// The class at the start of `pat` (which starts with `[`); null when no `]` closes it or, for git, it names an unknown POSIX class.
fn class(pat: []const u8, c: u8, flavor: Flavor) ?Class {
    var i: usize = 1;
    var negate = false;
    if (i < pat.len and (pat[i] == '!' or (flavor == .git and pat[i] == '^'))) {
        negate = true;
        i += 1;
    }
    var hit = false;
    const first = i;
    while (i < pat.len) {
        if (pat[i] == ']' and i > first) return .{ .len = i + 1, .hit = hit != negate };
        if (flavor == .git and std.mem.startsWith(u8, pat[i..], "[:")) {
            const end = std.mem.indexOfPos(u8, pat, i + 2, ":]") orelse return null;
            const test_fn = posixClass(pat[i + 2 .. end]) orelse return null;
            hit = hit or test_fn(c);
            i = end + 2;
            continue;
        }
        const lo = classChar(pat, &i) orelse return null;
        var hi = lo;
        if (i + 1 < pat.len and pat[i] == '-' and pat[i + 1] != ']') {
            i += 1;
            hi = classChar(pat, &i) orelse return null;
        }
        hit = hit or (lo <= c and c <= hi);
    }
    return null;
}

/// The character of a class at `i.*` (after a `\`, the one after it), moving `i` past it; null when a `\` ends the pattern.
fn classChar(pat: []const u8, i: *usize) ?u8 {
    if (pat[i.*] == '\\') {
        if (i.* + 1 == pat.len) return null;
        i.* += 1;
    }
    defer i.* += 1;
    return pat[i.*];
}

const posix_classes = [_]struct { []const u8, *const fn (u8) bool }{
    .{ "alnum", std.ascii.isAlphanumeric },
    .{ "alpha", std.ascii.isAlphabetic },
    .{ "blank", isBlank },
    .{ "cntrl", std.ascii.isControl },
    .{ "digit", std.ascii.isDigit },
    .{ "graph", isGraph },
    .{ "lower", std.ascii.isLower },
    .{ "print", std.ascii.isPrint },
    .{ "punct", isPunct },
    .{ "space", std.ascii.isWhitespace },
    .{ "upper", std.ascii.isUpper },
    .{ "xdigit", std.ascii.isHex },
};

fn posixClass(name: []const u8) ?*const fn (u8) bool {
    for (posix_classes) |pc| if (std.mem.eql(u8, pc[0], name)) return pc[1];
    return null;
}

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t';
}

fn isGraph(c: u8) bool {
    return std.ascii.isPrint(c) and c != ' ';
}

fn isPunct(c: u8) bool {
    return isGraph(c) and !std.ascii.isAlphanumeric(c);
}

/// The index of the first `{` of `glob` not after a `\` and not in a class; null when there is none.
fn firstGroup(glob: []const u8) GlobError!?usize {
    var i: usize = 0;
    while (i < glob.len) {
        switch (glob[i]) {
            '{' => return i,
            '\\' => i += 2,
            '[' => i += (class(glob[i..], 0, .rules) orelse return error.UnclosedClass).len,
            else => i += 1,
        }
    }
    return null;
}

/// The group that starts at `glob[open]`: where its `}` is, and its commas.
const Group = struct { close: usize, commas: []const usize };

fn group(arena: Allocator, glob: []const u8, open: usize) (GlobError || Allocator.Error)!Group {
    var commas: std.ArrayList(usize) = .empty;
    var i = open + 1;
    while (i < glob.len) {
        switch (glob[i]) {
            '}' => return .{ .close = i, .commas = commas.items },
            '{' => return error.NestedGroup,
            ',' => {
                try commas.append(arena, i);
                i += 1;
            },
            '\\' => i += 2,
            '[' => i += (class(glob[i..], 0, .rules) orelse return error.UnclosedClass).len,
            else => i += 1,
        }
    }
    return error.UnclosedGroup;
}

/// The globs the groups of `glob` expand to, appended to `out`; refuses a class that is not closed.
fn expand(arena: Allocator, glob: []const u8, out: *std.ArrayList([]const u8)) (GlobError || Allocator.Error)!void {
    const open = try firstGroup(glob) orelse {
        if (out.items.len == max_alternatives) return error.TooManyAlternatives;
        return out.append(arena, glob);
    };
    const g = try group(arena, glob, open);
    var start = open + 1;
    for (0..g.commas.len + 1) |k| {
        const end = if (k < g.commas.len) g.commas[k] else g.close;
        try expand(arena, try std.mem.concat(arena, u8, &.{ glob[0..open], glob[start..end], glob[g.close + 1 ..] }), out);
        start = end + 1;
    }
}

/// Whether `entry` is a glob: it has one of `*`, `?`, `[` and `{`.
fn isGlob(entry: []const u8) bool {
    return std.mem.indexOfAny(u8, entry, "*?[{") != null;
}

/// The parts of one entry of RULES.toml, appended to `out`, one list per glob its groups expand to.
pub fn compileEntry(arena: Allocator, entry: []const u8, out: *std.ArrayList([]const Part)) (GlobError || Allocator.Error)!void {
    if (std.mem.eql(u8, entry, ".")) return out.append(arena, &.{.any});
    if (!isGlob(entry)) {
        var parts: std.ArrayList(Part) = .empty;
        var names = std.mem.splitScalar(u8, entry, '/');
        while (names.next()) |n| {
            if (n.len == 0) return error.EmptyPart;
            try parts.append(arena, .{ .literal = n });
        }
        return out.append(arena, parts.items);
    }
    var escaped = false;
    for (entry) |ch| escaped = !escaped and ch == '\\';
    if (escaped) return error.EndsWithEscape;
    var globs: std.ArrayList([]const u8) = .empty;
    try expand(arena, entry, &globs);
    for (globs.items) |g| {
        var parts: std.ArrayList(Part) = .empty;
        var names = std.mem.splitScalar(u8, g, '/');
        while (names.next()) |n| {
            if (n.len == 0) return error.EmptyPart;
            if (std.mem.eql(u8, n, "**")) {
                if (parts.items.len == 0 or parts.items[parts.items.len - 1] != .any) try parts.append(arena, .any);
            } else if (hasPlainStars(n)) {
                return error.StarsInPart;
            } else {
                try parts.append(arena, .{ .glob = n });
            }
        }
        try out.append(arena, parts.items);
    }
}

/// Whether `name` has two `*` in a row, neither after a `\`.
fn hasPlainStars(name: []const u8) bool {
    var i: usize = 0;
    while (i < name.len) : (i += 1) {
        if (name[i] == '\\') {
            i += 1;
        } else if (name[i] == '*' and i + 1 < name.len and name[i + 1] == '*') {
            return true;
        }
    }
    return false;
}

/// One pattern of a `.gitignore`.
pub const Rule = struct {
    parts: []const Part,
    /// It brings back what an earlier pattern left out (`!`).
    negate: bool,
    /// It matches directories only (a trailing `/`).
    dir_only: bool,
};

/// The byte order mark git skips at the start of a `.gitignore`.
const bom = "\xef\xbb\xbf";

/// The patterns of the `.gitignore` text `text`, in the order of the file.
pub fn parseGitignore(arena: Allocator, text: []const u8) Allocator.Error![]const Rule {
    var rules: std.ArrayList(Rule) = .empty;
    const body = if (std.mem.startsWith(u8, text, bom)) text[bom.len..] else text;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |whole| {
        var line = if (std.mem.endsWith(u8, whole, "\r")) whole[0 .. whole.len - 1] else whole;
        while (line.len > 0 and line[line.len - 1] == ' ' and !(line.len > 1 and line[line.len - 2] == '\\')) line.len -= 1;
        if (line.len == 0 or line[0] == '#') continue;
        const negate = line[0] == '!';
        if (negate) line = line[1..];
        const dir_only = std.mem.endsWith(u8, line, "/");
        if (dir_only) line.len -= 1;
        const anchored = std.mem.indexOfScalar(u8, line, '/') != null;
        if (std.mem.startsWith(u8, line, "/")) line = line[1..];
        if (line.len == 0) continue;
        var parts: std.ArrayList(Part) = .empty;
        if (!anchored) try parts.append(arena, .any);
        var names = std.mem.splitScalar(u8, line, '/');
        while (names.next()) |n| {
            if (!std.mem.eql(u8, n, "**")) {
                try parts.append(arena, .{ .glob = n });
            } else if (parts.items.len == 0 or parts.items[parts.items.len - 1] != .any) {
                try parts.append(arena, .any);
            }
        }
        try rules.append(arena, .{ .parts = parts.items, .negate = negate, .dir_only = dir_only });
    }
    return rules.items;
}

/// The patterns of one `.gitignore`: `depth` is the number of names of the path of its directory.
pub const Frame = struct { depth: usize, rules: []const Rule };

/// What leaves paths out: the entries of RULES.toml and the `.gitignore` files of the directories a walk is in, the root's first.
pub const Ignores = struct {
    entries: []const []const Part = &.{},
    frames: std.ArrayList(Frame) = .empty,

    /// The entries of RULES.toml compiled; on a refusal `bad` is the entry refused.
    pub fn init(arena: Allocator, entries: []const []const u8, bad: *[]const u8) (GlobError || Allocator.Error)!Ignores {
        var compiled: std.ArrayList([]const Part) = .empty;
        for (entries) |e| {
            bad.* = e;
            try compileEntry(arena, e, &compiled);
        }
        return .{ .entries = compiled.items };
    }

    /// Whether the path `names` (from the root) is left out; `is_dir` says whether it is a directory (a link is not).
    pub fn ignored(x: *const Ignores, names: []const []const u8, is_dir: bool) bool {
        for (x.entries) |parts| if (matchParts(parts, names, .rules)) return true;
        var f = x.frames.items.len;
        while (f > 0) {
            f -= 1;
            const frame = x.frames.items[f];
            var r = frame.rules.len;
            while (r > 0) {
                r -= 1;
                const rule = frame.rules[r];
                if (rule.dir_only and !is_dir) continue;
                if (matchParts(rule.parts, names[frame.depth..], .git)) return !rule.negate;
            }
        }
        return false;
    }
};
