//! compare.zig over canonical targets made by hand: each field of a pair its own difference, the order of a command line's words compared,
//! the inputs and outputs compared as sets with what each side alone has, an action only one side has, an analysis one or both sides
//! failed, and the counts; each again with every allocation refused in turn (kit_test.zig's `sweep`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const canonical = @import("canonical.zig");
const compare = @import("compare.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const o = "$OUT(root//pkg:t)/t.o";

const cc: canonical.Action = .{
    .category = "cc",
    .identifier = "t.o",
    .argv = "[cc, -c, -O2, -o, " ++ o ++ ", pkg/t.c]",
    .inputs = &.{ "$OUT(root//pkg:h)/a.h", "$OUT(root//pkg:h)/b.h" },
    .outputs = &.{o},
};

fn target(actions: []const canonical.Action) canonical.Target {
    return .{ .label = "root//pkg:t", .actions = actions };
}

/// The differences of `want` against `got`, a line each (`field action: Buck2 | engine`), and the counts.
fn lines(a: Allocator, want: canonical.Target, got: canonical.Target) ![]const u8 {
    var out: std.ArrayList(compare.Difference) = .empty;
    const c = try compare.compare(a, want, got, &out);
    var w: std.Io.Writer.Allocating = .init(a);
    for (out.items) |d| try w.writer.print("{s} {s} {s}: {s} | {s}\n", .{ @tagName(d.field), d.target, d.action, d.buck2, d.engine });
    try w.writer.print("{d}/{d}\n", .{ c.equal, c.actions });
    return w.written();
}

fn equalActionsMatch(a: Allocator) !void {
    try t.expectEqualStrings("1/1\n", try lines(a, target(&.{cc}), target(&.{cc})));
}

test "compare: two equal listings have no difference, and every action counts as equal" {
    try kit.sweep(equalActionsMatch);
}

fn flagOrderDiffers(a: Allocator) !void {
    var swapped = cc;
    swapped.argv = "[cc, -O2, -c, -o, " ++ o ++ ", pkg/t.c]";
    try t.expectEqualStrings("argv root//pkg:t " ++ o ++ ": [cc, -c, -O2, -o, " ++ o ++ ", pkg/t.c] | [cc, -O2, -c, -o, " ++ o ++ ", pkg/t.c]\n0/1\n", try lines(a, target(&.{cc}), target(&.{swapped})));
}

test "compare: a command line with the same words in another order is an argv difference (defect: only the sets of words compared)" {
    try kit.sweep(flagOrderDiffers);
}

fn inputsAsSets(a: Allocator) !void {
    var fewer = cc;
    fewer.inputs = &.{ "$OUT(root//pkg:h)/b.h", "$OUT(root//pkg:h)/c.h" };
    try t.expectEqualStrings("inputs root//pkg:t " ++ o ++ ": [\"$OUT(root//pkg:h)/a.h\"] | [\"$OUT(root//pkg:h)/c.h\"]\n0/1\n", try lines(a, target(&.{cc}), target(&.{fewer})));
    var none = cc;
    none.inputs = &.{};
    try t.expectEqualStrings("inputs root//pkg:t " ++ o ++ ": [\"$OUT(root//pkg:h)/a.h\",\"$OUT(root//pkg:h)/b.h\"] | []\n0/1\n", try lines(a, target(&.{cc}), target(&.{none})));
    var more = cc;
    more.outputs = &.{ o, "$OUT(root//pkg:t)/t.d" };
    try t.expectEqualStrings("outputs root//pkg:t " ++ o ++ ": [] | [\"$OUT(root//pkg:t)/t.d\"]\n0/1\n", try lines(a, target(&.{cc}), target(&.{more})));
}

test "compare: a missing hidden input, an extra one and an extra output are differences naming what each side alone has" {
    try kit.sweep(inputsAsSets);
}

fn eachFieldItsOwn(a: Allocator) !void {
    const other: canonical.Action = .{ .category = "cxx", .identifier = "u.o", .contents = "x", .inputs = cc.inputs, .outputs = cc.outputs };
    try t.expectEqualStrings(
        "category root//pkg:t " ++ o ++ ": cc | cxx\n" ++
            "identifier root//pkg:t " ++ o ++ ": t.o | u.o\n" ++
            "argv root//pkg:t " ++ o ++ ": [cc, -c, -O2, -o, " ++ o ++ ", pkg/t.c] | none\n" ++
            "contents root//pkg:t " ++ o ++ ": none | x\n" ++
            "0/1\n",
        try lines(a, target(&.{cc}), target(&.{other})),
    );
}

test "compare: each field of a pair that differs is its own difference, a missing value `none`" {
    try kit.sweep(eachFieldItsOwn);
}

fn onlyOneSide(a: Allocator) !void {
    const w: canonical.Action = .{ .category = "write", .identifier = "w", .outputs = &.{"$OUT(root//pkg:t)/w"} };
    const z: canonical.Action = .{ .category = "copy", .identifier = "z", .outputs = &.{"$OUT(root//pkg:t)/z"} };
    try t.expectEqualStrings(
        "action root//pkg:t $OUT(root//pkg:t)/w: write | none\n" ++
            "action root//pkg:t $OUT(root//pkg:t)/z: none | copy\n" ++
            "1/2\n",
        try lines(a, target(&.{ cc, w }), target(&.{ cc, z })),
    );
    try t.expectEqualStrings("action root//pkg:t " ++ o ++ ": none | cc\n0/0\n", try lines(a, target(&.{}), target(&.{cc})));
}

test "compare: an action only one side has is an `action` difference with its category, whichever side has it" {
    try kit.sweep(onlyOneSide);
}

fn failures(a: Allocator) !void {
    const failed: canonical.Target = .{ .label = "root//pkg:t", .failed = "boom" };
    try t.expectEqualStrings("analysis root//pkg:t : boom | analysed\n0/0\n", try lines(a, failed, target(&.{cc})));
    try t.expectEqualStrings("analysis root//pkg:t : analysed | bang\n0/1\n", try lines(a, target(&.{cc}), .{ .label = "root//pkg:t", .failed = "bang" }));
    try t.expectEqualStrings("0/0\n", try lines(a, failed, .{ .label = "root//pkg:t", .failed = "bang" }));
}

test "compare: an analysis one side failed is an `analysis` difference; one both failed has none, whatever each said" {
    try kit.sweep(failures);
}
