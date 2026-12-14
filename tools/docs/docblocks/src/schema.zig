// SPDX-License-Identifier: Apache-2.0
//! The schema of docs.toml: the codes of the manifest check (`Code`), and `decode`, which reads the tree toml.zig returns into a
//! `Manifest` and refuses, at the line of the key, every key docs.toml does not have, every value of the wrong type, and every value a
//! rule below refuses. What only the pages on disk can tell (a page listed and absent, one present and not listed, a copy of the
//! summary) is manifest.zig's; this file sees docs.toml alone.
//!
//!     schema = 1                      required; this docblocks reads schema 1                       schema-version
//!     name = "tierstore"              required; 1 to 64 of a-z 0-9 -, no - at an end or twice      name-bad
//!     summary = "One sentence."       required; one line, 1 to 200 characters, ends in .           summary-bad
//!     domain = "docs.example.org"     a lower-case host name: no scheme, port or path               domain-bad
//!     repo = "https://host/o/n"       https://<host>/<owner>/<name>, no trailing / or .git          repo-bad
//!     license = "Apache-2.0"          required; SPDX ids joined by AND, OR or WITH                  license-bad
//!     lang = "en"                     required; a language tag: en, en-GB, fr, yue                  lang-bad
//!     home = "docs/index.md"          required; a relative path                                      home-missing
//!     [pages] roots, exclude          roots required, each a relative path                           root-missing
//!     [[section]] name, pages, blocks ("run" or "text"), runner = { <lang> = "<binding>" }, note, optional (a boolean)
//!                                     name one line; not Reference or Skills (case ignored)          section-reserved
//!                                     not Optional (case ignored) unless optional = true             section-reserved
//!                                     no two sections of one name (case ignored)                     section-twice
//!                                     at least one page                                              section-empty
//!                                     note one line of 1 to 160 characters                           note-bad
//!     [skill] name, use_when, text, include, compatibility, mcp
//!                                     name required, as `name`                                       skill-name-bad
//!                                     use_when required, one line of 1 to 1024 characters           skill-use-when-bad
//!                                     text required, a relative path                                 skill-text-missing
//!                                     compatibility one line of 1 to 500 characters                  skill-compat-bad
//!     [[binding]] name, kind          both required
//!     [code] timeout_secs (1 to 3600), runner = { <lang> = "<binding>" }, skip = { <lang> = "<reason>" }
//!                                     a reason is one line of 8 to 160 characters                    skip-reason-bad
//!                                     no runner or skip of `text`, `message`, `diagram` or `output`  type
//!     [examples] roots                relative paths (`docblocks examples` reports example-untested, examples.zig)
//!     [api] protos, cli, [api.mcp] server_name and instructions, [api.excluded] "<Service>/<Method>" = "<reason>"
//!                                     each proto a relative path                                     api-proto-missing
//!
//! A key docs.toml does not have, a value of the wrong type and a required key of a table that is missing are `type`. A key that is
//! missing from the root is refused with the code of that key, at line 1. A value that is refused is left out of the `Manifest`, so a later
//! check does not refuse it a second time.

const std = @import("std");
const toml = @import("toml");
const report = @import("report.zig");
const Allocator = std.mem.Allocator;

/// The code of a refusal of `docblocks manifest`, as the report writes it (its tag). tools/docs/README.md has the table of what each refuses.
pub const Code = enum {
    @"schema-version",
    @"name-bad",
    @"summary-bad",
    @"summary-copy",
    @"domain-bad",
    @"repo-bad",
    @"license-bad",
    @"lang-bad",
    @"home-missing",
    @"root-missing",
    @"exclude-unused",
    @"section-twice",
    @"section-reserved",
    @"type",
    @"section-empty",
    @"page-missing",
    @"page-twice",
    @"page-unlisted",
    @"page-h1",
    @"page-front-matter",
    @"page-raw-html",
    @"note-bad",
    @"blocks-none",
    @"runner-unbound",
    @"skip-reason-bad",
    @"skill-name-bad",
    @"skill-use-when-bad",
    @"use-when-copy",
    @"skill-text-missing",
    @"skill-text-long",
    @"skill-include-bad",
    @"skill-compat-bad",
    @"api-proto-missing",
    @"binding-missing",
    @"binding-unused",
    @"cli-reference-missing",
    @"mcp-needs-api",
    @"mcp-instructions-long",
    @"excluded-unused",
};

/// The refusals of one check, in the order found (report.render sorts them). Everything is allocated in `arena`.
pub const Found = struct {
    arena: Allocator,
    list: std.ArrayList(report.Refusal) = .empty,

    /// Adds the refusal `code` of `file` at `line`. `message` is formatted by the caller (`std.fmt.allocPrint` into `arena`, its
    /// failure passed on here), so that the one branch on a failed allocation is this function's.
    pub fn add(f: *Found, file: []const u8, line: u32, code: Code, message: Allocator.Error![]u8) Allocator.Error!void {
        const text = try message;
        try f.list.append(f.arena, .{ .file = file, .line = line, .code = @tagName(code), .message = text });
    }
};

/// A string of docs.toml and the line it is on.
pub const Text = struct { text: []const u8, line: u32 };

/// A key of a table of strings (`runner`, `skip`, `excluded`) and its value, on the key's line.
pub const Pair = struct { key: []const u8, value: Text };

pub const Section = struct {
    name: Text,
    /// The section's pages, in the order listed.
    pages: []const Text = &.{},
    /// `blocks = "run"`: each page must hold a block to run.
    run: bool = false,
    /// `note`: the note llms.txt gives each page of the section in place of the page's first sentence.
    note: ?Text = null,
    /// `optional = true`: llms.txt lists the section's pages under its one `## Optional`, for links an agent can skip.
    optional: bool = false,
    /// The section's `runner`: the runner of each language for the blocks of its pages (`docblocks run`, bound.zig).
    runners: []const Pair = &.{},
};

pub const Binding = struct { name: Text, kind: Text };

pub const Skill = struct {
    /// The line of `[skill]`.
    line: u32,
    name: ?Text = null,
    use_when: ?Text = null,
    text: ?Text = null,
    include: []const Text = &.{},
    compatibility: ?Text = null,
    /// The line of `mcp = true`, when it is.
    mcp: ?u32 = null,
};

pub const Mcp = struct {
    /// The line of `[api.mcp]`.
    line: u32,
    /// `server_name`, a name (`nameOk`); null when the key is absent or its value is refused.
    server_name: ?Text = null,
    instructions: ?Text = null,
};

pub const Api = struct {
    /// The line of `[api]`.
    line: u32,
    protos: []const Text = &.{},
    cli: ?Text = null,
    mcp: ?Mcp = null,
    excluded: []const Pair = &.{},
};

/// What docs.toml says, less every value `decode` refused.
pub const Manifest = struct {
    name: ?Text = null,
    summary: ?Text = null,
    license: ?Text = null,
    repo: ?Text = null,
    home: ?Text = null,
    roots: []const Text = &.{},
    exclude: []const Text = &.{},
    sections: []const Section = &.{},
    skill: ?Skill = null,
    bindings: []const Binding = &.{},
    /// The runner of every language, of `[code]` and of every section: the key is the language, the value the binding.
    runners: []const Pair = &.{},
    /// `[code] runner` alone: the runner of each language for every page that no section's runner of the language covers.
    code_runners: []const Pair = &.{},
    /// `[code] skip`, each reason one line of 8 to 160 characters (one that is not is refused and left out): no block of the language
    /// runs, and the reason is in the report of each block of it.
    skips: []const Pair = &.{},
    /// `[code] timeout_secs`, when it is given and from 1 to 3600.
    timeout_secs: ?u32 = null,
    api: ?Api = null,
    /// The roots of `[examples]`: every file under one is listed by a doc_examples target (examples.zig), and a page may link to a file
    /// under one (linkcheck.zig).
    examples: []const Text = &.{},
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The characters of UTF-8 text (toml.zig let only UTF-8 through): its bytes that do not continue a character.
fn chars(s: []const u8) usize {
    var n: usize = 0;
    for (s) |c| n += @intFromBool((c & 0xc0) != 0x80);
    return n;
}

/// One line of `min` to `max` characters with no white space at either end.
pub fn oneLine(s: []const u8, min: usize, max: usize) bool {
    const n = chars(s);
    if (n < min or n > max) return false;
    if (std.mem.indexOfAny(u8, s, "\r\n") != null) return false;
    return std.mem.trim(u8, s, " \t").len == s.len;
}

/// 1 to 64 of a-z, 0-9 and `-`, with no `-` at either end or two in a row: a project or skill name.
pub fn nameOk(s: []const u8) bool {
    if (s.len == 0 or s.len > 64) return false;
    for (s) |c| {
        if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-')) return false;
    }
    return s[0] != '-' and s[s.len - 1] != '-' and std.mem.indexOf(u8, s, "--") == null;
}

/// A reason of `[code.skip]` or `[api.excluded]`: one line of 8 to 160 characters.
pub fn reasonOk(s: []const u8) bool {
    return oneLine(s, 8, 160);
}

/// The languages that take no runner and no skip: `text`, `message` and `diagram` are only shown (cli.zig), and ```output is an output
/// fence, not a language.
pub const not_run = [_][]const u8{ "text", "message", "diagram", "output" };

/// One line of 1 to 200 characters ending in `.`.
pub fn summaryOk(s: []const u8) bool {
    return oneLine(s, 1, 200) and s[s.len - 1] == '.';
}

/// A lower-case host name of two labels or more, each 1 to 63 of a-z, 0-9 and `-` with no `-` at either end.
pub fn domainOk(s: []const u8) bool {
    if (s.len > 253) return false;
    var labels: usize = 0;
    var it = std.mem.splitScalar(u8, s, '.');
    while (it.next()) |label| {
        if (label.len == 0 or label.len > 63) return false;
        for (label) |c| {
            if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-')) return false;
        }
        if (label[0] == '-' or label[label.len - 1] == '-') return false;
        labels += 1;
    }
    return labels >= 2;
}

fn repoPartOk(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '.' or c == '_' or c == '-')) return false;
    }
    return true;
}

/// `https://<host>/<owner>/<name>`: a host name as `domainOk`, an owner and a name of letters, digits, `.`, `_` and `-`, the name not
/// ending in `.git`.
pub fn repoOk(s: []const u8) bool {
    const head = "https://";
    if (!std.mem.startsWith(u8, s, head)) return false;
    var it = std.mem.splitScalar(u8, s[head.len..], '/');
    const host = it.next().?;
    const owner = it.next() orelse return false;
    const name = it.next() orelse return false;
    if (it.next() != null) return false;
    return domainOk(host) and repoPartOk(owner) and repoPartOk(name) and !std.mem.endsWith(u8, name, ".git");
}

/// SPDX license ids (letters, digits, `.`, `-`, `+`) joined by ` AND `, ` OR ` or ` WITH `: `Apache-2.0`, `MIT OR Apache-2.0`.
pub fn licenseOk(s: []const u8) bool {
    var it = std.mem.splitScalar(u8, s, ' ');
    var want_id = true;
    while (it.next()) |word| {
        if (want_id) {
            if (word.len == 0) return false;
            for (word) |c| {
                if (!(std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == '+')) return false;
            }
        } else if (!(eql(word, "AND") or eql(word, "OR") or eql(word, "WITH"))) {
            return false;
        }
        want_id = !want_id;
    }
    return !want_id;
}

/// A language: two or three lower-case letters, then optionally `-` and two upper-case letters (`en`, `en-GB`).
pub fn langOk(s: []const u8) bool {
    const dash = std.mem.indexOfScalar(u8, s, '-') orelse s.len;
    const lang = s[0..dash];
    if (lang.len < 2 or lang.len > 3) return false;
    for (lang) |c| {
        if (!std.ascii.isLower(c)) return false;
    }
    if (dash == s.len) return true;
    const region = s[dash + 1 ..];
    return region.len == 2 and std.ascii.isUpper(region[0]) and std.ascii.isUpper(region[1]);
}

/// A path of the tree, relative to the repository: not empty, no leading `/`, no `\`, and no part that is empty, `.` or `..`.
pub fn pathOk(s: []const u8) bool {
    if (std.mem.indexOfScalar(u8, s, '\\') != null) return false;
    var it = std.mem.splitScalar(u8, s, '/');
    while (it.next()) |part| {
        if (part.len == 0 or eql(part, ".") or eql(part, "..")) return false;
    }
    return true;
}

/// The names the docs tools give sections of their own (llms.txt's `## Reference` and `## Skills`).
const reserved = [_][]const u8{ "Reference", "Skills" };

/// The section llms.txt merges every `optional = true` section under: a section may have the name only when it is optional itself.
const optional_name = "Optional";

/// The decoder: where its refusals go, and the file they name.
const D = struct {
    f: *Found,
    file: []const u8,

    fn refuse(d: D, line: u32, code: Code, message: Allocator.Error![]u8) Allocator.Error!void {
        return d.f.add(d.file, line, code, message);
    }

    fn wrong(d: D, line: u32, where: []const u8, key: []const u8, want: []const u8) Allocator.Error!void {
        return d.refuse(line, .@"type", std.fmt.allocPrint(d.f.arena, "`{s}{s}` must be {s}", .{ where, key, want }));
    }

    fn unknown(d: D, line: u32, where: []const u8, key: []const u8) Allocator.Error!void {
        return d.refuse(line, .@"type", std.fmt.allocPrint(d.f.arena, "`{s}{s}` is not a key of docs.toml", .{ where, key }));
    }

    /// A key a table must have and does not: `type`, at the table's line.
    fn absent(d: D, line: u32, where: []const u8, key: []const u8) Allocator.Error!void {
        return d.refuse(line, .@"type", std.fmt.allocPrint(d.f.arena, "`{s}{s}` is missing", .{ where, key }));
    }

    fn string(d: D, v: toml.Value, line: u32, where: []const u8, key: []const u8) Allocator.Error!?Text {
        switch (v) {
            .string => |s| return .{ .text = s, .line = line },
            else => {
                try d.wrong(line, where, key, "a string");
                return null;
            },
        }
    }

    /// A string that is a path of the tree (`pathOk`); one that is not is refused with `code`.
    fn path(d: D, v: toml.Value, line: u32, where: []const u8, key: []const u8, code: Code) Allocator.Error!?Text {
        const s = (try d.string(v, line, where, key)) orelse return null;
        if (pathOk(s.text)) return s;
        try d.badPath(s, where, key, code);
        return null;
    }

    fn badPath(d: D, s: Text, where: []const u8, key: []const u8, code: Code) Allocator.Error!void {
        try d.refuse(s.line, code, std.fmt.allocPrint(d.f.arena, "`{s}{s}` names `{s}`, which is not a relative path of the tree (no leading `/`, no `\\`, no empty, " ++
            "`.` or `..` part)", .{ where, key, s.text }));
    }

    /// An array of strings, each on its own line; an element that is not a string is refused and left out.
    fn strings(d: D, v: toml.Value, line: u32, where: []const u8, key: []const u8) Allocator.Error![]const Text {
        const arr = switch (v) {
            .array => |a| a,
            else => {
                try d.wrong(line, where, key, "an array of strings");
                return &.{};
            },
        };
        var out: std.ArrayList(Text) = .empty;
        for (arr.items.items, arr.lines.items) |x, at| {
            switch (x) {
                .string => |s| try out.append(d.f.arena, .{ .text = s, .line = at }),
                else => try d.wrong(at, where, key, "an array of strings"),
            }
        }
        return out.items;
    }

    /// `strings`, each a path of the tree; one that is not is refused with `code` and left out.
    fn paths(d: D, v: toml.Value, line: u32, where: []const u8, key: []const u8, code: Code) Allocator.Error![]const Text {
        const all = try d.strings(v, line, where, key);
        var out: std.ArrayList(Text) = .empty;
        for (all) |s| {
            if (pathOk(s.text)) {
                try out.append(d.f.arena, s);
            } else {
                try d.badPath(s, where, key, code);
            }
        }
        return out.items;
    }

    fn table(d: D, v: toml.Value, line: u32, where: []const u8, key: []const u8) Allocator.Error!?*const toml.Table {
        switch (v) {
            .table => |t| return t,
            else => {
                try d.wrong(line, where, key, "a table");
                return null;
            },
        }
    }

    /// An array of tables (`[[key]]`); an element that is not a table is refused and left out.
    fn tables(d: D, v: toml.Value, line: u32, key: []const u8) Allocator.Error![]const *const toml.Table {
        const arr = switch (v) {
            .array => |a| a,
            else => {
                try d.wrong(line, "", key, "an array of tables");
                return &.{};
            },
        };
        var out: std.ArrayList(*const toml.Table) = .empty;
        for (arr.items.items, arr.lines.items) |x, at| {
            switch (x) {
                .table => |t| try out.append(d.f.arena, t),
                else => try d.wrong(at, "", key, "an array of tables"),
            }
        }
        return out.items;
    }

    /// A table of strings: `runner`, `skip`, `excluded`. `where` ends in `.`.
    fn pairs(d: D, v: toml.Value, line: u32, where: []const u8, key: []const u8) Allocator.Error![]Pair {
        const t = (try d.table(v, line, where, key)) orelse return &.{};
        const inner = try std.mem.concat(d.f.arena, u8, &.{ where, key, "." });
        var out: std.ArrayList(Pair) = .empty;
        for (t.keys.items, t.values.items, t.lines.items) |k, x, at| {
            if (try d.string(x, at, inner, k)) |s| try out.append(d.f.arena, .{ .key = k, .value = s });
        }
        return out.items;
    }

    fn boolean(d: D, v: toml.Value, line: u32, where: []const u8, key: []const u8) Allocator.Error!?bool {
        switch (v) {
            .boolean => |b| return b,
            else => {
                try d.wrong(line, where, key, "true or false");
                return null;
            },
        }
    }

    /// A reason (of `[code.skip]` or `[api.excluded]`): one line of 8 to 160 characters.
    fn reasons(d: D, all: []const Pair, where: []const u8) Allocator.Error!void {
        for (all) |p| {
            if (!reasonOk(p.value.text)) {
                try d.refuse(p.value.line, .@"skip-reason-bad", std.fmt.allocPrint(d.f.arena, "the reason of `{s}` `{s}` is not one line of 8 to 160 characters", .{ where, p.key }));
            }
        }
    }

    /// The pairs of `runner` or `skip` (`where` is `code.runner.`, `section.runner.` or `code.skip.`) whose language takes one: each of
    /// `not_run` is refused and left out.
    fn langs(d: D, all: []Pair, where: []const u8) Allocator.Error![]Pair {
        var good: usize = 0;
        for (all) |p| {
            const shown = for (not_run) |l| {
                if (eql(l, p.key)) break true;
            } else false;
            if (shown) {
                try d.wrong(p.value.line, where, p.key, "of a language that runs: `text`, `message` and `diagram` are only shown and `output` is an output fence");
            } else {
                all[good] = p;
                good += 1;
            }
        }
        return all[0..good];
    }
};

/// Which keys of the root were there, for the refusal of each required one that is not.
const Seen = struct {
    schema: bool = false,
    name: bool = false,
    summary: bool = false,
    license: bool = false,
    lang: bool = false,
    home: bool = false,
    pages: bool = false,
};

/// Decodes `root`, the tree of the docs.toml named `file`, adding a refusal to `f` for each fault the schema finds in it.
pub fn decode(f: *Found, file: []const u8, root: *const toml.Table) Allocator.Error!Manifest {
    const d: D = .{ .f = f, .file = file };
    var m: Manifest = .{};
    var seen: Seen = .{};
    var runners: std.ArrayList(Pair) = .empty;
    for (root.keys.items, root.values.items, root.lines.items) |key, v, line| {
        if (eql(key, "schema")) {
            seen.schema = true;
            switch (v) {
                .integer => |n| if (n != 1) try d.refuse(line, .@"schema-version", std.fmt.allocPrint(d.f.arena, "`schema` is {d}; this docblocks reads schema 1", .{n})),
                else => try d.wrong(line, "", key, "an integer"),
            }
        } else if (eql(key, "name")) {
            seen.name = true;
            if (try d.string(v, line, "", key)) |s| {
                if (nameOk(s.text)) m.name = s else try d.refuse(line, .@"name-bad", std.fmt.allocPrint(d.f.arena, "`name` is `{s}`; a name is 1 to 64 of a-z, 0-9 and `-`, with no `-` " ++
                    "at either end or two in a row", .{s.text}));
            }
        } else if (eql(key, "summary")) {
            seen.summary = true;
            if (try d.string(v, line, "", key)) |s| {
                if (summaryOk(s.text)) {
                    m.summary = s;
                } else {
                    try d.refuse(line, .@"summary-bad", std.fmt.allocPrint(d.f.arena, "`summary` is not one sentence on one line: 1 to 200 characters, ending in `.`", .{}));
                }
            }
        } else if (eql(key, "domain")) {
            if (try d.string(v, line, "", key)) |s| {
                if (!domainOk(s.text)) try d.refuse(line, .@"domain-bad", std.fmt.allocPrint(d.f.arena, "`domain` is `{s}`; a domain is a lower-case host name such as " ++
                    "`docs.example.org`, with no scheme, port or path", .{s.text}));
            }
        } else if (eql(key, "repo")) {
            if (try d.string(v, line, "", key)) |s| {
                if (repoOk(s.text)) m.repo = s else try d.refuse(line, .@"repo-bad", std.fmt.allocPrint(d.f.arena, "`repo` is `{s}`; a repository is `https://<host>/<owner>/<name>`, " ++
                    "with no trailing `/` or `.git`", .{s.text}));
            }
        } else if (eql(key, "license")) {
            seen.license = true;
            if (try d.string(v, line, "", key)) |s| {
                if (licenseOk(s.text)) m.license = s else try d.refuse(line, .@"license-bad", std.fmt.allocPrint(d.f.arena, "`license` is `{s}`; a license is SPDX ids joined by `AND`, " ++
                    "`OR` or `WITH`, such as `Apache-2.0` or `MIT OR Apache-2.0`", .{s.text}));
            }
        } else if (eql(key, "lang")) {
            seen.lang = true;
            if (try d.string(v, line, "", key)) |s| {
                if (!langOk(s.text)) try d.refuse(line, .@"lang-bad", std.fmt.allocPrint(d.f.arena, "`lang` is `{s}`; a language is a tag such as `en` or `en-GB`", .{s.text}));
            }
        } else if (eql(key, "home")) {
            seen.home = true;
            m.home = try d.path(v, line, "", key, .@"home-missing");
        } else if (eql(key, "pages")) {
            seen.pages = true;
            if (try d.table(v, line, "", key)) |t| try decodePages(d, t, &m);
        } else if (eql(key, "section")) {
            var sections: std.ArrayList(Section) = .empty;
            for (try d.tables(v, line, key)) |t| {
                if (try decodeSection(d, t, &runners)) |s| try sections.append(f.arena, s);
            }
            m.sections = sections.items;
        } else if (eql(key, "skill")) {
            if (try d.table(v, line, "", key)) |t| m.skill = try decodeSkill(d, t);
        } else if (eql(key, "binding")) {
            var bindings: std.ArrayList(Binding) = .empty;
            for (try d.tables(v, line, key)) |t| {
                if (try decodeBinding(d, t)) |b| try bindings.append(f.arena, b);
            }
            m.bindings = bindings.items;
        } else if (eql(key, "code")) {
            if (try d.table(v, line, "", key)) |t| try decodeCode(d, t, &runners, &m);
        } else if (eql(key, "examples")) {
            if (try d.table(v, line, "", key)) |t| m.examples = try decodeExamples(d, t);
        } else if (eql(key, "api")) {
            if (try d.table(v, line, "", key)) |t| m.api = try decodeApi(d, t);
        } else {
            try d.unknown(line, "", key);
        }
    }
    m.runners = runners.items;
    if (!seen.schema) try d.refuse(1, .@"schema-version", std.fmt.allocPrint(d.f.arena, "docs.toml has no `schema`; this docblocks reads schema 1", .{}));
    if (!seen.name) try d.refuse(1, .@"name-bad", std.fmt.allocPrint(d.f.arena, "docs.toml has no `name`", .{}));
    if (!seen.summary) try d.refuse(1, .@"summary-bad", std.fmt.allocPrint(d.f.arena, "docs.toml has no `summary`", .{}));
    if (!seen.license) try d.refuse(1, .@"license-bad", std.fmt.allocPrint(d.f.arena, "docs.toml has no `license`", .{}));
    if (!seen.lang) try d.refuse(1, .@"lang-bad", std.fmt.allocPrint(d.f.arena, "docs.toml has no `lang`", .{}));
    if (!seen.home) try d.refuse(1, .@"home-missing", std.fmt.allocPrint(d.f.arena, "docs.toml has no `home`", .{}));
    if (!seen.pages) try d.refuse(1, .@"root-missing", std.fmt.allocPrint(d.f.arena, "docs.toml has no `[pages]` and so no root", .{}));
    try sectionNames(d, m.sections);
    return m;
}

fn decodePages(d: D, t: *const toml.Table, m: *Manifest) Allocator.Error!void {
    for (t.keys.items, t.values.items, t.lines.items) |key, v, line| {
        if (eql(key, "roots")) {
            m.roots = try d.paths(v, line, "pages.", key, .@"root-missing");
        } else if (eql(key, "exclude")) {
            m.exclude = try d.paths(v, line, "pages.", key, .@"exclude-unused");
        } else {
            try d.unknown(line, "pages.", key);
        }
    }
    if (t.get("roots") == null) try d.refuse(t.line, .@"root-missing", std.fmt.allocPrint(d.f.arena, "`[pages]` has no `roots`", .{}));
}

/// A section, or null when it has no name to call it by (refused).
fn decodeSection(d: D, t: *const toml.Table, runners: *std.ArrayList(Pair)) Allocator.Error!?Section {
    var name: ?Text = null;
    var named = false;
    var pages: []const Text = &.{};
    var run = false;
    var note: ?Text = null;
    var optional = false;
    var own: []const Pair = &.{};
    for (t.keys.items, t.values.items, t.lines.items) |key, v, line| {
        if (eql(key, "name")) {
            named = true;
            if (try d.string(v, line, "section.", key)) |s| {
                if (oneLine(s.text, 1, 80)) {
                    name = s;
                } else {
                    try d.wrong(line, "section.", key, "one line of 1 to 80 characters");
                }
            }
        } else if (eql(key, "pages")) {
            pages = try d.paths(v, line, "section.", key, .@"page-missing");
        } else if (eql(key, "blocks")) {
            if (try d.string(v, line, "section.", key)) |s| {
                if (eql(s.text, "run")) {
                    run = true;
                } else if (!eql(s.text, "text")) {
                    try d.wrong(line, "section.", key, "`run` or `text`");
                }
            }
        } else if (eql(key, "runner")) {
            own = try d.langs(try d.pairs(v, line, "section.", key), "section.runner.");
            try runners.appendSlice(d.f.arena, own);
        } else if (eql(key, "note")) {
            if (try d.string(v, line, "section.", key)) |s| {
                if (oneLine(s.text, 1, 160)) {
                    note = s;
                } else {
                    try d.refuse(line, .@"note-bad", std.fmt.allocPrint(d.f.arena, "`section.note` is not one line of 1 to 160 characters", .{}));
                }
            }
        } else if (eql(key, "optional")) {
            if (try d.boolean(v, line, "section.", key)) |b| optional = b;
        } else {
            try d.unknown(line, "section.", key);
        }
    }
    if (!named) try d.absent(t.line, "section.", "name");
    const n = name orelse return null;
    if (pages.len == 0) try d.refuse(n.line, .@"section-empty", std.fmt.allocPrint(d.f.arena, "the section `{s}` lists no page", .{n.text}));
    return .{ .name = n, .pages = pages, .run = run, .note = note, .optional = optional, .runners = own };
}

/// section-reserved and section-twice: each section whose name is a name the tools use (`Optional` unless it is optional), and each
/// whose name another section has too (every one of them, so that the report does not depend on which came first).
fn sectionNames(d: D, sections: []const Section) Allocator.Error!void {
    for (sections, 0..) |s, i| {
        for (reserved) |r| {
            if (std.ascii.eqlIgnoreCase(s.name.text, r)) {
                try d.refuse(s.name.line, .@"section-reserved", std.fmt.allocPrint(d.f.arena, "the section name `{s}` is reserved: the docs tools write the sections " ++
                    "`Reference` and `Skills` themselves", .{s.name.text}));
            }
        }
        if (!s.optional and std.ascii.eqlIgnoreCase(s.name.text, optional_name)) {
            try d.refuse(s.name.line, .@"section-reserved", std.fmt.allocPrint(d.f.arena, "the section name `{s}` is the one llms.txt merges every " ++
                "`optional = true` section under: set `optional = true` on this section, or name it otherwise", .{s.name.text}));
        }
        for (sections, 0..) |o, j| {
            if (i != j and std.ascii.eqlIgnoreCase(s.name.text, o.name.text)) {
                try d.refuse(s.name.line, .@"section-twice", std.fmt.allocPrint(d.f.arena, "the section name `{s}` is used by more than one [[section]] (case ignored)", .{s.name.text}));
                break;
            }
        }
    }
}

fn decodeSkill(d: D, t: *const toml.Table) Allocator.Error!Skill {
    var skill: Skill = .{ .line = t.line };
    for (t.keys.items, t.values.items, t.lines.items) |key, v, line| {
        if (eql(key, "name")) {
            if (try d.string(v, line, "skill.", key)) |s| {
                if (nameOk(s.text)) skill.name = s else try d.refuse(line, .@"skill-name-bad", std.fmt.allocPrint(d.f.arena, "`skill.name` is `{s}`; a skill name is 1 to 64 of a-z, 0-9 " ++
                    "and `-`, with no `-` at either end or two in a row", .{s.text}));
            }
        } else if (eql(key, "use_when")) {
            if (try d.string(v, line, "skill.", key)) |s| {
                if (oneLine(s.text, 1, 1024)) {
                    skill.use_when = s;
                } else {
                    try d.refuse(line, .@"skill-use-when-bad", std.fmt.allocPrint(d.f.arena, "`skill.use_when` is not one line of 1 to 1024 characters", .{}));
                }
            }
        } else if (eql(key, "text")) {
            skill.text = try d.path(v, line, "skill.", key, .@"skill-text-missing");
        } else if (eql(key, "include")) {
            skill.include = try d.strings(v, line, "skill.", key);
        } else if (eql(key, "compatibility")) {
            if (try d.string(v, line, "skill.", key)) |s| {
                if (oneLine(s.text, 1, 500)) skill.compatibility = s else try d.refuse(line, .@"skill-compat-bad", std.fmt.allocPrint(d.f.arena, "`skill.compatibility` is not one line of 1 to 500 characters", .{}));
            }
        } else if (eql(key, "mcp")) {
            if (try d.boolean(v, line, "skill.", key)) |b| {
                if (b) skill.mcp = line;
            }
        } else {
            try d.unknown(line, "skill.", key);
        }
    }
    if (t.get("name") == null) try d.refuse(t.line, .@"skill-name-bad", std.fmt.allocPrint(d.f.arena, "`[skill]` has no `name`", .{}));
    if (t.get("use_when") == null) try d.refuse(t.line, .@"skill-use-when-bad", std.fmt.allocPrint(d.f.arena, "`[skill]` has no `use_when`", .{}));
    if (t.get("text") == null) try d.refuse(t.line, .@"skill-text-missing", std.fmt.allocPrint(d.f.arena, "`[skill]` has no `text`", .{}));
    return skill;
}

fn decodeBinding(d: D, t: *const toml.Table) Allocator.Error!?Binding {
    var name: ?Text = null;
    var kind: ?Text = null;
    for (t.keys.items, t.values.items, t.lines.items) |key, v, line| {
        if (eql(key, "name")) {
            name = try d.string(v, line, "binding.", key);
        } else if (eql(key, "kind")) {
            kind = try d.string(v, line, "binding.", key);
        } else {
            try d.unknown(line, "binding.", key);
        }
    }
    if (t.get("name") == null) try d.absent(t.line, "binding.", "name");
    if (t.get("kind") == null) try d.absent(t.line, "binding.", "kind");
    return .{ .name = name orelse return null, .kind = kind orelse return null };
}

fn decodeCode(d: D, t: *const toml.Table, runners: *std.ArrayList(Pair), m: *Manifest) Allocator.Error!void {
    for (t.keys.items, t.values.items, t.lines.items) |key, v, line| {
        if (eql(key, "timeout_secs")) {
            switch (v) {
                .integer => |n| if (n < 1 or n > 3600) try d.wrong(line, "code.", key, "an integer from 1 to 3600") else {
                    m.timeout_secs = @as(u32, @intCast(n));
                },
                else => try d.wrong(line, "code.", key, "an integer from 1 to 3600"),
            }
        } else if (eql(key, "runner")) {
            m.code_runners = try d.langs(try d.pairs(v, line, "code.", key), "code.runner.");
            try runners.appendSlice(d.f.arena, m.code_runners);
        } else if (eql(key, "skip")) {
            const skips = try d.langs(try d.pairs(v, line, "code.", key), "code.skip.");
            try d.reasons(skips, "code.skip");
            var good: usize = 0;
            for (skips) |p| {
                if (!reasonOk(p.value.text)) continue;
                skips[good] = p;
                good += 1;
            }
            m.skips = skips[0..good];
        } else {
            try d.unknown(line, "code.", key);
        }
    }
}

fn decodeExamples(d: D, t: *const toml.Table) Allocator.Error![]const Text {
    var roots: []const Text = &.{};
    for (t.keys.items, t.values.items, t.lines.items) |key, v, line| {
        if (eql(key, "roots")) {
            roots = try d.paths(v, line, "examples.", key, .@"type");
        } else {
            try d.unknown(line, "examples.", key);
        }
    }
    return roots;
}

fn decodeApi(d: D, t: *const toml.Table) Allocator.Error!Api {
    var api: Api = .{ .line = t.line };
    for (t.keys.items, t.values.items, t.lines.items) |key, v, line| {
        if (eql(key, "protos")) {
            api.protos = try d.paths(v, line, "api.", key, .@"api-proto-missing");
        } else if (eql(key, "cli")) {
            api.cli = try d.string(v, line, "api.", key);
        } else if (eql(key, "mcp")) {
            if (try d.table(v, line, "api.", key)) |m| api.mcp = try decodeMcp(d, m);
        } else if (eql(key, "excluded")) {
            api.excluded = try d.pairs(v, line, "api.", key);
            try d.reasons(api.excluded, "api.excluded");
        } else {
            try d.unknown(line, "api.", key);
        }
    }
    return api;
}

fn decodeMcp(d: D, t: *const toml.Table) Allocator.Error!Mcp {
    var mcp: Mcp = .{ .line = t.line };
    for (t.keys.items, t.values.items, t.lines.items) |key, v, line| {
        if (eql(key, "server_name")) {
            if (try d.string(v, line, "api.mcp.", key)) |s| {
                if (nameOk(s.text)) mcp.server_name = s else try d.wrong(line, "api.mcp.", key, "a name: 1 to 64 of a-z, 0-9 and `-`");
            }
        } else if (eql(key, "instructions")) {
            mcp.instructions = try d.path(v, line, "api.mcp.", key, .@"page-missing");
        } else {
            try d.unknown(line, "api.mcp.", key);
        }
    }
    return mcp;
}
