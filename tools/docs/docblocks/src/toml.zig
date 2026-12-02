// SPDX-License-Identifier: Apache-2.0
//! docs.toml read through the one TOML parser of this repository (engine/toml, the module `toml`): the tree and the line of every key and
//! value (`Doc`), or the refusals of a file that is not a docs.toml TOML may be. The parser decides what TOML is; this file adds only the
//! limits a docs.toml is held to (`Limits`), the codes of a refusal (`Code`) and the one rule TOML does not have: a docs.toml holds no date
//! or time.
//!
//! A parse that fails is one refusal: the parser's line, its column and fixed message, and the code of its class (`codeOf`). A tree that
//! parses is refused once for each date or time value it holds, at the line the value starts on. Every refusal names the file as the caller
//! gave it.

const std = @import("std");
const toml = @import("toml");
const report = @import("report.zig");
const Allocator = std.mem.Allocator;

/// The code of a refusal, as the report writes it (its tag).
pub const Code = enum {
    /// Anything the parser refuses that no other code names: a malformed key, value or header, an unclosed string, a control character,
    /// a document over `Limits.max_bytes` or nesting deeper than `Limits.max_depth`.
    @"toml-syntax",
    /// A key defined twice, a table defined twice, or a key that holds a value and is then used as a table.
    @"toml-dup",
    /// An escape sequence in a string that TOML does not define.
    @"toml-escape",
    /// Bytes that are not UTF-8.
    @"toml-utf8",
    /// A date or time value, valid or not: a docs.toml holds none.
    @"toml-date",
};

/// The code of a failure of the parser. Every class is named, so a class the parser adds must be given a code here.
pub fn codeOf(class: toml.Class) Code {
    return switch (class) {
        .invalid_utf8 => .@"toml-utf8",
        .invalid_escape => .@"toml-escape",
        .duplicate_key, .table_redefined, .not_a_table => .@"toml-dup",
        .invalid_datetime => .@"toml-date",
        .too_large,
        .too_deep,
        .control_character,
        .bare_carriage_return,
        .expected_key,
        .expected_equals,
        .expected_value,
        .expected_newline,
        .expected_bracket,
        .expected_comma,
        .unterminated_string,
        .invalid_integer,
        .integer_overflow,
        .invalid_float,
        => .@"toml-syntax",
    };
}

/// The limits of the parser (engine/toml, `Options`) for a docs.toml.
pub const Limits = struct {
    /// The longest docs.toml, in bytes. A manifest of every page of a large repository is a few tens of KiB.
    max_bytes: usize = 4 * 1024 * 1024,
    /// How deep tables and arrays nest, counted as the parser counts (the root is 0, an element of `[[section]]` 2, an array in it 3).
    max_depth: u32 = 16,
};

/// A docs.toml that was not refused: its tree and the line of every key and value in it.
pub const Doc = struct {
    root: *const toml.Table,
    lines: *const toml.Lines,
};

pub const Read = union(enum) {
    doc: Doc,
    /// One refusal or more, in the order found (report.render sorts them).
    refused: []report.Refusal,
};

/// Reads `src`, the bytes of the docs.toml named `file` (relative to the repository), under `limits`. Everything it returns, and
/// everything it allocates, is in `arena`.
pub fn read(arena: Allocator, file: []const u8, src: []const u8, limits: Limits) Allocator.Error!Read {
    var parsed: toml.Report = .{};
    const lines = try arena.create(toml.Lines);
    const options: toml.Options = .{ .max_bytes = limits.max_bytes, .max_depth = limits.max_depth };
    const root = toml.parseLines(arena, src, options, &parsed, lines) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        // The parser fills the failure of every InvalidToml.
        error.InvalidToml => return refuseFailure(arena, file, parsed.failure.?),
    };
    const n = datesIn(.{ .table = root });
    if (n == 0) return .{ .doc = .{ .root = root, .lines = lines } };
    var dates: Dates = .{ .arena = arena, .file = file, .lines = lines, .found = try .initCapacity(arena, n) };
    try dates.table(root);
    return .{ .refused = dates.found.items };
}

/// How many date and time values `v` is or holds.
fn datesIn(v: toml.Value) usize {
    var n: usize = 0;
    switch (v) {
        .datetime => n = 1,
        .table => |t| for (t.values.items) |x| {
            n += datesIn(x);
        },
        .array => |arr| for (arr.items.items) |x| {
            n += datesIn(x);
        },
        .string, .integer, .float, .boolean => {},
    }
    return n;
}

fn refuseFailure(arena: Allocator, file: []const u8, failure: toml.Failure) Allocator.Error!Read {
    const out = try arena.alloc(report.Refusal, 1);
    out[0] = .{
        .file = file,
        .line = failure.line,
        .code = @tagName(codeOf(failure.class)),
        .message = try std.fmt.allocPrint(arena, "column {d}: {s}", .{ failure.column, failure.class.message() }),
    };
    return .{ .refused = out };
}

/// The walk that adds a refusal for each date and time value of a tree to `found`, in the order of its keys and elements. `found` has
/// the room for all of them (`datesIn` counted them), so adding one allocates nothing.
const Dates = struct {
    arena: Allocator,
    file: []const u8,
    lines: *const toml.Lines,
    found: std.ArrayList(report.Refusal),

    fn table(d: *Dates, t: *const toml.Table) Allocator.Error!void {
        for (t.keys.items, t.values.items, 0..) |key, v, i| {
            // parseLines records every key of every table it builds.
            try d.value(key, v, d.lines.entry(t, i).?.value);
        }
    }

    /// Adds the refusal of a date or time value held by `key`, starting on `line`.
    fn refuse(d: *Dates, key: []const u8, line: u32) Allocator.Error!void {
        const message = try std.mem.concat(d.arena, u8, &.{ "`", key, "` holds a date or time; a docs.toml holds none" });
        d.found.appendAssumeCapacity(.{ .file = d.file, .line = line, .code = @tagName(Code.@"toml-date"), .message = message });
    }

    /// `v`, held by `key` (an element of an array is held by the array's key), starting on `line`.
    fn value(d: *Dates, key: []const u8, v: toml.Value, line: u32) Allocator.Error!void {
        switch (v) {
            .datetime => try d.refuse(key, line),
            .table => |t| try d.table(t),
            .array => |arr| for (arr.items.items, 0..) |element, i| {
                // parseLines records every element of every array it builds.
                try d.value(key, element, d.lines.element(arr, i).?);
            },
            .string, .integer, .float, .boolean => {},
        }
    }
};
