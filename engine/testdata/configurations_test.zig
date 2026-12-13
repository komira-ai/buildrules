//! The configurations group as checked in: buck2/ (the files of Buck2, pinned) and configurations/ (the tables), staged under
//! BUILDRULES_TEST_WORK, run against the engine and against a stub engine that exits 1. The counts are read from the tables, never written
//! here.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const runner = @import("runner.zig");
const tree = runner.tree;
const kit = @import("kit_test.zig");

const Staged = struct { vendored: tree.Tree, tables: tree.Tree, cases: []const runner.tables.Case, exclusions: []const runner.tables.Exclusion };

/// The staged directories as trees, and the rows of the group's tables.
fn staged(a: Allocator) !Staged {
    const vendored = try a.create(tree.DirTree);
    vendored.* = tree.DirTree.init(try std.fs.cwd().openDir(try kit.staged(a, "buck2"), .{ .iterate = true }));
    const own = try a.create(tree.DirTree);
    own.* = tree.DirTree.init(try std.fs.cwd().openDir(try kit.staged(a, "configurations"), .{ .iterate = true }));
    var d: runner.tables.Diag = .{ .a = a };
    var tf: tree.Failure = .{};
    return .{
        .vendored = vendored.tree(),
        .tables = own.tree(),
        .cases = try runner.tables.cases(a, try own.tree().read(a, "cases.tsv", &tf), &d),
        .exclusions = try runner.tables.exclusions(a, try own.tree().read(a, "exclusions.tsv", &tf), &d),
    };
}

fn runConfigurations(a: Allocator, s: Staged, eng: runner.engine.Engine) !kit.Ran {
    var report: std.Io.Writer.Allocating = .init(a);
    var d: runner.tables.Diag = .{ .a = a };
    const o: runner.Options = .{ .gpa = t.allocator, .vendored = s.vendored, .tables = s.tables, .group = "configurations", .engine = eng };
    const summary = runner.run(a, o, &report.writer, &d) catch |e| {
        std.debug.print("the configurations group was refused: {s}\n", .{d.message});
        return e;
    };
    return .{ .summary = summary, .report = report.written(), .refusal = "" };
}

test "every case of the configurations group passes on the engine, every exclusion is reported, and the totals line counts them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try staged(a);
    const r = try runConfigurations(a, s, runner.engine.real());
    if (r.summary.?.passed != r.summary.?.cases) std.debug.print("{s}", .{r.report});
    try t.expect(s.cases.len > 0);
    try t.expectEqual(runner.Summary{ .passed = s.cases.len, .cases = s.cases.len, .excluded = s.exclusions.len }, r.summary.?);
    var daemon: usize = 0;
    for (s.exclusions) |x| {
        if (std.mem.eql(u8, x.reason, runner.daemon_only)) daemon += 1;
    }
    try t.expect(daemon > 0);
    const totals = try std.fmt.allocPrint(a, "\nexcluded as daemon-only: {d}\ncases {d}/{d} excluded {d}\n", .{ daemon, s.cases.len, s.cases.len, s.exclusions.len });
    try t.expect(std.mem.endsWith(u8, r.report, totals));
    for (s.cases) |c| try t.expect(std.mem.indexOf(u8, r.report, try std.fmt.allocPrint(a, "pass {s} ({s})\n", .{ c.id, c.source })) != null);
}

test "a stub engine that exits 1 passes no case of the configurations group that wants exit 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try staged(a);
    var stub: kit.Scripted = .{ .a = a, .code = 1 };
    const r = try runConfigurations(a, s, stub.engine_());
    var want_failure: usize = 0;
    for (s.cases) |c| {
        switch (c.exit) {
            .nonzero => want_failure += 1,
            .code => |code| {
                if (code == 1) {
                    want_failure += 1;
                    continue;
                }
                const line = try std.fmt.allocPrint(a, "fail {s} ({s}): exit 1, want {d}\n", .{ c.id, c.source, code });
                try t.expect(std.mem.indexOf(u8, r.report, line) != null);
            },
        }
    }
    try t.expect(r.summary.?.passed <= want_failure);
    try t.expectEqual(s.cases.len, stub.runs);
}

test "each id names the file of its source, and its line when a test is split; each case runs its test file's data directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try staged(a);
    // Each id is FILE::FUNCTION, then `#LINE` for one assertion of a test split across rows; the source names the same file.
    for (s.cases) |c| try expectIdMatchesSource(c.id, c.source);
    for (s.exclusions) |x| try expectIdMatchesSource(x.id, x.source);
    // Each data directory a case names is the data directory of its test file.
    for (s.cases) |c| {
        const stem = c.id[0..std.mem.indexOf(u8, c.id, "::").?];
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ stem, "_data" }), c.dir[0 .. std.mem.indexOfScalar(u8, c.dir, '/') orelse c.dir.len]);
    }
}

fn expectIdMatchesSource(id: []const u8, source: []const u8) !void {
    const sep = std.mem.indexOf(u8, id, "::") orelse return error.TestIdWithoutFunction;
    const colon = std.mem.lastIndexOfScalar(u8, source, ':').?;
    try t.expectEqualStrings(id[0..sep], source[0 .. colon - ".rs".len]);
    if (std.mem.indexOfScalar(u8, id, '#')) |hash| try t.expectEqualStrings(id[hash + 1 ..], source[colon + 1 ..]);
}
