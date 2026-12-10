// SPDX-License-Identifier: Apache-2.0
//! The report of `docblocks run`: one page, the counts, one row for each block of it in page order, and the refusals. Pure: no I/O.
//!
//!     {"page":"README.md","counts":{"blocks":2,"failed":1,"ran":1,...,"refusals":0},
//!      "rows":[{"line":27,"lang":"sh","class":"ran","exit":0},{"line":40,"lang":"sh","class":"ran","exit":1,"diff":"..."}],
//!      "refusals":[]}
//!
//! One line, then a newline. `counts` holds `blocks`, `failed`, each class in the order of `Class`, and `refusals`, every key always.
//! A row holds `line`, `lang` and `class`, then only what it has, in this order: `exit` (class `ran`), `signal` (class `signal`),
//! `no_run` (true, for a block checked and not run), `file` (its `file=` path), `reason` (why it did not run: an `ignore` reason, a
//! `[code] skip` reason, or what refused it) and `diff` (what failed). A row fails exactly when it has a `diff`. The refusals are report.zig's, sorted as there.
//! Nothing in it depends on the machine or the run: no time, no absolute path (the page and every refusal's file are relative, or the
//! report is not written), and every string is UTF-8.

const std = @import("std");
const report = @import("report.zig");
const Allocator = std.mem.Allocator;
const Sink = report.Sink;

/// What happened to a block: the classes of the runner contract (sandbox.zig), then five for a block that no runner runs.
pub const Class = enum {
    ran,
    hang,
    @"output-too-big",
    signal,
    oom,
    refused,
    /// `ignore (reason)`: not run, for its reason.
    ignored,
    /// `file=PATH` of a language that cannot be checked: written to its path, nothing more.
    written,
    /// A language that is only shown (`text`).
    shown,
    /// A language docblocks checks itself, with no process (`toml`, `json`; syntax.zig): its text was parsed, and nothing ran.
    checked,
    /// A language of `[code] skip` in docs.toml: not run, for the reason given there.
    skipped,
};

pub const Row = struct {
    /// The line of the block's opening fence.
    line: u32,
    lang: []const u8,
    class: Class,
    exit: ?u8 = null,
    signal: ?u32 = null,
    no_run: bool = false,
    file: ?[]const u8 = null,
    reason: ?[]const u8 = null,
    /// What failed; null for a row that passed.
    diff: ?[]const u8 = null,
};

pub const Report = struct {
    /// The page, relative to the repository.
    page: []const u8,
    rows: []const Row,
    refusals: []report.Refusal,
};

/// 1 when a row failed or a refusal is there, else 0.
pub fn exitCode(r: Report) u8 {
    for (r.rows) |row| {
        if (row.diff != null) return 1;
    }
    return report.exitCode(r.refusals);
}

fn key(s: *Sink, first: bool, name: []const u8) void {
    if (!first) s.put(",");
    s.put("\"");
    s.put(name);
    s.put("\":");
}

fn writeRow(s: *Sink, r: Row) void {
    s.put("{\"line\":");
    report.number(s, r.line);
    s.put(",\"lang\":");
    report.string(s, r.lang);
    s.put(",\"class\":");
    report.string(s, @tagName(r.class));
    if (r.exit) |e| {
        key(s, false, "exit");
        report.number(s, e);
    }
    if (r.signal) |n| {
        key(s, false, "signal");
        report.number(s, n);
    }
    if (r.no_run) s.put(",\"no_run\":true");
    const texts = [_]struct { []const u8, ?[]const u8 }{ .{ "file", r.file }, .{ "reason", r.reason }, .{ "diff", r.diff } };
    for (texts) |kv| {
        if (kv[1]) |v| {
            key(s, false, kv[0]);
            report.string(s, v);
        }
    }
    s.put("}");
}

fn json(s: *Sink, r: Report) void {
    s.put("{\"page\":");
    report.string(s, r.page);
    s.put(",\"counts\":{");
    var failed: u32 = 0;
    var by: [@typeInfo(Class).@"enum".fields.len]u32 = @splat(0);
    for (r.rows) |x| {
        failed += @intFromBool(x.diff != null);
        by[@intFromEnum(x.class)] += 1;
    }
    key(s, true, "blocks");
    report.number(s, @intCast(r.rows.len));
    key(s, false, "failed");
    report.number(s, failed);
    inline for (@typeInfo(Class).@"enum".fields, 0..) |f, k| {
        key(s, false, f.name);
        report.number(s, by[k]);
    }
    key(s, false, "refusals");
    report.number(s, @intCast(r.refusals.len));
    s.put("},\"rows\":[");
    for (r.rows, 0..) |x, i| {
        if (i != 0) s.put(",");
        writeRow(s, x);
    }
    s.put("],\"refusals\":[");
    for (r.refusals, 0..) |x, i| {
        if (i != 0) s.put(",");
        report.refusal(s, x);
    }
    s.put("]}\n");
}

fn utf8(s: []const u8) report.RenderError!void {
    if (!std.unicode.utf8ValidateSlice(s)) return error.InvalidUtf8;
}

/// The report of `r`, whose refusals it sorts in place first (report.before). A page or refusal file named by an absolute path is
/// `error.AbsolutePath`, a string that is not UTF-8 `error.InvalidUtf8`.
pub fn render(alloc: Allocator, r: Report) report.RenderError![]u8 {
    if (std.fs.path.isAbsolute(r.page)) return error.AbsolutePath;
    try utf8(r.page);
    for (r.rows) |x| {
        try utf8(x.lang);
        for ([_]?[]const u8{ x.file, x.reason, x.diff }) |v| try utf8(v orelse "");
    }
    try report.check(r.refusals);
    std.mem.sort(report.Refusal, r.refusals, {}, report.before);
    var count = Sink{ .buf = null };
    json(&count, r);
    const buf = try alloc.alloc(u8, count.n);
    var fill = Sink{ .buf = buf };
    json(&fill, r);
    return buf;
}

/// What `docblocks run` prints: `<page>:<line>: <diff>` for each row that failed, in page order, then the lines of the refusals
/// (report.lines; `render` sorted them).
pub fn lines(alloc: Allocator, r: Report) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (r.rows) |x| {
        const d = x.diff orelse continue;
        try out.print(alloc, "{s}:{d}: {s}{s}", .{ r.page, x.line, d, if (std.mem.endsWith(u8, d, "\n")) "" else "\n" });
    }
    return std.mem.concat(alloc, u8, &.{ out.items, try report.lines(alloc, r.refusals) });
}
