//! The parser's behaviour on inputs written for one rule each: the failures a corpus case could hide behind another, the limits, the line
//! and column of a failure, the work a long string takes, and every allocation failing in turn.

const std = @import("std");
const toml = @import("toml.zig");
const t = std.testing;

/// The failure `src` parses to under `options`; a parse that succeeds fails the test.
fn failureWith(src: []const u8, options: toml.Options) !toml.Failure {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var report: toml.Report = .{};
    if (toml.parse(arena.allocator(), src, options, &report)) |_| {
        std.debug.print("parsed, expected a failure: {s}\n", .{src});
        return error.TestUnexpectedSuccess;
    } else |e| try t.expectEqual(error.InvalidToml, e);
    return report.failure.?;
}

fn expectClass(src: []const u8, class: toml.Class) !void {
    errdefer std.debug.print("source: {s}\n", .{src});
    const f = try failureWith(src, .{});
    try t.expectEqual(class, f.class);
}

fn expectAt(src: []const u8, class: toml.Class, line: u32, column: u32) !void {
    errdefer std.debug.print("source: {s}\n", .{src});
    const f = try failureWith(src, .{});
    try t.expectEqual(toml.Failure{ .class = class, .line = line, .column = column }, f);
}

fn parseOk(arena: std.mem.Allocator, src: []const u8) !*toml.Table {
    var report: toml.Report = .{};
    return toml.parse(arena, src, .{}, &report) catch |e| {
        std.debug.print("{s} ({any}) for: {s}\n", .{ @errorName(e), report.failure, src });
        return e;
    };
}

test "duplicate key is refused, and the first value is not replaced by the last" {
    try expectAt("a = 1\nb = 2\na = 3\n", .duplicate_key, 3, 1);
    try expectAt("x.a = 1\nx.a = 2\n", .duplicate_key, 2, 3);
    try expectAt("t = { a = 1, a = 2 }\n", .duplicate_key, 1, 14);
    try expectAt("[s]\nk = 'x'\n\"k\" = 'y'\n", .duplicate_key, 3, 1);
}

test "redefined table is refused" {
    try expectAt("[a]\nx = 1\n\n[a]\ny = 2\n", .table_redefined, 4, 2);
    try expectAt("[a.b]\n[a]\n[a]\n", .table_redefined, 3, 2);
    // A table dotted keys created is not defined again by a header, and a header's table is not added to by dotted keys from its parent.
    try expectAt("[a]\nb.c = 1\n[a.b]\n", .table_redefined, 3, 4);
    try expectAt("[a.b.c]\n[a]\nb.d = 1\n", .table_redefined, 3, 1);
    // An inline table is complete when it closes.
    try expectAt("a = {}\n[a]\n", .table_redefined, 2, 2);
    try expectAt("a = { b = 1 }\n[a.c]\n", .table_redefined, 2, 2);
    try expectAt("a = { b = 1 }\na.c = 2\n", .table_redefined, 2, 1);
    try expectAt("a = { b = {}, b.c = 1 }\n", .table_redefined, 1, 15);
}

test "integer overflow is refused, and the extremes of i64 are not" {
    try expectAt("a = 9223372036854775808\n", .integer_overflow, 1, 5);
    try expectClass("a = -9223372036854775809\n", .integer_overflow);
    try expectClass("a = 0x8000000000000000\n", .integer_overflow);
    // Past u64: a carry out of the last addition, and out of a multiplication.
    try expectClass("a = 18446744073709551616\n", .integer_overflow);
    try expectClass("a = 184467440737095516150\n", .integer_overflow);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const root = try parseOk(arena.allocator(), "max = 9223372036854775807\nmin = -9223372036854775808\nhex = 0x7FFF_ffff_FFFF_FFFF\n");
    try t.expectEqual(std.math.maxInt(i64), root.get("max").?.integer);
    try t.expectEqual(std.math.minInt(i64), root.get("min").?.integer);
    try t.expectEqual(std.math.maxInt(i64), root.get("hex").?.integer);
}

/// A document holding one string of `n` bytes, each `fill`, between `open` and `close`.
fn longString(gpa: std.mem.Allocator, open: []const u8, fill: u8, n: usize, close: []const u8) ![]u8 {
    const src = try gpa.alloc(u8, 4 + open.len + n + close.len);
    @memcpy(src[0..4], "s = ");
    @memcpy(src[4..][0..open.len], open);
    @memset(src[4 + open.len ..][0..n], fill);
    @memcpy(src[4 + open.len + n ..], close);
    return src;
}

fn stepsFor(src: []const u8, want_len: usize) !u64 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var report: toml.Report = .{};
    const root = try toml.parse(arena.allocator(), src, .{}, &report);
    try t.expectEqual(want_len, root.get("s").?.string.len);
    return report.steps;
}

test "a 1 MiB string parses in a number of steps linear in its length" {
    const mib = 1024 * 1024;
    const shapes = [_]struct { open: []const u8, close: []const u8 }{
        .{ .open = "\"", .close = "\"" },
        .{ .open = "'", .close = "'" },
        .{ .open = "\"\"\"\n", .close = "\"\"\"" },
        .{ .open = "'''\n", .close = "'''" },
    };
    for (shapes) |shape| {
        const one = try longString(t.allocator, shape.open, 'x', mib, shape.close);
        defer t.allocator.free(one);
        const two = try longString(t.allocator, shape.open, 'x', 2 * mib, shape.close);
        defer t.allocator.free(two);
        const steps_one = try stepsFor(one, mib);
        const steps_two = try stepsFor(two, 2 * mib);
        // A few steps a byte, and twice the bytes take twice the steps: a parse that went back over the string for each byte would take
        // about a million times more.
        try t.expect(steps_one <= 4 * one.len);
        try t.expect(steps_two <= 2 * steps_one + 64);
    }
}

test "unterminated string reports the line and column of its start" {
    try expectAt("a = 1\nb = \"abc\nc = 2\n", .unterminated_string, 2, 5);
    try expectAt("a = \"abc", .unterminated_string, 1, 5);
    try expectAt("a = 1\nb = \"\"\"abc\n\ndef\n", .unterminated_string, 2, 5);
    try expectAt("\n\nx = '''a\nb", .unterminated_string, 3, 5);
    try expectAt("x = 'abc\n'", .unterminated_string, 1, 5);
    try expectAt("x = 'abc", .unterminated_string, 1, 5);
    try expectAt("x = \"abc\r\n\"", .unterminated_string, 1, 5);
    try expectAt("x = 'abc\r\n'", .unterminated_string, 1, 5);
}

test "a column counts characters, not bytes, and a line starts after each line feed" {
    try expectAt("a = \"\u{e9}\"\nb = \"\u{e9}\" \u{e9}\n", .expected_newline, 2, 9);
    try expectAt("a = 1\nb = \"\xff\"\n", .invalid_utf8, 2, 6);
}

test "every failure class has its fixed message" {
    const want = [_]struct { toml.Class, []const u8 }{
        .{ .too_large, "the document is longer than the size limit" },
        .{ .too_deep, "tables and arrays nest deeper than the depth limit" },
        .{ .invalid_utf8, "the document is not valid UTF-8" },
        .{ .control_character, "a control character is not allowed here" },
        .{ .bare_carriage_return, "a carriage return is not followed by a line feed" },
        .{ .expected_key, "expected a key" },
        .{ .expected_equals, "expected `=` after a key" },
        .{ .expected_value, "expected a value" },
        .{ .expected_newline, "expected the end of the line" },
        .{ .expected_bracket, "expected `]` to close a table header" },
        .{ .expected_comma, "expected `,` or the end of an array or inline table" },
        .{ .unterminated_string, "a string is not closed" },
        .{ .invalid_escape, "an escape sequence is not valid" },
        .{ .invalid_integer, "an integer is not valid" },
        .{ .integer_overflow, "an integer does not fit in 64 bits" },
        .{ .invalid_float, "a float is not valid" },
        .{ .invalid_datetime, "a date or time is not valid" },
        .{ .duplicate_key, "a key is defined twice" },
        .{ .table_redefined, "a table is defined twice, or added to after it was complete" },
        .{ .not_a_table, "a key used as a table holds another value" },
    };
    try t.expectEqual(std.enums.values(toml.Class).len, want.len);
    for (want) |w| try t.expectEqualStrings(w[1], w[0].message());
}

test "the size limit refuses a longer document before reading it" {
    const f = try failureWith("a = 1\n", .{ .max_bytes = 5 });
    try t.expectEqual(toml.Failure{ .class = .too_large, .line = 1, .column = 1 }, f);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var report: toml.Report = .{};
    _ = try toml.parse(arena.allocator(), "a = 1\n", .{ .max_bytes = 6 }, &report);
}

test "the depth limit refuses tables and arrays nested past it, and admits them at it" {
    const too_deep = [_]struct { []const u8, u32 }{
        .{ "[a.b]\n", 1 },
        .{ "[[a]]\n", 1 },
        .{ "[[a]]\n[a.b]\n", 2 },
        .{ "a.b.c = 1\n", 1 },
        .{ "a = [[1]]\n", 1 },
        .{ "a = { b = {} }\n", 1 },
        .{ "[a]\nb = [1]\n", 1 },
    };
    for (too_deep) |c| {
        errdefer std.debug.print("source: {s}\n", .{c[0]});
        const f = try failureWith(c[0], .{ .max_depth = c[1] });
        try t.expectEqual(toml.Class.too_deep, f.class);
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var report: toml.Report = .{};
        _ = try toml.parse(arena.allocator(), c[0], .{ .max_depth = c[1] + 1 }, &report);
    }
}

test "malformed UTF-8 is refused where it starts" {
    try expectAt("a = \"\xff\"", .invalid_utf8, 1, 6);
    try expectAt("a = \"\xe2\x82\"", .invalid_utf8, 1, 6);
    try expectAt("# \xe2\x82", .invalid_utf8, 1, 3);
    try expectAt("a = \"\xc0\x80\"", .invalid_utf8, 1, 6);
    try expectAt("a = \"\xed\xa0\x80\"", .invalid_utf8, 1, 6);
    try expectAt("a = \"\xf4\x90\x80\x80\"", .invalid_utf8, 1, 6);
}

test "control characters and lone carriage returns are refused" {
    try expectAt("# a\x01\n", .control_character, 1, 4);
    try expectClass("a = \"\x01\"", .control_character);
    try expectClass("a = '\x7f'", .control_character);
    try expectClass("a = \"\"\"\x00\"\"\"", .control_character);
    try expectClass("a = '''\x1f'''", .control_character);
    try expectAt("a = 1\r", .bare_carriage_return, 1, 6);
    try expectClass("\r", .bare_carriage_return);
    try expectClass("# c\rx", .bare_carriage_return);
    try expectClass("a = [\r]", .bare_carriage_return);
    try expectClass("a = \"\"\"\rx\"\"\"", .bare_carriage_return);
    try expectClass("a = '''x\ry'''", .bare_carriage_return);
    try expectClass("a = \"\"\"x\\  \r \"\"\"", .bare_carriage_return);
}

test "malformed keys, headers and separators are refused by class" {
    const cases = [_]struct { []const u8, toml.Class }{
        .{ "= 1", .expected_key },
        .{ "a. = 1", .expected_key },
        .{ ".a = 1", .expected_key },
        .{ "[]", .expected_key },
        .{ "a = {,}", .expected_key },
        .{ "a = { b = 1, }", .expected_key },
        .{ "a 1", .expected_equals },
        .{ "a", .expected_equals },
        .{ "\"a\"\"b\" = 1", .expected_equals },
        .{ "a = ", .expected_value },
        .{ "a = @", .expected_value },
        .{ "a = tru", .expected_value },
        .{ "a = fals", .expected_value },
        .{ "a = [,]", .expected_value },
        .{ "a = .5", .expected_value },
        .{ "a = 1 b = 2", .expected_newline },
        .{ "[a] b", .expected_newline },
        .{ "a = 'x' y", .expected_newline },
        .{ "[a", .expected_bracket },
        .{ "[[a]", .expected_bracket },
        .{ "[[a] ]", .expected_bracket },
        .{ "[a b]", .expected_bracket },
        .{ "a = [1 2]", .expected_comma },
        .{ "a = [1", .expected_comma },
        .{ "a = { b = 1 c = 2 }", .expected_comma },
        .{ "a = { b = 1", .expected_comma },
        .{ "a = { b = 1\n}", .expected_comma },
        .{ "a = 1\n[a]\n", .duplicate_key },
        .{ "a = []\n[[a]]\n", .duplicate_key },
        .{ "a = 1\n[[a]]\n", .duplicate_key },
        .{ "[[a]]\n[a]\n", .duplicate_key },
        .{ "[a]\n[[a]]\n", .duplicate_key },
        .{ "a = 1\n[a.b]\n", .not_a_table },
        .{ "a = []\n[a.b]\n", .not_a_table },
        .{ "a = 1\na.b = 2\n", .not_a_table },
        .{ "a = {}\n[a.b]\n", .table_redefined },
        // The document ends where more was due.
        .{ "[", .expected_key },
        .{ "a.", .expected_key },
        .{ "a = {", .expected_key },
        .{ "a = [", .expected_value },
        .{ "'a", .unterminated_string },
        .{ "a = '''x", .unterminated_string },
        .{ "a = \"\"\"x", .unterminated_string },
        .{ "a = 1:2", .invalid_datetime },
        .{ "a = 1e.5", .invalid_float },
        // A lone carriage return after a comment at the end, after an array element, and after an opening `'''`.
        .{ "# c\r", .bare_carriage_return },
        .{ "a = [1\r]", .bare_carriage_return },
        .{ "a = '''\rx'''", .bare_carriage_return },
    };
    for (cases) |c| try expectClass(c[0], c[1]);
}

test "malformed escapes are refused" {
    const cases = [_][]const u8{
        "a = \"\\x41\"",
        "a = \"\\",
        "a = \"\\u12\"",
        "a = \"\\u00",
        "a = \"\\u12G4\"",
        "a = \"\\UFFFFFFFF\"",
        "a = \"\\U00110000\"",
        "a = \"\\uD800\"",
        "a = \"\"\"\\ x\"\"\"",
        "a = \"\"\"\\",
    };
    for (cases) |c| try expectClass(c, .invalid_escape);
}

test "malformed integers and floats are refused" {
    const integers = [_][]const u8{
        "a = +",  "a = 01",  "a = 1__2", "a = -_1",  "a = 1_",   "a = +0x1", "a = 0x",
        "a = 0xG", "a = 0b2", "a = 0o8",  "a = 1a",  "a = 0X1",  "a = 0x_1", "a = -0o7",
        "a = 1+2", "a = no",  "a = in_f",
    };
    for (integers) |c| try expectClass(c, .invalid_integer);
    const floats = [_][]const u8{
        "a = 1.",    "a = +.5", "a = 01.5", "a = 1._5",  "a = 1e",  "a = 1.5e", "a = 1e+",
        "a = 1.2.3", "a = 1e5.5", "a = 1e5+5", "a = -e5", "a = 1x.5", "a = 1_.5", "a = 1.e5",
    };
    for (floats) |c| try expectClass(c, .invalid_float);
}

test "malformed dates and times are refused" {
    const cases = [_][]const u8{
        "a = 2027-13-01",             "a = 2027-00-01",             "a = 2027-12-00",            "a = 2026-12-32",
        "a = 2027-02-29",             "a = 2100-02-29",             "a = 2027-04-31",            "a = 2026-12-1",
        "a = 2026-123-1",             "a = 2026-ab-01",             "a = 2026-12-ab",            "a = 2026-12-01X07:32:00",
        "a = 2026-12-01T07",          "a = 2026-12-01Tab:32:00",    "a = 07:32",                 "a = 07x32:00",
        "a = 07:32x00",               "a = 24:00:00",               "a = 07:60:00",              "a = 07:32:61",
        "a = 07:32:00.",              "a = 07:32:00Z",              "a = 2026-12-01T07:32:00+0500", "a = 2026-12-01T07:32:00X05:00",
        "a = 2026-12-01T07:32:00+05x00", "a = 2026-12-01T07:32:00+ab:00", "a = 2026-12-01T07:32:00+05:ab", "a = 2026-12-01T07:32:00+24:00",
        "a = 2026-12-01T07:32:00+05:60", "a = +999-01:00",          "a = 2026-12-01 07:32",      "a = 2026-12-01T07:32:00Zz",
    };
    for (cases) |c| try expectClass(c, .invalid_datetime);
}

test "every shape of value parses to its value" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const src =
        \\# a comment
        \\int = [0, +1, -2, 1_000, 0xdead_BEEF, 0o755, 0b1101, -0]
        \\flt = [1.5, -0.25, 1e3, 2E-2, 6.02_2e2_3, +inf, -inf, inf, nan, -nan, 0e0, 0.0]
        \\bool = [true, false]
        \\dt = [2026-12-01T07:32:00Z, 2026-12-01t07:32:00.25+05:30, 2026-12-01 07:32:00z, 2026-12-01T07:32:00, 2026-12-01, 07:32:00.5, 2028-02-29, 2400-02-29, 2026-12-01T23:59:60-00:00, 2027-06-30, 2027-01-31]
        \\str = ["tab\there", 'lit\n', "\b\f\r\"\\\u00e9\U0001F600", """
        \\multi ""
        \\line""", '''
        \\''lit''multi
        \\''', """a \
        \\
        \\    b""", """""quoted""""", '''''q''''', """x\
        \\  """, "\u0000"]
        \\"quoted key" . 'lit key' . bare-key_1 = 1 # trailing comment
        \\inline = { a = 1, b.c = [ { d = 2 } ], e = {} }
        \\nested = [ [ 1, 2 ], [ ], [ # comment
        \\  3, # comment
        \\
        \\], ]
        \\[t . "u"]
        \\[t]
        \\x = 1
        \\[[aot]]
        \\[aot.sub]
        \\[[aot.list]]
        \\[[aot]]
        \\[t.u.v]
        \\
    ;
    const root = try parseOk(arena.allocator(), src);
    const ints = root.get("int").?.array.items.items;
    const want_ints = [_]i64{ 0, 1, -2, 1000, 0xdeadbeef, 0o755, 0b1101, 0 };
    for (want_ints, ints) |w, v| try t.expectEqual(w, v.integer);
    const flts = root.get("flt").?.array.items.items;
    const want_flts = [_]f64{ 1.5, -0.25, 1e3, 2e-2, 6.022e23, std.math.inf(f64), -std.math.inf(f64), std.math.inf(f64) };
    for (want_flts, flts[0..want_flts.len]) |w, v| try t.expectEqual(w, v.float);
    try t.expect(std.math.isNan(flts[8].float));
    try t.expect(std.math.isNan(flts[9].float));
    try t.expectEqual(@as(f64, 0), flts[10].float);
    try t.expectEqual(true, root.get("bool").?.array.items.items[0].boolean);
    try t.expectEqual(false, root.get("bool").?.array.items.items[1].boolean);
    const dts = root.get("dt").?.array.items.items;
    const want_dts = [_]toml.Datetime{
        .{ .kind = .offset_datetime, .text = "2026-12-01T07:32:00Z" },
        .{ .kind = .offset_datetime, .text = "2026-12-01T07:32:00.25+05:30" },
        .{ .kind = .offset_datetime, .text = "2026-12-01T07:32:00Z" },
        .{ .kind = .local_datetime, .text = "2026-12-01T07:32:00" },
        .{ .kind = .local_date, .text = "2026-12-01" },
        .{ .kind = .local_time, .text = "07:32:00.5" },
        .{ .kind = .local_date, .text = "2028-02-29" },
        .{ .kind = .local_date, .text = "2400-02-29" },
        .{ .kind = .offset_datetime, .text = "2026-12-01T23:59:60-00:00" },
        .{ .kind = .local_date, .text = "2027-06-30" },
        .{ .kind = .local_date, .text = "2027-01-31" },
    };
    try t.expectEqual(want_dts.len, dts.len);
    for (want_dts, dts) |w, v| {
        try t.expectEqual(w.kind, v.datetime.kind);
        try t.expectEqualStrings(w.text, v.datetime.text);
    }
    const strs = root.get("str").?.array.items.items;
    const want_strs = [_][]const u8{
        "tab\there",
        "lit\\n",
        "\x08\x0c\r\"\\\u{e9}\u{1F600}",
        "multi \"\"\nline",
        "''lit''multi\n",
        "a b",
        "\"\"quoted\"\"",
        "''q''",
        "x",
        "\x00",
    };
    try t.expectEqual(want_strs.len, strs.len);
    for (want_strs, strs) |w, v| try t.expectEqualStrings(w, v.string);
    try t.expectEqual(@as(i64, 1), root.get("quoted key").?.table.get("lit key").?.table.get("bare-key_1").?.integer);
    const inl = root.get("inline").?.table;
    try t.expectEqual(toml.Origin.inline_table, inl.origin);
    try t.expectEqual(@as(i64, 2), inl.get("b").?.table.get("c").?.array.items.items[0].table.get("d").?.integer);
    try t.expectEqual(@as(usize, 0), inl.get("e").?.table.count());
    const nested = root.get("nested").?.array.items.items;
    try t.expectEqual(@as(usize, 3), nested.len);
    try t.expectEqual(@as(i64, 3), nested[2].array.items.items[0].integer);
    const tt = root.get("t").?.table;
    try t.expectEqual(@as(i64, 1), tt.get("x").?.integer);
    try t.expect(tt.get("u").?.table.get("v") != null);
    const aot = root.get("aot").?.array;
    try t.expect(aot.of_tables);
    try t.expectEqual(@as(usize, 2), aot.items.items.len);
    try t.expect(aot.items.items[0].table.get("sub") != null);
    try t.expectEqual(@as(usize, 1), aot.items.items[0].table.get("list").?.array.items.items.len);
    try t.expectEqual(@as(usize, 0), aot.items.items[1].table.count());
    try t.expect(root.get("missing") == null);
}

test "line endings: CR LF ends a line, and a multi-line string's CR LF reads as LF" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const root = try parseOk(arena.allocator(), "a = 1\r\n# c\r\nb = \"\"\"\r\nx\r\ny\"\"\"\r\nc = '''\r\nz\r\n'''\r\nd = \"\"\"\\\r\n  w\"\"\"\r\n\r\n");
    try t.expectEqualStrings("x\ny", root.get("b").?.string);
    try t.expectEqualStrings("z\n", root.get("c").?.string);
    try t.expectEqualStrings("w", root.get("d").?.string);
    // A date followed by a space at the end of the document is a date, not the start of a date-time.
    const date = try parseOk(arena.allocator(), "a = 2026-12-01 ");
    try t.expectEqualStrings("2026-12-01", date.get("a").?.datetime.text);
}

test "a failed allocation anywhere in a parse is reported as out of memory" {
    const src =
        \\a = "x"
        \\b = "\n"
        \\c = "\u00e9"
        \\d = """
        \\
        \\x"""
        \\e = """x"""
        \\f = """"x"""
        \\g = """\tx"""
        \\h = '''
        \\
        \\x'''
        \\i = '''x'''
        \\j = ''''x'''
        \\k = 'x'
        \\l = [1.5_0, 2026-12-01, { m = 1 }, [true]]
        \\n.o.p = 1
        \\"q" = 1
        \\[r.s]
        \\[[u.v]]
        \\[[u.v]]
        \\w = 1
        \\[[y]]
        \\[[y]]
        \\[[y]]
        \\[[y]]
        \\[[y]]
        \\[[y]]
        \\[[y]]
        \\[[y]]
        \\
    ;
    // Eight elements outgrow the first capacity of an array, so appending to an array of tables that exists allocates too.
    var failures: usize = 0;
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        var report: toml.Report = .{};
        if (toml.parse(failing.allocator(), src, .{}, &report)) |_| {
            break;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
            failures += 1;
        }
    }
    try t.expect(failures > 20);
}

test "every key and every table holds the line it was defined on, and a key put by hand holds line 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try parseOk(a,
        \\top = 1
        \\
        \\[a.b]
        \\x = "one"
        \\y = { z = 2, w = 0 }
        \\w = [
        \\    { v = 3 },
        \\  ]
        \\d.e = 4
        \\
        \\[[list]]
        \\k = 5
        \\[[list]]
        \\k = 6
        \\
        \\[a]
        \\later = 7
        \\
    );
    try t.expectEqual(@as(u32, 0), root.line);
    try t.expectEqual(@as(?u32, 1), root.lineOf("top"));
    try t.expectEqual(@as(?u32, null), root.lineOf("missing"));
    // `a` was first named by `[a.b]` on line 3; `[a]` on line 16 defines it and holds that line as the table's own.
    try t.expectEqual(@as(?u32, 3), root.lineOf("a"));
    const a_table = root.get("a").?.table;
    try t.expectEqual(@as(u32, 16), a_table.line);
    try t.expectEqual(@as(?u32, 17), a_table.lineOf("later"));
    const b = a_table.get("b").?.table;
    try t.expectEqual(@as(u32, 3), b.line);
    try t.expectEqual(@as(?u32, 4), b.lineOf("x"));
    try t.expectEqual(@as(?u32, 5), b.lineOf("y"));
    const y = b.get("y").?.table;
    try t.expectEqual(@as(u32, 5), y.line);
    try t.expectEqual(@as(?u32, 5), y.lineOf("z"));
    try t.expectEqual(@as(?u32, 5), y.lineOf("w"));
    try t.expectEqual(@as(?u32, 6), b.lineOf("w"));
    // An inline table inside an array holds the line of its brace, not of the array's key.
    try t.expectEqual(@as(u32, 7), b.get("w").?.array.items.items[0].table.line);
    try t.expectEqual(@as(?u32, 7), b.get("w").?.array.items.items[0].table.lineOf("v"));
    try t.expectEqual(@as(?u32, 9), b.lineOf("d"));
    try t.expectEqual(@as(u32, 9), b.get("d").?.table.line);
    try t.expectEqual(@as(?u32, 9), b.get("d").?.table.lineOf("e"));
    try t.expectEqual(@as(?u32, 11), root.lineOf("list"));
    const list = root.get("list").?.array.items.items;
    try t.expectEqual(@as(u32, 11), list[0].table.line);
    try t.expectEqual(@as(?u32, 12), list[0].table.lineOf("k"));
    try t.expectEqual(@as(u32, 13), list[1].table.line);
    try t.expectEqual(@as(?u32, 14), list[1].table.lineOf("k"));

    var by_hand: toml.Table = .{};
    try t.expect(try by_hand.put(a, "k", .{ .integer = 1 }));
    try t.expectEqual(@as(?u32, 0), by_hand.lineOf("k"));
    try t.expectEqual(@as(u32, 0), by_hand.line);
}

test "lines count CR LF line ends once each" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const root = try parseOk(arena.allocator(), "a = 1\r\n\r\n[t]\r\nb = '''\r\nx\r\n'''\r\nc = 2\r\n");
    try t.expectEqual(@as(?u32, 1), root.lineOf("a"));
    try t.expectEqual(@as(u32, 3), root.get("t").?.table.line);
    try t.expectEqual(@as(?u32, 4), root.get("t").?.table.lineOf("b"));
    try t.expectEqual(@as(?u32, 7), root.get("t").?.table.lineOf("c"));
}

test "every element of an array holds the line it starts on, and one appended by hand holds line 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try parseOk(a,
        \\one = [1, 2]
        \\many = [
        \\  "x", # a comment
        \\
        \\  [
        \\    3,
        \\    { k = 4 },
        \\  ],
        \\  """
        \\y""",
        \\  5,
        \\]
        \\[[list]]
        \\[[list]]
        \\
    );
    const one = root.get("one").?.array;
    try t.expectEqualSlices(u32, &.{ 1, 1 }, one.lines.items);
    // An element is at the line it starts on: after a comment and an empty line, a nested array, a multi-line string.
    const many = root.get("many").?.array;
    try t.expectEqualSlices(u32, &.{ 3, 5, 9, 11 }, many.lines.items);
    try t.expectEqualSlices(u32, &.{ 6, 7 }, many.items.items[1].array.lines.items);
    // An element of an array of tables is at its header.
    try t.expectEqualSlices(u32, &.{ 13, 14 }, root.get("list").?.array.lines.items);
    // CR LF ends a line once.
    const crlf = try parseOk(a, "a = [\r\n1,\r\n\r\n2]\r\n");
    try t.expectEqualSlices(u32, &.{ 2, 4 }, crlf.get("a").?.array.lines.items);

    var by_hand: toml.Array = .{};
    try by_hand.append(a, .{ .integer = 1 });
    try by_hand.appendAt(a, .{ .integer = 2 }, 9);
    try t.expectEqualSlices(u32, &.{ 0, 9 }, by_hand.lines.items);
}
