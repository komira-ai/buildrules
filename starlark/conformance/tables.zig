//! The tables of the data directory (data/PINS.tsv, data/exclusions.tsv, data/tolerated.tsv), the ratchet's list (expected_pass.txt) and
//! the table of the second suite (starlark/tests/ours/PORTED.tsv, ours.zig).
//!
//! A table is lines of tab-separated fields, every field non-empty; an empty line and a line starting with `#` are skipped. A line with another
//! number of fields than its table has is an error naming the line.

const std = @import("std");
const text = @import("text.zig");

/// A row of PINS.tsv: one upstream file.
pub const Pin = struct {
    line: usize,
    /// Its path under the data directory, or `-` for a file pinned but not copied (go.rs, the source of the two lists).
    file: []const u8,
    /// `owner/repository:path`.
    upstream: []const u8,
    commit: []const u8,
    /// Lowercase hex.
    sha256: []const u8,
    size: u64,
};

/// A row of exclusions.tsv or tolerated.tsv.
pub const Rule = struct {
    line: usize,
    /// The script's name (`dict.star`).
    script: []const u8,
    substring: []const u8,
    reason: []const u8,
};

/// A name of expected_pass.txt.
pub const Name = struct {
    line: usize,
    name: []const u8,
};

/// The files of the data directory that are ours, not upstream's, so not rows of PINS.tsv.
pub const own_tables = [_][]const u8{ "PINS.tsv", "exclusions.tsv", "tolerated.tsv" };

/// A row of PORTED.tsv: one #[test] function of starlark-rust, and the script that follows it or why none does.
pub const Port = struct {
    line: usize,
    /// Its file, a path in starlark-rust's repository.
    file: []const u8,
    function: []const u8,
    /// The script's file name, or null when the test is not ported (`-`).
    script: ?[]const u8,
    /// Why it is not ported; null for a ported test (`-`).
    reason: ?[]const u8,
};

const Row = struct { line: usize, fields: []const []const u8 };

/// The rows of the table `name` whose bytes are `bytes`, each of `n` fields.
fn rows(a: std.mem.Allocator, name: []const u8, bytes: []const u8, n: usize, d: *text.Diag) text.Error![]Row {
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

/// The rows of PINS.tsv: file, upstream, commit (40 hex digits), sha256 (64), size (bytes). A file is pinned once.
pub fn pins(a: std.mem.Allocator, bytes: []const u8, d: *text.Diag) text.Error![]Pin {
    const rs = try rows(a, "PINS.tsv", bytes, 5, d);
    const out = try a.alloc(Pin, rs.len);
    for (rs, out, 0..) |r, *p, i| {
        const f = r.fields;
        if (!isHex(f[2], 40)) return d.fail("PINS.tsv:{d}: the commit {s} is not 40 lowercase hex digits", .{ r.line, f[2] });
        if (!isHex(f[3], 64)) return d.fail("PINS.tsv:{d}: the sha256 {s} is not 64 lowercase hex digits", .{ r.line, f[3] });
        const size = std.fmt.parseUnsigned(u64, f[4], 10) catch return d.fail("PINS.tsv:{d}: the size {s} is not a number of bytes", .{ r.line, f[4] });
        p.* = .{ .line = r.line, .file = f[0], .upstream = f[1], .commit = f[2], .sha256 = f[3], .size = size };
        for (out[0..i]) |q| {
            if (!std.mem.eql(u8, p.file, "-") and std.mem.eql(u8, p.file, q.file)) return d.fail("PINS.tsv:{d}: {s} is pinned on line {d} already", .{ r.line, p.file, q.line });
        }
    }
    return out;
}

/// Whether `bytes` are the file `p` pins: its size and sha256.
pub fn check(p: Pin, bytes: []const u8, d: *text.Diag) error{Data}!void {
    if (bytes.len != p.size) return d.fail("{s} is {d} bytes, and PINS.tsv:{d} pins {d}: it is not the upstream file", .{ p.file, bytes.len, p.line, p.size });
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &hex, p.sha256)) return d.fail("{s} has sha256 {s}, and PINS.tsv:{d} pins {s}: it is not the upstream file", .{ p.file, &hex, p.line, p.sha256 });
}

/// The first of `files` (paths under the data directory) that is neither pinned nor one of `own_tables`, or null.
pub fn unpinned(ps: []const Pin, files: []const []const u8) ?[]const u8 {
    next: for (files) |f| {
        for (own_tables) |t| {
            if (std.mem.eql(u8, f, t)) continue :next;
        }
        for (ps) |p| {
            if (std.mem.eql(u8, f, p.file)) continue :next;
        }
        return f;
    }
    return null;
}

/// The rows of exclusions.tsv or tolerated.tsv (`name`): script, substring, reason.
pub fn rules(a: std.mem.Allocator, name: []const u8, bytes: []const u8, d: *text.Diag) text.Error![]Rule {
    const rs = try rows(a, name, bytes, 3, d);
    const out = try a.alloc(Rule, rs.len);
    for (rs, out) |r, *rule| rule.* = .{ .line = r.line, .script = r.fields[0], .substring = r.fields[1], .reason = r.fields[2] };
    return out;
}

/// The names of expected_pass.txt: one per line, as it is; an empty line and a `#` line are skipped. A name is listed once.
pub fn names(a: std.mem.Allocator, bytes: []const u8, d: *text.Diag) text.Error![]Name {
    const rs = try rows(a, "expected_pass.txt", bytes, 1, d);
    const out = try a.alloc(Name, rs.len);
    for (rs, out, 0..) |r, *n, i| {
        n.* = .{ .line = r.line, .name = r.fields[0] };
        for (out[0..i]) |m| {
            if (std.mem.eql(u8, n.name, m.name)) return d.fail("expected_pass.txt:{d}: {s} is listed on line {d} already", .{ r.line, n.name, m.line });
        }
    }
    return out;
}

/// The rows of PORTED.tsv: upstream file, function, script (`-`: not ported), reason (`-` for a ported test). A test is listed once, a
/// script names one test, and a script is a file name ending in `.star`.
pub fn ports(a: std.mem.Allocator, bytes: []const u8, d: *text.Diag) text.Error![]Port {
    const rs = try rows(a, "PORTED.tsv", bytes, 4, d);
    const out = try a.alloc(Port, rs.len);
    for (rs, out, 0..) |r, *p, i| {
        const f = r.fields;
        const dash = [2]bool{ std.mem.eql(u8, f[2], "-"), std.mem.eql(u8, f[3], "-") };
        if (dash[0] == dash[1]) return d.fail("PORTED.tsv:{d}: a ported test has the reason -, a test not ported has the script - and a reason", .{r.line});
        p.* = .{ .line = r.line, .file = f[0], .function = f[1], .script = if (dash[0]) null else f[2], .reason = if (dash[1]) null else f[3] };
        if (p.script) |s| {
            if (!std.mem.endsWith(u8, s, ".star") or std.mem.indexOfScalar(u8, s, '/') != null)
                return d.fail("PORTED.tsv:{d}: the script {s} is not a file name ending in .star", .{ r.line, s });
        }
        for (out[0..i]) |q| {
            if (std.mem.eql(u8, p.file, q.file) and std.mem.eql(u8, p.function, q.function))
                return d.fail("PORTED.tsv:{d}: {s}, {s} is listed on line {d} already", .{ r.line, p.file, p.function, q.line });
            if (p.script != null and q.script != null and std.mem.eql(u8, p.script.?, q.script.?))
                return d.fail("PORTED.tsv:{d}: the script {s} follows the test of line {d} already", .{ r.line, p.script.?, q.line });
        }
    }
    return out;
}
