//! Whether what the engine did is what a case of cases.tsv expects (`judge`), and Buck2's golden comparison (`goldenMatches`).
//!
//! `json` compares the stream and the text as JSON values, as a test that parses the output with serde_json and compares it with `json!`
//! does; `labels` reads the targets of the stream as Buck2's `target_list()` does (`targetList`); `hashed` compares the stream, each
//! configuration hash replaced by `<HASH>` as Buck2's `replace_hash()` replaces one (`replaceHash`), with the text; `exit` reads no stream.
//!
//! A golden is compared as the `golden()` of Buck2's Rust tests compares one (tests/e2e_util/rust/src/golden.rs at the pinned commit):
//! the output is given the header Buck2 writes at the top of every golden file, its lines are each ended with `\n`, and the two texts
//! are equal once each drops the lines that are a CI label (`"ci:...",`). Lines are split as Python's `str.splitlines` splits them. One
//! difference: before a CI label, only spaces and tabs are skipped, where Buck2's pattern (`^\s*`) also skips the other Unicode spaces.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tables = @import("tables.zig");
const build = @import("build.zig");

/// What one run of the engine gave: for a `build`, the default outputs of the targets it made too (`output:LABEL` and `mode:LABEL`
/// read them).
pub const Outcome = struct { exit: u8, stdout: []const u8, stderr: []const u8, built: ?*const build.Built = null };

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
        const line = try oneLine(a, got.stderr);
        if (line.len == 0) return try std.fmt.allocPrint(a, "exit {d}, want {s}", .{ got.exit, want });
        return try std.fmt.allocPrint(a, "exit {d}, want {s} (stderr: {s})", .{ got.exit, want, line });
    }
    // `exit` reads no stream (its stream is null): its arm below answers null whatever the stream holds.
    const stream = c.stream orelse .stdout;
    const name = switch (stream) {
        .stdout, .stderr => @tagName(stream),
        .output => |l| try std.fmt.allocPrint(a, "the default output of {s}", .{l}),
        .mode => |l| try std.fmt.allocPrint(a, "the mode of the default output of {s}", .{l}),
    };
    const s = switch (stream) {
        .stdout => got.stdout,
        .stderr => got.stderr,
        .output, .mode => |l| switch (try defaultOutput(a, got.built, l)) {
            .file => |f| if (stream == .mode) try std.fmt.allocPrint(a, "{o:0>3}", .{f.mode}) else f.bytes,
            .why => |why| return why,
        },
    };
    return switch (c.match) {
        .contains => if (std.mem.indexOf(u8, s, c.text) == null) try std.fmt.allocPrint(a, "{s} does not contain `{s}`", .{ name, c.text }) else null,
        .lacks => if (std.mem.indexOf(u8, s, c.text) != null) try std.fmt.allocPrint(a, "{s} contains `{s}`", .{ name, c.text }) else null,
        .exact => if (!std.mem.eql(u8, s, c.text)) try std.fmt.allocPrint(a, "{s} differs from the expected text at byte {d}", .{ name, diffAt(s, c.text) }) else null,
        .hashed => blk: {
            const r = try replaceHash(a, s);
            break :blk if (!std.mem.eql(u8, r, c.text)) try std.fmt.allocPrint(a, "{s}, each hash <HASH>, differs from the expected text at byte {d}", .{ name, diffAt(r, c.text) }) else null;
        },
        .golden => if (!try goldenMatches(a, s, golden)) try std.fmt.allocPrint(a, "{s} differs from the golden {s}", .{ name, c.text }) else null,
        .json => try jsonVerdict(a, name, s, c.text),
        .labels => try labelsVerdict(a, name, s, c.text),
        .exit => null,
    };
}

/// The one default output of `label` that a build made, a file: its bytes and mode; or why there is none (Buck2's `output_for_target`
/// fails a test the same way: no such target, not one output, an output that is no file).
fn defaultOutput(a: Allocator, built: ?*const build.Built, label: []const u8) Allocator.Error!union(enum) { file: struct { bytes: []const u8, mode: u12 }, why: []const u8 } {
    const b = built orelse return .{ .why = "the command is no build: it made no outputs" };
    const m = try b.find(a, label) orelse return .{ .why = try std.fmt.allocPrint(a, "the build made no target {s}", .{label}) };
    if (m.outputs.len != 1) return .{ .why = try std.fmt.allocPrint(a, "{s} has {d} default outputs, not one", .{ label, m.outputs.len }) };
    return switch (m.outputs[0].what) {
        .file => |f| .{ .file = .{ .bytes = f.bytes, .mode = f.mode } },
        .directory => .{ .why = try std.fmt.allocPrint(a, "the default output of {s} is a directory, not a file", .{label}) },
        .symlink => .{ .why = try std.fmt.allocPrint(a, "the default output of {s} is a symbolic link, not a file", .{label}) },
        .inside => .{ .why = try std.fmt.allocPrint(a, "the default output of {s} is a path inside a directory output, which the harness does not read", .{label}) },
    };
}

/// Null when `s` and `want` are the same JSON value (objects compared by their keys, in any order); else why not.
fn jsonVerdict(a: Allocator, name: []const u8, s: []const u8, want: []const u8) Allocator.Error!?[]const u8 {
    const got = parseJson(a, s) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotJson => return try std.fmt.allocPrint(a, "{s} is not JSON", .{name}),
    };
    // The table refuses a text that is not JSON; a case made otherwise is judged failed, not passed.
    const expected = parseJson(a, want) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotJson => return try std.fmt.allocPrint(a, "the case's text `{s}` is not JSON", .{want}),
    };
    if (!jsonEqual(got, expected)) return try std.fmt.allocPrint(a, "{s} is another JSON value than `{s}`", .{ name, want });
    return null;
}

fn parseJson(a: Allocator, s: []const u8) error{ OutOfMemory, NotJson }!std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, a, s, .{}) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.NotJson,
    };
}

/// Whether `x` and `y` are the same JSON value: an object's keys in any order, a number by its value (an integer and a float are equal
/// when the float is that integer), a number too long for an i64 by its digits.
pub fn jsonEqual(x: std.json.Value, y: std.json.Value) bool {
    return switch (x) {
        .null => y == .null,
        .bool => |b| y == .bool and y.bool == b,
        .integer => |i| switch (y) {
            .integer => |j| i == j,
            .float => |g| @as(f64, @floatFromInt(i)) == g,
            else => false,
        },
        .float => |f| switch (y) {
            .integer => |j| f == @as(f64, @floatFromInt(j)),
            .float => |g| f == g,
            else => false,
        },
        .number_string => |n| y == .number_string and std.mem.eql(u8, n, y.number_string),
        .string => |str| y == .string and std.mem.eql(u8, str, y.string),
        .array => |xs| y == .array and xs.items.len == y.array.items.len and for (xs.items, y.array.items) |p, q| {
            if (!jsonEqual(p, q)) break false;
        } else true,
        .object => |o| y == .object and o.count() == y.object.count() and for (o.keys(), o.values()) |k, v| {
            const w = y.object.get(k) orelse break false;
            if (!jsonEqual(v, w)) break false;
        } else true,
    };
}

/// Null when the targets of `s` are the labels `want` (separated by one space); else why not. The targets are read as Buck2's
/// `target_list()` reads them, `buck.package` and `name` of each JSON object joined by `:`, sorted; `s` is one JSON array of objects (the
/// engine's `--json`) or one object on each line (Buck2's `--json-lines`).
fn labelsVerdict(a: Allocator, name: []const u8, s: []const u8, want: []const u8) Allocator.Error!?[]const u8 {
    const got = targetList(a, s) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotTargets => return try std.fmt.allocPrint(a, "{s} is not targets as JSON: each needs a `buck.package` and a `name`", .{name}),
    };
    const listed = try std.mem.join(a, " ", got);
    var expected: std.ArrayList([]const u8) = .empty;
    var words = std.mem.splitScalar(u8, want, ' ');
    while (words.next()) |w| try expected.append(a, w);
    std.mem.sort([]const u8, expected.items, {}, lessThan);
    if (!std.mem.eql(u8, listed, try std.mem.join(a, " ", expected.items))) {
        return try std.fmt.allocPrint(a, "{s} lists the targets `{s}`, want `{s}`", .{ name, listed, want });
    }
    return null;
}

/// The sorted `package:name` of each target of `s`, a JSON array of objects or one JSON object on each line.
pub fn targetList(a: Allocator, s: []const u8) error{ OutOfMemory, NotTargets }![]const []const u8 {
    var objects: std.ArrayList(std.json.Value) = .empty;
    if (std.mem.startsWith(u8, std.mem.trimStart(u8, s, " \t\r\n"), "[")) {
        const whole = parseJson(a, s) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.NotTargets;
        // A JSON text that starts with `[` and parses is an array.
        try objects.appendSlice(a, whole.array.items);
    } else {
        var lines = std.mem.splitScalar(u8, s, '\n');
        while (lines.next()) |line| {
            if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
            try objects.append(a, parseJson(a, line) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.NotTargets);
        }
    }
    const out = try a.alloc([]const u8, objects.items.len);
    for (objects.items, out) |o, *label| {
        if (o != .object) return error.NotTargets;
        const package = o.object.get("buck.package") orelse return error.NotTargets;
        const target = o.object.get("name") orelse return error.NotTargets;
        if (package != .string or target != .string) return error.NotTargets;
        label.* = try std.mem.concat(a, u8, &.{ package.string, ":", target.string });
    }
    std.mem.sort([]const u8, out, {}, lessThan);
    return out;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// `s` with each configuration hash replaced by `<HASH>`, as Buck2's `replace_hash()` (tests/e2e_util/rust/src/utils.rs) replaces every
/// match of `\b[0-9a-f]{16}\b`: sixteen lowercase hex digits with no word character on either side. A word character is an ASCII letter,
/// digit or `_`, or any byte of a character beyond ASCII. One difference: Buck2's `\b` is Unicode's, under which a character beyond
/// ASCII is a word character only when it is a letter, a mark, a digit or a connector.
pub fn replaceHash(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    // What is written is never longer than `s`: `<HASH>` is six bytes for sixteen.
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len);
    var i: usize = 0;
    while (i < s.len) {
        if (isHashAt(s, i)) {
            out.appendSliceAssumeCapacity("<HASH>");
            i += 16;
        } else {
            out.appendAssumeCapacity(s[i]);
            i += 1;
        }
    }
    return out.items;
}

/// Whether sixteen lowercase hex digits start at `i`, with no word character before or after them.
fn isHashAt(s: []const u8, i: usize) bool {
    if (i + 16 > s.len) return false;
    if (i > 0 and isWord(s[i - 1])) return false;
    if (i + 16 < s.len and isWord(s[i + 16])) return false;
    for (s[i .. i + 16]) |ch| {
        if (!std.ascii.isDigit(ch) and !(ch >= 'a' and ch <= 'f')) return false;
    }
    return true;
}

fn isWord(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_' or ch >= 0x80;
}

/// The offset of the first byte where `x` and `y` differ: the length of the shorter when one starts the other.
fn diffAt(x: []const u8, y: []const u8) usize {
    var i: usize = 0;
    while (i < x.len and i < y.len and x[i] == y[i]) i += 1;
    return i;
}

/// `s` on one line of the report: its lines, without the last `\n`, joined by ` | `.
fn oneLine(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    return std.mem.replaceOwned(u8, a, std.mem.trimEnd(u8, s, "\n"), "\n", " | ");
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
