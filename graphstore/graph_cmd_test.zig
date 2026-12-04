//! graph_command: `buildrules graph from-buck2` and `graph check`, run as the program runs them, in a temporary directory, with a fake Buck2
//! (and the real runner against the busybox applet `cat`, which the test action puts on PATH). What each prints on success, each usage error (exit 2), and each failure (exit 1) with its
//! message: a file that cannot be read or written, a refusal of the producer, a Buck2 that cannot start or exits non-zero, answers Buck2 marked
//! as errors, and answers that differ from the tables.
const std = @import("std");
const Allocator = std.mem.Allocator;
const mf = @import("manifest.zig");
const fb = @import("from_buck2.zig");
const gc = @import("graph_cmd.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const gt = @import("graph_tables.zig");
const t = std.testing;

/// The fake Buck2: an answer for each kind of command, and every command line it was given.
const Fake = struct {
    var version: []const u8 = "buck2 2026-09-15 fake\n";
    var version_code: u8 = 0;
    var uquery: []const u8 = B.subset;
    var uquery_code: u8 = 0;
    var deps: []const u8 = B.subset_deps;
    var deps_code: u8 = 0;
    var rdeps: []const u8 = B.subset_rdeps;
    var owner: []const u8 = B.subset_owner;
    var fail_start = false;
    var lines: std.ArrayList(u8) = .empty;

    fn reset() void {
        version_code = 0;
        uquery = B.subset;
        uquery_code = 0;
        deps = B.subset_deps;
        deps_code = 0;
        rdeps = B.subset_rdeps;
        owner = B.subset_owner;
        fail_start = false;
        lines.clearAndFree(t.allocator);
    }

    fn has(argv: []const []const u8, word: []const u8) bool {
        for (argv) |a| {
            if (std.mem.eql(u8, a, word)) return true;
        }
        return false;
    }

    fn run(gpa: Allocator, _: std.fs.Dir, argv: []const []const u8) anyerror!gc.Ran {
        for (argv, 0..) |a, i| {
            if (i > 0) try lines.append(t.allocator, ' ');
            try lines.appendSlice(t.allocator, a);
        }
        try lines.append(t.allocator, '\n');
        if (fail_start) return error.FileNotFound;
        const out: struct { []const u8, u8 } = if (has(argv, "--version")) .{ version, version_code } else if (has(argv, "--output-all-attributes")) .{ uquery, uquery_code } else if (has(argv, "deps(%s, 1)")) .{ deps, deps_code } else if (has(argv, "rdeps(//..., %s, 1)")) .{ rdeps, 0 } else .{ owner, 0 };
        const stdout = try gpa.dupe(u8, out[0]);
        errdefer gpa.free(stdout);
        // What Buck2 says on its standard error: the command prints it when Buck2 fails.
        return .{ .code = out[1], .stdout = stdout, .stderr = try gpa.dupe(u8, if (out[1] == 0) "" else "buck2 says no\n") };
    }
};

const Cmd = struct {
    tmp: std.testing.TmpDir,
    buf: [4096]u8 = undefined,
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,

    fn init() !Cmd {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var repo = try tmp.dir.makeOpenPath("repo", .{});
        defer repo.close();
        try B.checkout(repo, 1);
        Fake.reset();
        return .{ .tmp = tmp, .out = .init(t.allocator), .err = .init(t.allocator) };
    }

    fn deinit(c: *Cmd) void {
        c.out.deinit();
        c.err.deinit();
        c.tmp.cleanup();
        Fake.reset();
    }

    fn io(c: *Cmd, gpa: Allocator) gc.Io {
        return .{ .gpa = gpa, .dir = c.tmp.dir, .out = &c.out.writer, .err = &c.err.writer, .runner = Fake.run };
    }

    /// Runs the command line; clears what earlier runs printed. Then runs it once more with standard output and standard error that fail
    /// every write: the exit code is the same (a message that cannot be written changes nothing), and what it ran is not logged twice.
    fn run(c: *Cmd, argv: []const []const u8) u8 {
        c.out.clearRetainingCapacity();
        c.err.clearRetainingCapacity();
        const code = gc.run(c.io(t.allocator), argv);
        const logged = Fake.lines.items.len;
        var failing: std.Io.Writer = .failing;
        var replay = c.io(t.allocator);
        replay.out = &failing;
        replay.err = &failing;
        const again = gc.run(replay, argv);
        Fake.lines.shrinkRetainingCapacity(logged);
        if (again != code) std.debug.panic("exit {d} with failing streams, {d} without", .{ again, code });
        return code;
    }

    fn put(c: *Cmd, path: []const u8, data: []const u8) !void {
        try c.tmp.dir.writeFile(.{ .sub_path = path, .data = data });
    }
};

fn expectUsage(c: *Cmd, argv: []const []const u8, says: []const u8) !void {
    try t.expectEqual(gc.exit_usage, c.run(argv));
    try t.expectEqualStrings("", c.out.written());
    const want = try std.fmt.allocPrint(t.allocator, "buildrules: graph: {s}\n{s}", .{ says, gc.usage_text });
    defer t.allocator.free(want);
    try t.expectEqualStrings(want, c.err.written());
}

fn expectFail(c: *Cmd, argv: []const []const u8, says: []const u8) !void {
    try t.expectEqual(gc.exit_fail, c.run(argv));
    try t.expectEqualStrings(says, c.err.written());
}

/// Like `expectFail`, for a message whose end names an error of the file system that may differ between kernels.
fn expectFailStart(c: *Cmd, argv: []const []const u8, starts: []const u8) !void {
    try t.expectEqual(gc.exit_fail, c.run(argv));
    try t.expect(std.mem.startsWith(u8, c.err.written(), starts));
}

test "graph_command: help, and usage errors of the command and its subcommands" {
    var c = try Cmd.init();
    defer c.deinit();
    try t.expectEqual(gc.exit_ok, c.run(&.{"--help"}));
    try t.expectEqualStrings(gc.usage_text ++ "\n", c.out.written());
    try t.expectEqual(gc.exit_ok, c.run(&.{"-h"}));
    try expectUsage(&c, &.{}, "no subcommand");
    try expectUsage(&c, &.{"nope"}, "unknown subcommand nope");

    const fb2 = "from-buck2";
    try expectUsage(&c, &.{ fb2, "--uquery" }, "--uquery needs a value");
    try expectUsage(&c, &.{ fb2, "--bogus", "x" }, "unknown flag --bogus");
    try expectUsage(&c, &.{ fb2, "--cell", "a", "--cell", "b" }, "--cell is given twice");
    try expectUsage(&c, &.{fb2}, "--uquery is required");
    try expectUsage(&c, &.{ fb2, "--uquery", "q" }, "--cell is required");
    try expectUsage(&c, &.{ fb2, "--uquery", "q", "--cell", "c" }, "--trunk is required");
    try expectUsage(&c, &.{ fb2, "--uquery", "q", "--cell", "c", "--trunk", "x" }, "--trunk x is not a number");
    try expectUsage(&c, &.{ fb2, "--uquery", "q", "--cell", "c", "--trunk", "1" }, "--out is required");
    const all = [_][]const u8{ fb2, "--uquery", "q", "--cell", "c", "--trunk", "1", "--out", "o" };
    try expectUsage(&c, &(all ++ [_][]const u8{ "--base", "abc" }), "--base abc is not a manifest digest (64 hex digits)");
    try expectUsage(&c, &(all ++ [_][]const u8{ "--base", "g" ** 64 }), "--base " ++ "g" ** 64 ++ " is not a manifest digest (64 hex digits)");
    try expectUsage(&c, &(all ++ [_][]const u8{ "--space", "a/b" }), "--space a/b is not a name");

    try expectUsage(&c, &.{"check"}, "--buck2 is required");
    try expectUsage(&c, &.{ "check", "--buck2", "b" }, "--cell is required");
    try expectUsage(&c, &.{ "check", "--buck2", "b", "--cell", "c" }, "--out is required");
    const chk = [_][]const u8{ "check", "--buck2", "b", "--cell", "c", "--out", "o" };
    try expectUsage(&c, &(chk ++ [_][]const u8{ "--space", ".x" }), "--space .x is not a name");
    try expectUsage(&c, &(chk ++ [_][]const u8{ "--trunk", "-1" }), "--trunk -1 is not a number");
    try expectUsage(&c, &(chk ++ [_][]const u8{ "--sample", "many" }), "--sample many is not a number");
    try expectUsage(&c, &(chk ++ [_][]const u8{"--buck2-config"}), "--buck2-config needs a value");
}

/// What the command must print for the uquery output `json` written as a base at `trunk` (and, with `on`, as a delta for `trunk` on the base
/// of that output at that trunk), from the checkout of trunk 1: the same writes through the library, into a store in memory.
const Expected = struct {
    digest: mf.Digest,
    text: []u8,

    fn deinit(x: Expected) void {
        t.allocator.free(x.text);
    }
};

fn expected(json: []const u8, trunk: u64, on: ?struct { []const u8, u64 }) !Expected {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var g = try B.build(t.allocator, json, x.repo);
    defer g.deinit();
    const w = if (on) |base| blk: {
        var gb = try B.build(t.allocator, base[0], x.repo);
        defer gb.deinit();
        const b = try fb.writeBase(t.allocator, ms.store(), B.space, base[1], &gb);
        break :blk try fb.writeDelta(t.allocator, ms.store(), B.space, trunk, &g, b.digest);
    } else try fb.writeBase(t.allocator, ms.store(), B.space, trunk, &g);
    var aw: std.Io.Writer.Allocating = .init(t.allocator);
    defer aw.deinit();
    try aw.writer.print("manifest {x}\ntrunk {d}\ngraph: {d} targets, {d} edges, {d} files\n", .{ w.digest[0..], trunk, g.of(.targets).len, g.of(.edges).len, g.of(.files).len });
    for (gt.names, w.counts) |name, c| try aw.writer.print("table {s}: {d} rows, {d} tombstones\n", .{ name, c.rows, c.tombstones });
    return .{ .digest = w.digest, .text = try aw.toOwnedSlice() };
}

test "graph_command: from-buck2 writes a base, then a delta on it, and prints what it wrote" {
    var c = try Cmd.init();
    defer c.deinit();
    try c.put("q1.json", B.subset);
    try c.put("q2.json", B.next);
    try t.expectEqual(gc.exit_ok, c.run(&.{ "from-buck2", "--uquery", "q1.json", "--cell", "buildrules", "--trunk", "1", "--out", "o", "--repo", "repo" }));
    const e1 = try expected(B.subset, 1, null);
    defer e1.deinit();
    try t.expectEqualStrings(e1.text, c.out.written());
    try t.expectEqualStrings("", c.err.written());
    // The numbers the base report gives (the rows of the pinned subset).
    try t.expect(std.mem.indexOf(u8, e1.text, "graph: 13 targets, 17 edges, 18 files\ntable attrs: 19 rows, 0 tombstones\ntable edges: 17 rows, 0 tombstones\n") != null);
    // The head of the space names it.
    const head = try c.tmp.dir.readFileAlloc(t.allocator, "o/graph/main/head", 1024);
    defer t.allocator.free(head);
    const hex = std.fmt.bytesToHex(e1.digest, .lower);
    try t.expect(std.mem.indexOf(u8, head, &hex) != null);

    try t.expectEqual(gc.exit_ok, c.run(&.{ "from-buck2", "--uquery", "q2.json", "--cell", "buildrules", "--trunk", "2", "--out", "o", "--repo", "repo", "--base", &hex, "--space", "main" }));
    const e2 = try expected(B.next, 2, .{ B.subset, 1 });
    defer e2.deinit();
    try t.expectEqualStrings(e2.text, c.out.written());
    try t.expect(std.mem.indexOf(u8, e2.text, "table targets: 4 rows, 1 tombstones\n") != null);
}

test "graph_command: from-buck2 fails, saying why, on files it cannot read or write and on what the producer refuses" {
    var c = try Cmd.init();
    defer c.deinit();
    try c.put("q.json", B.subset);
    try c.put("bad.json", "[]");
    try c.put("long.json", "{\"buildrules//:t\":{\"buck.type\":\"x\",\"buck.deps\":[],\"src\":\"buildrules///" ++ "n" ** 300 ++ "\"}}");
    try c.put("afile", "");
    const args = [_][]const u8{ "--cell", "buildrules", "--trunk", "1", "--repo", "repo" };
    try expectFail(&c, &([_][]const u8{ "from-buck2", "--uquery", "none.json", "--out", "o" } ++ args), "buildrules: graph: cannot read none.json: FileNotFound\n");
    try expectFail(&c, &.{ "from-buck2", "--uquery", "q.json", "--out", "o", "--cell", "buildrules", "--trunk", "1", "--repo", "none" }, "buildrules: graph: cannot open the checkout none: FileNotFound\n");
    try expectFailStart(&c, &([_][]const u8{ "from-buck2", "--uquery", "q.json", "--out", "afile" } ++ args), "buildrules: graph: cannot open afile: ");
    try expectFail(&c, &([_][]const u8{ "from-buck2", "--uquery", "bad.json", "--out", "o" } ++ args), "buildrules: graph: BadUquery: the uquery output is not an object of targets\n");
    try expectFail(&c, &([_][]const u8{ "from-buck2", "--uquery", "long.json", "--out", "o" } ++ args), "buildrules: graph: NameTooLong\n");
    // A base the store does not hold.
    try expectFail(&c, &([_][]const u8{ "from-buck2", "--uquery", "q.json", "--out", "o", "--base", "00" ** 32 } ++ args), "buildrules: graph: NotFound\n");
}

test "graph_command: check runs Buck2's version, the uquery and the three queries, writes their outputs, and verifies" {
    var c = try Cmd.init();
    defer c.deinit();
    try t.expectEqual(gc.exit_ok, c.run(&.{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o", "--repo", "repo", "--buck2-config", "k=v", "--buck2-config", "x.y=z" }));
    const e = try expected(B.subset, 1, null);
    defer e.deinit();
    const want = try std.fmt.allocPrint(t.allocator, "buck2: buck2 2026-09-15 fake\n{s}verified: deps 13/13 and rdeps 13/13 targets, owner 18/18 paths\n", .{e.text});
    defer t.allocator.free(want);
    try t.expectEqualStrings(want, c.out.written());
    try t.expectEqualStrings("", c.err.written());
    // Buck2's outputs, beside the tables.
    for ([_][2][]const u8{ .{ "o/buck2/uquery.json", B.subset }, .{ "o/buck2/deps.json", B.subset_deps }, .{ "o/buck2/rdeps.json", B.subset_rdeps }, .{ "o/buck2/owner.json", B.subset_owner } }) |f| {
        const got = try c.tmp.dir.readFileAlloc(t.allocator, f[0], 1 << 20);
        defer t.allocator.free(got);
        try t.expectEqualStrings(f[1], got);
    }
    // Every command line: the configuration after the command, the arguments of a multi-query last.
    var it = std.mem.splitScalar(u8, Fake.lines.items, '\n');
    try t.expectEqualStrings("b2 --version", it.next().?);
    try t.expectEqualStrings("b2 uquery --output-all-attributes --json //... -c k=v -c x.y=z", it.next().?);
    try t.expect(std.mem.startsWith(u8, it.next().?, "b2 uquery --json deps(%s, 1) -c k=v -c x.y=z buildrules//"));
    try t.expect(std.mem.startsWith(u8, it.next().?, "b2 uquery --json rdeps(//..., %s, 1) -c k=v -c x.y=z buildrules//"));
    const owner_line = it.next().?;
    try t.expect(std.mem.startsWith(u8, owner_line, "b2 uquery --json owner(%s) -c k=v -c x.y=z "));
    try t.expectEqual(@as(usize, 18), std.mem.count(u8, owner_line, " ") - 7);
    try t.expectEqualStrings("", it.next().?);
    try t.expectEqual(@as(?[]const u8, null), it.next());
}

test "graph_command: without --repo the checkout is the current directory" {
    var c = try Cmd.init();
    defer c.deinit();
    try c.put("q.json", "{\"buildrules//:t\":{\"buck.type\":\"x\",\"buck.deps\":[],\"srcs\":[\"buildrules///q.json\"]}}");
    try t.expectEqual(gc.exit_ok, c.run(&.{ "from-buck2", "--uquery", "q.json", "--cell", "buildrules", "--trunk", "1", "--out", "o" }));
    try t.expect(std.mem.endsWith(u8, c.out.written(), "table files: 1 rows, 0 tombstones\ntable targets: 1 rows, 0 tombstones\n"));
    // The file's row holds the digest of q.json as the current directory has it.
    var store = @import("object_store.zig").DirStore.init(t.allocator, try c.tmp.dir.openDir("o", .{}));
    defer store.root.close();
    var r = try @import("reader.zig").GraphReader.open(t.allocator, store.store(), "main", .head);
    defer r.deinit();
    const v = (try r.get("files", &@import("keys.zig").h64("q.json"))).?;
    const f = try gt.decodeFile(t.allocator, v);
    defer t.allocator.free(f.owners);
    var want: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(try c.tmp.dir.readFile("q.json", &c.buf), &want, .{});
    try t.expectEqualSlices(u8, &want, &f.sha256);

    Fake.uquery = "{}";
    try t.expectEqual(gc.exit_ok, c.run(&.{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o2" }));
    try t.expectEqual(gc.exit_fail, c.run(&.{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o2", "--repo", "q.json" }));
}

test "graph_command: check samples the first N targets and paths, and an empty graph asks Buck2 nothing more" {
    var c = try Cmd.init();
    defer c.deinit();
    try t.expectEqual(gc.exit_ok, c.run(&.{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o", "--repo", "repo", "--sample", "2" }));
    try t.expect(std.mem.endsWith(u8, c.out.written(), "verified: deps 2/2 and rdeps 2/2 targets, owner 2/2 paths\n"));

    Fake.reset();
    Fake.uquery = "{}";
    try t.expectEqual(gc.exit_ok, c.run(&.{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o2", "--repo", "repo" }));
    try t.expect(std.mem.endsWith(u8, c.out.written(), "verified: deps 0/0 and rdeps 0/0 targets, owner 0/0 paths\n"));
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, Fake.lines.items, "\n"));
    const deps = try c.tmp.dir.readFileAlloc(t.allocator, "o2/buck2/deps.json", 1024);
    defer t.allocator.free(deps);
    try t.expectEqualStrings("{}", deps);
}

test "graph_command: check fails on any difference from Buck2, naming each" {
    var c = try Cmd.init();
    defer c.deinit();
    Fake.owner = "{}";
    try t.expectEqual(gc.exit_fail, c.run(&.{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o", "--repo", "repo", "--sample", "1" }));
    try t.expect(std.mem.endsWith(u8, c.out.written(), "verified: deps 1/1 and rdeps 1/1 targets, owner 0/1 paths\n"));
    const err = c.err.written();
    try t.expect(std.mem.startsWith(u8, err, "owner "));
    try t.expect(std.mem.endsWith(u8, err, "buildrules: graph: 1 answers of the tables differ from Buck2's\n"));
}

test "graph_command: check fails when Buck2 cannot start, exits non-zero, or answers with an error" {
    var c = try Cmd.init();
    defer c.deinit();
    const argv = [_][]const u8{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o", "--repo", "repo" };
    Fake.fail_start = true;
    try expectFail(&c, &argv, "buildrules: graph: cannot run b2: FileNotFound\n");
    Fake.reset();
    Fake.version_code = 1;
    try expectFail(&c, &argv, "buck2 says no\nbuildrules: graph: buck2 --version exited 1\n");
    Fake.reset();
    Fake.uquery_code = 3;
    try expectFail(&c, &argv, "buck2 says no\nbuildrules: graph: buck2 uquery exited 3\n");
    Fake.reset();
    Fake.deps_code = 4;
    try expectFail(&c, &argv, "buck2 says no\nbuildrules: graph: deps(%s, 1) exited 4\n");
    Fake.reset();
    Fake.uquery = "[]";
    try expectFail(&c, &argv, "buildrules: graph: BadUquery: the uquery output is not an object of targets\n");
    Fake.reset();
    Fake.deps = "{\"buildrules//:VERSION\":{\"$error\":\"no\"}}";
    try expectFail(&c, &argv, "buildrules: graph: the answers of deps(%s, 1): QueryFailed\n");
}

test "graph_command: check fails, saying why, when it cannot open or write what it needs" {
    var c = try Cmd.init();
    defer c.deinit();
    const base = [_][]const u8{ "check", "--buck2", "b2", "--cell", "buildrules", "--repo", "repo" };
    try expectFail(&c, &.{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o", "--repo", "none" }, "buildrules: graph: cannot open the checkout none: FileNotFound\n");
    try c.put("afile", "");
    try expectFailStart(&c, &(base ++ [_][]const u8{ "--out", "afile" }), "buildrules: graph: cannot open afile: ");
    try c.tmp.dir.makePath("o1");
    try c.put("o1/buck2", "");
    try expectFailStart(&c, &(base ++ [_][]const u8{ "--out", "o1" }), "buildrules: graph: cannot make o1/buck2: ");
    try c.tmp.dir.makePath("o2/buck2/uquery.json");
    try expectFailStart(&c, &(base ++ [_][]const u8{ "--out", "o2" }), "buildrules: graph: cannot write buck2/uquery.json: ");
    try c.tmp.dir.makePath("o3/buck2/rdeps.json");
    try expectFailStart(&c, &(base ++ [_][]const u8{ "--out", "o3" }), "buildrules: graph: cannot write buck2/rdeps.json: ");
    // A head at trunk 1 of another graph: the base for trunk 1 is refused (head.zig `advance`).
    try t.expectEqual(gc.exit_ok, c.run(&(base ++ [_][]const u8{ "--out", "o4" })));
    Fake.uquery = B.next;
    try expectFail(&c, &(base ++ [_][]const u8{ "--out", "o4" }), "buildrules: graph: HeadConflict\n");
}

fn runSweep(gpa: Allocator, argv: []const []const u8) anyerror!void {
    var c = try Cmd.init();
    defer c.deinit();
    try c.put("q1.json", B.subset);
    try c.put("q2.json", B.next);
    const code = gc.run(c.io(gpa), argv);
    if (code != gc.exit_ok) return error.OutOfMemory;
}

test "graph_command: an allocation that fails anywhere in from-buck2 or check ends the command with exit 1" {
    // runSweep turns any exit other than 0 into OutOfMemory: a run that meets no failure must exit 0, and each that does must not (B.sweepOom).
    try B.sweepOom(@as([]const []const u8, &.{ "from-buck2", "--uquery", "q1.json", "--cell", "buildrules", "--trunk", "1", "--out", "o", "--repo", "repo" }), runSweep);
    try B.sweepOom(@as([]const []const u8, &.{ "check", "--buck2", "b2", "--cell", "buildrules", "--out", "o", "--repo", "repo", "--buck2-config", "k=v", "--sample", "3" }), runSweep);
}

fn deltaSweep(gpa: Allocator, hex: *const [64]u8) anyerror!void {
    var c = try Cmd.init();
    defer c.deinit();
    try c.put("q1.json", B.subset);
    try c.put("q2.json", B.next);
    if (c.run(&.{ "from-buck2", "--uquery", "q1.json", "--cell", "buildrules", "--trunk", "1", "--out", "o", "--repo", "repo" }) != 0) return error.Setup;
    const code = gc.run(c.io(gpa), &.{ "from-buck2", "--uquery", "q2.json", "--cell", "buildrules", "--trunk", "2", "--out", "o", "--repo", "repo", "--base", hex });
    if (code != gc.exit_ok) return error.OutOfMemory;
}

test "graph_command: an allocation that fails anywhere in a delta ends the command with exit 1" {
    const e = try expected(B.subset, 1, null);
    defer e.deinit();
    const hex = std.fmt.bytesToHex(e.digest, .lower);
    try B.sweepOom(&hex, deltaSweep);
}

test "graph_command: the program's runner captures a child's output and exit code" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "f", .data = "hello\n" });
    const ran = try gc.spawn(t.allocator, tmp.dir, &.{ "cat", "f" });
    defer t.allocator.free(ran.stdout);
    try t.expectEqual(@as(u8, 0), ran.code);
    try t.expectEqualStrings("hello\n", ran.stdout);
    defer t.allocator.free(ran.stderr);
    try t.expectEqualStrings("", ran.stderr);
    // A child that fails: its exit code, the output it gave before, and what it said on standard error.
    const failed = try gc.spawn(t.allocator, tmp.dir, &.{ "cat", "f", "missing" });
    defer t.allocator.free(failed.stdout);
    defer t.allocator.free(failed.stderr);
    try t.expectEqual(@as(u8, 1), failed.code);
    try t.expectEqualStrings("hello\n", failed.stdout);
    try t.expect(std.mem.indexOf(u8, failed.stderr, "missing") != null);
    try t.expectError(error.FileNotFound, gc.spawn(t.allocator, tmp.dir, &.{"no-such-program-anywhere"}));
}

fn spawnCat(gpa: Allocator, dir: std.fs.Dir) anyerror!void {
    const ran = try gc.spawn(gpa, dir, &.{ "cat", "f" });
    gpa.free(ran.stdout);
    gpa.free(ran.stderr);
}

test "graph_command: an allocation that fails in the runner is OutOfMemory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "f", .data = "x" ** 10000 });
    try B.sweepOom(tmp.dir, spawnCat);
}
