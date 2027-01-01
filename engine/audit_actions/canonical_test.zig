//! canonical.zig: Buck2's listing of a target made canonical (outputs and inputs by their owners' `$OUT`, sorted, each once; the
//! actions sorted by their first output, then category, then identifier), and the lines it writes; each again with every allocation
//! refused in turn (kit_test.zig's `sweep`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const aquery = @import("aquery");
const listing = aquery.listing;
const canonical = @import("canonical.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const label = "root//pkg:t (root//cfg:linux#0123456789abcdef)";

fn attrs(comptime category: []const u8, comptime identifier: []const u8) []const listing.Attr {
    return &.{ .{ .name = "category", .value = category }, .{ .name = "identifier", .value = identifier } };
}

fn makesBuck2Canonical(a: Allocator) !void {
    const acts = [_]listing.Action{
        // Its outputs out of order and one twice; no owner line: the target's own.
        .{ .attrs = &.{ .{ .name = "category", .value = "cc" }, .{ .name = "identifier", .value = "" }, .{ .name = "cmd", .value = "[cc, buck-out/v2/art/root/0123456789abcdef/pkg/__t__/b.o]" } }, .outputs = &.{ "b.o", "a.o", "b.o" }, .inputs = &.{
            .{ .owner = "root//pkg:h (root//cfg:linux#0123456789abcdef)", .path = "z.h" },
            .{ .owner = "root//lib:l (root//cfg:linux#0123456789abcdef)", .path = "l.h" },
            .{ .owner = "root//pkg:h (root//cfg:linux#0123456789abcdef)", .path = "z.h" },
        } },
        // Owned by another target (an alias's actual's default output).
        .{ .attrs = &.{ .{ .name = "category", .value = "write" }, .{ .name = "identifier", .value = "x" }, .{ .name = "contents", .value = "y" } }, .outputs = &.{"x"}, .owner = "root//other:o (root//cfg:linux#0123456789abcdef)" },
        // Two actions whose first output is the same: by category, then by identifier.
        .{ .attrs = attrs("zz", "b"), .outputs = &.{"m"} },
        .{ .attrs = attrs("aa", "b"), .outputs = &.{"m"} },
        .{ .attrs = attrs("aa", "a"), .outputs = &.{"m"} },
        .{ .attrs = attrs("aa", "a"), .outputs = &.{"m"} },
        // No output at all (none does, in Buck2; the form still holds it): first, its key empty.
        .{ .attrs = &.{}, .outputs = &.{} },
    };
    const got = try canonical.fromBuck2(a, .{ .label = label, .platform = "", .actions = &acts });
    try t.expectEqualStrings("root//pkg:t", got.label);
    var out: std.Io.Writer.Allocating = .init(a);
    try canonical.write(&out.writer, got);
    try t.expectEqualStrings(
        \\{"target":"root//pkg:t","category":"","identifier":"","argv":null,"contents":null,"inputs":[],"outputs":[]}
        \\{"target":"root//pkg:t","category":"write","identifier":"x","argv":null,"contents":"y","inputs":[],"outputs":["$OUT(root//other:o)/x"]}
        \\{"target":"root//pkg:t","category":"cc","identifier":"","argv":"[cc, $OUT(root//pkg:t)/b.o]","contents":null,"inputs":["$OUT(root//lib:l)/l.h","$OUT(root//pkg:h)/z.h"],"outputs":["$OUT(root//pkg:t)/a.o","$OUT(root//pkg:t)/b.o"]}
        \\{"target":"root//pkg:t","category":"aa","identifier":"a","argv":null,"contents":null,"inputs":[],"outputs":["$OUT(root//pkg:t)/m"]}
        \\{"target":"root//pkg:t","category":"aa","identifier":"a","argv":null,"contents":null,"inputs":[],"outputs":["$OUT(root//pkg:t)/m"]}
        \\{"target":"root//pkg:t","category":"aa","identifier":"b","argv":null,"contents":null,"inputs":[],"outputs":["$OUT(root//pkg:t)/m"]}
        \\{"target":"root//pkg:t","category":"zz","identifier":"b","argv":null,"contents":null,"inputs":[],"outputs":["$OUT(root//pkg:t)/m"]}
        \\
    , out.written());
    try t.expectEqualStrings("", got.actions[0].key());
    try t.expectEqualStrings("$OUT(root//other:o)/x", got.actions[1].key());
    try t.expectEqualStrings("$OUT(root//pkg:t)/a.o", got.actions[2].key());
}

test "canonical: Buck2's outputs and inputs are their owners' `$OUT` paths, sorted, each once, and the actions sorted by first output, category, identifier" {
    try kit.sweep(makesBuck2Canonical);
}

fn failedHasNoLine(a: Allocator) !void {
    const got = try canonical.fromBuck2(a, .{ .label = "root//pkg:f (p#0123456789abcdef)", .platform = "", .actions = &.{}, .failed = "boom" });
    try t.expectEqualStrings("root//pkg:f", got.label);
    try t.expectEqualStrings("boom", got.failed.?);
    var out: std.Io.Writer.Allocating = .init(a);
    try canonical.write(&out.writer, got);
    try t.expectEqualStrings("", out.written());
    // A label with no configuration has no directory to resolve a relative path from: its paths stay as they are.
    const bare = try canonical.fromBuck2(a, .{ .label = "root//pkg:b", .platform = "", .actions = &.{.{ .attrs = &.{}, .outputs = &.{"o"} }} });
    try t.expectEqualStrings("$OUT(root//pkg:b)/o", bare.actions[0].outputs[0]);
}

test "canonical: a target whose analysis failed keeps its error and writes no line" {
    try kit.sweep(failedHasNoLine);
}

fn ownerlessInput(a: Allocator) !void {
    // An output of an anon target has no owner in BXL: the script prints its whole path, which is normalised as the engine's is.
    const got = try canonical.fromBuck2(a, .{ .label = label, .platform = "", .actions = &.{.{ .attrs = &.{}, .outputs = &.{"o"}, .inputs = &.{.{ .owner = "", .path = "buck-out/v2/art-anon/anonoutput_artifacts/__args__/a.txt" }} }} });
    try t.expectEqual(@as(usize, 1), got.actions[0].inputs.len);
    try t.expectEqualStrings("$OUT(anon//:args)/a.txt", got.actions[0].inputs[0]);
}

test "canonical: an input with no owner (an anon target's output, its path printed whole) is normalised to its `$OUT`" {
    try kit.sweep(ownerlessInput);
}

test "canonical: a line that cannot be written is the writer's error" {
    var b: [4]u8 = undefined;
    var w = kit.failingWriter(&b);
    const x: canonical.Target = .{ .label = "root//pkg:t", .actions = &.{.{ .category = "c", .identifier = "i" }} };
    try t.expectError(error.WriteFailed, canonical.write(&w, x));
}

test "canonical: lines the writer takes only part of are the writer's error, wherever the writer stops; all of them are written whole" {
    const x: canonical.Target = .{ .label = "root//pkg:t", .actions = &.{
        .{ .category = "cc", .identifier = "t.o", .argv = "[cc]", .inputs = &.{"$OUT(root//pkg:h)/h.h"}, .outputs = &.{"$OUT(root//pkg:t)/t.o"} },
        .{ .category = "write", .identifier = "h.h", .contents = "x", .outputs = &.{"$OUT(root//pkg:t)/h.h"} },
    } };
    const whole =
        \\{"target":"root//pkg:t","category":"cc","identifier":"t.o","argv":"[cc]","contents":null,"inputs":["$OUT(root//pkg:h)/h.h"],"outputs":["$OUT(root//pkg:t)/t.o"]}
        \\{"target":"root//pkg:t","category":"write","identifier":"h.h","argv":null,"contents":"x","inputs":[],"outputs":["$OUT(root//pkg:t)/h.h"]}
        \\
    ;
    var b: [whole.len]u8 = undefined;
    // A writer that holds `n` bytes and fails when a write does not fit, for each `n` short of the whole: each field, each bracket, each newline.
    for (0..whole.len) |n| {
        var w = kit.failingWriter(b[0..n]);
        try t.expectError(error.WriteFailed, canonical.write(&w, x));
        // What it holds is the start of the lines, no more than `n` bytes of it.
        try t.expect(std.mem.startsWith(u8, whole, w.buffered()));
    }
    var w = std.Io.Writer.fixed(&b);
    try canonical.write(&w, x);
    try t.expectEqualStrings(whole, w.buffered());
}

fn engineUnconfigured(a: Allocator) !void {
    // A label with no configuration: no directory to resolve a relative path from, as on Buck2's side.
    const got = try canonical.fromEngine(a, "root//pkg:t", &.{}, &.{});
    try t.expectEqualStrings("root//pkg:t", got.label);
    try t.expectEqual(@as(usize, 0), got.actions.len);
    try t.expectEqual(@as(?[]const u8, null), got.failed);
}

test "canonical: the engine's target of a label with no configuration keeps its label and has no directory" {
    try kit.sweep(engineUnconfigured);
}
