//! The tables of the harness (README.md): buck2/PINS.tsv, the pins of the files of Buck2 copied here, and a group's cases.tsv and
//! exclusions.tsv, written by hand from Buck2's tests.
//!
//! A table is lines of tab-separated fields, every field non-empty; an empty line and a line starting with `#` are skipped. A line with
//! another number of fields than its table has, a field the table does not accept, or an id given twice is an error naming the table and
//! the line.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Error = error{ OutOfMemory, Refused };

/// Why a call answered `error.Refused`: the message, allocated from `a`.
pub const Diag = struct {
    a: Allocator,
    message: []const u8 = "",

    pub fn fail(d: *Diag, comptime fmt: []const u8, args: anytype) Error {
        return d.refuse(std.fmt.allocPrint(d.a, fmt, args));
    }

    /// The one place a refusal's message is kept, or its allocation's failure answered, whatever the message's format.
    fn refuse(d: *Diag, message: Allocator.Error![]u8) Error {
        d.message = try message;
        return error.Refused;
    }
};

/// A row of PINS.tsv: one file of Buck2.
pub const Pin = struct {
    line: usize,
    /// Its path under buck2/, or `-` for a file pinned but not copied.
    file: []const u8,
    /// `owner/repository:path`.
    upstream: []const u8,
    commit: []const u8,
    /// Lowercase hex.
    sha256: []const u8,
    size: u64,
};

/// The stream a case reads.
pub const Stream = enum { stdout, stderr };

/// How a case reads its stream: holds the text, lacks it, is exactly it, or matches a golden file of the data directory as Buck2's
/// `golden()` compares one (verdict.zig).
pub const Match = enum { contains, lacks, exact, golden };

/// The exit status a case expects: one code, or any but 0 (Buck2's `expect_failure()`).
pub const Exit = union(enum) { code: u8, nonzero };

/// A row of cases.tsv: one command run over one data directory, and one thing its result must show.
pub const Case = struct {
    line: usize,
    id: []const u8,
    /// The data directory, a path under the group's directory of buck2/.
    dir: []const u8,
    /// Buck2's command line without `buck2`, its words separated by one space in the table.
    argv: []const []const u8,
    exit: Exit,
    stream: Stream,
    match: Match,
    /// The text, its escapes read (`\n`, `\t`, `\\`); for `golden`, the path of the golden file under the data directory.
    text: []const u8,
    /// The Rust test the row was written from: `test_x.rs:LINE`.
    source: []const u8,
};

/// A row of exclusions.tsv: a test of Buck2 the harness does not run, and why.
pub const Exclusion = struct {
    line: usize,
    id: []const u8,
    source: []const u8,
    reason: []const u8,
};

const Row = struct { line: usize, fields: []const []const u8 };

/// The rows of the table `name`, each of `n` fields.
fn rows(a: Allocator, name: []const u8, bytes: []const u8, n: usize, d: *Diag) Error![]Row {
    var out: std.ArrayList(Row) = .empty;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    var number: usize = 0;
    while (it.next()) |line| {
        number += 1;
        if (line.len == 0 or line[0] == '#') continue;
        var fields: std.ArrayList([]const u8) = .empty;
        var f = std.mem.splitScalar(u8, line, '\t');
        while (f.next()) |field| {
            if (field.len == 0) return d.fail("{s}:{d}: an empty field", .{ name, number });
            try fields.append(a, field);
        }
        if (fields.items.len != n) return d.fail("{s}:{d}: {d} fields, want {d}, separated by tabs", .{ name, number, fields.items.len, n });
        try out.append(a, .{ .line = number, .fields = try fields.toOwnedSlice(a) });
    }
    return out.toOwnedSlice(a);
}

fn isHex(s: []const u8, n: usize) bool {
    if (s.len != n) return false;
    for (s) |c| {
        if (!std.ascii.isDigit(c) and (c < 'a' or c > 'f')) return false;
    }
    return true;
}

/// Whether `p` is a relative path below a directory: not empty, no leading `/`, and no empty, `.` or `..` part.
pub fn isPath(p: []const u8) bool {
    if (p.len == 0 or p[0] == '/') return false;
    var parts = std.mem.splitScalar(u8, p, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

/// The rows of PINS.tsv.
pub fn pins(a: Allocator, bytes: []const u8, d: *Diag) Error![]Pin {
    var out: std.ArrayList(Pin) = .empty;
    for (try rows(a, "PINS.tsv", bytes, 5, d)) |r| {
        const f = r.fields;
        if (!std.mem.eql(u8, f[0], "-") and !isPath(f[0])) return d.fail("PINS.tsv:{d}: `{s}` is not a path under buck2/", .{ r.line, f[0] });
        if (std.mem.indexOfScalar(u8, f[1], ':') == null) return d.fail("PINS.tsv:{d}: the upstream `{s}` is not owner/repository:path", .{ r.line, f[1] });
        if (!isHex(f[2], 40)) return d.fail("PINS.tsv:{d}: the commit {s} is not 40 lowercase hex digits", .{ r.line, f[2] });
        if (!isHex(f[3], 64)) return d.fail("PINS.tsv:{d}: the sha256 {s} is not 64 lowercase hex digits", .{ r.line, f[3] });
        const size = std.fmt.parseUnsigned(u64, f[4], 10) catch return d.fail("PINS.tsv:{d}: the size {s} is not a number of bytes", .{ r.line, f[4] });
        if (!std.mem.eql(u8, f[0], "-")) {
            for (out.items) |p| {
                if (std.mem.eql(u8, p.file, f[0])) return d.fail("PINS.tsv:{d}: {s} is pinned on line {d} already", .{ r.line, f[0], p.line });
            }
        }
        try out.append(a, .{ .line = r.line, .file = f[0], .upstream = f[1], .commit = f[2], .sha256 = f[3], .size = size });
    }
    return out.toOwnedSlice(a);
}

/// Refuses `bytes`, the file `p.file`, unless it has the size and the sha256 of its row.
pub fn check(p: Pin, bytes: []const u8, d: *Diag) Error!void {
    if (bytes.len != p.size) return d.fail("{s} is {d} bytes, and PINS.tsv:{d} pins {d}: it is not the upstream file", .{ p.file, bytes.len, p.line, p.size });
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &hex, p.sha256)) return d.fail("{s} has sha256 {s}, and PINS.tsv:{d} pins {s}: it is not the upstream file", .{ p.file, &hex, p.line, p.sha256 });
}

/// Refuses a source that is not `test_x.rs:LINE`.
fn source(name: []const u8, line: usize, s: []const u8, d: *Diag) Error!void {
    const colon = std.mem.lastIndexOfScalar(u8, s, ':') orelse return d.fail("{s}:{d}: the source `{s}` is not FILE.rs:LINE", .{ name, line, s });
    const valid = std.mem.endsWith(u8, s[0..colon], ".rs") and (std.fmt.parseUnsigned(u32, s[colon + 1 ..], 10) catch 0) > 0;
    if (!valid) return d.fail("{s}:{d}: the source `{s}` is not FILE.rs:LINE", .{ name, line, s });
}

/// `s` with its escapes read: `\n`, `\t` and `\\`.
fn unescape(a: Allocator, line: usize, s: []const u8, d: *Diag) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] != '\\') {
            try out.append(a, s[i]);
            continue;
        }
        i += 1;
        const c: u8 = if (i < s.len) switch (s[i]) {
            'n' => '\n',
            't' => '\t',
            '\\' => '\\',
            else => 0,
        } else 0;
        if (c == 0) return d.fail("cases.tsv:{d}: `{s}` holds a backslash that is not \\n, \\t or \\\\", .{ line, s });
        try out.append(a, c);
    }
    return out.toOwnedSlice(a);
}

/// The rows of cases.tsv: id, data directory, command, exit, stream, match, text and source.
pub fn cases(a: Allocator, bytes: []const u8, d: *Diag) Error![]Case {
    var out: std.ArrayList(Case) = .empty;
    for (try rows(a, "cases.tsv", bytes, 8, d)) |r| {
        const f = r.fields;
        for (out.items) |c| {
            if (std.mem.eql(u8, c.id, f[0])) return d.fail("cases.tsv:{d}: the id {s} is on line {d} already", .{ r.line, f[0], c.line });
        }
        if (!isPath(f[1])) return d.fail("cases.tsv:{d}: `{s}` is not a path under the group's directory", .{ r.line, f[1] });
        var argv: std.ArrayList([]const u8) = .empty;
        var words = std.mem.splitScalar(u8, f[2], ' ');
        while (words.next()) |w| {
            if (w.len == 0) return d.fail("cases.tsv:{d}: the command `{s}` has an empty word; its words are separated by one space", .{ r.line, f[2] });
            try argv.append(a, w);
        }
        const exit: Exit = if (std.mem.eql(u8, f[3], "nonzero")) .nonzero else .{
            .code = std.fmt.parseUnsigned(u8, f[3], 10) catch return d.fail("cases.tsv:{d}: the exit `{s}` is not 0 to 255 or `nonzero`", .{ r.line, f[3] }),
        };
        const stream = std.meta.stringToEnum(Stream, f[4]) orelse return d.fail("cases.tsv:{d}: the stream `{s}` is not stdout or stderr", .{ r.line, f[4] });
        const match = std.meta.stringToEnum(Match, f[5]) orelse return d.fail("cases.tsv:{d}: the match `{s}` is not contains, lacks, exact or golden", .{ r.line, f[5] });
        const text = if (match == .golden) f[6] else try unescape(a, r.line, f[6], d);
        // Buck2's golden() refuses a path without `golden` in it; so does the table.
        if (match == .golden and !(isPath(text) and std.mem.indexOf(u8, text, "golden") != null)) {
            return d.fail("cases.tsv:{d}: the golden `{s}` is not a path under the data directory holding `golden`", .{ r.line, text });
        }
        try source("cases.tsv", r.line, f[7], d);
        try out.append(a, .{
            .line = r.line,
            .id = f[0],
            .dir = f[1],
            .argv = try argv.toOwnedSlice(a),
            .exit = exit,
            .stream = stream,
            .match = match,
            .text = text,
            .source = f[7],
        });
    }
    return out.toOwnedSlice(a);
}

/// The rows of exclusions.tsv: id, source and reason.
pub fn exclusions(a: Allocator, bytes: []const u8, d: *Diag) Error![]Exclusion {
    var out: std.ArrayList(Exclusion) = .empty;
    for (try rows(a, "exclusions.tsv", bytes, 3, d)) |r| {
        const f = r.fields;
        for (out.items) |x| {
            if (std.mem.eql(u8, x.id, f[0])) return d.fail("exclusions.tsv:{d}: the id {s} is on line {d} already", .{ r.line, f[0], x.line });
        }
        try source("exclusions.tsv", r.line, f[1], d);
        try out.append(a, .{ .line = r.line, .id = f[0], .source = f[1], .reason = f[2] });
    }
    return out.toOwnedSlice(a);
}
