//! TOML 1.0 parsed into the tree of toml.zig.
//!
//! `parse` reads a whole document and returns its root table, or fails with `error.InvalidToml` and fills the `Report` it is handed with
//! the class of the failure and its line and column. Every byte it allocates comes from the allocator it is handed. It never frees a node
//! or a string of the tree, after a failure too (only the old buffer of a list that grew): hand it an arena and free the arena. The input
//! is limited by `Options`: its length in bytes, and how deep tables and arrays nest.
//!
//! Date-time values are kept as text with their kind (toml.zig, `Datetime`), after the text is checked: the fields are in range and the day
//! exists in its month.
//!
//! `parseLines` parses as `parse` does and also records the line of every key and value of the tree (lines.zig, `Lines`).

const std = @import("std");
const tree = @import("toml.zig");
const Allocator = std.mem.Allocator;
const Value = tree.Value;
const Table = tree.Table;
const Array = tree.Array;
const Datetime = tree.Datetime;
const Origin = tree.Origin;
const Lines = @import("lines.zig").Lines;

pub const Options = struct {
    /// How deep tables and arrays may nest. The root table is at depth 0; a table or an array is one deeper than the table or array that
    /// holds it, and an element of an array of tables two deeper than the table that holds the array (`[[a]]` is at depth 2).
    max_depth: u32 = 128,
    /// The longest document, in bytes.
    max_bytes: usize = 64 * 1024 * 1024,
};

/// The class of a failure. Each has a fixed message (`message`); a caller matches on the class, never on the text.
pub const Class = enum {
    too_large,
    too_deep,
    invalid_utf8,
    control_character,
    bare_carriage_return,
    expected_key,
    expected_equals,
    expected_value,
    expected_newline,
    expected_bracket,
    expected_comma,
    unterminated_string,
    invalid_escape,
    invalid_integer,
    integer_overflow,
    invalid_float,
    invalid_datetime,
    duplicate_key,
    table_redefined,
    not_a_table,

    pub fn message(self: Class) []const u8 {
        return switch (self) {
            .too_large => "the document is longer than the size limit",
            .too_deep => "tables and arrays nest deeper than the depth limit",
            .invalid_utf8 => "the document is not valid UTF-8",
            .control_character => "a control character is not allowed here",
            .bare_carriage_return => "a carriage return is not followed by a line feed",
            .expected_key => "expected a key",
            .expected_equals => "expected `=` after a key",
            .expected_value => "expected a value",
            .expected_newline => "expected the end of the line",
            .expected_bracket => "expected `]` to close a table header",
            .expected_comma => "expected `,` or the end of an array or inline table",
            .unterminated_string => "a string is not closed",
            .invalid_escape => "an escape sequence is not valid",
            .invalid_integer => "an integer is not valid",
            .integer_overflow => "an integer does not fit in 64 bits",
            .invalid_float => "a float is not valid",
            .invalid_datetime => "a date or time is not valid",
            .duplicate_key => "a key is defined twice",
            .table_redefined => "a table is defined twice, or added to after it was complete",
            .not_a_table => "a key used as a table holds another value",
        };
    }
};

pub const Failure = struct {
    class: Class,
    /// The line of the failure, from 1.
    line: u32,
    /// The column of the failure, from 1, in characters (Unicode scalar values) from the start of its line.
    column: u32,
};

pub const Report = struct {
    /// Why the parse failed; null after a parse that succeeded.
    failure: ?Failure = null,
    /// The work the parse did: one step for each byte it examined. A document of n bytes takes a number of steps proportional to n.
    steps: u64 = 0,
};

pub const Error = error{ OutOfMemory, InvalidToml };

/// Parses `src` into a tree allocated from `arena` and returns its root. `report` is reset, then holds the steps taken and, after
/// `error.InvalidToml`, the failure. The tree does not refer to `src`.
pub fn parse(arena: Allocator, src: []const u8, options: Options, report: *Report) Error!*Table {
    return run(arena, src, options, report, null);
}

/// As `parse`, and `lines` is reset, then holds the line of every key and value of the tree it returns (lines.zig), allocated from
/// `arena` too. After a failure its records are of no use.
pub fn parseLines(arena: Allocator, src: []const u8, options: Options, report: *Report, lines: *Lines) Error!*Table {
    lines.* = .{};
    return run(arena, src, options, report, lines);
}

fn run(arena: Allocator, src: []const u8, options: Options, report: *Report, lines: ?*Lines) Error!*Table {
    report.* = .{};
    if (src.len > options.max_bytes) return failAt(report, src, .too_large, 0);
    if (firstInvalidUtf8(src)) |at| return failAt(report, src, .invalid_utf8, at);
    report.steps += src.len;
    if (lines) |l| l.* = try Lines.index(arena, src);
    const root = try arena.create(Table);
    root.* = .{};
    var p: Parser = .{ .a = arena, .src = src, .opts = options, .report = report, .root = root, .current = root, .lines = lines };
    try p.document();
    return root;
}

fn failAt(report: *Report, src: []const u8, class: Class, at: usize) error{InvalidToml} {
    var line: u32 = 1;
    var start: usize = 0;
    for (src[0..at], 0..) |c, i| {
        if (c == '\n') {
            line += 1;
            start = i + 1;
        }
    }
    var column: u32 = 1;
    for (src[start..at]) |c| {
        // A continuation byte of UTF-8 does not start a character.
        if (c & 0xC0 != 0x80) column += 1;
    }
    report.failure = .{ .class = class, .line = line, .column = column };
    return error.InvalidToml;
}

/// The offset of the first byte that does not begin a well-formed UTF-8 sequence (overlong forms, surrogates and code points above
/// U+10FFFF are not well-formed), or null when the whole of `s` is UTF-8.
fn firstInvalidUtf8(s: []const u8) ?usize {
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return i;
        if (n > s.len - i) return i;
        _ = std.unicode.utf8Decode(s[i .. i + n]) catch return i;
        i += n;
    }
    return null;
}

fn isControl(c: u8) bool {
    return (c < 0x20 and c != '\t') or c == 0x7F;
}

fn isBare(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
}

/// A byte of a number or date-time token: what an integer, a float, a date or a time may be spelled with.
fn isScalarByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '+' or c == '-' or c == '.' or c == ':';
}

const KeyPart = struct { name: []const u8, at: usize };

const Parser = struct {
    a: Allocator,
    src: []const u8,
    pos: usize = 0,
    opts: Options,
    report: *Report,
    root: *Table,
    /// The table the key/value pairs of the current section go to: the root, or the table of the last header.
    current: *Table,
    depth: u32 = 0,
    /// Where the line of each key and value goes (`parseLines`), or null.
    lines: ?*Lines = null,

    /// Records the line of the key `table` was just given, at `key_at`, and of its value, at `value_at`, when lines are recorded.
    fn markKey(p: *Parser, table: *const Table, key_at: usize, value_at: usize) Allocator.Error!void {
        if (p.lines) |l| try l.addKey(p.a, table, key_at, value_at);
    }

    /// Records the line of the element `arr` was just given, at `at`, when lines are recorded.
    fn markElement(p: *Parser, arr: *const Array, at: usize) Allocator.Error!void {
        if (p.lines) |l| try l.addElement(p.a, arr, at);
    }

    fn fail(p: *Parser, class: Class, at: usize) error{InvalidToml} {
        return failAt(p.report, p.src, class, at);
    }

    fn peekAt(p: *Parser, ahead: usize) ?u8 {
        p.report.steps += 1;
        const i = p.pos + ahead;
        if (i >= p.src.len) return null;
        return p.src[i];
    }

    fn peek(p: *Parser) ?u8 {
        return p.peekAt(0);
    }

    fn startsWith(p: *Parser, s: []const u8) bool {
        p.report.steps += s.len;
        return std.mem.startsWith(u8, p.src[p.pos..], s);
    }

    fn checkDepth(p: *Parser, depth: u32, at: usize) error{InvalidToml}!void {
        if (depth > p.opts.max_depth) return p.fail(.too_deep, at);
    }

    fn skipWs(p: *Parser) void {
        while (p.peek()) |c| {
            if (c != ' ' and c != '\t') return;
            p.pos += 1;
        }
    }

    /// Consumes one newline (LF or CR LF) and answers true, or answers false when the next byte starts no newline.
    fn newline(p: *Parser) error{InvalidToml}!bool {
        const c = p.peek() orelse return false;
        if (c == '\n') {
            p.pos += 1;
            return true;
        }
        if (c != '\r') return false;
        if ((p.peekAt(1) orelse 0) != '\n') return p.fail(.bare_carriage_return, p.pos);
        p.pos += 2;
        return true;
    }

    /// Consumes a comment up to, not including, the newline that ends it.
    fn comment(p: *Parser) error{InvalidToml}!void {
        p.pos += 1;
        while (p.peek()) |c| {
            if (c == '\n') return;
            if (c == '\r') {
                if ((p.peekAt(1) orelse 0) == '\n') return;
                return p.fail(.bare_carriage_return, p.pos);
            }
            try p.plain(c);
            p.pos += 1;
        }
    }

    /// Whitespace, comments and newlines: what may stand between the elements of an array.
    fn skipBlank(p: *Parser) error{InvalidToml}!void {
        while (true) {
            p.skipWs();
            if ((p.peek() orelse 0) == '#') try p.comment();
            if (!try p.newline()) return;
        }
    }

    /// Refuses a control character (tab excepted) where text is read: in a comment or a string.
    fn plain(p: *Parser, c: u8) error{InvalidToml}!void {
        if (isControl(c)) return p.fail(.control_character, p.pos);
    }

    fn document(p: *Parser) Error!void {
        while (true) {
            p.skipWs();
            const c = p.peek() orelse return;
            switch (c) {
                '#' => try p.comment(),
                '\n', '\r' => _ = try p.newline(),
                '[' => {
                    try p.header();
                    try p.endOfLine();
                },
                else => {
                    try p.keyValue(p.current, p.depth);
                    try p.endOfLine();
                },
            }
        }
    }

    /// After a header or a key/value pair: whitespace, perhaps a comment, then a newline or the end of the document.
    fn endOfLine(p: *Parser) error{InvalidToml}!void {
        p.skipWs();
        const c = p.peek() orelse return;
        if (c == '#') return p.comment();
        if (!try p.newline()) return p.fail(.expected_newline, p.pos);
    }

    /// A dotted key: simple keys separated by `.`, with whitespace around each. Ends after the whitespace that follows the last.
    fn key(p: *Parser, parts: *std.ArrayList(KeyPart)) Error!void {
        while (true) {
            p.skipWs();
            const at = p.pos;
            const c = p.peek() orelse 0;
            const name = switch (c) {
                '"' => try p.basicString(false),
                '\'' => try p.literalString(false),
                else => try p.bareKey(),
            };
            try parts.append(p.a, .{ .name = name, .at = at });
            p.skipWs();
            if ((p.peek() orelse 0) != '.') return;
            p.pos += 1;
        }
    }

    fn bareKey(p: *Parser) Error![]const u8 {
        const start = p.pos;
        while (p.peek()) |c| {
            if (!isBare(c)) break;
            p.pos += 1;
        }
        if (p.pos == start) return p.fail(.expected_key, start);
        return p.a.dupe(u8, p.src[start..p.pos]);
    }

    /// A new table under `name` in `parent`, the key at offset `at`.
    fn newTable(p: *Parser, parent: *Table, name: []const u8, origin: Origin, at: usize) Allocator.Error!*Table {
        const t = try p.a.create(Table);
        t.* = .{ .origin = origin };
        _ = try parent.put(p.a, name, .{ .table = t });
        try p.markKey(parent, at, at);
        return t;
    }

    /// `[a.b.c]` or `[[a.b.c]]`: makes the table it names the current one.
    fn header(p: *Parser) Error!void {
        p.pos += 1;
        const of_tables = (p.peek() orelse 0) == '[';
        if (of_tables) p.pos += 1;
        var parts: std.ArrayList(KeyPart) = .empty;
        try p.key(&parts);
        if ((p.peek() orelse 0) != ']') return p.fail(.expected_bracket, p.pos);
        p.pos += 1;
        if (of_tables) {
            if ((p.peek() orelse 0) != ']') return p.fail(.expected_bracket, p.pos);
            p.pos += 1;
        }
        var t = p.root;
        var depth: u32 = 0;
        const last = parts.items[parts.items.len - 1];
        for (parts.items[0 .. parts.items.len - 1]) |part| {
            t = try p.headerParent(t, part, &depth);
        }
        // The table a header names is one deeper than its parent; an element of an array of tables is two (the array, then the element).
        // Every table on the path is shallower, so this one check bounds them all.
        depth += if (of_tables) 2 else 1;
        try p.checkDepth(depth, last.at);
        if (of_tables) {
            const elem = try p.a.create(Table);
            elem.* = .{};
            if (t.get(last.name)) |existing| {
                const arr = switch (existing) {
                    .array => |x| x,
                    else => return p.fail(.duplicate_key, last.at),
                };
                if (!arr.of_tables) return p.fail(.duplicate_key, last.at);
                try arr.append(p.a, .{ .table = elem });
                try p.markElement(arr, last.at);
            } else {
                const arr = try p.a.create(Array);
                arr.* = .{ .of_tables = true };
                try arr.append(p.a, .{ .table = elem });
                try p.markElement(arr, last.at);
                _ = try t.put(p.a, last.name, .{ .array = arr });
                try p.markKey(t, last.at, last.at);
            }
            p.current = elem;
        } else if (t.get(last.name)) |existing| {
            const child = switch (existing) {
                .table => |x| x,
                else => return p.fail(.duplicate_key, last.at),
            };
            if (child.origin != .implicit) return p.fail(.table_redefined, last.at);
            child.origin = .header;
            if (p.lines) |l| l.define(t, last.name, last.at);
            p.current = child;
        } else {
            p.current = try p.newTable(t, last.name, .header, last.at);
        }
        p.depth = depth;
    }

    /// One step of a header's path before its last key: the table the key names (created when missing), or the last element of the array
    /// of tables it names.
    fn headerParent(p: *Parser, t: *Table, part: KeyPart, depth: *u32) Error!*Table {
        depth.* += 1;
        const existing = t.get(part.name) orelse return p.newTable(t, part.name, .implicit, part.at);
        switch (existing) {
            .table => |child| {
                if (child.origin == .inline_table) return p.fail(.table_redefined, part.at);
                return child;
            },
            .array => |arr| {
                if (!arr.of_tables) return p.fail(.not_a_table, part.at);
                depth.* += 1;
                const items = arr.items.items;
                return items[items.len - 1].table;
            },
            else => return p.fail(.not_a_table, part.at),
        }
    }

    /// `key = value` into `table` (at `table_depth`). A dotted key creates the tables before its last part, and may only go through tables
    /// that dotted keys created.
    fn keyValue(p: *Parser, table: *Table, table_depth: u32) Error!void {
        var parts: std.ArrayList(KeyPart) = .empty;
        try p.key(&parts);
        if ((p.peek() orelse 0) != '=') return p.fail(.expected_equals, p.pos);
        p.pos += 1;
        p.skipWs();
        var t = table;
        var depth = table_depth;
        const last = parts.items[parts.items.len - 1];
        for (parts.items[0 .. parts.items.len - 1]) |part| {
            depth += 1;
            try p.checkDepth(depth, part.at);
            if (t.get(part.name)) |existing| {
                const child = switch (existing) {
                    .table => |x| x,
                    else => return p.fail(.not_a_table, part.at),
                };
                if (child.origin != .dotted) return p.fail(.table_redefined, part.at);
                t = child;
            } else {
                t = try p.newTable(t, part.name, .dotted, part.at);
            }
        }
        const value_at = p.pos;
        const v = try p.value(depth);
        if (!try t.put(p.a, last.name, v)) return p.fail(.duplicate_key, last.at);
        try p.markKey(t, last.at, value_at);
    }

    /// A value held by a table or array at `depth`.
    fn value(p: *Parser, depth: u32) Error!Value {
        const at = p.pos;
        const c = p.peek() orelse 0;
        return switch (c) {
            '"' => .{ .string = try p.basicString(true) },
            '\'' => .{ .string = try p.literalString(true) },
            't' => p.word("true", .{ .boolean = true }),
            'f' => p.word("false", .{ .boolean = false }),
            '[' => .{ .array = try p.array(depth + 1) },
            '{' => .{ .table = try p.inlineTable(depth + 1) },
            '+', '-', '0'...'9', 'i', 'n' => p.scalar(),
            else => p.fail(.expected_value, at),
        };
    }

    fn word(p: *Parser, w: []const u8, v: Value) error{InvalidToml}!Value {
        if (!p.startsWith(w)) return p.fail(.expected_value, p.pos);
        p.pos += w.len;
        return v;
    }

    fn array(p: *Parser, depth: u32) Error!*Array {
        try p.checkDepth(depth, p.pos);
        p.pos += 1;
        const arr = try p.a.create(Array);
        arr.* = .{};
        while (true) {
            try p.skipBlank();
            if ((p.peek() orelse 0) == ']') break;
            const at = p.pos;
            try arr.append(p.a, try p.value(depth));
            try p.markElement(arr, at);
            try p.skipBlank();
            const c = p.peek() orelse 0;
            if (c == ']') break;
            if (c != ',') return p.fail(.expected_comma, p.pos);
            p.pos += 1;
        }
        p.pos += 1;
        return arr;
    }

    fn inlineTable(p: *Parser, depth: u32) Error!*Table {
        try p.checkDepth(depth, p.pos);
        p.pos += 1;
        const t = try p.a.create(Table);
        t.* = .{ .origin = .inline_table };
        p.skipWs();
        if ((p.peek() orelse 0) == '}') {
            p.pos += 1;
            return t;
        }
        while (true) {
            try p.keyValue(t, depth);
            p.skipWs();
            const c = p.peek() orelse 0;
            if (c == '}') break;
            if (c != ',') return p.fail(.expected_comma, p.pos);
            p.pos += 1;
        }
        p.pos += 1;
        return t;
    }

    /// An integer, a float or a date-time: the run of bytes they are spelled with (a date followed by a space and a digit runs on through
    /// the time), then told apart by its shape.
    fn scalar(p: *Parser) Error!Value {
        const start = p.pos;
        p.token();
        if (isDateAt(p.src[start..p.pos]) and (p.peek() orelse 0) == ' ' and std.ascii.isDigit(p.peekAt(1) orelse 0)) {
            p.pos += 1;
            p.token();
        }
        const text = p.src[start..p.pos];
        if (std.mem.indexOfScalar(u8, text, ':') != null or isDateAt(text)) return .{ .datetime = try p.datetime(text, start) };
        const signed = text[0] == '+' or text[0] == '-';
        const body = text[@intFromBool(signed)..];
        if (std.mem.eql(u8, body, "inf")) return .{ .float = if (text[0] == '-') -std.math.inf(f64) else std.math.inf(f64) };
        if (std.mem.eql(u8, body, "nan")) return .{ .float = if (text[0] == '-') -std.math.nan(f64) else std.math.nan(f64) };
        if (body.len > 1 and body[0] == '0' and std.mem.indexOfScalar(u8, "xob", body[1]) != null) {
            if (signed) return p.fail(.invalid_integer, start);
            const radix: u8 = switch (body[1]) {
                'x' => 16,
                'o' => 8,
                else => 2,
            };
            return .{ .integer = try p.integer(body[2..], radix, false, start) };
        }
        if (std.mem.indexOfAny(u8, body, ".eE") != null) return .{ .float = try p.float(text, start) };
        if (body.len > 1 and body[0] == '0') return p.fail(.invalid_integer, start);
        return .{ .integer = try p.integer(body, 10, text[0] == '-', start) };
    }

    fn token(p: *Parser) void {
        while (p.peek()) |c| {
            if (!isScalarByte(c)) return;
            p.pos += 1;
        }
    }

    /// The digits of an integer in `radix`, underscores between digits allowed; negative when `negative`. Refuses a value outside the
    /// range of i64.
    fn integer(p: *Parser, digits: []const u8, radix: u8, negative: bool, at: usize) error{InvalidToml}!i64 {
        if (digits.len == 0 or !underscoresBetweenDigits(digits, radix)) return p.fail(.invalid_integer, at);
        var magnitude: u64 = 0;
        for (digits) |c| {
            if (c == '_') continue;
            const d = std.fmt.charToDigit(c, radix) catch return p.fail(.invalid_integer, at);
            magnitude = std.math.mul(u64, magnitude, radix) catch return p.fail(.integer_overflow, at);
            magnitude = std.math.add(u64, magnitude, d) catch return p.fail(.integer_overflow, at);
        }
        const limit: u64 = @as(u64, std.math.maxInt(i64)) + @intFromBool(negative);
        if (magnitude > limit) return p.fail(.integer_overflow, at);
        if (!negative) return @intCast(magnitude);
        return @intCast(-@as(i65, magnitude));
    }

    /// A decimal float: an integer part with no leading zero, then a fraction, an exponent or both. The shape is checked here; the digits
    /// are read by `std.fmt.parseFloat`, which also refuses an exponent with no digits.
    fn float(p: *Parser, text: []const u8, at: usize) Error!f64 {
        if (!underscoresBetweenDigits(text, 10)) return p.fail(.invalid_float, at);
        var clean: std.ArrayList(u8) = .empty;
        for (text) |c| {
            if (c != '_') try clean.append(p.a, c);
        }
        const s = clean.items;
        // Not empty: `scalar` sends here only a token with a `.`, `e` or `E` after its sign.
        const body = s[@intFromBool(s[0] == '+' or s[0] == '-')..];
        if (!std.ascii.isDigit(body[0])) return p.fail(.invalid_float, at);
        if (body[0] == '0' and body.len > 1 and std.ascii.isDigit(body[1])) return p.fail(.invalid_float, at);
        // From here body[0] is a digit, so every byte checked below has one before it.
        for (body[1..], 1..) |c, i| {
            const ok = switch (c) {
                '0'...'9', 'e', 'E' => true,
                // A point has a digit on each side.
                '.' => std.ascii.isDigit(body[i - 1]) and i + 1 < body.len and std.ascii.isDigit(body[i + 1]),
                // A sign inside the number belongs to the exponent.
                '+', '-' => body[i - 1] == 'e' or body[i - 1] == 'E',
                else => false,
            };
            if (!ok) return p.fail(.invalid_float, at);
        }
        return std.fmt.parseFloat(f64, s) catch return p.fail(.invalid_float, at);
    }

    fn datetime(p: *Parser, text: []const u8, at: usize) Error!Datetime {
        const kind = datetimeKind(text) orelse return p.fail(.invalid_datetime, at);
        const out = try p.a.dupe(u8, text);
        for (out) |*c| {
            if (c.* == 't' or c.* == ' ') c.* = 'T';
            if (c.* == 'z') c.* = 'Z';
        }
        return .{ .kind = kind, .text = out };
    }

    /// A basic string, `"..."`, or (when `multi_line` allows it) a multi-line basic string, `"""..."""`.
    fn basicString(p: *Parser, multi_line: bool) Error![]const u8 {
        const start = p.pos;
        if (multi_line and p.startsWith("\"\"\"")) return p.multiLineBasic(start);
        p.pos += 1;
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            const c = p.peek() orelse return p.fail(.unterminated_string, start);
            switch (c) {
                '"' => {
                    p.pos += 1;
                    return out.items;
                },
                '\\' => try p.escape(&out),
                '\n', '\r' => return p.fail(.unterminated_string, start),
                else => {
                    try p.plain(c);
                    try out.append(p.a, c);
                    p.pos += 1;
                },
            }
        }
    }

    fn multiLineBasic(p: *Parser, start: usize) Error![]const u8 {
        p.pos += 3;
        _ = try p.newline();
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            const c = p.peek() orelse return p.fail(.unterminated_string, start);
            if (try p.newline()) {
                try out.append(p.a, '\n');
                continue;
            }
            switch (c) {
                '"' => if (try p.closeQuotes(&out, '"')) return out.items,
                '\\' => if (!try p.lineEndingBackslash()) try p.escape(&out),
                else => {
                    try p.plain(c);
                    try out.append(p.a, c);
                    p.pos += 1;
                },
            }
        }
    }

    /// At a quote inside a multi-line string: fewer than three are text; three close the string, and up to two more before them are text.
    fn closeQuotes(p: *Parser, out: *std.ArrayList(u8), q: u8) Error!bool {
        var n: usize = 0;
        while ((p.peekAt(n) orelse 0) == q) n += 1;
        const text = if (n < 3) n else @min(n - 3, 2);
        try out.appendNTimes(p.a, q, text);
        p.pos += if (n < 3) n else text + 3;
        return n >= 3;
    }

    /// A backslash that ends a line, with only whitespace after it: it and every whitespace and newline after it are trimmed. Answers false
    /// (and consumes nothing) for any other backslash.
    fn lineEndingBackslash(p: *Parser) error{InvalidToml}!bool {
        var j: usize = 1;
        while (true) : (j += 1) {
            const c = p.peekAt(j) orelse return false;
            switch (c) {
                ' ', '\t' => {},
                '\n', '\r' => break,
                else => return false,
            }
        }
        p.pos += j;
        while (true) {
            p.skipWs();
            if (!try p.newline()) return true;
        }
    }

    fn escape(p: *Parser, out: *std.ArrayList(u8)) Error!void {
        const at = p.pos;
        const e = p.peekAt(1) orelse 0;
        p.pos += 2;
        const c: u8 = switch (e) {
            'b' => 0x08,
            't' => '\t',
            'n' => '\n',
            'f' => 0x0C,
            'r' => '\r',
            '"' => '"',
            '\\' => '\\',
            'u' => return p.unicodeEscape(out, 4, at),
            'U' => return p.unicodeEscape(out, 8, at),
            else => return p.fail(.invalid_escape, at),
        };
        try out.append(p.a, c);
    }

    /// `\uXXXX` or `\UXXXXXXXX`: exactly `n` hex digits naming a Unicode scalar value (not a surrogate, at most U+10FFFF).
    fn unicodeEscape(p: *Parser, out: *std.ArrayList(u8), n: usize, at: usize) Error!void {
        if (n > p.src.len - p.pos) return p.fail(.invalid_escape, at);
        var code: u32 = 0;
        for (p.src[p.pos..][0..n]) |c| {
            const d = std.fmt.charToDigit(c, 16) catch return p.fail(.invalid_escape, at);
            code = code * 16 + d;
        }
        p.report.steps += n;
        p.pos += n;
        if (code > 0x10FFFF) return p.fail(.invalid_escape, at);
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(@intCast(code), &buf) catch return p.fail(.invalid_escape, at);
        try out.appendSlice(p.a, buf[0..len]);
    }

    /// A literal string, `'...'`, or (when `multi_line` allows it) a multi-line literal string, `'''...'''`.
    fn literalString(p: *Parser, multi_line: bool) Error![]const u8 {
        const start = p.pos;
        if (multi_line and p.startsWith("'''")) return p.multiLineLiteral(start);
        p.pos += 1;
        const begin = p.pos;
        while (true) {
            const c = p.peek() orelse return p.fail(.unterminated_string, start);
            switch (c) {
                '\'' => {
                    const s = try p.a.dupe(u8, p.src[begin..p.pos]);
                    p.pos += 1;
                    return s;
                },
                '\n', '\r' => return p.fail(.unterminated_string, start),
                else => {
                    try p.plain(c);
                    p.pos += 1;
                },
            }
        }
    }

    fn multiLineLiteral(p: *Parser, start: usize) Error![]const u8 {
        p.pos += 3;
        _ = try p.newline();
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            const c = p.peek() orelse return p.fail(.unterminated_string, start);
            if (try p.newline()) {
                try out.append(p.a, '\n');
            } else if (c == '\'') {
                if (try p.closeQuotes(&out, '\'')) return out.items;
            } else {
                try p.plain(c);
                try out.append(p.a, c);
                p.pos += 1;
            }
        }
    }
};

/// Whether `s` starts with a date's shape, four digits and a hyphen: how a date-time is told from a number.
fn isDateAt(s: []const u8) bool {
    if (s.len < 5 or s[4] != '-') return false;
    for (s[0..4]) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

/// The value of the `n` decimal digits of `s` at `at`, or null when `s` holds no `n` digits there.
fn digitsAt(s: []const u8, at: usize, n: usize) ?u32 {
    if (at + n > s.len) return null;
    var v: u32 = 0;
    for (s[at .. at + n]) |c| {
        if (!std.ascii.isDigit(c)) return null;
        v = v * 10 + (c - '0');
    }
    return v;
}

fn daysInMonth(year: u32, month: u32) u32 {
    return switch (month) {
        2 => if (year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)) 29 else 28,
        4, 6, 9, 11 => 30,
        else => 31,
    };
}

/// The kind of the date-time `s` spells (RFC 3339, with TOML's local forms and a space allowed between date and time), or null when it is
/// not one or a field is out of range.
fn datetimeKind(s: []const u8) ?Datetime.Kind {
    var i: usize = 0;
    var has_date = false;
    if (s.len >= 5 and s[4] == '-') {
        const year = digitsAt(s, 0, 4) orelse return null;
        if (s.len < 10 or s[7] != '-') return null;
        const month = digitsAt(s, 5, 2) orelse return null;
        const day = digitsAt(s, 8, 2) orelse return null;
        if (month < 1 or month > 12 or day < 1 or day > daysInMonth(year, month)) return null;
        if (s.len == 10) return .local_date;
        if (std.mem.indexOfScalar(u8, "Tt ", s[10]) == null) return null;
        i = 11;
        has_date = true;
    }
    const hour = digitsAt(s, i, 2) orelse return null;
    const minute = digitsAt(s, i + 3, 2) orelse return null;
    const second = digitsAt(s, i + 6, 2) orelse return null;
    if (s[i + 2] != ':' or s[i + 5] != ':' or hour > 23 or minute > 59 or second > 60) return null;
    i += 8;
    if (i < s.len and s[i] == '.') {
        const first = i + 1;
        i = first;
        while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        if (i == first) return null;
    }
    if (i == s.len) return if (has_date) .local_datetime else .local_time;
    if (!has_date) return null;
    const rest = s[i..];
    if (rest.len == 1 and (rest[0] == 'Z' or rest[0] == 'z')) return .offset_datetime;
    if (rest.len != 6 or (rest[0] != '+' and rest[0] != '-') or rest[3] != ':') return null;
    const oh = digitsAt(rest, 1, 2) orelse return null;
    const om = digitsAt(rest, 4, 2) orelse return null;
    if (oh > 23 or om > 59) return null;
    return .offset_datetime;
}

/// Every underscore of `s` stands between two digits of `radix`.
fn underscoresBetweenDigits(s: []const u8, radix: u8) bool {
    for (s, 0..) |c, i| {
        if (c != '_') continue;
        if (i == 0 or i + 1 == s.len) return false;
        _ = std.fmt.charToDigit(s[i - 1], radix) catch return false;
        _ = std.fmt.charToDigit(s[i + 1], radix) catch return false;
    }
    return true;
}
