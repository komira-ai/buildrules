//! The key file (key.zig): its exact text for a known input, and that it follows its four parts and only them: the indexer's digest, the
//! sources (name and digest), the dependencies' public.syms digests and the doc JSON's digest. Each part changes the key; the order the sources
//! and the dependencies are given in does not; the text is the same bytes for the same input.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const common = @import("common.zig");
const key = @import("key.zig");
const syms = @import("syms.zig");
const Digest = common.Digest;

const abc_hex = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
const empty_hex = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

fn keyOf(c: *kit.Case, parts: key.Parts) ![]const u8 {
    return key.text(c.a(), parts);
}

/// The text of the `key` line, the last one.
fn lastLine(text: []const u8) []const u8 {
    const body = text[0 .. text.len - 1];
    const start = if (std.mem.lastIndexOfScalar(u8, body, '\n')) |k| k + 1 else 0;
    return text[start..];
}

test "the text for a known input, sources and dependencies given out of order" {
    var c = kit.Case.init();
    defer c.deinit();
    const abc = common.sha256("abc");
    const empty = common.sha256("");
    // The last line is the sha256 of every byte above it (printf '...' | sha256sum).
    const want = "graph.key 1\n" ++
        "indexer " ++ abc_hex ++ "\n" ++
        "src " ++ empty_hex ++ " a.zig\n" ++
        "src " ++ abc_hex ++ " b.zig\n" ++
        "dep " ++ abc_hex ++ "\n" ++
        "dep " ++ empty_hex ++ "\n" ++
        "doc none\n" ++
        "key fe0924df7af7070a2a9f45a76af7b65f7c203503298458ddadca5af4044ffa00\n";
    const got = try keyOf(&c, .{
        .indexer = abc,
        .sources = &.{ .{ .name = "b.zig", .digest = abc }, .{ .name = "a.zig", .digest = empty } },
        .deps = &.{ empty, abc },
        .doc = null,
    });
    try t.expectEqualStrings(want, got);
}

test "no sources and no dependencies leave only the indexer and the doc lines" {
    var c = kit.Case.init();
    defer c.deinit();
    const abc = common.sha256("abc");
    const empty = common.sha256("");
    const none = try keyOf(&c, .{ .indexer = abc, .sources = &.{}, .deps = &.{}, .doc = null });
    try t.expectEqualStrings("graph.key 1\nindexer " ++ abc_hex ++ "\ndoc none\nkey 5a22db992b637c8b9f2ab9bca1ff3216bafcc151b437cf200f77472c11e73ed3\n", none);
    const doc = try keyOf(&c, .{ .indexer = abc, .sources = &.{}, .deps = &.{}, .doc = empty });
    try t.expectEqualStrings("graph.key 1\nindexer " ++ abc_hex ++ "\ndoc " ++ empty_hex ++ "\nkey 48bac681e4a96e5f2c87c8b3c3bd5d1877272f007a4b203a472b5ce07b168865\n", doc);
}

/// The digests, the sources and the dependencies of a library, as the parts of a key (`parts`). Hashed at run time: a test is not a place for a compile-time sha256.
const Fixture = struct {
    abc: Digest,
    empty: Digest,
    sources: [2]key.Source,
    deps: [1]Digest,

    fn init() Fixture {
        const abc = common.sha256("abc");
        const empty = common.sha256("");
        return .{ .abc = abc, .empty = empty, .sources = .{ .{ .name = "a.zig", .digest = abc }, .{ .name = "b.zig", .digest = empty } }, .deps = .{abc} };
    }

    fn parts(f: *const Fixture) key.Parts {
        return .{ .indexer = f.abc, .sources = &f.sources, .deps = &f.deps, .doc = f.empty };
    }
};

test "each of the four parts changes the key" {
    var c = kit.Case.init();
    defer c.deinit();
    const abc = common.sha256("abc");
    const empty = common.sha256("");
    var fx = Fixture.init();
    const base = fx.parts();
    const want = try keyOf(&c, base);
    var other = base;
    other.indexer = empty;
    try t.expect(!std.mem.eql(u8, want, try keyOf(&c, other)));
    other = base;
    other.sources = &.{ .{ .name = "a.zig", .digest = empty }, .{ .name = "b.zig", .digest = empty } };
    try t.expect(!std.mem.eql(u8, want, try keyOf(&c, other)));
    other = base;
    other.sources = &.{ .{ .name = "a.zig", .digest = abc }, .{ .name = "c.zig", .digest = empty } };
    try t.expect(!std.mem.eql(u8, want, try keyOf(&c, other)));
    other = base;
    other.deps = &.{empty};
    try t.expect(!std.mem.eql(u8, want, try keyOf(&c, other)));
    other = base;
    other.doc = abc;
    try t.expect(!std.mem.eql(u8, want, try keyOf(&c, other)));
    other = base;
    other.doc = null;
    try t.expect(!std.mem.eql(u8, want, try keyOf(&c, other)));
    // the same parts, the same bytes
    try t.expectEqualStrings(want, try keyOf(&c, base));
}

test "each change of a part changes the key line and no other part's line" {
    var c = kit.Case.init();
    defer c.deinit();
    const empty = common.sha256("");
    var fx = Fixture.init();
    const base = fx.parts();
    const want = try keyOf(&c, base);
    var other = base;
    other.deps = &.{empty};
    const got = try keyOf(&c, other);
    var a_lines = std.mem.splitScalar(u8, want, '\n');
    var b_lines = std.mem.splitScalar(u8, got, '\n');
    while (a_lines.next()) |l| {
        const m = b_lines.next().?;
        const same = std.mem.eql(u8, l, m);
        try t.expectEqual(!(std.mem.startsWith(u8, l, "dep ") or std.mem.startsWith(u8, l, "key ")), same);
    }
}

test "the order of the sources and of the dependencies does not change the key" {
    var c = kit.Case.init();
    defer c.deinit();
    const abc = common.sha256("abc");
    const empty = common.sha256("");
    const x = common.sha256("x");
    const y = common.sha256("y");
    const sources_ab = [_]key.Source{ .{ .name = "a.zig", .digest = abc }, .{ .name = "b/c.zig", .digest = empty }, .{ .name = "b.zig", .digest = x } };
    const sources_ba = [_]key.Source{ sources_ab[2], sources_ab[0], sources_ab[1] };
    const deps_1 = [_]Digest{ abc, empty, x, y };
    const deps_2 = [_]Digest{ y, x, empty, abc };
    const one = try keyOf(&c, .{ .indexer = abc, .sources = &sources_ab, .deps = &deps_1, .doc = null });
    const two = try keyOf(&c, .{ .indexer = abc, .sources = &sources_ba, .deps = &deps_2, .doc = null });
    try t.expectEqualStrings(one, two);
    // sorted by name bytewise: `b.zig` before `b/c.zig` ('.' is before '/')
    try t.expect(std.mem.indexOf(u8, one, " b.zig\n").? < std.mem.indexOf(u8, one, " b/c.zig\n").?);
}

test "a dependency listed twice is kept twice" {
    var c = kit.Case.init();
    defer c.deinit();
    const abc = common.sha256("abc");
    const once = try keyOf(&c, .{ .indexer = abc, .sources = &.{}, .deps = &.{abc}, .doc = null });
    const twice = try keyOf(&c, .{ .indexer = abc, .sources = &.{}, .deps = &.{ abc, abc }, .doc = null });
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, once, "dep "));
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, twice, "dep "));
    try t.expect(!std.mem.eql(u8, lastLine(once), lastLine(twice)));
}

/// The key of a library with one source and one dependency whose public.syms is `dep_text`.
fn keyWithDep(c: *kit.Case, dep_text: []const u8) ![]const u8 {
    const abc = common.sha256("abc");
    return keyOf(c, .{ .indexer = abc, .sources = &.{.{ .name = "u.zig", .digest = abc }}, .deps = &.{common.sha256(dep_text)}, .doc = null });
}

test "a dependency's public.syms is the part: other text changes the key, equal text does not, whatever the dependency's sources" {
    var c = kit.Case.init();
    defer c.deinit();
    const syms_one = try syms.format(c.a(), &.{"buildrules . d . m/f()."});
    const syms_same = try syms.format(c.a(), &.{"buildrules . d . m/f()."});
    const syms_other = try syms.format(c.a(), &.{ "buildrules . d . m/f().", "buildrules . d . m/g()." });
    const k1 = try keyWithDep(&c, syms_one);
    try t.expectEqualStrings(k1, try keyWithDep(&c, syms_same));
    try t.expect(!std.mem.eql(u8, k1, try keyWithDep(&c, syms_other)));
}

test "the key line is the sha256 of every byte above it and the text ends with a newline" {
    var c = kit.Case.init();
    defer c.deinit();
    var fx = Fixture.init();
    const base = fx.parts();
    const text = try keyOf(&c, base);
    try t.expect(text[text.len - 1] == '\n');
    const last = lastLine(text);
    try t.expect(std.mem.startsWith(u8, last, "key "));
    const above = text[0 .. text.len - last.len];
    const hex = common.hex(common.sha256(above));
    try t.expectEqualStrings(&hex, last["key ".len .. last.len - 1]);
    try t.expect(std.mem.startsWith(u8, text, key.first_line));
}

test "a failed allocation ends the text as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    var fx = Fixture.init();
    const base = fx.parts();
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        if (key.text(failing.allocator(), base)) |_| {
            try t.expect(!failing.has_induced_failure);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 200) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}
