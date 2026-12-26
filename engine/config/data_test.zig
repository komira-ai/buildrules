//! A configuration's hash and name, against Buck2's own values, and its constraints' order.

const std = @import("std");
const labels = @import("labels");
const config = @import("config.zig");
const data = config.data;
const t = std.testing;

fn label(cell: []const u8, package: []const u8, name: []const u8) labels.Label {
    return .{ .cell = cell, .package = package, .name = name };
}

test "data: the hash is Buck2's (test_stable_output_hash of app/buck2_core/src/configuration/data.rs)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Given out of Buck2's order: the configuration sorts them.
    const cs = [_]data.Constraint{
        .{ .setting = label("foo", "qux", "c"), .value = label("foo", "qux", "vx") },
        .{ .setting = label("foo", "bar", "c"), .value = label("foo", "bar", "v") },
    };
    const c = try data.Configuration.of(a, "cfg_for//:testing_exec", &cs);
    try t.expectEqualStrings("39f3b844d3613e4f", &c.bound.hash);
    try t.expectEqualStrings("cfg_for//:testing_exec#39f3b844d3613e4f", try c.text(a));
}

test "data: the hash is Buck2's for a platform of tests/core/configurations (root//:p-cat#80a6d043e3330ec7)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cs = [_]data.Constraint{.{ .setting = label("root", "", "animal"), .value = label("root", "", "cat") }};
    const c = try data.Configuration.of(a, "root//:p-cat", &cs);
    try t.expectEqualStrings("root//:p-cat#80a6d043e3330ec7", try c.text(a));
}

test "data: a value with a sub-target hashes its names (Buck2's NonDefault)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sub = [_][]const u8{"x"};
    var v = label("r", "", "v");
    const plain = try data.Configuration.of(a, "r//:p", &.{.{ .setting = label("r", "", "s"), .value = v }});
    v.sub = &sub;
    const with = try data.Configuration.of(a, "r//:p", &.{.{ .setting = label("r", "", "s"), .value = v }});
    try t.expect(!std.mem.eql(u8, &plain.bound.hash, &with.bound.hash));
}

test "data: a configuration label Buck2 refuses is refused with its reason" {
    try t.expectEqual(@as(?[]const u8, null), data.check("root//cfg:linux"));
    try t.expectEqualStrings("configuration label is empty", data.check("").?);
    try t.expectEqualStrings("configuration label is too long", data.check("x" ** 1001).?);
    try t.expectEqual(@as(?[]const u8, null), data.check("x" ** 1000));
    for ([_][]const u8{ "<unspecified>", "<unspecified_exec>", "<unbound>", "<unbound_exec>" }) |b| {
        try t.expectEqualStrings("configuration label is a builtin configuration label", data.check(b).?);
    }
    try t.expectEqualStrings("configuration label must be ASCII", data.check("r//:\xc3\xa9").?);
    for ([_][]const u8{ "r//:a#b", "r//:a(b", "r//:a)b", "r//:a b", "r//:a\tb", "r//:a\x7fb" }) |l| {
        try t.expectEqualStrings("configuration label contains a character it may not have", data.check(l).?);
    }
}

test "data: two configurations are equal when both are the same built-in, or bound to one label with one hash" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try data.Configuration.of(a, "r//:p", &.{.{ .setting = label("r", "", "s"), .value = label("r", "", "v") }});
    const y = try data.Configuration.of(a, "r//:p", &.{.{ .setting = label("r", "", "s"), .value = label("r", "", "w") }});
    const z = try data.Configuration.of(a, "r//:q", &.{.{ .setting = label("r", "", "s"), .value = label("r", "", "v") }});
    const u: data.Configuration = .{ .builtin = .unspecified };
    const b: data.Configuration = .{ .builtin = .unbound };
    try t.expect(x.eql(x));
    try t.expect(!x.eql(y));
    try t.expect(!x.eql(z));
    try t.expect(!x.eql(u));
    try t.expect(u.eql(u));
    try t.expect(!u.eql(b));
    try t.expect(!u.eql(x));
    // A built-in configuration has no constraint and prints its label alone.
    try t.expectEqual(@as(?labels.Label, null), u.get(label("r", "", "s")));
    try t.expect(!u.has(&.{.{ .setting = label("r", "", "s"), .value = label("r", "", "v") }}));
    try t.expect(u.has(&.{}));
    try t.expectEqualStrings("<unspecified>", try u.text(a));
    try t.expectEqualStrings("<unspecified_exec>", (data.Configuration{ .builtin = .unspecified_exec }).name().name);
    try t.expectEqualStrings("<unbound_exec>", (data.Configuration{ .builtin = .unbound_exec }).name().name);
}

test "data: constraints are kept in Buck2's order of their settings: cell, package, name, then sub-targets" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = [_][]const u8{"a"};
    const two = [_][]const u8{"b"};
    const longer = [_][]const u8{ "a", "b" };
    var sub_a = label("r", "p", "s");
    sub_a.sub = &one;
    var sub_b = label("r", "p", "s");
    sub_b.sub = &two;
    var sub_ab = label("r", "p", "s");
    sub_ab.sub = &longer;
    const v = label("r", "", "v");
    const given = [_]data.Constraint{
        .{ .setting = sub_ab, .value = v },
        .{ .setting = sub_b, .value = v },
        .{ .setting = label("r", "q", "a"), .value = v },
        .{ .setting = label("r", "p", "t"), .value = v },
        .{ .setting = sub_a, .value = v },
        .{ .setting = label("r", "p", "s"), .value = v },
        .{ .setting = label("q", "z", "z"), .value = v },
    };
    const got = try data.normalize(a, &given);
    const want = [_]labels.Label{ label("q", "z", "z"), label("r", "p", "s"), sub_a, sub_ab, sub_b, label("r", "p", "t"), label("r", "q", "a") };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expect(w.eql(g.setting));
}

test "data: a setting's default is part of the hash, and a configuration with no value for a setting has its default" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sub_none = [_][]const u8{"none"};
    const sub_x = [_][]const u8{"x"};
    var none = label("r", "", "s");
    none.sub = &sub_none;
    var x = label("r", "", "s");
    x.sub = &sub_x;
    const value = label("r", "", "v");
    const plain = try data.Configuration.of(a, "r//:p", &.{.{ .setting = label("r", "", "s"), .value = value }});
    const with_none = try data.Configuration.of(a, "r//:p", &.{.{ .setting = label("r", "", "s"), .value = value, .default = none }});
    const with_x = try data.Configuration.of(a, "r//:p", &.{.{ .setting = label("r", "", "s"), .value = value, .default = x }});
    try t.expect(!std.mem.eql(u8, &plain.bound.hash, &with_none.bound.hash));
    try t.expect(!std.mem.eql(u8, &with_x.bound.hash, &with_none.bound.hash));

    // A setting the configuration has no value for: its default is the value, for a requirement that names a default.
    const empty = try data.Configuration.of(a, "r//:e", &.{});
    const want_default: data.Constraint = .{ .setting = label("r", "", "s"), .value = none, .default = none };
    const want_other: data.Constraint = .{ .setting = label("r", "", "s"), .value = x, .default = none };
    const want_no_default: data.Constraint = .{ .setting = label("r", "", "s"), .value = none };
    try t.expect(empty.has(&.{want_default}));
    try t.expect(!empty.has(&.{want_other}));
    try t.expect(!empty.has(&.{want_no_default}));
    // A setting it has a value for does not take the default.
    const set = try data.Configuration.of(a, "r//:e", &.{.{ .setting = label("r", "", "s"), .value = x, .default = none }});
    try t.expect(!set.has(&.{want_default}));
    try t.expect(set.has(&.{want_other}));
}
