//! toml.zig: the refusal fixtures and the check that every code has one, tierstore's docs.toml as a tree with its lines and in another
//! order, the limits (a deep nesting, a big file), every prefix of a file, the code of each class of the parser, dates wherever they stand,
//! and every allocation failing in turn.
//!
//! The fixtures are in testdata/toml (tools/docs/docblocks/BUCK copies the directory to `toml/` of BUILDRULES_TEST_WORK, the directory the
//! build rule hands a test; docblocks itself reads no environment variable): `refused/<code>/docs.toml` with one defect and the report it
//! gives, `expect.json`, written by hand; `tierstore/docs.toml`, the same in another order (`reordered.toml`) and its tree (`tree.txt`).

const std = @import("std");
const toml = @import("toml");
const docs = @import("toml.zig");
const report = @import("report.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, "toml", sub });
}

fn fixture(a: Allocator, sub: []const u8) ![]u8 {
    return std.fs.cwd().readFileAlloc(a, try work(a, sub), 1 << 20);
}

fn expectDoc(got: docs.Read) !docs.Doc {
    return switch (got) {
        .doc => |d| d,
        .refused => |r| {
            for (r) |x| std.debug.print("{d}:{s}: {s}\n", .{ x.line, x.code, x.message });
            return error.Refused;
        },
    };
}

fn expectRefused(got: docs.Read) ![]report.Refusal {
    return switch (got) {
        .doc => error.NotRefused,
        .refused => |r| r,
    };
}

/// The one refusal `src` gives, as `code`, `line` and `message`.
fn expectOne(src: []const u8, limits: docs.Limits, code: docs.Code, line: u32, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try expectRefused(try docs.read(arena.allocator(), "docs.toml", src, limits));
    try t.expectEqual(@as(usize, 1), r.len);
    try t.expectEqualStrings("docs.toml", r[0].file);
    try t.expectEqualStrings(@tagName(code), r[0].code);
    try t.expectEqual(line, r[0].line);
    try t.expectEqualStrings(message, r[0].message);
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// What is wrong with the fixture directories in `dir`: a line for each code with no directory, in the order of `Code`, then one for
/// each directory that is no code, in byte order. Empty when each code has a directory and each directory is a code.
fn fixtureGaps(a: Allocator, dir: std.fs.Dir) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (std.enums.values(docs.Code)) |code| {
        dir.access(@tagName(code), .{}) catch |e| switch (e) {
            error.FileNotFound => try out.print(a, "{s}: no fixture directory\n", .{@tagName(code)}),
            else => return e,
        };
    }
    var stray: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |entry| {
        if (std.meta.stringToEnum(docs.Code, entry.name) == null) try stray.append(a, try a.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, stray.items, {}, lessThan);
    for (stray.items) |name| try out.print(a, "{s}: a fixture directory of no code\n", .{name});
    return out.items;
}

test "toml_every_code_has_a_fixture" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dir = try std.fs.cwd().openDir(try work(a, "refused"), .{ .iterate = true });
    defer dir.close();
    try t.expectEqualStrings("", try fixtureGaps(a, dir));
}

test "toml_every_code_has_a_fixture names a code whose directory is gone and a directory of no code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for (std.enums.values(docs.Code)) |code| {
        if (code != .@"toml-date") try tmp.dir.makeDir(@tagName(code));
    }
    try tmp.dir.makeDir("toml-old");
    try t.expectEqualStrings("toml-date: no fixture directory\ntoml-old: a fixture directory of no code\n", try fixtureGaps(a, tmp.dir));
}

test "toml_fixtures_refuse_as_expect_json: each fixture gives its expect.json, and only its own code" {
    for (std.enums.values(docs.Code)) |code| {
        errdefer std.debug.print("fixture: {s}\n", .{@tagName(code)});
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const dir = try std.fmt.allocPrint(a, "refused/{s}/", .{@tagName(code)});
        const src = try fixture(a, try std.mem.concat(a, u8, &.{ dir, "docs.toml" }));
        const want = try fixture(a, try std.mem.concat(a, u8, &.{ dir, "expect.json" }));
        const refusals = try expectRefused(try docs.read(a, "docs.toml", src, .{}));
        for (refusals) |r| try t.expectEqualStrings(@tagName(code), r.code);
        try t.expectEqualStrings(want, try report.render(a, refusals));
    }
}

/// The tree of `doc`, a line per value: `<path> = <value>`, then ` @<key line>:<value line>` for a key of a table or ` @<line>` for an
/// element of an array when `with_lines`. A table or an array is written `table` or `array`, then its keys (in byte order) or elements
/// below it. A string is written between double quotes as it is, a float with `{d}`, a date or time as its text.
fn dump(a: Allocator, doc: docs.Doc, with_lines: bool) ![]const u8 {
    var d: Dumper = .{ .a = a, .lines = doc.lines, .with_lines = with_lines };
    try d.table("", doc.root);
    return d.out.items;
}

const Dumper = struct {
    a: Allocator,
    lines: *const toml.Lines,
    with_lines: bool,
    out: std.ArrayList(u8) = .empty,

    fn keyBefore(tab: *const toml.Table, x: usize, y: usize) bool {
        return std.mem.lessThan(u8, tab.keys.items[x], tab.keys.items[y]);
    }

    fn table(d: *Dumper, prefix: []const u8, tab: *const toml.Table) !void {
        const order = try d.a.alloc(usize, tab.count());
        for (order, 0..) |*o, i| o.* = i;
        std.mem.sort(usize, order, tab, keyBefore);
        for (order) |i| {
            const key = tab.keys.items[i];
            const path = if (prefix.len == 0) key else try std.fmt.allocPrint(d.a, "{s}.{s}", .{ prefix, key });
            const place = d.lines.entry(tab, i) orelse return error.NoLine;
            try d.value(path, tab.values.items[i], try std.fmt.allocPrint(d.a, " @{d}:{d}", .{ place.key, place.value }));
        }
    }

    fn value(d: *Dumper, path: []const u8, v: toml.Value, at: []const u8) anyerror!void {
        try d.out.print(d.a, "{s} = ", .{path});
        switch (v) {
            .string => |s| try d.out.print(d.a, "\"{s}\"", .{s}),
            .integer => |n| try d.out.print(d.a, "{d}", .{n}),
            .float => |x| try d.out.print(d.a, "{d}", .{x}),
            .boolean => |b| try d.out.appendSlice(d.a, if (b) "true" else "false"),
            .datetime => |dt| try d.out.appendSlice(d.a, dt.text),
            .table => try d.out.appendSlice(d.a, "table"),
            .array => try d.out.appendSlice(d.a, "array"),
        }
        if (d.with_lines) try d.out.appendSlice(d.a, at);
        try d.out.append(d.a, '\n');
        switch (v) {
            .table => |tab| try d.table(path, tab),
            .array => |arr| for (arr.items.items, 0..) |element, i| {
                const line = d.lines.element(arr, i) orelse return error.NoLine;
                try d.value(try std.fmt.allocPrint(d.a, "{s}[{d}]", .{ path, i }), element, try std.fmt.allocPrint(d.a, " @{d}", .{line}));
            },
            else => {},
        }
    }
};

test "toml_tierstore_tree_and_lines: tierstore's docs.toml is not refused, and its tree and lines are tree.txt" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try expectDoc(try docs.read(a, "docs.toml", try fixture(a, "tierstore/docs.toml"), .{}));
    try t.expectEqualStrings(try fixture(a, "tierstore/tree.txt"), try dump(a, doc, true));
}

test "toml_tables_in_another_order_same_tree: tierstore's docs.toml with its tables and keys moved reads to the same tree" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try expectDoc(try docs.read(a, "docs.toml", try fixture(a, "tierstore/docs.toml"), .{}));
    const two = try expectDoc(try docs.read(a, "docs.toml", try fixture(a, "tierstore/reordered.toml"), .{}));
    try t.expect(one.root.eql(two.root));
    try t.expectEqualStrings(try dump(a, one, false), try dump(a, two, false));
    // The lines are each file's own.
    try t.expect(!std.mem.eql(u8, try dump(a, one, true), try dump(a, two, true)));
}

test "toml_deep_nesting_refused: 100 nested arrays or tables are refused at the depth limit; at the limit, or with a higher one, they parse" {
    const deep_array = "a = " ++ "[" ** 100 ++ "]" ** 100 ++ "\n";
    // The 17th `[` is one deeper than the limit, 16.
    try expectOne(deep_array, .{}, .@"toml-syntax", 1, "column 21: tables and arrays nest deeper than the depth limit");
    const deep_table = "\n[" ++ "t." ** 99 ++ "t]\n";
    try expectOne(deep_table, .{}, .@"toml-syntax", 2, "column 200: tables and arrays nest deeper than the depth limit");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try expectDoc(try docs.read(a, "docs.toml", "a = " ++ "[" ** 16 ++ "]" ** 16 ++ "\n", .{}));
    _ = try expectDoc(try docs.read(a, "docs.toml", deep_array, .{ .max_depth = 100 }));
    _ = try expectDoc(try docs.read(a, "docs.toml", deep_table, .{ .max_depth = 100 }));
}

test "toml_big_file_ok: a docs.toml of 1 MiB parses, with the line of its last element; one byte over the size limit is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    while (src.items.len < 1024 * 1024) : (n += 1) {
        try src.print(a, "[[section]]\nname = \"s{d}\"\npages = [\"docs/a{d}.md\", \"docs/b{d}.md\"]\n\n", .{ n, n, n });
    }
    const doc = try expectDoc(try docs.read(a, "docs.toml", src.items, .{}));
    const sections = doc.root.get("section").?.array;
    try t.expectEqual(n, sections.items.items.len);
    // Section k starts on line 4k + 1; its pages on the line after its name.
    const header: u32 = @intCast(4 * (n - 1) + 1);
    try t.expectEqual(@as(?u32, header), doc.lines.element(sections, n - 1));
    const last = sections.items.items[n - 1].table;
    try t.expectEqual(toml.Place{ .key = header + 2, .value = header + 2 }, doc.lines.entry(last, 1).?);
    // At the size limit it parses; a byte over it is refused, as is a byte over the default limit.
    _ = try expectDoc(try docs.read(a, "docs.toml", src.items, .{ .max_bytes = src.items.len }));
    try expectOne(src.items, .{ .max_bytes = src.items.len - 1 }, .@"toml-syntax", 1, "column 1: the document is longer than the size limit");
    const over = try a.alloc(u8, (docs.Limits{}).max_bytes + 1);
    @memset(over, '\n');
    try expectOne(over, .{}, .@"toml-syntax", 1, "column 1: the document is longer than the size limit");
}

test "toml_every_prefix_terminates: 200 prefixes of tierstore's docs.toml each read to a tree or one refusal inside the prefix" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const src = try fixture(arena.allocator(), "tierstore/docs.toml");
    var trees: usize = 0;
    var refused: usize = 0;
    for (0..200) |i| {
        // Each prefix in an allocation of its own length, so a read past its end is a read past the allocation (a slice bounds fault in
        // this Debug build), not a read of the rest of the file.
        const prefix = try t.allocator.dupe(u8, src[0 .. src.len * i / 200]);
        defer t.allocator.free(prefix);
        var per = std.heap.ArenaAllocator.init(t.allocator);
        defer per.deinit();
        const line_count: u32 = @intCast(std.mem.count(u8, prefix, "\n") + 1);
        errdefer std.debug.print("prefix of {d} bytes\n", .{prefix.len});
        switch (try docs.read(per.allocator(), "docs.toml", prefix, .{})) {
            .doc => |d| {
                trees += 1;
                for (d.root.keys.items, 0..) |_, k| try t.expect(d.lines.entry(d.root, k).?.value <= line_count);
            },
            .refused => |r| {
                refused += 1;
                try t.expectEqual(@as(usize, 1), r.len);
                try t.expect(r[0].line >= 1 and r[0].line <= line_count);
            },
        }
    }
    // A cut between two lines leaves a tree; a cut inside a string or an array does not.
    try t.expect(trees > 0);
    try t.expect(refused > 0);
}

test "toml_code_of_every_class: each class of the parser has its code" {
    const want = [_]struct { toml.Class, docs.Code }{
        .{ .too_large, .@"toml-syntax" },
        .{ .too_deep, .@"toml-syntax" },
        .{ .invalid_utf8, .@"toml-utf8" },
        .{ .control_character, .@"toml-syntax" },
        .{ .bare_carriage_return, .@"toml-syntax" },
        .{ .expected_key, .@"toml-syntax" },
        .{ .expected_equals, .@"toml-syntax" },
        .{ .expected_value, .@"toml-syntax" },
        .{ .expected_newline, .@"toml-syntax" },
        .{ .expected_bracket, .@"toml-syntax" },
        .{ .expected_comma, .@"toml-syntax" },
        .{ .unterminated_string, .@"toml-syntax" },
        .{ .invalid_escape, .@"toml-escape" },
        .{ .invalid_integer, .@"toml-syntax" },
        .{ .integer_overflow, .@"toml-syntax" },
        .{ .invalid_float, .@"toml-syntax" },
        .{ .invalid_datetime, .@"toml-date" },
        .{ .duplicate_key, .@"toml-dup" },
        .{ .table_redefined, .@"toml-dup" },
        .{ .not_a_table, .@"toml-dup" },
    };
    try t.expectEqual(std.enums.values(toml.Class).len, want.len);
    for (want) |w| try t.expectEqual(w[1], docs.codeOf(w[0]));
}

test "a table defined twice and a value used as a table are toml-dup; a date that is not one is toml-date" {
    try expectOne("[a]\nx = 1\n[a]\n", .{}, .@"toml-dup", 3, "column 2: a table is defined twice, or added to after it was complete");
    try expectOne("a = 1\na.b = 2\n", .{}, .@"toml-dup", 2, "column 1: a key used as a table holds another value");
    try expectOne("when = 2026-13-01\n", .{}, .@"toml-date", 1, "column 8: a date or time is not valid");
    try expectOne("a = \"\\u00\"\n", .{}, .@"toml-escape", 1, "column 6: an escape sequence is not valid");
}

test "a date or time is refused wherever it stands: a table, an array, an array in an array, an inline table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\a = 2026-12-02
        \\[t]
        \\b = [1, 2026-12-02T10:00:00Z]
        \\c = { d = 10:00:00 }
        \\e = [
        \\  [2026-12-02 10:00:00.5],
        \\]
        \\
    ;
    const refusals = try expectRefused(try docs.read(a, "docs/docs.toml", src, .{}));
    try t.expectEqualStrings("{\"refusals\":[" ++
        "{\"file\":\"docs/docs.toml\",\"line\":1,\"code\":\"toml-date\",\"message\":\"`a` holds a date or time; a docs.toml holds none\"}," ++
        "{\"file\":\"docs/docs.toml\",\"line\":3,\"code\":\"toml-date\",\"message\":\"`b` holds a date or time; a docs.toml holds none\"}," ++
        "{\"file\":\"docs/docs.toml\",\"line\":4,\"code\":\"toml-date\",\"message\":\"`d` holds a date or time; a docs.toml holds none\"}," ++
        "{\"file\":\"docs/docs.toml\",\"line\":6,\"code\":\"toml-date\",\"message\":\"`e` holds a date or time; a docs.toml holds none\"}" ++
        "]}\n", try report.render(a, refusals));
}

/// `src` read with the `i`th allocation failing: out of memory, or (when there are fewer than `i` allocations) the read that succeeds.
fn readFailing(src: []const u8) !usize {
    var failures: usize = 0;
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        if (docs.read(failing.allocator(), "docs.toml", src, .{})) |_| {
            return failures;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
            failures += 1;
        }
    }
}

test "a failed allocation anywhere in a read is out of memory: a tree, a refused parse and refused dates" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expect(try readFailing(try fixture(arena.allocator(), "tierstore/docs.toml")) > 20);
    try t.expect(try readFailing("a = 1\na = 2\n") > 2);
    // A date in the root table, in an array and in a table under the root: the failure of its message comes back through each.
    try t.expect(try readFailing("a = 2026-12-02\nb = [2026-12-02]\n[t]\nc = 2026-12-02\n") > 4);
}
