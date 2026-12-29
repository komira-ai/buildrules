//! `glob(include, exclude, allow_empty)` over the files of one package of a tree, as Buck2's `glob()` answers it
//! (app/buck2_interpreter_for_build/src/interpreter/globspec.rs and functions/path.rs, app/buck2_common/src/package_listing, and the
//! `glob` crate 0.3.4 they use, at facebook/buck2 commit 6507dd157a6f81a810c48583edf1758dd0c337c5).
//!
//! The files of a package are every entry below its directory that is not a directory, read with `Tree.list` (each directory once),
//! except the files of a subpackage (a directory below it holding an entry named as a build file, which is listed and left), and, when
//! the package has `cells`, a path an `ignore` entry of RULES.toml ignores or the root of a cell nested in the package's cell. A symlink
//! is a file of the listing whatever it points to, and glob() never goes through it: Buck2 lists a symlink as a file and never descends
//! into one. A directory is never a file, so no pattern matches one. A name that is not UTF-8 fails (class `not_utf8`), as Buck2's
//! listing does.
//!
//! An include with a `*` is a pattern; any other include is an exact path, matched byte for byte (so `a/[bc]` is the path `a/[bc]`, and
//! `?` without a `*` is a plain byte: Buck2's behaviour). Every exclude is a pattern. A pattern is the `glob` crate's:
//!
//! - `?` is one character, `*` any run of characters, `[...]` one character of a class (`[a-z]` a range, `[!...]` the characters not
//!   in it; a `]` right after `[` or `[!` is a member, a `-` first or last is a member); none of them matches `/`, nor a `.` that starts
//!   a part of the path;
//! - `**` is a whole part: `**/x` is `x` in the package or any directory below it, `x/**` everything below `x`; it never enters a part
//!   that starts with `.`;
//! - characters are Unicode scalar values, and ASCII letters match either case (Buck2 matches patterns case-insensitively; an exact path
//!   is matched exactly);
//! - there is no escape character: `[*]` is a literal `*`.
//!
//! A path is a match when an include matches it and no exclude does; from 100 files on, Buck2 matches only the files that start, byte for
//! byte and case-sensitively, with the includes' common literal prefix (`commonPrefix`), and so does glob(). The result is the matching files, as paths relative to the
//! package, sorted byte for byte. A pattern is refused with Buck2's message: by the crate (class `pattern`: `***`, a `**` that is not a
//! whole part, a `[` that no `]` closes), then for `//` (`double_slash`), a leading `/` (`leading_slash`), a trailing `/`
//! (`trailing_slash`), a `..` part (`dot_dot`) or a `.` part (`dot`); an exact include that is not a forward relative path (absolute,
//! a backslash, an empty, `.` or `..` part) is refused (`exact_not_forward`). So no pattern names a path above the package.
//!
//! `allow_empty`: Buck2's glob() has no such parameter and always allows an empty result; with `allow_empty` false an empty result
//! fails (class `empty`).

const std = @import("std");
const labels = @import("labels");
const module = @import("tree.zig");
const Allocator = std.mem.Allocator;
const Error = module.Error;
const Failure = module.Failure;
const fail = module.fail;

/// The package glob() lists.
pub const Package = struct {
    tree: module.Tree,
    /// The directory of the package, a path of the tree.
    dir: []const u8,
    /// The names of a build file (Buck2's `buildfile.name` candidates): a directory below `dir` holding an entry of one of these names
    /// is a package of its own.
    build_files: []const []const u8,
    /// The cells and `ignore` entries of RULES.toml, when the tree is a repository (its root the repository's): a path one of the
    /// entries ignores, and the root of a cell nested in the cell of `dir`, is not listed. Null: no path is left out.
    cells: ?*const labels.Resolver = null,
};

/// The files of `pkg` that `include` and not `exclude` match, relative to `pkg.dir` and sorted; see the module comment.
pub fn glob(a: Allocator, pkg: Package, include: []const []const u8, exclude: []const []const u8, allow_empty: bool, failure: *Failure) Error![]const []const u8 {
    const spec = try Spec.compile(a, include, exclude, failure);
    const files = try listFiles(a, pkg, failure);
    // Buck2's resolve_glob: from 100 files on, only the files that start with the includes' common prefix, compared byte for byte and
    // case-sensitively, are matched. A shortcut in Buck2, but it changes answers (`src/**/*` never answers `SRC/foo` there), so it is kept.
    const prefix = commonPrefix(include);
    const shortcut = files.len >= 100 and prefix.len != 0;
    var out: std.ArrayList([]const u8) = .empty;
    for (files) |f| {
        if (shortcut and !std.mem.startsWith(u8, f, prefix)) continue;
        if (spec.matches(f)) try out.append(a, f);
    }
    if (out.items.len == 0 and !allow_empty) {
        const parts = [_][]const u8{
            "glob(include = ", try listText(a, include), ", exclude = ", try listText(a, exclude),
            ") matched no file of the package, and allow_empty is False",
        };
        return fail(a, failure, .empty, pkg.dir, &parts);
    }
    return out.items;
}

/// `items` as a Starlark list of strings: `["a", "b"]`.
fn listText(a: Allocator, items: []const []const u8) Allocator.Error![]const u8 {
    if (items.len == 0) return "[]";
    return std.mem.concat(a, u8, &.{ "[\"", try std.mem.join(a, "\", \"", items), "\"]" });
}

/// The files of the package, relative to its directory, sorted byte for byte. Each directory is listed once.
pub fn listFiles(a: Allocator, pkg: Package, failure: *Failure) Error![]const []const u8 {
    return (try walk(a, pkg, failure)).files;
}

/// The subpackages of the package, relative to its directory and sorted byte for byte: each directory below it that holds a build file
/// and has no directory between it and the package that does. This is Buck2's `subpackages` of a package listing
/// (app/buck2_common/src/package_listing/interpreter.rs, `Directory::gather`), which `__internal__.sub_packages()` answers; the walk is
/// `listFiles`'s, so a subpackage is found as `glob()` leaves it.
pub fn subPackages(a: Allocator, pkg: Package, failure: *Failure) Error![]const []const u8 {
    return (try walk(a, pkg, failure)).packages;
}

const Walked = struct { files: []const []const u8, packages: []const []const u8 };

/// Every directory of the package listed once: its files, and its subpackages (not entered), each sorted byte for byte.
fn walk(a: Allocator, pkg: Package, failure: *Failure) Error!Walked {
    const cell = if (pkg.cells) |c| c.locate(pkg.dir).cell else "";
    var files: std.ArrayList([]const u8) = .empty;
    var packages: std.ArrayList([]const u8) = .empty;
    var dirs: std.ArrayList([]const u8) = .empty;
    try dirs.append(a, "");
    while (dirs.pop()) |dir| {
        const listed = try pkg.tree.list(a, try cat(a, pkg.dir, dir), failure);
        // As Buck2's read_dir: a name that is not UTF-8 fails the listing, then ignored paths and other cells' roots leave it, and only
        // then is the directory a subpackage if what is left holds a build file.
        var entries: std.ArrayList(Entry) = .empty;
        for (listed) |e| {
            const path = try cat(a, dir, e.name);
            if (!std.unicode.utf8ValidateSlice(e.name)) {
                const full = try cat(a, pkg.dir, path);
                return fail(a, failure, .not_utf8, full, &.{ "`", full, "`: a name in the package that is not UTF-8" });
            }
            if (pkg.cells) |c| {
                const full = try cat(a, pkg.dir, path);
                if (c.ignored(full) != null or !std.mem.eql(u8, c.locate(full).cell, cell)) continue;
            }
            try entries.append(a, .{ .path = path, .name = e.name, .directory = e.kind == .directory });
        }
        if (dir.len != 0 and holdsBuildFile(entries.items, pkg.build_files)) {
            try packages.append(a, dir);
            continue;
        }
        for (entries.items) |e| try (if (e.directory) &dirs else &files).append(a, e.path);
    }
    std.mem.sort([]const u8, files.items, {}, lessThan);
    std.mem.sort([]const u8, packages.items, {}, lessThan);
    return .{ .files = files.items, .packages = packages.items };
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// An entry of a listed directory that the package keeps: its path relative to the package, its name, and whether it is a directory.
const Entry = struct { path: []const u8, name: []const u8, directory: bool };

fn holdsBuildFile(entries: []const Entry, names: []const []const u8) bool {
    for (names) |name| {
        for (entries) |e| {
            if (std.mem.eql(u8, e.name, name)) return true;
        }
    }
    return false;
}

/// Buck2's `longest_common_glob_prefix` of the includes: the text before the first of `*[]?` in the first include, cut to what every
/// include starts with. Kept as Buck2 writes it, which counts the first cut in bytes and the second in characters: when the first
/// include has fewer characters than that count, the prefix is the whole first include (`é*` gives `é*`).
pub fn commonPrefix(include: []const []const u8) []const u8 {
    if (include.len == 0) return "";
    const first = include[0];
    var len = std.mem.indexOfAny(u8, first, "*[]?") orelse first.len;
    for (include) |p| {
        if (len == 0) break;
        // How many characters, up to `len`, `p` and `first` share from the start.
        var same: usize = 0;
        var i: usize = 0;
        var j: usize = 0;
        while (same < len and i < p.len and j < first.len) : (same += 1) {
            const x = decode(p, i);
            const y = decode(first, j);
            if (x.c != y.c) break;
            i = x.next;
            j = y.next;
        }
        len = @min(len, same);
    }
    // The byte where the `len`-th character of `first` starts; the whole of `first` when it has no such character.
    var at: usize = 0;
    var n: usize = 0;
    while (at < first.len) : (n += 1) {
        if (n == len) return first[0..at];
        at = decode(first, at).next;
    }
    return first;
}

/// `x/y`, or the one that is not empty.
fn cat(a: Allocator, x: []const u8, y: []const u8) Allocator.Error![]const u8 {
    if (x.len == 0) return y;
    if (y.len == 0) return x;
    return std.mem.concat(a, u8, &.{ x, "/", y });
}

/// The includes and excludes of one glob(), compiled: Buck2's `GlobSpec`.
pub const Spec = struct {
    /// The includes with no `*`, matched byte for byte.
    exact: []const []const u8,
    patterns: []const Pattern,
    excludes: []const Pattern,

    /// Compiles the includes, then the excludes, in order; the first that is refused fails (see the module comment).
    pub fn compile(a: Allocator, include: []const []const u8, exclude: []const []const u8, failure: *Failure) Error!Spec {
        var exact: std.ArrayList([]const u8) = .empty;
        var patterns: std.ArrayList(Pattern) = .empty;
        for (include) |p| {
            if (std.mem.indexOfScalar(u8, p, '*') != null) {
                try patterns.append(a, try Pattern.compile(a, p, failure));
            } else {
                // A Starlark string is UTF-8; one that is not cannot name a file of the listing, which is.
                if (!std.unicode.utf8ValidateSlice(p)) return fail(a, failure, .pattern, p, &.{ "`", p, "` is not UTF-8" });
                if (!isForwardRelative(p)) {
                    return fail(a, failure, .exact_not_forward, p, &.{ "Exact pattern must be valid forward relative path: `", p, "` (this pattern cannot match anything)" });
                }
                try exact.append(a, p);
            }
        }
        const excludes = try a.alloc(Pattern, exclude.len);
        for (exclude, excludes) |p, *out| out.* = try Pattern.compile(a, p, failure);
        return .{ .exact = exact.items, .patterns = patterns.items, .excludes = excludes };
    }

    /// Whether glob() answers `path` (relative to the package) when it is a file of the package.
    pub fn matches(self: Spec, path: []const u8) bool {
        const included = for (self.exact) |e| {
            if (std.mem.eql(u8, e, path)) break true;
        } else for (self.patterns) |p| {
            if (p.matches(path)) break true;
        } else false;
        if (!included) return false;
        for (self.excludes) |p| {
            if (p.matches(path)) return false;
        }
        return true;
    }
};

/// Buck2's `ForwardRelativePath` check: empty, or parts joined by `/` with no empty, `.` or `..` part, no leading `/` and no backslash.
fn isForwardRelative(p: []const u8) bool {
    if (p.len == 0) return true;
    if (std.mem.indexOfScalar(u8, p, '\\') != null) return false;
    var parts = std.mem.splitScalar(u8, p, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

/// A range of a class, inclusive; one character is a range of one.
const Range = struct { lo: u21, hi: u21 };

const Token = union(enum) {
    char: u21,
    /// `?` (no ranges, negated), `[...]` or `[!...]` (negated).
    class: struct { ranges: []const Range, negated: bool },
    /// `*`
    sequence,
    /// `**`, with the `/` after it.
    recursive,
};

/// One pattern, compiled: the `glob` crate's `Pattern`.
pub const Pattern = struct {
    tokens: []const Token,

    /// The crate's `Pattern::new`, then Buck2's `GlobPattern::new` checks.
    pub fn compile(a: Allocator, text: []const u8, failure: *Failure) Error!Pattern {
        if (!std.unicode.utf8ValidateSlice(text)) return fail(a, failure, .pattern, text, &.{ "`", text, "` is not UTF-8" });
        var chars: std.ArrayList(u21) = .empty;
        var at: usize = 0;
        while (at < text.len) {
            const d = decode(text, at);
            try chars.append(a, d.c);
            at = d.next;
        }
        const tokens = try parse(a, text, chars.items, failure);
        if (std.mem.indexOf(u8, text, "//") != null) return refuse(a, failure, .double_slash, text, "Double slash in pattern");
        if (std.mem.startsWith(u8, text, "/")) return refuse(a, failure, .leading_slash, text, "Pattern must not start with `/`");
        if (std.mem.endsWith(u8, text, "/")) return refuse(a, failure, .trailing_slash, text, "Pattern must not end with `/`");
        if (hasPart(text, "..")) return refuse(a, failure, .dot_dot, text, "Pattern must not contain `..`");
        if (hasPart(text, ".")) return refuse(a, failure, .dot, text, "Pattern must not contain `.`");
        return .{ .tokens = tokens };
    }

    /// The crate's `matches_with` with Buck2's options: a literal separator, a literal leading dot, and ASCII letters in either case.
    /// `path` is UTF-8.
    pub fn matches(self: Pattern, path: []const u8) bool {
        return matchFrom(self.tokens, true, path, 0) == .match;
    }
};

fn refuse(a: Allocator, failure: *Failure, class: module.Class, text: []const u8, why: []const u8) Error {
    return fail(a, failure, class, text, &.{ why, ": `", text, "` (this pattern cannot match anything)" });
}

fn hasPart(text: []const u8, part: []const u8) bool {
    var parts = std.mem.splitScalar(u8, text, '/');
    while (parts.next()) |p| {
        if (std.mem.eql(u8, p, part)) return true;
    }
    return false;
}

const wildcards = "wildcards are either regular `*` or recursive `**`";
const recursive_wildcards = "recursive wildcards must form a single path component";
const invalid_range = "invalid range pattern";

/// The crate's parse of `chars`, the characters of `text`. A position in a message counts characters.
fn parse(a: Allocator, text: []const u8, chars: []const u21, failure: *Failure) Error![]const Token {
    var tokens: std.ArrayList(Token) = .empty;
    var i: usize = 0;
    while (i < chars.len) {
        switch (chars[i]) {
            '?' => {
                try tokens.append(a, .{ .class = .{ .ranges = &.{}, .negated = true } });
                i += 1;
            },
            '*' => {
                const old = i;
                while (i < chars.len and chars[i] == '*') i += 1;
                const count = i - old;
                if (count > 2) return syntax(a, failure, text, old + 2, wildcards);
                if (count == 1) {
                    try tokens.append(a, .sequence);
                    continue;
                }
                // `**` is a whole part: at the start or after a `/`, and at the end or before a `/` (which it takes).
                if (i != 2 and chars[old - 1] != '/') return syntax(a, failure, text, old - 1, recursive_wildcards);
                if (i < chars.len and chars[i] == '/') {
                    i += 1;
                } else if (i != chars.len) {
                    return syntax(a, failure, text, i, recursive_wildcards);
                }
                // The crate keeps one `**` of a run of them, but not the second when the run starts the pattern (`**/**`).
                const n = tokens.items.len;
                if (!(n > 1 and tokens.items[n - 1] == .recursive)) try tokens.append(a, .recursive);
            },
            '[' => {
                if (i + 4 <= chars.len and chars[i + 1] == '!') {
                    if (std.mem.indexOfScalar(u21, chars[i + 3 ..], ']')) |j| {
                        try tokens.append(a, .{ .class = .{ .ranges = try ranges(a, chars[i + 2 .. i + 3 + j]), .negated = true } });
                        i += j + 4;
                        continue;
                    }
                } else if (i + 3 <= chars.len and chars[i + 1] != '!') {
                    if (std.mem.indexOfScalar(u21, chars[i + 2 ..], ']')) |j| {
                        try tokens.append(a, .{ .class = .{ .ranges = try ranges(a, chars[i + 1 .. i + 2 + j]), .negated = false } });
                        i += j + 3;
                        continue;
                    }
                }
                return syntax(a, failure, text, i, invalid_range);
            },
            else => |c| {
                try tokens.append(a, .{ .char = c });
                i += 1;
            },
        }
    }
    return tokens.items;
}

fn syntax(a: Allocator, failure: *Failure, text: []const u8, pos: usize, msg: []const u8) Error {
    const at = std.fmt.allocPrint(a, "{d}", .{pos}) catch return error.OutOfMemory;
    return fail(a, failure, .pattern, text, &.{ "Pattern syntax error near position ", at, ": ", msg });
}

/// The crate's `parse_char_specifiers`: `x-y` is a range, any other character itself.
fn ranges(a: Allocator, s: []const u21) Allocator.Error![]const Range {
    var out: std.ArrayList(Range) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (i + 3 <= s.len and s[i + 1] == '-') {
            try out.append(a, .{ .lo = s[i], .hi = s[i + 2] });
            i += 3;
        } else {
            try out.append(a, .{ .lo = s[i], .hi = s[i] });
            i += 1;
        }
    }
    return out.items;
}

/// One character of valid UTF-8 at `at`, and where the next starts.
fn decode(s: []const u8, at: usize) struct { c: u21, next: usize } {
    const b = s[at];
    if (b < 0x80) return .{ .c = b, .next = at + 1 };
    if (b < 0xE0) return .{ .c = (@as(u21, b & 0x1F) << 6) | (s[at + 1] & 0x3F), .next = at + 2 };
    if (b < 0xF0) return .{ .c = (@as(u21, b & 0x0F) << 12) | (@as(u21, s[at + 1] & 0x3F) << 6) | (s[at + 2] & 0x3F), .next = at + 3 };
    return .{ .c = (@as(u21, b & 0x07) << 18) | (@as(u21, s[at + 1] & 0x3F) << 12) | (@as(u21, s[at + 2] & 0x3F) << 6) | (s[at + 3] & 0x3F), .next = at + 4 };
}

fn lower(c: u21) u21 {
    return if (c >= 'A' and c <= 'Z') c + ('a' - 'A') else c;
}

/// The crate's `chars_eq`, case-insensitive: ASCII letters in either case, anything else exactly.
fn charsEq(x: u21, y: u21) bool {
    return lower(x) == lower(y);
}

/// The crate's `in_char_specifiers`, case-insensitive: a range whose ends are both ASCII letters also takes the other case of its
/// letters (`[A-Z]` takes `q`); any other range takes exactly its characters.
fn inRanges(rs: []const Range, c: u21) bool {
    for (rs) |r| {
        const lo = lower(r.lo);
        const hi = lower(r.hi);
        if (isLowerLetter(lo) and isLowerLetter(hi) and lower(c) >= lo and lower(c) <= hi) return true;
        if (c >= r.lo and c <= r.hi) return true;
    }
    return false;
}

fn isLowerLetter(c: u21) bool {
    return c >= 'a' and c <= 'z';
}

const Outcome = enum { match, sub_pattern_does_not_match, entire_pattern_does_not_match };

/// The crate's `matches_from`: `tokens` against `path` from byte `at`, `follows_separator` when that is the start of a part.
fn matchFrom(tokens: []const Token, follows_separator: bool, path: []const u8, at: usize) Outcome {
    var follows = follows_separator;
    var i = at;
    for (tokens, 0..) |token, ti| {
        switch (token) {
            .sequence, .recursive => {
                const rest = tokens[ti + 1 ..];
                const empty = matchFrom(rest, follows, path, i);
                if (empty != .sub_pattern_does_not_match) return empty;
                while (i < path.len) {
                    const d = decode(path, i);
                    i = d.next;
                    if (follows and d.c == '.') return .sub_pattern_does_not_match;
                    follows = d.c == '/';
                    if (token == .recursive and !follows) continue;
                    if (token == .sequence and follows) return .sub_pattern_does_not_match;
                    const m = matchFrom(rest, follows, path, i);
                    if (m != .sub_pattern_does_not_match) return m;
                }
                // Every character taken: the tokens after this one go on against the empty rest of the path, as the crate's loop does.
            },
            .char => |want| {
                if (i == path.len) return .entire_pattern_does_not_match;
                const d = decode(path, i);
                i = d.next;
                if (!charsEq(d.c, want)) return .sub_pattern_does_not_match;
                follows = d.c == '/';
            },
            .class => |class| {
                if (i == path.len) return .entire_pattern_does_not_match;
                const d = decode(path, i);
                i = d.next;
                if (d.c == '/' or (follows and d.c == '.')) return .sub_pattern_does_not_match;
                if (inRanges(class.ranges, d.c) == class.negated) return .sub_pattern_does_not_match;
                follows = false;
            },
        }
    }
    return if (i == path.len) .match else .sub_pattern_does_not_match;
}
