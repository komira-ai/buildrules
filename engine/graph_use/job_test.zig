//! job.zig, `buildrules job-analyze`: the analysis it writes is the bytes an overlay makes of the package in its own process; a package that
//! fails is analysed all the same; what is no package of the tree's root cell, a tree that cannot be opened and an output that cannot be
//! written are refused by their messages; and the arguments are parsed as the usage says.

const std = @import("std");
const Allocator = std.mem.Allocator;
const check_corpus = @import("check_corpus");
const kit = @import("kit_test.zig");
const tree = @import("tree");
const analysis = @import("analysis.zig");
const checkout = @import("checkout.zig");
const job = @import("job.zig");
const t = std.testing;

const Result = struct { code: u8, out: []const u8, err: []const u8, result: []const u8 };

/// The job run over the checkout of `files` (which need not hold RULES.toml) for `package`, with the external cell `ext` mounted unless
/// `cells` says otherwise.
fn runJob(a: Allocator, files: []const kit.File, package: []const u8, cells: ?[]const checkout.CellTree) !Result {
    const repo = try a.create(tree.MemTree);
    repo.* = try tree.MemTree.init(a);
    for (files) |x| try repo.addFile(x[0], x[1]);
    const ext = try a.create(tree.MemTree);
    ext.* = try tree.MemTree.init(a);
    for (kit.ext_files) |x| try ext.addFile(x[0], x[1]);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    var result: std.Io.Writer.Allocating = .init(a);
    const mounted = [_]checkout.CellTree{.{ .cell = "ext", .tree = ext.tree() }};
    const code = job.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .result = &result.writer, .repo = repo.tree(), .cells = cells orelse &mounted, .package = package });
    return .{ .code = code, .out = out.written(), .err = err.written(), .result = result.written() };
}

test "job-analyze: the analysis it writes is the bytes the overlay makes of the package in its own process, for //dir and cell//dir alike (defect: a job's analysis in another format than the client's)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try kit.world(a);
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    const want = try analysis.run(a, f.options(t.allocator, null), try check_corpus.evaluate.natives(a), .{ .cell = "root", .path = "p" });
    for ([_][]const u8{ "//p", "root//p", "//p/" }) |package| {
        const r = try runJob(a, files, package, null);
        try t.expectEqual(job.exit_ok, r.code);
        try t.expectEqualStrings("", r.err);
        try t.expectEqualStrings("root//p: 8 targets\n", r.out);
        try t.expectEqualStrings(want, r.result);
    }
    const root = try runJob(a, files, "//", null);
    try t.expectEqualStrings("root//: 1 targets\n", root.out);
}

test "job-analyze: a package that fails to evaluate is analysed, its message in the analysis, and the run exits 0 (defect: a failed package answered as a failed job)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runJob(a, try kit.mini(a), "//x", null);
    try t.expectEqual(job.exit_ok, r.code);
    try t.expect(std.mem.startsWith(u8, r.out, "root//x: failed: "));
    var why: []const u8 = "";
    const e = try analysis.decode(a, r.result, &why);
    try t.expect(e.failed != null);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "root//x: failed: {s}\n", .{std.mem.sliceTo(e.failed.?, '\n')}), r.out);
}

test "job-analyze refuses: what is no package of the root cell of the tree, a tree without RULES.toml, and a cell RULES.toml does not pin, each exit 1 with its reason (defect: an analysis of a directory that is no package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try kit.world(a);
    const no_build = "is no package of the tree: its directory holds no BUCK file, or RULES.toml ignores it";
    for ([_][2][]const u8{
        .{ "p", "buildrules: job-analyze: p is no package: give //dir or cell//dir\n" },
        .{ "ext//x", "buildrules: job-analyze: ext//x is not of the root cell `root`: the graph holds the packages of the root cell alone\n" },
        .{ "//docs", "buildrules: job-analyze: //docs " ++ no_build ++ "\n" },
        .{ "//skip", "buildrules: job-analyze: //skip " ++ no_build ++ "\n" },
        .{ "//other", "buildrules: job-analyze: //other " ++ no_build ++ "\n" },
    }) |c| {
        const r = try runJob(a, files, c[0], null);
        try t.expectEqual(job.exit_fail, r.code);
        try t.expectEqualStrings(c[1], r.err);
        try t.expectEqualStrings("", r.result);
    }
    const unpinned = [_]checkout.CellTree{.{ .cell = "nope", .tree = undefined }};
    const r = try runJob(a, files, "//p", &unpinned);
    try t.expectEqualStrings("buildrules: job-analyze: --cell-dir names `nope`, which is not an external cell of RULES.toml\n", r.err);
    const bare = try runJob(a, try kit.removing(a, files, "RULES.toml"), "//p", &.{});
    try t.expectEqual(job.exit_fail, bare.code);
    try t.expect(std.mem.startsWith(u8, bare.err, "buildrules: job-analyze: cannot read RULES.toml: "));
    const bad = try runJob(a, try kit.replacing(a, files, "RULES.toml", "cells = 3\n"), "//p", &.{});
    try t.expectEqual(job.exit_fail, bad.code);
}

test "job-analyze: an analysis that cannot be written, or flushed, is exit 1; so is a run out of memory (defect: exit 0 with no analysis written)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.mini(a));
    var small: [1]u8 = undefined;
    var large: [1 << 16]u8 = undefined;
    for ([_][]u8{ &small, &large }) |buf| {
        var result = kit.failingWriter(buf);
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        const code = job.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .result = &result, .repo = f.repo.tree(), .package = "//m" });
        try t.expectEqual(job.exit_fail, code);
        try t.expectEqualStrings("buildrules: job-analyze: cannot write the analysis\n", err.written());
    }
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    var result: std.Io.Writer.Allocating = .init(a);
    const code = job.run(.{ .gpa = failing.allocator(), .out = &out.writer, .err = &err.writer, .result = &result.writer, .repo = f.repo.tree(), .package = "//m" });
    try t.expectEqual(job.exit_fail, code);
    try t.expectEqualStrings("buildrules: job-analyze: out of memory\n", err.written());
}

fn sweepJob(_: void, a: Allocator, _: bool) !void {
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.mini(a));
    // The streams are the caller's and do not fail: the allocations refused are the run's.
    var streams = std.heap.ArenaAllocator.init(t.allocator);
    defer streams.deinit();
    var out: std.Io.Writer.Allocating = .init(streams.allocator());
    var err: std.Io.Writer.Allocating = .init(streams.allocator());
    var result: std.Io.Writer.Allocating = .init(streams.allocator());
    const io: job.Io = .{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .result = &result.writer, .repo = f.repo.tree(), .package = "//m" };
    try t.expectEqual(job.exit_ok, try job.runIn(a, io));
    var refused = io;
    refused.package = "//nothing";
    try t.expectEqual(job.exit_fail, try job.runIn(a, refused));
    // A tree without RULES.toml: the checkout's refusal.
    var bare: kit.Fixture = undefined;
    try bare.init(a, try kit.mini(a));
    const files = try kit.removing(a, try kit.mini(a), "RULES.toml");
    bare.repo = try tree.MemTree.init(a);
    for (files) |x| try bare.repo.addFile(x[0], x[1]);
    var no_rules = io;
    no_rules.repo = bare.repo.tree();
    try t.expectEqual(job.exit_fail, try job.runIn(a, no_rules));
}

test "job-analyze: each allocation of a run refused in turn is out of memory, and no other error" {
    try kit.sweep({}, sweepJob);
}

fn parsed(a: Allocator, argv: []const []const u8) !job.Parsed {
    return job.parse(a, argv);
}

test "job-analyze: the arguments are parsed as the usage says, and each mistake is a usage error naming it (defect: a flag taken for the package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try parsed(a, &.{ "--tree", "repo", "--config", "a.b=c", "--out", "res", "--cell-dir", "ext=e", "root//p" });
    try t.expectEqualStrings("repo", p.args.tree);
    try t.expectEqualStrings("res", p.args.out);
    try t.expectEqualStrings("root//p", p.args.package);
    try t.expectEqualStrings("c", p.args.config[0].value);
    try t.expectEqualStrings("e", p.args.cell_dirs[0].dir);
    for ([_]struct { argv: []const []const u8, want: []const u8 }{
        .{ .argv = &.{ "--out", "r", "//p" }, .want = "give the tree: --tree DIR" },
        .{ .argv = &.{ "--tree", "d", "//p" }, .want = "give the file the analysis is written to: --out FILE" },
        .{ .argv = &.{ "--tree", "d", "--out", "r" }, .want = "give the package: //dir or cell//dir" },
        .{ .argv = &.{ "//p", "//q" }, .want = "give one package, not //p and //q" },
        .{ .argv = &.{"--base"}, .want = "unknown argument --base" },
        .{ .argv = &.{"--tree"}, .want = "--tree needs a value" },
        .{ .argv = &.{ "--tree", "d", "--tree", "e" }, .want = "--tree given twice" },
        .{ .argv = &.{ "--config", "nodot" }, .want = "--config takes SECTION.KEY=VALUE, not nodot" },
        .{ .argv = &.{ "--cell-dir", "x" }, .want = "--cell-dir takes CELL=DIR, not x" },
        .{ .argv = &.{ "--cell-dir", "x=a", "--cell-dir", "x=b" }, .want = "--cell-dir names the cell x twice" },
    }) |c| try t.expectEqualStrings(c.want, (try parsed(a, c.argv)).usage);

    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(job.exit_usage, job.usage(&err.writer, "give the tree: --tree DIR"));
    try t.expectEqualStrings("buildrules: job-analyze: give the tree: --tree DIR\n" ++ job.usage_text, err.written());
}

test "job-analyze: a report that cannot be written does not change the exit: the analysis is what the runner reads (defect: a job failed for its report line)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.mini(a));
    for ([_][]const u8{ "//m", "//x" }) |package| for ([_]usize{ 1, 256 }) |size| {
        // One byte: the report's first write fails; more: its flush does.
        var buf: [256]u8 = undefined;
        var out = kit.failingWriter(buf[0..size]);
        var err: std.Io.Writer.Allocating = .init(a);
        var result: std.Io.Writer.Allocating = .init(a);
        const code = job.run(.{ .gpa = t.allocator, .out = &out, .err = &err.writer, .result = &result.writer, .repo = f.repo.tree(), .package = package });
        try t.expectEqual(job.exit_ok, code);
        try t.expectEqualStrings("", err.written());
        var why: []const u8 = "";
        _ = try analysis.decode(a, result.written(), &why);
    };
}

test "job-analyze refuses a package of a cell RULES.toml does not declare, by the resolver's message (defect: an unknown cell read as the root)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runJob(a, try kit.world(a), "nocell//x", null);
    try t.expectEqual(job.exit_fail, r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-analyze: unknown cell name: `nocell`. known cell names are `"));
    try t.expectEqualStrings("", r.result);
}

fn sweepParse(_: void, a: Allocator, _: bool) !void {
    const p = try job.parse(a, &.{ "--tree", "repo", "--config", "a.b=c", "--config", "d.e=f", "--out", "res", "--cell-dir", "ext=e", "--cell-dir", "two=t", "root//p" });
    try t.expectEqual(@as(usize, 2), p.args.cell_dirs.len);
    for ([_][]const []const u8{
        &.{"--base"},
        &.{ "//p", "//q" },
        &.{"--tree"},
        &.{ "--config", "nodot" },
        &.{ "--cell-dir", "x" },
        &.{ "--cell-dir", "x=a", "--cell-dir", "x=b" },
        &.{ "--tree", "d", "--tree", "e" },
    }) |argv| try t.expect((try job.parse(a, argv)).usage.len > 0);
}

test "job-analyze: each allocation of a parse refused in turn is out of memory, and no other error" {
    try kit.sweep({}, sweepParse);
}
