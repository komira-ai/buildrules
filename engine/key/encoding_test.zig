//! The encoding of a key's inputs (target_key.zig) against docs/target-key.md: its bytes, what each part changes, what a dependency
//! contributes, and when a key is final.

const std = @import("std");
const Allocator = std.mem.Allocator;
const key = @import("key.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

fn d(b: u8) key.Digest {
    return @splat(b);
}

const linux = "(root//cfg:linux#0123456789abcdef)";

/// The example of docs/target-key.md ("Example"): every part, a read of each kind, a dependency with a result and one without.
const example: key.Inputs = .{
    .label = "root//p:t",
    .rule = "root//defs.bzl:r",
    .attributes = &.{ .{ .name = "name", .canonical = "\"t\"" }, .{ .name = "srcs", .canonical = "[source(\"root\", \"p\", \"a.c\")]" } },
    .sources = &.{
        .{ .path = "p/a.c", .seen = .{ .file = d(1) } },
        .{ .path = "p/d", .seen = .{ .directory = d(2) } },
        .{ .path = "p/gone", .seen = .{ .failed = .not_found } },
        .{ .path = "p/l", .seen = .{ .other = d(3) } },
    },
    .modules = &.{.{ .path = "defs.bzl", .seen = .{ .file = d(4) } }},
    .toolchains = &.{.{ .label = "root//:tc " ++ linux ++ " (root//cfg:exec#fedcba9876543210)", .digest = d(5) }},
    .config_keys = d(6),
    .configuration = .{ .name = "root//cfg:linux", .hash = "0123456789abcdef" },
    .engine = "engine 1",
    .execution = .{ .name = "exec", .configuration = .{ .name = "root//cfg:exec", .hash = "fedcba9876543210" } },
    .deps = &.{
        .{ .label = "root//p:a " ++ linux, .key = d(7), .result = d(8) },
        .{ .label = "root//p:b " ++ linux, .key = d(9) },
    },
};

/// The digest docs/target-key.md gives for `example`, computed from the layout the document writes, apart from this code.
const example_digest = "783bfd71ad6d416fc5c256e462becacdd0fcabfe0adf745f8adccf24ab68a490";

fn digestOf(a: Allocator, in: key.Inputs) !key.Digest {
    return (try key.target_key.key(a, in, true)).digest;
}

test "target key: the example's key is the digest docs/target-key.md gives, its encoding 840 bytes starting with the format (defect: a part in another order or width)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try key.encode(a, example);
    try t.expectEqual(@as(usize, 840), bytes.len);
    const head = [_]u8{ 23, 0, 0, 0, 0, 0, 0, 0 } ++ "buildrules-target-key-1".*;
    try t.expectEqualSlices(u8, &head, bytes[0..head.len]);
    try t.expectEqualStrings(example_digest, &std.fmt.bytesToHex(try digestOf(a, example), .lower));
    try t.expectEqualSlices(u8, &kit.sha256(bytes), &try digestOf(a, example));
}

test "target key: a change of any one part changes the key, and no two changes give one key (defect: a part left out of the encoding)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var changed = [_]key.Inputs{example} ** 16;
    changed[0].label = "root//p:u";
    changed[1].rule = "root//defs.bzl:s";
    changed[2].attributes = &.{ .{ .name = "name", .canonical = "\"t\"" }, .{ .name = "srcs", .canonical = "[]" } };
    changed[3].attributes = &.{ .{ .name = "name", .canonical = "\"t\"" }, .{ .name = "srcz", .canonical = "[source(\"root\", \"p\", \"a.c\")]" } };
    changed[4].sources = example.sources[1..];
    changed[5].sources = &.{ .{ .path = "p/a.c", .seen = .{ .file = d(0x11) } }, example.sources[1], example.sources[2], example.sources[3] };
    changed[6].modules = &.{.{ .path = "defs.bzl", .seen = .{ .file = d(0x44) } }};
    changed[7].toolchains = &.{.{ .label = example.toolchains[0].label, .digest = d(0x55) }};
    changed[8].config_keys = d(0x66);
    changed[9].configuration = .{ .name = "root//cfg:linux", .hash = "0123456789abcdee" };
    changed[10].configuration = .{ .name = "root//cfg:mac", .hash = "0123456789abcdef" };
    changed[11].engine = "engine 2";
    changed[12].execution = null;
    changed[13].execution = .{ .name = "exec", .configuration = .{ .name = "root//cfg:exec", .hash = "fedcba9876543211" } };
    changed[14].deps = &.{ .{ .label = example.deps[0].label, .key = d(7), .result = d(0x88) }, example.deps[1] };
    changed[15].deps = example.deps[0..1];
    var seen: [changed.len + 1]key.Digest = undefined;
    seen[0] = try digestOf(a, example);
    for (changed, 1..) |c, i| {
        seen[i] = try digestOf(a, c);
        for (seen[0..i], 0..) |s, j| {
            if (std.mem.eql(u8, &s, &seen[i])) {
                std.debug.print("change {d} gives the key of {d}\n", .{ i - 1, j });
                return error.TestExpectedNotEqual;
            }
        }
    }
}

test "target key: texts are written with their lengths, so two attributes that join to the same bytes differ (defect: texts written bare)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = example;
    var y = example;
    x.attributes = &.{.{ .name = "ab", .canonical = "c" }};
    y.attributes = &.{.{ .name = "a", .canonical = "bc" }};
    try t.expect(!std.mem.eql(u8, &try digestOf(a, x), &try digestOf(a, y)));
    // A failed read and the class's name as a path of a file read: the kind byte keeps them apart.
    x = example;
    y = example;
    x.sources = &.{.{ .path = "p", .seen = .{ .failed = .not_found } }};
    y.sources = &.{.{ .path = "p", .seen = .{ .failed = .not_file } }};
    try t.expect(!std.mem.eql(u8, &try digestOf(a, x), &try digestOf(a, y)));
    x.sources = &.{.{ .path = "p", .seen = .{ .file = d(1) } }};
    y.sources = &.{.{ .path = "p", .seen = .{ .directory = d(1) } }};
    try t.expect(!std.mem.eql(u8, &try digestOf(a, x), &try digestOf(a, y)));
}

test "target key: a dependency with a result contributes its result, one without its own key; the two kinds never match (defect: a key and a result of the same digest confused)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(key.Contribution{ .kind = .result, .digest = d(8) }, key.contribution(example.deps[0]));
    try t.expectEqual(key.Contribution{ .kind = .key, .digest = d(9) }, key.contribution(example.deps[1]));
    // Built again with another key and the same result: the dependent's key is the same (early cutoff).
    var x = example;
    x.deps = &.{ .{ .label = example.deps[0].label, .key = d(0x77), .result = d(8) }, example.deps[1] };
    try t.expectEqualSlices(u8, &try digestOf(a, example), &try digestOf(a, x));
    // Without a result, its key counts.
    x.deps = &.{ example.deps[0], .{ .label = example.deps[1].label, .key = d(0x99) } };
    try t.expect(!std.mem.eql(u8, &try digestOf(a, example), &try digestOf(a, x)));
    // A result whose digest is the other's key: still another key.
    x.deps = &.{ example.deps[0], .{ .label = example.deps[1].label, .key = d(1), .result = d(9) } };
    try t.expect(!std.mem.eql(u8, &try digestOf(a, example), &try digestOf(a, x)));
}

test "target key: a key is final only when made from an analysis and every dependency gave its result (defect: a predicted key stored)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect(!(try key.target_key.key(a, example, true)).final);
    var x = example;
    x.deps = &.{ example.deps[0], .{ .label = example.deps[1].label, .key = d(9), .result = d(10) } };
    try t.expect((try key.target_key.key(a, x, true)).final);
    try t.expect(!(try key.target_key.key(a, x, false)).final);
    x.deps = &.{};
    try t.expect((try key.target_key.key(a, x, true)).final);
    try t.expect(!(try key.target_key.key(a, x, false)).final);
}

test "target key: the encoding is made whole or fails with OutOfMemory at any allocation (defect: a part cut short)" {
    const Run = struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            const k = try key.target_key.key(a, example, true);
            if (!refused) try t.expectEqualStrings(example_digest, &std.fmt.bytesToHex(k.digest, .lower));
        }
    };
    try kit.sweepRuns({}, Run.run);
}
