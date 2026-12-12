//! Whether what the engine did is what a case of cases.tsv expects (`judge`), and Buck2's golden comparison (`goldenMatches`).
//!
//! A golden is compared as the `golden()` of Buck2's Rust tests compares one (tests/e2e_util/rust/src/golden.rs at the pinned commit):
//! the output is given the header Buck2 writes at the top of every golden file, its lines are each ended with `\n`, and the two texts
//! are equal once each drops the lines that are a CI label (`"ci:...",`). Lines are split as Python's `str.splitlines` splits them. One
//! difference: before a CI label, only spaces and tabs are skipped, where Buck2's pattern (`^\s*`) also skips the other Unicode spaces.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tables = @import("tables.zig");

/// What one run of the engine gave.
pub const Outcome = struct { exit: u8, stdout: []const u8, stderr: []const u8 };

/// The header Buck2 writes at the top of every golden file. `@` is apart so that this file is not marked generated.
pub const golden_header = "# This file is " ++ "@" ++ "generated, regenerate by re-running test with `-- --env BUCK2_UPDATE_GOLDEN=1` appended to the test command\n\n";

/// Null when `got` is what `c` expects; else why not. `golden` is the golden file's bytes for a `golden` case, and is not read otherwise.
pub fn judge(a: Allocator, c: tables.Case, got: Outcome, golden: []const u8) Allocator.Error!?[]const u8 {
    const exit_ok = switch (c.exit) {
        .code => |want| got.exit == want,
        .nonzero => got.exit != 0,
    };
    if (!exit_ok) {
        const want = switch (c.exit) {
            .code => |code| try std.fmt.allocPrint(a, "{d}", .{code}),
            .nonzero => "nonzero",
        };
        const line = firstLine(got.stderr);
        if (line.len == 0) return try std.fmt.allocPrint(a, "exit {d}, want {s}", .{ got.exit, want });
        return try std.fmt.allocPrint(a, "exit {d}, want {s} (stderr: {s})", .{ got.exit, want, line });
    }
    const name = @tagName(c.stream);
    const s = switch (c.stream) {
        .stdout => got.stdout,
        .stderr => got.stderr,
    };
    return switch (c.match) {
        .contains => if (std.mem.indexOf(u8, s, c.text) == null) try std.fmt.allocPrint(a, "{s} does not contain `{s}`", .{ name, c.text }) else null,
        .lacks => if (std.mem.indexOf(u8, s, c.text) != null) try std.fmt.allocPrint(a, "{s} contains `{s}`", .{ name, c.text }) else null,
        .exact => if (!std.mem.eql(u8, s, c.text)) try std.fmt.allocPrint(a, "{s} differs from the expected text at byte {d}", .{ name, diffAt(s, c.text) }) else null,
        .golden => if (!try goldenMatches(a, s, golden)) try std.fmt.allocPrint(a, "{s} differs from the golden {s}", .{ name, c.text }) else null,
    };
}

/// The offset of the first byte where `x` and `y` differ: the length of the shorter when one starts the other.
fn diffAt(x: []const u8, y: []const u8) usize {
    var i: usize = 0;
    while (i < x.len and i < y.len and x[i] == y[i]) i += 1;
    return i;
}

/// The first line of `s`, without its `\n`.
fn firstLine(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, '\n') orelse s.len];
}

/// Whether `output` matches the golden file whose bytes are `golden`.
pub fn goldenMatches(a: Allocator, output: []const u8, golden: []const u8) Allocator.Error!bool {
    const lines = try splitLines(a, try std.mem.concat(a, u8, &.{ golden_header, output }));
    // Each line and its `\n`, joined once.
    const ended = try a.alloc([]const u8, 2 * lines.len);
    for (lines, 0..) |line, k| {
        ended[2 * k] = line;
        ended[2 * k + 1] = "\n";
    }
    return std.mem.eql(u8, try withoutCiLabels(a, golden), try withoutCiLabels(a, try std.mem.concat(a, u8, ended)));
}

/// The lines of `s`, split as Python's `str.splitlines` splits them: at `\n`, `\r`, `\r\n`, `\x0b`, `\x0c`, `\x1c`, `\x1d`, `\x1e`, U+0085,
/// U+2028 and U+2029; a break at the end gives no empty last line.
pub fn splitLines(a: Allocator, s: []const u8) Allocator.Error![]const []const u8 {
    // A line holds at least one byte, or ends at a break of at least one byte: `s` has at most `s.len` lines.
    var lines: std.ArrayList([]const u8) = .empty;
    try lines.ensureTotalCapacityPrecise(a, s.len);
    var start: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const n = breakLen(s, i);
        if (n == 0) {
            i += 1;
            continue;
        }
        lines.appendAssumeCapacity(s[start..i]);
        i += n;
        start = i;
    }
    if (start < s.len) lines.appendAssumeCapacity(s[start..]);
    return lines.items;
}

/// The length in bytes of the line break at `s[i]`, or 0 when none starts there. U+0085 is C2 85 in UTF-8, U+2028 and U+2029 are E2 80 A8
/// and E2 80 A9; C2 and E2 are lead bytes, never inside another character.
fn breakLen(s: []const u8, i: usize) usize {
    const rest = s[i..];
    return switch (rest[0]) {
        '\n', 0x0b, 0x0c, 0x1c, 0x1d, 0x1e => 1,
        '\r' => if (std.mem.startsWith(u8, rest, "\r\n")) 2 else 1,
        0xc2 => if (std.mem.startsWith(u8, rest, "\xc2\x85")) 2 else 0,
        0xe2 => if (std.mem.startsWith(u8, rest, "\xe2\x80\xa8") or std.mem.startsWith(u8, rest, "\xe2\x80\xa9")) 3 else 0,
        else => 0,
    };
}

/// The lines of `s` that are not a CI label, joined by `\n` (no `\n` after the last).
fn withoutCiLabels(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var kept: std.ArrayList([]const u8) = .empty;
    for (try splitLines(a, s)) |line| {
        if (!isCiLabel(line)) try kept.append(a, line);
    }
    return std.mem.join(a, "\n", kept.items);
}

/// Whether `line` is a CI label of a target listing: spaces or tabs, `"ci:`, no `"`, `"`, and an optional `,`.
pub fn isCiLabel(line: []const u8) bool {
    const rest = std.mem.trimStart(u8, line, " \t");
    if (!std.mem.startsWith(u8, rest, "\"ci:")) return false;
    const close = std.mem.indexOfScalarPos(u8, rest, 4, '"') orelse return false;
    const tail = rest[close + 1 ..];
    return tail.len == 0 or std.mem.eql(u8, tail, ",");
}
