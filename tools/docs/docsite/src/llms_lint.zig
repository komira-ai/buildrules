// SPDX-License-Identifier: Apache-2.0
//! llms-lint: the files `llms.txt` and `llms-full.txt` of a built site, read against the rules the writer is held to, and each way
//! they break one refused with its code, its file, its line and one plain sentence. It is written from the rules and not from the
//! writer, so a bug the two shared still shows. It imports nothing but `std`: it holds nothing of the writer.
//!
//! The rules, each refusal named by its code:
//!
//! - `llms-h1`: line 1 of `llms.txt` is one H1 (`# ` and a title); no other line starts with `# `.
//! - `llms-summary`: the first line with text after the H1 is a blockquote (`> ` and text).
//! - `llms-base-url`: exactly one line starts with `Base URL:`, in the top part (before the first `## ` line), and it is
//!   `Base URL: https://<host>/` with a host of `a-z`, `0-9`, `.` and `-`.
//! - `llms-item`: from the first `## ` line on, every line is blank, an H2 or an item `- [title](https://url)` with an optional
//!   `: note`; in the title a backslash escapes the next byte and `[` and `]` are escaped.
//! - `llms-dead-url`: an item whose URL starts with the Base URL names, by its path (cut at `#`, percent-decoded), a regular file of
//!   dist. A URL on another host is not checked.
//! - `llms-unlisted`: each raw page of dist (a `.md` file outside `examples/` and `skills/`) is the path of some item.
//! - `llms-full-order`: `llms-full.txt` holds the listed pages in the order of `llms.txt`, each after its marker line
//!   `<!-- URL -->` and whole, as dist holds it.
//! - `llms-template`: neither file holds what a template leaves behind: `.source.md`, front matter, or a directive (`{{`, `{%`,
//!   `:::`, `<!-- include`) outside a code fence.
//!
//! Lines are split on `\n`; a trailing `\r` is part of the line and fails an exact match. Pure but for `lint`, which reads dist.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A regular file of dist: its path from the dist root, `/`-separated with no leading `/`, and its bytes.
pub const File = struct { path: []const u8, bytes: []const u8 };

/// The rule a refusal names.
pub const Code = enum {
    @"llms-h1",
    @"llms-summary",
    @"llms-base-url",
    @"llms-item",
    @"llms-dead-url",
    @"llms-unlisted",
    @"llms-full-order",
    @"llms-template",
};

/// One refusal: the rule, the file (`llms.txt`, `llms-full.txt`, or the dist path of a page), the line from 1 (0 when it names a
/// whole file), and one sentence saying what is wrong and what was found.
pub const Refusal = struct { code: Code, file: []const u8, line: u32, message: []const u8 };

/// What `lint` found: the refusals (none when the files hold the rules), or why dist could not be read.
pub const Outcome = union(enum) { refusals: []const Refusal, failed: []const u8 };

const llms_name = "llms.txt";
const full_name = "llms-full.txt";

/// The longest text a message quotes; longer text is cut at a UTF-8 boundary.
const max_quote = 80;

/// The largest file `lint` reads.
const max_file = 1 << 28;

/// Text quoted in a message: in backticks, cut to `max_quote` bytes at a UTF-8 boundary, with `...` after it when cut.
const Quote = struct {
    text: []const u8,

    pub fn format(q: Quote, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const long = q.text.len > max_quote;
        var cut = q.text.len;
        if (long) {
            cut = max_quote;
            while (cut > 0 and (q.text[cut] & 0xC0) == 0x80) cut -= 1;
        }
        try w.print("`{s}`{s}", .{ q.text[0..cut], if (long) "..." else "" });
    }
};

fn quote(text: []const u8) Quote {
    return .{ .text = text };
}

/// The refusals being collected; every message and list is allocated from `alloc`.
const Ctx = struct {
    alloc: Allocator,
    out: std.ArrayList(Refusal) = .empty,

    fn add(c: *Ctx, code: Code, file: []const u8, line: usize, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        const message = try std.fmt.allocPrint(c.alloc, fmt, args);
        try c.out.append(c.alloc, .{ .code = code, .file = file, .line = @intCast(line), .message = message });
    }
};

/// An item line that parsed: its line (from 1) and its URL.
const Item = struct { line: usize, url: []const u8 };

/// An item whose URL is on the site: the URL cut at `#`, and its path, percent-decoded.
const Site = struct { line: usize, url: []const u8, path: []const u8 };

/// Every refusal of the `llms.txt` bytes `llms` and `llms-full.txt` bytes `full` of a dist that holds `files` (every regular file of
/// dist, `llms.txt` and `llms-full.txt` among them or not, in any order), sorted by file, line, code, then message. Pure: no I/O.
/// The slice, every message and every scratch value are allocated from `alloc` and none is freed: give it an arena.
pub fn check(alloc: Allocator, llms: []const u8, full: []const u8, files: []const File) Allocator.Error![]const Refusal {
    var c: Ctx = .{ .alloc = alloc };
    const lines = try splitLines(alloc, llms);
    const top = firstH2(lines);
    try checkH1(&c, lines);
    try checkSummary(&c, lines);
    const base = try checkBase(&c, lines, top);
    const items = try checkItems(&c, lines, top);
    const sites = try checkSites(&c, items, base, files);
    try checkUnlisted(&c, sites, files);
    try checkOrder(&c, sites, full, files);
    try checkTemplate(&c, llms_name, llms, false);
    try checkTemplate(&c, full_name, full, true);
    std.mem.sort(Refusal, c.out.items, {}, lessThan);
    return c.out.toOwnedSlice(alloc);
}

/// Reads every regular file under `dist` (opened with `.iterate = true`) and checks dist's `llms.txt` and `llms-full.txt`. Every
/// file is read whole, the bytes of an image as much as a page, and one over 256 MiB fails the lint. A symbolic link is read as the
/// file it names, so a link to nothing or to a directory fails the lint, by name, rather than being skipped. `failed` (the caller
/// exits 2) with a one-line reason when dist cannot be walked, a file cannot be read, or `llms.txt` or `llms-full.txt` is not there.
/// Allocates from `alloc` and frees nothing: give it an arena.
pub fn lint(alloc: Allocator, dist: std.fs.Dir) Allocator.Error!Outcome {
    const files = switch (try read(alloc, dist)) {
        .files => |f| f,
        .failed => |why| return .{ .failed = why },
    };
    const llms = findFile(files, llms_name) orelse return missing(alloc, llms_name);
    const full = findFile(files, full_name) orelse return missing(alloc, full_name);
    return .{ .refusals = try check(alloc, llms, full, files) };
}

/// What `read` found: every regular file of dist, in the order of the walk, or why dist could not be read.
pub const Read = union(enum) { files: []const File, failed: []const u8 };

/// Every regular file under `dist` (opened with `.iterate = true`), read as `lint` says; check-dist (check_dist.zig) reads dist with it
/// too. Allocates from `alloc` and frees nothing: give it an arena.
pub fn read(alloc: Allocator, dist: std.fs.Dir) Allocator.Error!Read {
    var files: std.ArrayList(File) = .empty;
    var doing: []const u8 = "";
    collect(alloc, dist, &doing, &files) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .failed = try std.fmt.allocPrint(alloc, "{s}: {s}", .{ doing, @errorName(e) }) },
    };
    return .{ .files = files.items };
}

/// "<code>: <file>:<line>: <message>", or "<code>: <file>: <message>" when line is 0.
pub fn format(alloc: Allocator, r: Refusal) Allocator.Error![]const u8 {
    if (r.line == 0) return std.fmt.allocPrint(alloc, "{s}: {s}: {s}", .{ @tagName(r.code), r.file, r.message });
    return std.fmt.allocPrint(alloc, "{s}: {s}:{d}: {s}", .{ @tagName(r.code), r.file, r.line, r.message });
}

fn missing(alloc: Allocator, name: []const u8) Allocator.Error!Outcome {
    return .{ .failed = try std.fmt.allocPrint(alloc, "dist holds no {s}", .{name}) };
}

/// Every regular file under `dist` into `files`; `doing` holds what was being done when an error is returned: the start of the
/// reason, `cannot walk dist` while the walk steps on, `cannot read `<path>` of dist` while a file is read.
fn collect(alloc: Allocator, dist: std.fs.Dir, doing: *[]const u8, files: *std.ArrayList(File)) !void {
    var walker = try dist.walk(alloc);
    defer walker.deinit();
    while (true) {
        doing.* = "cannot walk dist";
        const entry = try walker.next() orelse return;
        switch (entry.kind) {
            .file, .sym_link => {},
            else => continue,
        }
        const path = try alloc.dupe(u8, entry.path);
        doing.* = try std.fmt.allocPrint(alloc, "cannot read {f} of dist", .{quote(path)});
        const bytes = try entry.dir.readFileAlloc(alloc, entry.basename, max_file);
        try files.append(alloc, .{ .path = path, .bytes = bytes });
    }
}

fn lessThan(_: void, a: Refusal, b: Refusal) bool {
    const by_file = std.mem.order(u8, a.file, b.file);
    if (by_file != .eq) return by_file == .lt;
    if (a.line != b.line) return a.line < b.line;
    if (a.code != b.code) return @intFromEnum(a.code) < @intFromEnum(b.code);
    return std.mem.lessThan(u8, a.message, b.message);
}

// ---- lines -------------------------------------------------------------------------------------------------------------------

fn splitLines(alloc: Allocator, bytes: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |l| try out.append(alloc, l);
    return out.toOwnedSlice(alloc);
}

fn isBlank(l: []const u8) bool {
    return std.mem.trim(u8, l, &std.ascii.whitespace).len == 0;
}

/// The index of the first line starting with `## `, or the number of lines: the top part is what comes before it.
fn firstH2(lines: []const []const u8) usize {
    for (lines, 0..) |l, i| if (std.mem.startsWith(u8, l, "## ")) return i;
    return lines.len;
}

// ---- llms.txt ----------------------------------------------------------------------------------------------------------------

fn isH1(l: []const u8) bool {
    if (!std.mem.startsWith(u8, l, "# ")) return false;
    const text = std.mem.trim(u8, l[2..], &std.ascii.whitespace);
    return text.len != 0 and text[0] != '#';
}

fn checkH1(c: *Ctx, lines: []const []const u8) Allocator.Error!void {
    if (!isH1(lines[0])) try c.add(.@"llms-h1", llms_name, 1, "the first line is {f}, not one H1 (`# ` and a title)", .{quote(lines[0])});
    for (lines[1..], 2..) |l, n| {
        if (std.mem.startsWith(u8, l, "# "))
            try c.add(
                .@"llms-h1",
                llms_name,
                n,
                "another H1 {f} stands after the first line",
                .{quote(l)},
            );
    }
}

fn isSummary(l: []const u8) bool {
    return std.mem.startsWith(u8, l, "> ") and !isBlank(l[2..]);
}

/// The first line that is not empty (a line of white space is text: only an empty line is blank in the layout), or "".
fn firstWithText(lines: []const []const u8) []const u8 {
    for (lines) |l| if (l.len != 0) return l;
    return "";
}

fn checkSummary(c: *Ctx, lines: []const []const u8) Allocator.Error!void {
    const found = firstWithText(lines[1..]);
    if (found.len == 0) {
        try c.add(
            .@"llms-summary",
            llms_name,
            1,
            "no line with text stands after the H1, so there is no blockquote summary (`> ` and text)",
            .{},
        );
    } else if (!isSummary(found)) {
        try c.add(
            .@"llms-summary",
            llms_name,
            1,
            "the first line with text after the H1 is {f}, not a blockquote summary (`> ` and text)",
            .{quote(found)},
        );
    }
}

fn isHostByte(ch: u8) bool {
    return std.ascii.isLower(ch) or std.ascii.isDigit(ch) or ch == '.' or ch == '-';
}

/// The Base URL (`https://<host>/`) a `Base URL: ` line holds, or null when the line is not exactly that.
fn parseBase(l: []const u8) ?[]const u8 {
    const label = "Base URL: ";
    const scheme = "https://";
    if (!std.mem.startsWith(u8, l, label ++ scheme)) return null;
    const rest = l[(label ++ scheme).len..];
    if (!std.mem.endsWith(u8, rest, "/")) return null;
    const host = rest[0 .. rest.len - 1];
    for (host) |ch| if (!isHostByte(ch)) return null;
    return if (host.len > 0) l[label.len..] else null;
}

/// The Base URL: the first `Base URL:` line when it is in the top part and well formed; each other such line is refused.
fn checkBase(c: *Ctx, lines: []const []const u8, top: usize) Allocator.Error!?[]const u8 {
    var base: ?[]const u8 = null;
    var seen: usize = 0;
    for (lines, 0..) |l, i| {
        if (!std.mem.startsWith(u8, l, "Base URL:")) continue;
        if (seen > 0) {
            try c.add(.@"llms-base-url", llms_name, i + 1, "an extra Base URL line {f}; the file has exactly one", .{quote(l)});
        } else if (i >= top) {
            try c.add(
                .@"llms-base-url",
                llms_name,
                i + 1,
                "the Base URL line {f} stands in the sections, not in the top part before the first H2",
                .{quote(l)},
            );
        } else if (parseBase(l)) |b| {
            base = b;
        } else {
            try c.add(
                .@"llms-base-url",
                llms_name,
                i + 1,
                "the Base URL line {f} is not `Base URL: https://<host>/` with a host of a-z, 0-9, `.` and `-`",
                .{quote(l)},
            );
        }
        seen += 1;
    }
    if (seen == 0) try c.add(.@"llms-base-url", llms_name, 1, "the file has no line starting with `Base URL:`", .{});
    return base;
}

fn isH2(l: []const u8) bool {
    return std.mem.startsWith(u8, l, "## ") and !isBlank(l[3..]);
}

/// The URL of an item line `- [title](url)` with an optional `: note`, or null when the line is not one.
fn parseItem(l: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, l, "- [")) return null;
    var i: usize = 3;
    while (i < l.len and l[i] != ']') : (i += 1) {
        switch (l[i]) {
            '\\' => i += 1,
            '[' => return null,
            else => {},
        }
    }
    if (i >= l.len or i == 3) return null;
    if (!std.mem.startsWith(u8, l[i + 1 ..], "(")) return null;
    const end = std.mem.indexOfScalarPos(u8, l, i + 2, ')') orelse return null;
    const url = l[i + 2 .. end];
    if (!std.mem.startsWith(u8, url, "https://")) return null;
    for (url) |ch| if (ch <= ' ' or ch == 0x7f or std.mem.indexOfScalar(u8, "()<>", ch) != null) return null;
    const rest = l[end + 1 ..];
    if (rest.len == 0) return url;
    if (!std.mem.startsWith(u8, rest, ": ")) return null;
    const note = rest[2..];
    return if (note.len > 0 and !std.ascii.isWhitespace(note[note.len - 1])) url else null;
}

/// The items from the first H2 on (that line included, so a first H2 without a name is refused); every line there that is not empty,
/// an H2 or an item is refused. A line of white space, a lone `\r` among them, is not empty: the layout is exact.
fn checkItems(c: *Ctx, lines: []const []const u8, top: usize) Allocator.Error![]const Item {
    var items: std.ArrayList(Item) = .empty;
    for (lines[top..], top + 1..) |l, n| {
        if (l.len == 0 or isH2(l)) continue;
        if (parseItem(l)) |url| {
            try items.append(c.alloc, .{ .line = n, .url = url });
        } else {
            try c.add(
                .@"llms-item",
                llms_name,
                n,
                "the line {f} is not blank, an H2 or an item `- [title](https://url)` with an optional `: note`",
                .{quote(l)},
            );
        }
    }
    return items.toOwnedSlice(c.alloc);
}

/// `s` with each `%XX` (hex of either case) replaced by its byte; a `%` that does not start one stays as it is.
fn decodePath(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    const out = try alloc.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (percent(s[i..])) |b| {
            out[n] = b;
            i += 3;
        } else {
            out[n] = s[i];
            i += 1;
        }
    }
    return out[0..n];
}

fn percent(s: []const u8) ?u8 {
    if (s.len < 3 or s[0] != '%') return null;
    const hi = std.fmt.charToDigit(s[1], 16) catch return null;
    const lo = std.fmt.charToDigit(s[2], 16) catch return null;
    return hi * 16 + lo;
}

/// A path that is not empty and has no empty, `.` or `..` segment.
fn isCleanPath(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

fn findFile(files: []const File, path: []const u8) ?[]const u8 {
    for (files) |f| if (std.mem.eql(u8, f.path, path)) return f.bytes;
    return null;
}

/// The items on the site (their URL starts with the Base URL); one whose path is no regular file of dist is refused. With no valid
/// Base URL no URL is on the site.
fn checkSites(c: *Ctx, items: []const Item, base: ?[]const u8, files: []const File) Allocator.Error![]const Site {
    const b = base orelse return &.{};
    var sites: std.ArrayList(Site) = .empty;
    for (items) |it| {
        const url = std.mem.sliceTo(it.url, '#');
        if (!std.mem.startsWith(u8, url, b)) continue;
        const path = try decodePath(c.alloc, url[b.len..]);
        try sites.append(c.alloc, .{ .line = it.line, .url = url, .path = path });
        if (!isCleanPath(path) or findFile(files, path) == null) {
            try c.add(
                .@"llms-dead-url",
                llms_name,
                it.line,
                "the URL {f} is on the site but its path {f} is not a regular file of dist",
                .{ quote(url), quote(path) },
            );
        }
    }
    return sites.toOwnedSlice(c.alloc);
}

// ---- the pages of dist -------------------------------------------------------------------------------------------------------

/// A raw page: a `.md` file of dist outside `examples/` and `skills/`, which hold copies of example files and skill bundles.
fn isRawPage(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".md") and !std.mem.startsWith(u8, path, "examples/") and !std.mem.startsWith(u8, path, "skills/");
}

fn checkUnlisted(c: *Ctx, sites: []const Site, files: []const File) Allocator.Error!void {
    for (files) |f| {
        if (!isRawPage(f.path) or listed(sites, f.path)) continue;
        try c.add(.@"llms-unlisted", f.path, 0, "the raw page {f} has no item in llms.txt", .{quote(f.path)});
    }
}

fn listed(sites: []const Site, path: []const u8) bool {
    for (sites) |s| if (std.mem.eql(u8, s.path, path)) return true;
    return false;
}

// ---- llms-full.txt -----------------------------------------------------------------------------------------------------------

/// Where the line `<!-- url -->` was found in llms-full.txt: its start, and the start of what follows it.
const Marker = struct { start: usize, after: usize };

fn isMarker(l: []const u8, url: []const u8) bool {
    const open = "<!-- ";
    const close = " -->";
    if (l.len != open.len + url.len + close.len) return false;
    return std.mem.startsWith(u8, l, open) and std.mem.eql(u8, l[open.len..][0..url.len], url) and std.mem.endsWith(u8, l, close);
}

/// The first line at or after `from` that is the marker of `url`.
fn findMarker(full: []const u8, from: usize, url: []const u8) ?Marker {
    var pos = from;
    while (pos < full.len) {
        const end = std.mem.indexOfScalarPos(u8, full, pos, '\n') orelse full.len;
        if (isMarker(full[pos..end], url)) return .{ .start = pos, .after = @min(end + 1, full.len) };
        pos = end + 1;
    }
    return null;
}

/// The pages listed (items on the site that name a raw page of dist, each once, first time) in order, each found after the one
/// before it in llms-full.txt and followed by the bytes dist holds.
fn checkOrder(c: *Ctx, sites: []const Site, full: []const u8, files: []const File) Allocator.Error!void {
    var cursor: usize = 0;
    for (sites, 0..) |s, i| {
        const bytes = findFile(files, s.path) orelse continue;
        if (!isRawPage(s.path) or listed(sites[0..i], s.path)) continue;
        const found = findMarker(full, cursor, s.url) orelse {
            try c.add(
                .@"llms-full-order",
                full_name,
                0,
                "the page {f} is missing from llms-full.txt or stands out of the order of llms.txt",
                .{quote(s.url)},
            );
            continue;
        };
        cursor = found.after;
        if (std.mem.startsWith(u8, full[cursor..], bytes)) {
            cursor += bytes.len;
        } else {
            const line = std.mem.count(u8, full[0..found.start], "\n") + 1;
            try c.add(
                .@"llms-full-order",
                full_name,
                line,
                "the marker of {f} is not followed by the page {f} whole, as dist holds it",
                .{ quote(s.url), quote(s.path) },
            );
        }
    }
}

// ---- what a template leaves ----------------------------------------------------------------------------------------------------

/// An open code fence: its character and its length.
const Fence = struct { ch: u8, len: usize };

/// `l` without up to 3 leading spaces; null when it has more (an indented code line).
fn unindent(l: []const u8) ?[]const u8 {
    const k = std.mem.indexOfNone(u8, l, " ") orelse l.len;
    return if (k <= 3) l[k..] else null;
}

fn run(body: []const u8, ch: u8) usize {
    var n: usize = 0;
    while (n < body.len and body[n] == ch) n += 1;
    return n;
}

fn fenceOpens(l: []const u8) ?Fence {
    const body = unindent(l) orelse return null;
    if (body.len == 0 or (body[0] != '`' and body[0] != '~')) return null;
    const n = run(body, body[0]);
    return if (n >= 3) .{ .ch = body[0], .len = n } else null;
}

fn fenceCloses(l: []const u8, f: Fence) bool {
    const body = unindent(l) orelse return false;
    const n = run(body, f.ch);
    return n >= f.len and isBlank(body[n..]);
}

fn isDirective(l: []const u8) bool {
    const body = unindent(l) orelse return false;
    for ([_][]const u8{ "{{", "{%", ":::", "<!-- include" }) |p| if (std.mem.startsWith(u8, body, p)) return true;
    return false;
}

/// A page marker line of llms-full.txt: `<!-- https://... -->`, the shape of a page's URL in a comment. Any other comment, a
/// `<!-- file: ` marker among them, is page text.
fn isPageMarker(l: []const u8) bool {
    return std.mem.startsWith(u8, l, "<!-- https://") and std.mem.endsWith(u8, l, " -->");
}

/// `.source.md`, front matter, and a directive outside a code fence, in the file `name` holding `bytes`. `markers`: the file is
/// llms-full.txt, whose page markers may be followed by a page's front matter.
fn checkTemplate(c: *Ctx, name: []const u8, bytes: []const u8, markers: bool) Allocator.Error!void {
    var fence: ?Fence = null;
    var after_marker = false;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |l| {
        n += 1;
        const front = std.mem.eql(u8, l, "---");
        if (std.mem.indexOf(u8, l, ".source.md") != null)
            try c.add(
                .@"llms-template",
                name,
                n,
                "the line {f} holds `.source.md`, the name of a template source",
                .{quote(l)},
            );
        if (front and n == 1) try c.add(.@"llms-template", name, n, "the file starts with front matter `---`", .{});
        if (front and after_marker) try c.add(.@"llms-template", name, n, "a page marker is followed by front matter `---`", .{});
        after_marker = markers and isPageMarker(l);
        if (fence) |f| {
            if (fenceCloses(l, f)) fence = null;
            continue;
        }
        fence = fenceOpens(l);
        if (fence == null and isDirective(l))
            try c.add(
                .@"llms-template",
                name,
                n,
                "the line {f} holds a template directive outside a code fence",
                .{quote(l)},
            );
    }
}
