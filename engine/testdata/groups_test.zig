//! Each group as checked in: buck2/ (the files of Buck2, pinned) and the group's tables (interpreter/, cells/, ...), staged under
//! BUILDRULES_TEST_WORK, run against the engine and against a stub engine that exits 1. The counts are read from the tables, never written
//! here.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const runner = @import("runner.zig");
const tree = runner.tree;
const kit = @import("kit_test.zig");

const Staged = struct { vendored: tree.Tree, tables: tree.Tree, cases: []const runner.tables.Case, exclusions: []const runner.tables.Exclusion };

/// The groups of Buck2's tests/core the harness runs: each directory BUCK stages beside buck2/ (`_GROUPS`) holds a group's tables. Each must
/// have its data in buck2/<group>/, and each directory of buck2/ other than bundled/ must be a group, so the two lists cannot drift.
fn groupsOf(a: Allocator) ![]const []const u8 {
    var work = try std.fs.cwd().openDir(try kit.staged(a, ""), .{ .iterate = true });
    defer work.close();
    var out: std.ArrayList([]const u8) = .empty;
    var it = work.iterate();
    while (try it.next()) |e| {
        if (e.kind == .directory and !std.mem.eql(u8, e.name, "buck2")) try out.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    var data = try std.fs.cwd().openDir(try kit.staged(a, "buck2"), .{ .iterate = true });
    defer data.close();
    var names: std.ArrayList([]const u8) = .empty;
    var dit = data.iterate();
    while (try dit.next()) |e| {
        if (e.kind == .directory and !std.mem.eql(u8, e.name, "bundled")) try names.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    try t.expectEqual(names.items.len, out.items.len);
    for (names.items, out.items) |n, g| try t.expectEqualStrings(n, g);
    try t.expect(out.items.len > 0);
    return out.items;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The staged directories as trees, and the rows of the tables of `group`.
fn staged(a: Allocator, group: []const u8) !Staged {
    const vendored = try a.create(tree.DirTree);
    vendored.* = tree.DirTree.init(try std.fs.cwd().openDir(try kit.staged(a, "buck2"), .{ .iterate = true }));
    const own = try a.create(tree.DirTree);
    own.* = tree.DirTree.init(try std.fs.cwd().openDir(try kit.staged(a, group), .{ .iterate = true }));
    var d: runner.tables.Diag = .{ .a = a };
    var tf: tree.Failure = .{};
    return .{
        .vendored = vendored.tree(),
        .tables = own.tree(),
        .cases = try runner.tables.cases(a, try own.tree().read(a, "cases.tsv", &tf), &d),
        .exclusions = try runner.tables.exclusions(a, try own.tree().read(a, "exclusions.tsv", &tf), &d),
    };
}

fn runGroup(a: Allocator, group: []const u8, s: Staged, eng: runner.engine.Engine) !kit.Ran {
    var report: std.Io.Writer.Allocating = .init(a);
    var d: runner.tables.Diag = .{ .a = a };
    const o: runner.Options = .{ .gpa = t.allocator, .vendored = s.vendored, .tables = s.tables, .group = group, .engine = eng };
    const summary = runner.run(a, o, &report.writer, &d) catch |e| {
        std.debug.print("the group {s} was refused: {s}\n", .{ group, d.message });
        return e;
    };
    return .{ .summary = summary, .report = report.written(), .refusal = "" };
}

/// Expects every case of `group` to pass on the engine, every exclusion to be reported, and each reason and the totals counted.
fn expectGroupPasses(group: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try staged(a, group);
    const r = try runGroup(a, group, s, runner.engine.real());
    if (r.summary.?.passed != r.summary.?.cases) std.debug.print("{s}:\n{s}", .{ group, r.report });
    try t.expectEqual(runner.Summary{ .passed = s.cases.len, .cases = s.cases.len, .excluded = s.exclusions.len }, r.summary.?);
    var counts: [runner.tables.Reason.all.len]usize = @splat(0);
    for (s.exclusions) |x| counts[x.reason.index()] += 1;
    var tail: std.ArrayList(u8) = .empty;
    for (runner.tables.Reason.all, counts) |reason, k| {
        if (k > 0) try tail.print(a, "excluded as {s}: {d}\n", .{ reason.text(), k });
    }
    try tail.print(a, "cases {d}/{d} excluded {d}\n", .{ s.cases.len, s.cases.len, s.exclusions.len });
    try t.expect(std.mem.endsWith(u8, r.report, tail.items));
    for (s.cases) |c| try t.expect(std.mem.indexOf(u8, r.report, try std.fmt.allocPrint(a, "pass {s} ({s})\n", .{ c.id, c.source })) != null);
}

test "every case of each group passes on the engine, every exclusion is reported, and each reason and the totals are counted" {
    var list_arena = std.heap.ArenaAllocator.init(t.allocator);
    defer list_arena.deinit();
    // Every group is run, and each that fails prints its report, before the test fails.
    var failed: usize = 0;
    for (try groupsOf(list_arena.allocator())) |group| {
        expectGroupPasses(group) catch |e| {
            std.debug.print("the group {s} failed: {s}\n", .{ group, @errorName(e) });
            failed += 1;
        };
    }
    try t.expectEqual(@as(usize, 0), failed);
}

/// Whether `c` runs `uquery` (or `query`, its other name): the runner runs it over both graphs.
fn isUquery(c: runner.tables.Case) bool {
    return std.mem.eql(u8, c.argv[0], "uquery") or std.mem.eql(u8, c.argv[0], "query");
}

/// Whether `c` runs `build`: the runner runs it in the fake sandbox, then in the Linux one.
fn isBuild(c: runner.tables.Case) bool {
    return std.mem.eql(u8, c.argv[0], "build");
}

test "a stub engine that exits 1 passes no case of any group that wants exit 0" {
    var list_arena = std.heap.ArenaAllocator.init(t.allocator);
    defer list_arena.deinit();
    for (try groupsOf(list_arena.allocator())) |group| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const s = try staged(a, group);
        var stub: kit.Scripted = .{ .a = a, .code = 1 };
        const r = try runGroup(a, group, s, stub.engine_());
        var want_failure: usize = 0;
        for (s.cases) |c| {
            switch (c.exit) {
                .nonzero => want_failure += 1,
                .code => |code| {
                    if (code == 1) {
                        want_failure += 1;
                        continue;
                    }
                    // A uquery case's failure names the graph it ran over, the one in memory first; a build's the sandbox, the fake one
                    // first.
                    const over = if (isUquery(c)) "over the graph memory: " else if (isBuild(c)) "in the fake sandbox: " else "";
                    const line = try std.fmt.allocPrint(a, "fail {s} ({s}): {s}exit 1, want {d}\n", .{ c.id, c.source, over, code });
                    try t.expect(std.mem.indexOf(u8, r.report, line) != null);
                },
            }
        }
        try t.expect(r.summary.?.passed <= want_failure);
        // Each case runs once, a uquery case a second time, over the stored graph, and a build in the Linux sandbox, when its first run
        // is what it expects.
        var again: usize = 0;
        for (s.cases) |c| again += @intFromBool(isUquery(c) or isBuild(c));
        try t.expect(stub.runs >= s.cases.len and stub.runs <= s.cases.len + again);
    }
}

test "each id names the file of its source, and its line when a test is split; each case runs its test file's data directory" {
    var list_arena = std.heap.ArenaAllocator.init(t.allocator);
    defer list_arena.deinit();
    for (try groupsOf(list_arena.allocator())) |group| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const s = try staged(a, group);
        // Each id is FILE::FUNCTION, then `#LINE` for one assertion of a test split across rows; the source names the same file.
        for (s.cases) |c| try expectIdMatchesSource(c.id, c.source);
        for (s.exclusions) |x| try expectIdMatchesSource(x.id, x.source);
        // Each data directory a case names is the data directory of its test file.
        for (s.cases) |c| {
            const stem = c.id[0..std.mem.indexOf(u8, c.id, "::").?];
            try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ stem, "_data" }), c.dir[0 .. std.mem.indexOfScalar(u8, c.dir, '/') orelse c.dir.len]);
        }
    }
}

fn expectIdMatchesSource(id: []const u8, source: []const u8) !void {
    const sep = std.mem.indexOf(u8, id, "::") orelse return error.TestIdWithoutFunction;
    const colon = std.mem.lastIndexOfScalar(u8, source, ':').?;
    try t.expectEqualStrings(id[0..sep], source[0 .. colon - ".rs".len]);
    // The line of the check, then `:ITEM` for each item of a loop over a one-line list (cquery/cases.tsv).
    if (std.mem.indexOfScalar(u8, id, '#')) |hash| {
        const line = id[hash + 1 ..];
        try t.expectEqualStrings(line[0 .. std.mem.indexOfScalar(u8, line, ':') orelse line.len], source[colon + 1 ..]);
    }
}
