// SPDX-License-Identifier: Apache-2.0
//! The info string of a fence (fence.zig): what a code block of a page says about itself. Pure: no I/O.
//!
//!     info   = lang *( sep attr )
//!     attr   = "no_run" | "module" | "ignore" sep "(" reason ")"
//!            | "exit=" N | "group=" NAME | "file=" PATH
//!     sep    = one or more spaces or tabs
//!
//! `lang` is the first word and must be a language of the runner table (`Lang`, given by the caller: the table decides which
//! languages exist, which of them run and which can be checked without running; this file only asks it). `output` is not a
//! language: ```output and ```output stderr are output fences, the bytes the block before them prints (page.zig).
//!
//! - `no_run`: the block is checked and not run; refused for a language the table cannot check so (`fence-no-run-unsupported`).
//! - `module`: the block is a whole program rather than statements.
//! - `ignore (reason)`: the block is not run, for the reason given: 8 to 160 characters (Unicode scalar values) between the
//!   parentheses, which hold no parenthesis themselves (`fence-ignore-reason`).
//! - `exit=N`: the exit status the block is to end with, 0 to 255 in decimal without a leading zero (`fence-exit-bad`).
//! - `group=NAME`: blocks of one page with the same NAME share a directory; NAME is letters, digits, `_`, `.` and `-`.
//! - `file=PATH`: the block's text is written to PATH, relative and inside the block's directory (`fence-file-path`).
//!
//! Each attribute is given at most once. A word outside the grammar is refused, and a near miss is named: `Sh`, `.sh`, `sh,no_run`,
//! `mojo-module`, `no-run`, `noRun` each say which spelling was meant, so a typo cannot turn a block that should run into one that
//! silently does not. The first refusal of an info string is the one reported.
//!
//! The near-miss check and the closed vocabulary are ported from the info-string check of the README examples tool of the project
//! this repository grew out of (tools/build/readme_examples/examples.zig there, Apache-2.0, as this file is), generalised from its
//! one language to the runner table.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A language of the runner table.
pub const Lang = struct {
    name: []const u8,
    /// Its blocks run (a language that is only shown, such as `text`, does not).
    runs: bool,
    /// Its blocks can be checked without running (`no_run`).
    no_run: bool,
};

pub const Attrs = struct {
    no_run: bool = false,
    module: bool = false,
    /// The reason of `ignore (reason)`, a slice of the info string; null without `ignore`.
    ignore: ?[]const u8 = null,
    /// `exit=N`; null when not given.
    exit: ?u8 = null,
    group: ?[]const u8 = null,
    file: ?[]const u8 = null,
};

pub const Stream = enum { stdout, stderr };

/// The codes of the refusals of the fence reader (this file, page.zig and hidden.zig), as the report writes them (their tags). Each has
/// a fixture of its own (src/testdata/refuse/<code>.md, page_test.zig), and tools/docs/README.md has the table of what each refuses.
pub const Code = enum {
    @"fence-attr-bad",
    @"fence-exit-bad",
    @"fence-file-path",
    @"fence-group-single",
    @"fence-ignore-reason",
    @"fence-no-lang",
    @"fence-no-run-unsupported",
    @"fence-output-orphan",
    @"fence-unclosed",
    @"fence-unknown-lang",
    @"hidden-layout",
    @"hidden-marker",
    @"hidden-orphan",
};

/// A refusal of an info string: its code and what is wrong.
pub const Problem = struct { code: Code, message: []const u8 };

pub const Parsed = union(enum) {
    /// A code block in `lang` (a slice of the info string).
    code: struct { lang: []const u8, attrs: Attrs },
    /// An output fence, and which stream it holds.
    output: Stream,
    refused: Problem,
};

/// The words of the grammar after the language, in the spelling a near miss is told to use.
const WORDS = [_][]const u8{ "no_run", "module", "ignore", "exit", "group", "file" };

const REASON_MIN = 8;
const REASON_MAX = 160;

fn isSep(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// The words of an info string, split at runs of spaces and tabs.
const Words = struct {
    s: []const u8,
    i: usize = 0,

    fn skipSep(w: *Words) void {
        while (w.i < w.s.len and isSep(w.s[w.i])) w.i += 1;
    }

    fn next(w: *Words) ?[]const u8 {
        w.skipSep();
        if (w.i == w.s.len) return null;
        const from = w.i;
        while (w.i < w.s.len and !isSep(w.s[w.i])) w.i += 1;
        return w.s[from..w.i];
    }
};

fn refuse(alloc: Allocator, code: Code, comptime fmt: []const u8, args: anytype) Allocator.Error!Parsed {
    return .{ .refused = .{ .code = code, .message = try std.fmt.allocPrint(alloc, fmt, args) } };
}

/// `w` as a near miss of `name`: equal ignoring case, `-` for `_`, and `_`s left out.
fn sameWord(w: []const u8, name: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (true) {
        while (i < w.len and (w[i] == '_' or w[i] == '-')) i += 1;
        while (j < name.len and name[j] == '_') j += 1;
        if (i == w.len or j == name.len) return i == w.len and j == name.len;
        if (std.ascii.toLower(w[i]) != name[j]) return false;
        i += 1;
        j += 1;
    }
}

/// The attribute word `key` is a near miss of, or null.
fn nearWord(key: []const u8) ?[]const u8 {
    for (WORDS) |name| {
        if (sameWord(std.mem.trimEnd(u8, key, ",;"), name)) return name;
    }
    return null;
}

/// What an unknown language word `w` is a near miss of: a language (or `output`) in another case or with punctuation around it
/// (`Sh`, `.sh`, `sh,`, `sh-`), or one followed by more words without the space (`mojo-module`, `sh,no_run`), with the spelling meant.
fn nearLang(alloc: Allocator, w: []const u8, langs: []const Lang) Allocator.Error!?[]const u8 {
    const bare = std.mem.trim(u8, w, ".,;:-_+/");
    const cut = std.mem.indexOfAny(u8, bare, "-_,:+/") orelse bare.len;
    for (langs) |l| {
        if (try nearName(alloc, bare, cut, l.name)) |s| return s;
    }
    return nearName(alloc, bare, cut, "output");
}

fn nearName(alloc: Allocator, bare: []const u8, cut: usize, name: []const u8) Allocator.Error!?[]const u8 {
    if (std.ascii.eqlIgnoreCase(bare, name)) return name;
    // `bare` has no separator at either end, so a cut inside it leaves text on both sides.
    if (cut == bare.len or !std.ascii.eqlIgnoreCase(bare[0..cut], name)) return null;
    const rest = try alloc.dupe(u8, bare[cut + 1 ..]);
    std.mem.replaceScalar(u8, rest, ',', ' ');
    return try std.mem.concat(alloc, u8, &.{ name, " ", rest });
}

fn findLang(w: []const u8, langs: []const Lang) ?Lang {
    for (langs) |l| {
        if (std.mem.eql(u8, l.name, w)) return l;
    }
    return null;
}

/// What `info` (a fence's info string, fence.zig) says, against the runner table `langs`.
pub fn parse(alloc: Allocator, info: []const u8, langs: []const Lang) Allocator.Error!Parsed {
    // A refusal quotes the info string, and the report holds only UTF-8.
    if (!std.unicode.utf8ValidateSlice(info)) return refuse(alloc, .@"fence-attr-bad", "the info string is not UTF-8", .{});
    var words = Words{ .s = info };
    const lang = words.next() orelse
        return refuse(alloc, .@"fence-no-lang", "a fence names its language: ```sh for a block that runs, ```text for one that is only shown", .{});
    const key = lang[0 .. std.mem.indexOfScalar(u8, lang, '=') orelse lang.len];
    if (key.len < lang.len or lang[0] == '(' or nearWord(key) != null) {
        return refuse(alloc, .@"fence-no-lang", "`{s}` is not a language; a fence names its language first, then its attributes (```sh {s})", .{ lang, info });
    }
    if (std.mem.eql(u8, lang, "output")) return output(alloc, &words);
    const known = findLang(lang, langs) orelse {
        if (try nearLang(alloc, lang, langs)) |meant| {
            return refuse(alloc, .@"fence-unknown-lang", "`{s}` is not a language of the runner table; write ```{s}", .{ lang, meant });
        }
        return refuse(alloc, .@"fence-unknown-lang", "`{s}` is not a language of the runner table", .{lang});
    };
    var attrs = Attrs{};
    var seen = [_]bool{false} ** WORDS.len;
    while (words.next()) |word| {
        const eq = std.mem.indexOfScalar(u8, word, '=');
        const name = word[0 .. eq orelse word.len];
        const value: ?[]const u8 = if (eq) |e| word[e + 1 ..] else null;
        const k = for (WORDS, 0..) |w, i| {
            if (std.mem.eql(u8, w, name)) break i;
        } else {
            if (std.mem.startsWith(u8, word, "ignore(")) {
                return refuse(alloc, .@"fence-ignore-reason", "`{s}`: write `ignore (reason)`, with a space before the parenthesis", .{word});
            }
            if (nearWord(name)) |meant| {
                return refuse(alloc, .@"fence-attr-bad", "`{s}` is not an attribute; write `{s}`", .{ word, meant });
            }
            return refuse(alloc, .@"fence-attr-bad", "`{s}` is not an attribute: they are no_run, module, ignore (reason), exit=N, group=NAME and file=PATH", .{word});
        };
        if (seen[k]) return refuse(alloc, .@"fence-attr-bad", "`{s}` is given twice", .{name});
        seen[k] = true;
        if (k <= 2 and value != null) return refuse(alloc, .@"fence-attr-bad", "`{s}` takes no value", .{word});
        switch (k) {
            0 => attrs.no_run = true,
            1 => attrs.module = true,
            2 => attrs.ignore = switch (try reason(alloc, &words)) {
                .ok => |r| r,
                .refused => |p| return .{ .refused = p },
            },
            3 => attrs.exit = exitStatus(value orelse "") orelse
                return refuse(alloc, .@"fence-exit-bad", "`{s}`: write exit=N, N from 0 to 255 in decimal without a leading zero", .{word}),
            4 => attrs.group = groupName(value orelse "") orelse
                return refuse(alloc, .@"fence-attr-bad", "`{s}`: write group=NAME, NAME of letters, digits, `_`, `.` and `-`", .{word}),
            else => attrs.file = filePath(value orelse "") orelse
                return refuse(alloc, .@"fence-file-path", "`{s}`: write file=PATH, a relative path that does not leave the block's directory (no `..`)", .{word}),
        }
    }
    if (attrs.no_run and !known.no_run) {
        return refuse(alloc, .@"fence-no-run-unsupported", "```{s} blocks cannot be checked without running; no_run is not theirs", .{lang});
    }
    return .{ .code = .{ .lang = lang, .attrs = attrs } };
}

fn output(alloc: Allocator, words: *Words) Allocator.Error!Parsed {
    const stream = words.next() orelse return .{ .output = .stdout };
    if (std.mem.eql(u8, stream, "stderr") and words.next() == null) return .{ .output = .stderr };
    return refuse(alloc, .@"fence-attr-bad", "an output fence is ```output (what the block before it prints) or ```output stderr", .{});
}

const Reason = union(enum) { ok: []const u8, refused: Problem };

/// The `(reason)` after `ignore`.
fn reason(alloc: Allocator, words: *Words) Allocator.Error!Reason {
    const r = try reasonText(alloc, words);
    return switch (r) {
        .ok => |text| blk: {
            // `parse` took only UTF-8, so a code point is a byte that does not continue one.
            var n: usize = 0;
            for (text) |b| n += @intFromBool(b & 0xc0 != 0x80);
            if (n < REASON_MIN or n > REASON_MAX) {
                break :blk try problem(alloc, "`ignore ({s})`: a reason is 8 to 160 characters; this one has {d}", .{ text, n });
            }
            break :blk .{ .ok = text };
        },
        .refused => r,
    };
}

fn reasonText(alloc: Allocator, words: *Words) Allocator.Error!Reason {
    words.skipSep();
    const s = words.s;
    if (words.i == s.len or s[words.i] != '(') return problem(alloc, "`ignore` needs a reason: ignore (why the block cannot run)", .{});
    const from = words.i + 1;
    const close = std.mem.indexOfAnyPos(u8, s, from, "()") orelse return problem(alloc, "the reason of ignore is never closed with `)`", .{});
    if (s[close] == '(') return problem(alloc, "the reason of ignore holds no parenthesis", .{});
    words.i = close + 1;
    if (words.i < s.len and !isSep(s[words.i])) return problem(alloc, "write a space after the reason of ignore", .{});
    return .{ .ok = std.mem.trim(u8, s[from..close], " \t") };
}

fn problem(alloc: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Reason {
    return .{ .refused = .{ .code = .@"fence-ignore-reason", .message = try std.fmt.allocPrint(alloc, fmt, args) } };
}

/// N of exit=N: 0 to 255, decimal, no sign, no leading zero.
fn exitStatus(v: []const u8) ?u8 {
    if (v.len == 0 or v.len > 3 or (v[0] == '0' and v.len > 1)) return null;
    var n: u16 = 0;
    for (v) |c| {
        if (!std.ascii.isDigit(c)) return null;
        n = n * 10 + (c - '0');
    }
    return if (n <= 255) @intCast(n) else null;
}

fn groupName(v: []const u8) ?[]const u8 {
    if (v.len == 0) return null;
    for (v) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.' and c != '-') return null;
    }
    return v;
}

/// PATH of file=PATH: not empty, not absolute, and no `..` part.
fn filePath(v: []const u8) ?[]const u8 {
    if (v.len == 0 or v[0] == '/') return null;
    var parts = std.mem.splitScalar(u8, v, '/');
    while (parts.next()) |p| {
        if (std.mem.eql(u8, p, "..")) return null;
    }
    return v;
}
