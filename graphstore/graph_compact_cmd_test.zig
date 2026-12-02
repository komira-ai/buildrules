//! graph_compact_command: `buildrules graph compact` run as the program runs it, over a directory store in a temporary directory. The JSON
//! line it prints for a compaction that runs, one that is reused and one whose trigger is not met; the head as the default manifest and `--at`
//! in its place; each usage error by name (exit 2); each failure of the library by its error's name (exit 1); and an allocation that fails
//! anywhere ends it with exit 1, nothing printed on standard output and nothing leaked.
//! Red if a flag is read wrongly, a usage error exits other than 2, a library error is not named, or the printed line is not the outcome.
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const gc = @import("graph_cmd.zig");
const G = @import("graph_testkit.zig");
const T = @import("table.zig");
const t = std.testing;

const zeros = "0" ** 64;

/// A directory `store/` holding two level-0 tables of `deps`, the manifest of trunk 1 over them and a head naming it.
const Cmd = struct {
    tmp: std.testing.TmpDir,
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,
    /// The command lines of the test.
    arena: std.heap.ArenaAllocator,
    manifest: mf.Digest,

    fn init() !Cmd {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var dir = try tmp.dir.makeOpenPath("store", .{});
        defer dir.close();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var ds = os.DirStore.init(t.allocator, dir);
        const store = ds.store();
        const older = try G.putTable(a, store, "deps", .delta, 0, &[_]T.Entry{ .{ .key = "a", .value = "\x001" }, .{ .key = "c", .value = "\x003" } });
        const newer = try G.putTable(a, store, "deps", .delta, 0, &[_]T.Entry{ .{ .key = "b", .value = "\x002" }, .{ .key = "c", .value = &T.tombstone } });
        const d = try mf.put(t.allocator, store, "main", &.{ .trunk = 1, .tables = &.{ newer, older }, .schema = &.{.{ .table = "deps", .version = 1 }} });
        _ = try hd.advance(t.allocator, store, "main", .{ .trunk = 1, .manifest = d });
        return .{ .tmp = tmp, .out = .init(t.allocator), .err = .init(t.allocator), .arena = .init(t.allocator), .manifest = d };
    }

    fn deinit(c: *Cmd) void {
        c.out.deinit();
        c.err.deinit();
        c.arena.deinit();
        c.tmp.cleanup();
    }

    fn io(c: *Cmd, gpa: Allocator) gc.Io {
        return .{ .gpa = gpa, .dir = c.tmp.dir, .out = &c.out.writer, .err = &c.err.writer };
    }

    /// Runs `graph <argv>`; clears what earlier runs printed. Then runs it once more with standard output and standard error that fail every
    /// write: the exit code is the same, since a message that cannot be written changes nothing (the second run of a compaction finds the
    /// first's result, and prints the same line).
    fn run(c: *Cmd, argv: []const []const u8) u8 {
        c.out.clearRetainingCapacity();
        c.err.clearRetainingCapacity();
        const code = gc.run(c.io(t.allocator), argv);
        var failing: std.Io.Writer = .failing;
        var replay = c.io(t.allocator);
        replay.out = &failing;
        replay.err = &failing;
        const again = gc.run(replay, argv);
        if (again != code) std.debug.panic("exit {d} with failing streams, {d} without", .{ again, code });
        return code;
    }

    /// `compact` with the store, level 0 and a level-0 trigger of 2 tables, then `extra`.
    fn line(c: *Cmd, extra: []const []const u8) []const []const u8 {
        const first = [_][]const u8{ "compact", "--store", "store", "--level", "0", "--l0-tables", "2" };
        return std.mem.concat(c.arena.allocator(), []const u8, &.{ &first, extra }) catch @panic("out of memory");
    }

    fn openStore(c: *Cmd, dir: *std.fs.Dir) !os.DirStore {
        dir.* = try c.tmp.dir.openDir("store", .{});
        return os.DirStore.init(t.allocator, dir.*);
    }
};

fn hexOf(d: mf.Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

fn expectUsage(c: *Cmd, argv: []const []const u8, says: []const u8) !void {
    try t.expectEqual(gc.exit_usage, c.run(argv));
    try t.expectEqualStrings("", c.out.written());
    const want = try std.fmt.allocPrint(t.allocator, "buildrules: graph: {s}\n{s}", .{ says, gc.usage_text });
    defer t.allocator.free(want);
    try t.expectEqualStrings(want, c.err.written());
}

fn expectFail(c: *Cmd, argv: []const []const u8, says: []const u8) !void {
    try t.expectEqual(gc.exit_fail, c.run(argv));
    try t.expectEqualStrings("", c.out.written());
    try t.expectEqualStrings(says, c.err.written());
}

/// The digests of the line `{"job":"<hex>","manifest":"<hex>","reused":<bool>}` and its `reused`.
const Printed = struct { job: mf.Digest, manifest: mf.Digest, reused: bool };

fn printed(out: []const u8) !Printed {
    const head = "{\"job\":\"";
    const mid = "\",\"manifest\":\"";
    try t.expect(std.mem.startsWith(u8, out, head));
    try t.expectEqualStrings(mid, out[head.len + 64 ..][0..mid.len]);
    var p: Printed = undefined;
    _ = try std.fmt.hexToBytes(&p.job, out[head.len..][0..64]);
    _ = try std.fmt.hexToBytes(&p.manifest, out[head.len + 64 + mid.len ..][0..64]);
    const tail = out[head.len + 64 + mid.len + 64 ..];
    if (std.mem.eql(u8, tail, "\",\"reused\":false}\n")) {
        p.reused = false;
    } else {
        try t.expectEqualStrings("\",\"reused\":true}\n", tail);
        p.reused = true;
    }
    return p;
}

test "graph_compact_command: a level that meets its trigger is compacted from the head's manifest; the head does not move" {
    var c = try Cmd.init();
    defer c.deinit();
    try t.expectEqual(gc.exit_ok, c.run(c.line(&.{})));
    try t.expectEqualStrings("", c.err.written());
    const p = try printed(c.out.written());
    try t.expect(!p.reused);

    var dir: std.fs.Dir = undefined;
    var ds = try c.openStore(&dir);
    defer dir.close();
    var m = try mf.read(t.allocator, ds.store(), "main", p.manifest);
    defer m.deinit();
    try t.expectEqual(@as(u64, 1), m.manifest.trunk);
    try t.expectEqual(@as(usize, 1), m.manifest.tables.len);
    try t.expectEqual(@as(u32, 1), m.manifest.tables[0].level);
    try t.expectEqual(mf.TableKind.base, m.manifest.tables[0].kind);
    const h = try hd.read(t.allocator, ds.store(), "main");
    try t.expectEqualSlices(u8, &c.manifest, &h.head.manifest);

    // Run again: the same job and manifest, reused.
    try t.expectEqual(gc.exit_ok, c.run(c.line(&.{})));
    const again = try printed(c.out.written());
    try t.expect(again.reused);
    try t.expectEqualSlices(u8, &p.job, &again.job);
    try t.expectEqualSlices(u8, &p.manifest, &again.manifest);
}

test "graph_compact_command: a level below its trigger prints {\"job\":null}" {
    var c = try Cmd.init();
    defer c.deinit();
    try t.expectEqual(gc.exit_ok, c.run(&.{ "compact", "--store", "store", "--level", "0" }));
    try t.expectEqualStrings("{\"job\":null}\n", c.out.written());
    try t.expectEqualStrings("", c.err.written());
    try t.expectEqual(gc.exit_ok, c.run(&.{ "compact", "--store", "store", "--level", "1", "--level-bytes", "1000000", "--level-ratio", "3" }));
    try t.expectEqualStrings("{\"job\":null}\n", c.out.written());
}

test "graph_compact_command: --at, --space, --table, --retain and --table-bytes are read" {
    var c = try Cmd.init();
    defer c.deinit();
    const at = hexOf(c.manifest);
    // Without the head: --at names the manifest, so the head is not read.
    try c.tmp.dir.deleteFile("store/graph/main/head");
    try t.expectEqual(gc.exit_ok, c.run(c.line(&.{ "--at", &at, "--space", "main", "--table", "deps", "--retain", &at, "--retain", &at, "--table-bytes", "1" })));
    const p = try printed(c.out.written());
    var dir: std.fs.Dir = undefined;
    var ds = try c.openStore(&dir);
    defer dir.close();
    var m = try mf.read(t.allocator, ds.store(), "main", p.manifest);
    defer m.deinit();
    // --table-bytes 1: one output table per row kept (a, b; the tombstone of c has nothing below it to hide).
    try t.expectEqual(@as(usize, 2), m.manifest.tables.len);
    // And now with no head and no --at, the head is what is missing.
    try expectFail(&c, c.line(&.{}), "buildrules: graph: the head of main: NotFound\n");
}

test "graph_compact_command: a long --retain list is read whole, and the first that does not resolve stops it before a write" {
    var c = try Cmd.init();
    defer c.deinit();
    const good = hexOf(c.manifest);
    var args: std.ArrayList([]const u8) = .empty;
    defer args.deinit(t.allocator);
    try args.appendSlice(t.allocator, c.line(&.{}));
    for (0..1000) |_| try args.appendSlice(t.allocator, &.{ "--retain", &good });
    try args.appendSlice(t.allocator, &.{ "--retain", zeros });
    try expectFail(&c, args.items, "buildrules: graph: NotFound\n");
    var dir = try c.tmp.dir.openDir("store/graph/main", .{ .iterate = true });
    defer dir.close();
    try t.expectError(error.FileNotFound, dir.access("compacted", .{}));
    _ = args.pop();
    _ = args.pop();
    try t.expectEqual(gc.exit_ok, c.run(args.items));
    try t.expect(!(try printed(c.out.written())).reused);
}

test "graph_compact_command: each usage error names its flag" {
    var c = try Cmd.init();
    defer c.deinit();
    try expectUsage(&c, &.{"compact"}, "--store is required");
    try expectUsage(&c, &.{ "compact", "--store", "store" }, "--level is required");
    try expectUsage(&c, &.{ "compact", "--store", "store", "--level", "x" }, "--level x is not a number below 2^32");
    try expectUsage(&c, &.{ "compact", "--store", "store", "--level", "4294967296" }, "--level 4294967296 is not a number below 2^32");
    try expectUsage(&c, &.{ "compact", "--store", "store", "--store", "s" }, "--store is given twice");
    try expectUsage(&c, &.{ "compact", "--bogus", "1" }, "unknown flag --bogus");
    try expectUsage(&c, &.{ "compact", "--retain" }, "--retain needs a value");
    try expectUsage(&c, c.line(&.{ "--space", "a/b" }), "--space a/b is not a name");
    try expectUsage(&c, c.line(&.{ "--at", "abc" }), "--at abc is not a manifest digest (64 lowercase hex digits)");
    try expectUsage(&c, c.line(&.{ "--at", "A" ** 64 }), "--at " ++ "A" ** 64 ++ " is not a manifest digest (64 lowercase hex digits)");
    try expectUsage(&c, c.line(&.{ "--at", "g" ** 64 }), "--at " ++ "g" ** 64 ++ " is not a manifest digest (64 lowercase hex digits)");
    try expectUsage(&c, c.line(&.{ "--retain", "z" }), "--retain z is not a manifest digest (64 lowercase hex digits)");
    try expectUsage(&c, &.{ "compact", "--store", "store", "--level", "0", "--l0-tables", "-1" }, "--l0-tables -1 is not a number below 2^32");
    try expectUsage(&c, c.line(&.{ "--level-bytes", "x" }), "--level-bytes x is not a number");
    try expectUsage(&c, c.line(&.{ "--level-ratio", "x" }), "--level-ratio x is not a number");
    try expectUsage(&c, c.line(&.{ "--table-bytes", "x" }), "--table-bytes x is not a number");
}

test "graph_compact_command: a failure of the library is exit 1 with the error's name" {
    var c = try Cmd.init();
    defer c.deinit();
    try expectFail(&c, c.line(&.{ "--at", zeros }), "buildrules: graph: NotFound\n");
    try expectFail(&c, c.line(&.{ "--table", "nope" }), "buildrules: graph: UnknownTable\n");
    try expectFail(&c, c.line(&.{ "--table-bytes", "0" }), "buildrules: graph: BadConfig\n");
    try expectFail(&c, c.line(&.{ "--space", "other" }), "buildrules: graph: the head of other: NotFound\n");
    try t.expectEqual(gc.exit_fail, c.run(&.{ "compact", "--store", "missing", "--level", "0" }));
    try t.expect(std.mem.startsWith(u8, c.err.written(), "buildrules: graph: cannot open missing: "));
}

fn sweep(gpa: Allocator, argv: []const []const u8) !void {
    var c = try Cmd.init();
    defer c.deinit();
    c.out.clearRetainingCapacity();
    const code = gc.run(c.io(gpa), argv);
    if (code == gc.exit_ok) return;
    try t.expectEqual(gc.exit_fail, code);
    try t.expectEqualStrings("", c.out.written());
    return error.OutOfMemory;
}

test "graph_compact_command: an allocation that fails anywhere ends the command with exit 1 and leaks nothing" {
    var c = try Cmd.init();
    defer c.deinit();
    const good = hexOf(c.manifest);
    try t.checkAllAllocationFailures(t.allocator, sweep, .{c.line(&.{ "--retain", &good, "--table-bytes", "1" })});
}
