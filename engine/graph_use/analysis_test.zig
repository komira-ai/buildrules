//! analysis.zig: a package's analysis as bytes gives back the evaluation it was made of, a failed package's as well, and bytes that are not
//! an analysis are refused, each by its message.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const check_corpus = @import("check_corpus");
const kit = @import("kit_test.zig");
const analysis = @import("analysis.zig");
const produce = @import("produce.zig");
const vt = bg.validity;
const at = bg.attrs;
const gt = bg.tables;
const table = bg.graph.table;
const t = std.testing;

fn evaluationOf(a: Allocator, files: []const kit.File, path: []const u8) !produce.Evaluation {
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    return produce.evaluate(a, f.options(t.allocator, null), try check_corpus.evaluate.natives(a), .{ .cell = "root", .path = path });
}

fn expectSameEvaluation(want: produce.Evaluation, got: produce.Evaluation) !void {
    try t.expectEqualStrings(want.package, got.package);
    try t.expectEqualStrings(want.validity.value, got.validity.value);
    try t.expectEqual(want.row == null, got.row == null);
    if (want.row) |r| try t.expectEqualStrings(r.value, got.row.?.value);
    try t.expectEqual(want.configuration, got.configuration);
    try t.expectEqual(want.failed == null, got.failed == null);
    if (want.failed) |m| try t.expectEqualStrings(m, got.failed.?);
    try t.expectEqual(want.loads.len, got.loads.len);
    for (want.loads, got.loads) |x, y| {
        try t.expectEqualStrings(x.loader, y.loader);
        try t.expectEqualStrings(x.loaded, y.loaded);
    }
    try t.expectEqual(want.nodes.len, got.nodes.len);
    for (want.nodes, got.nodes) |x, y| {
        try t.expectEqualStrings(x.target.label, y.target.label);
        try t.expectEqualStrings(x.target.kind, y.target.kind);
        try t.expectEqualStrings(x.attrs, y.attrs);
        try expectStrings(x.target.deps, y.target.deps);
        try expectStrings(x.target.srcs, y.target.srcs);
    }
}

/// `got` is `want` sorted, each once.
fn expectStrings(want: []const []const u8, got: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const sorted = try analysis.sortedOnce(arena.allocator(), want);
    try t.expectEqual(sorted.len, got.len);
    for (sorted, got) |x, y| try t.expectEqualStrings(x, y);
}

test "analysis: the bytes of a package's evaluation give it back, its targets' lists sorted, and the same bytes again (defect: a field of the evaluation lost on the way through a job)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try kit.world(a);
    for ([_][]const u8{ "p", "cfg", "" }) |path| {
        const e = try evaluationOf(a, files, path);
        const bytes = try analysis.encode(a, e);
        var why: []const u8 = "";
        const back = try analysis.decode(a, bytes, &why);
        try expectSameEvaluation(e, back);
        try t.expectEqualStrings(bytes, try analysis.encode(a, back));
    }
    try t.expect((try evaluationOf(a, files, "cfg")).configuration);
}

test "analysis: a target's lists are sorted with each string once, as graphstore's builder writes a targets row (defect: a job's row that differs from the client's by a repeated dependency)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try analysis.sortedOnce(a, &.{ "root//b:y", "root//a:x", "root//b:y", "root//a:x" });
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("root//a:x", got[0]);
    try t.expectEqualStrings("root//b:y", got[1]);
    try t.expectEqual(@as(usize, 0), (try analysis.sortedOnce(a, &.{})).len);
}

test "analysis: a package that failed to evaluate gives its validity row alone, holding the message (defect: a failed package read as one with no targets)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try evaluationOf(a, try kit.mini(a), "x");
    try t.expect(e.failed != null);
    var why: []const u8 = "";
    const back = try analysis.decode(a, try analysis.encode(a, e), &why);
    try expectSameEvaluation(e, back);
    try t.expectEqual(@as(usize, 0), back.nodes.len);
}

/// A field of the bytes of an analysis: a string (its length, then its bytes), one byte, or a count.
const Part = union(enum) { str: []const u8, byte: u8, count: u64 };

/// The version byte, then `parts`.
fn bytesOf(a: Allocator, parts: []const Part) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    try w.writer.writeByte(analysis.version);
    for (parts) |p| switch (p) {
        .str => |x| {
            try varint(&w.writer, x.len);
            try w.writer.writeAll(x);
        },
        .byte => |x| try w.writer.writeByte(x),
        .count => |n| try varint(&w.writer, n),
    };
    return w.written();
}

fn varint(w: *std.Io.Writer, v: u64) !void {
    var buf: [table.max_varint]u8 = undefined;
    try w.writeAll(buf[0..table.encodeVarint(&buf, v)]);
}

fn expectBad(a: Allocator, data: []const u8, want: []const u8) !void {
    var why: []const u8 = "";
    try t.expectError(error.BadAnalysis, analysis.decode(a, data, &why));
    try t.expectEqualStrings(want, why);
}

test "analysis: bytes that are not an analysis are refused, each by its message (defect: a damaged answer of a job read as a package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ev = try vt.encodePackage(a, .{ .package = "root//p", .build_file = "root//p/BUCK", .outcome = .{ .evaluated = .{ .configuration = false, .calls = &.{}, .loads = &.{} } } });
    const failed = try vt.encodePackage(a, .{ .package = "root//x", .build_file = "root//x/BUCK", .outcome = .{ .failed = "boom" } });
    const row_a = try at.encodePackage(a, .{ .cell = "root", .path = "p", .names = &.{"a"} });
    const row_q = try at.encodePackage(a, .{ .cell = "root", .path = "q", .names = &.{} });
    const none = try at.encodePackage(a, .{ .cell = "root", .path = "p", .names = &.{} });
    const target_b = try gt.encodeTarget(a, .{ .label = "root//p:b", .kind = "lib", .deps = &.{}, .srcs = &.{} });
    const start = "the analysis of a package does not start with the version byte 0x00";
    const short = "the analysis of a package ends inside a field";
    try expectBad(a, "", start);
    try expectBad(a, "\x01", start);
    const cases = [_]struct { parts: []const Part, want: []const u8 }{
        .{ .parts = &.{}, .want = short },
        .{ .parts = &.{.{ .str = "\x00" }}, .want = "the analysis of a package has its `validity` row that cannot be read: BadRow" },
        .{ .parts = &.{.{ .str = ev }}, .want = short },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 2 } }, .want = "the analysis of root//p has 2 where 0 or 1 says whether a package row follows" },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 1 } }, .want = short },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 0 } }, .want = short },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 0 }, .{ .count = 100 } }, .want = short },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 0 }, .{ .count = 1 }, .{ .byte = 9 }, .{ .byte = 0 } }, .want = short },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 0 }, .{ .count = 1 }, .{ .str = "" }, .{ .byte = 9 } }, .want = short },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 0 }, .{ .count = 1 }, .{ .str = "\x00" }, .{ .str = "" } }, .want = "the analysis of a package has a `targets` row that cannot be read: BadRow" },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 1 }, .{ .str = none }, .{ .count = 0 }, .{ .byte = 0 } }, .want = "the analysis of root//p goes on past its last target" },
        .{ .parts = &.{ .{ .str = failed }, .{ .byte = 1 }, .{ .str = none }, .{ .count = 0 } }, .want = "the analysis of root//x failed, and has targets or a package row" },
        .{ .parts = &.{ .{ .str = failed }, .{ .byte = 0 }, .{ .count = 1 }, .{ .str = target_b }, .{ .str = "" } }, .want = "the analysis of root//x failed, and has targets or a package row" },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 0 }, .{ .count = 0 } }, .want = "the analysis of root//p has no package row" },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 1 }, .{ .str = "\x00" }, .{ .count = 0 } }, .want = "the analysis of a package has its package row that cannot be read: BadRow" },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 1 }, .{ .str = row_q }, .{ .count = 0 } }, .want = "the analysis of root//p has the package row of root//q" },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 1 }, .{ .str = row_a }, .{ .count = 0 } }, .want = "the package row of root//p names 1 targets, and the analysis has 0" },
        .{ .parts = &.{ .{ .str = ev }, .{ .byte = 1 }, .{ .str = row_a }, .{ .count = 1 }, .{ .str = target_b }, .{ .str = "" } }, .want = "the package row of root//p names root//p:a where the analysis has root//p:b" },
    };
    for (cases) |c| try expectBad(a, try bytesOf(a, c.parts), c.want);
}

fn sweepRoundTrip(_: void, a: Allocator, _: bool) !void {
    const e = try evaluationOf(a, try kit.mini(a), "m");
    var why: []const u8 = "";
    const back = try analysis.decode(a, try analysis.encode(a, e), &why);
    try t.expectEqual(e.nodes.len, back.nodes.len);
    // A refusal that reports its reason, for want of memory too.
    if (analysis.decode(a, "\x01", &why)) |_| return error.TestUnexpectedResult else |err| if (err != error.BadAnalysis) return err;
}

test "analysis: each allocation of an encode and a decode refused in turn is out of memory, and no other error" {
    try kit.sweep({}, sweepRoundTrip);
}
