//! `graph build` (command.zig) over kit_test.zig's checkout: the report of a base graph, of a delta and of a graph with table `configured`, the
//! graph it writes, its exit codes, each usage error and each refusal by its exact words.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const query = @import("query");
const tree = @import("tree");
const command = @import("command.zig");
const kit = @import("kit_test.zig");
const gs = bg.graph;
const t = std.testing;

/// The checkout, the external cell's tree, the store in memory and the streams, at addresses that stay.
const Harness = struct {
    repo: tree.MemTree,
    ext: tree.MemTree,
    store: *query.write_graph.MemoryStore,
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,
    cells: [1]command.CellTree,
    /// A tree over `repo` that fails, for the tests that set `io.repo` to it.
    fault: kit.Fault = undefined,

    fn init(h: *Harness, a: Allocator, files: []const kit.File, store: *query.write_graph.MemoryStore) !void {
        h.repo = try tree.MemTree.init(a);
        for (files) |f| try h.repo.addFile(f[0], f[1]);
        h.ext = try tree.MemTree.init(a);
        for (kit.ext_files) |x| try h.ext.addFile(x[0], x[1]);
        h.store = store;
        h.out = .init(a);
        h.err = .init(a);
        h.cells = .{.{ .cell = "ext", .tree = h.ext.tree() }};
    }

    fn io(h: *Harness) command.Io {
        return .{ .gpa = t.allocator, .out = &h.out.writer, .err = &h.err.writer, .repo = h.repo.tree(), .cells = &h.cells, .store = h.store.store(), .trunk = 1 };
    }
};

/// The value after `prefix` on the line of `text` that starts with it.
fn lineWith(text: []const u8, prefix: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, prefix)) return line[prefix.len..];
    }
    return null;
}

/// The manifest the report names.
fn manifestOf(out: []const u8) !gs.Digest {
    var d: gs.Digest = undefined;
    _ = try std.fmt.hexToBytes(&d, lineWith(out, "manifest ").?);
    return d;
}

/// How many rows table `name` of the graph of `digest` has.
fn rowsIn(store: gs.ObjectStore, space: []const u8, digest: gs.Digest, name: []const u8) !usize {
    var r = try gs.GraphReader.open(t.allocator, store, space, .{ .manifest = digest });
    defer r.deinit();
    var s = try r.scan(name, "", null);
    defer s.deinit();
    var n: usize = 0;
    while (try s.next()) |_| n += 1;
    return n;
}

test "command: a base graph is written, and the report says its manifest, trunk, packages, size and each table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var h: Harness = undefined;
    try h.init(a, try kit.world(a), &store);
    const code = command.run(h.io());
    try t.expectEqualStrings("", h.err.written());
    try t.expectEqual(command.exit_ok, code);
    const d = try manifestOf(h.out.written());
    // The head of the space is the manifest the report names, at the trunk it names.
    var r = try gs.GraphReader.open(t.allocator, store.store(), "main", .head);
    defer r.deinit();
    try t.expectEqualSlices(u8, &d, &r.digest);
    try t.expectEqual(@as(u64, 1), r.manifest().trunk);
    var expected: std.Io.Writer.Allocating = .init(a);
    try expected.writer.print("manifest {x}\ntrunk 1\npackages 4 (evaluated 4, reused 0, failed 0)\n", .{d[0..]});
    try expected.writer.print("graph: {d} targets, {d} edges, {d} files\n", .{ try rowsIn(store.store(), "main", d, "targets"), try rowsIn(store.store(), "main", d, "edges"), try rowsIn(store.store(), "main", d, "files") });
    // The tables the graph lists, in the order of their names: the optional tables `loads` and `validity` are among them, `configured` is not.
    for ([_][]const u8{ "attrs", "edges", "edges_rev", "files", "loads", "targets", "validity" }) |name| {
        try expected.writer.print("table {s}: {d} rows, 0 tombstones\n", .{ name, try rowsIn(store.store(), "main", d, name) });
    }
    try t.expectEqualStrings(expected.written(), h.out.written());
}

test "command: a delta on a base names the packages it evaluated and reused, and the tables that changed hold tombstones" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var first: Harness = undefined;
    try first.init(a, before, &store);
    try t.expectEqual(command.exit_ok, command.run(first.io()));
    const base = try manifestOf(first.out.written());

    // `p/BUCK` loses a target.
    const build = try std.mem.replaceOwned(u8, a, kit.p_build, "lib(name = \"bad\", deps = [\":never\"])\n", "");
    var second: Harness = undefined;
    try second.init(a, try kit.replacing(a, before, "p/BUCK", build), &store);
    var io = second.io();
    io.trunk = 2;
    io.base = .{ .digest = base, .edited = "p/BUCK\r\n\n" };
    try t.expectEqual(command.exit_ok, command.run(io));
    try t.expectEqualStrings("", second.err.written());
    const out = second.out.written();
    try t.expectEqualStrings("2", lineWith(out, "trunk ").?);
    try t.expectEqualStrings("4 (evaluated 1, reused 3, failed 0)", lineWith(out, "packages ").?);
    // The target `p:bad` is gone: its row of `targets` is a tombstone, and no row of that table is new.
    try t.expectEqualStrings("0 rows, 1 tombstones", lineWith(out, "table targets: ").?);
    var r = try gs.GraphReader.open(t.allocator, store.store(), "main", .head);
    defer r.deinit();
    try t.expectEqual(@as(u64, 2), r.manifest().trunk);
}

test "command: with --configure the report lists table configured among the others, and --target-platform configures every target for it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var h: Harness = undefined;
    try h.init(a, try kit.world(a), &store);
    var io = h.io();
    io.configure = .{ .platform = "//cfg:linux", .engine = "engine 1" };
    try t.expectEqual(command.exit_ok, command.run(io));
    try t.expectEqualStrings("", h.err.written());
    const d = try manifestOf(h.out.written());
    try t.expect((try rowsIn(store.store(), "main", d, "configured")) > 0);
    const out = h.out.written();
    const at = std.mem.indexOf(u8, out, "table attrs: ").?;
    const configured = std.mem.indexOf(u8, out, "table configured: ").?;
    const edges = std.mem.indexOf(u8, out, "table edges: ").?;
    try t.expect(at < configured and configured < edges);

    // Each target for its own platform: only `p:own` has one.
    var own: Harness = undefined;
    try own.init(a, try kit.world(a), &store);
    var own_io = own.io();
    own_io.space = "own";
    own_io.configure = .{ .engine = "engine 1" };
    try t.expectEqual(command.exit_ok, command.run(own_io));
    try t.expectEqual(@as(usize, 2), try rowsIn(store.store(), "own", try manifestOf(own.out.written()), "configured"));
}

/// The refusal `graph build` gives over the checkout of `files`, as `tune` sets it up; the run must exit 1 with nothing on the output stream.
fn refusal(a: Allocator, files: []const kit.File, comptime tune: fn (*Harness, *command.Io) anyerror!void) ![]const u8 {
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var h: Harness = undefined;
    try h.init(a, files, &store);
    var io = h.io();
    try tune(&h, &io);
    try t.expectEqual(command.exit_fail, command.run(io));
    try t.expectEqualStrings("", h.out.written());
    return h.err.written();
}

fn untuned(_: *Harness, _: *command.Io) anyerror!void {}

fn listFails(h: *Harness, io: *command.Io) anyerror!void {
    h.fault = .{ .inner = h.repo.tree(), .list = true };
    io.repo = h.fault.asTree();
}

fn notExternal(h: *Harness, _: *command.Io) anyerror!void {
    h.cells[0].cell = "other";
}

fn badPlatform(_: *Harness, io: *command.Io) anyerror!void {
    io.configure = .{ .platform = "not a label", .engine = "e" };
}

fn noPlatform(_: *Harness, io: *command.Io) anyerror!void {
    io.configure = .{ .platform = "//cfg:nowhere", .engine = "e" };
}

fn unknownBase(_: *Harness, io: *command.Io) anyerror!void {
    io.base = .{ .digest = @splat(9), .edited = "" };
}

fn badEdited(_: *Harness, io: *command.Io) anyerror!void {
    io.base = .{ .digest = @splat(9), .edited = "p/BUCK\n../x\n" };
}

test "command: a checkout, a platform, an edited path or a base the command cannot read is refused with the reason, and exits 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const world = try kit.world(a);
    const p = "buildrules: graph build: ";
    try t.expectEqualStrings(p ++ "cannot read RULES.toml: `RULES.toml` does not exist in the tree\n", try refusal(a, &.{}, untuned));
    try t.expect(std.mem.startsWith(u8, try refusal(a, &.{.{ "RULES.toml", "x = \n" }}, untuned), p ++ "RULES.toml:1"));
    try t.expectEqualStrings(p ++ "No cell name for the root path, add an entry for `.`\n", try refusal(a, &.{.{ "RULES.toml", "[cells]\nlib = \"lib\"\n" }}, untuned));
    try t.expectEqualStrings(p ++ "--cell-dir names `other`, which is not an external cell of RULES.toml\n", try refusal(a, world, notExternal));
    try t.expect(std.mem.startsWith(u8, try refusal(a, world, badPlatform), p ++ "--target-platform: "));
    try t.expect(std.mem.indexOf(u8, try refusal(a, world, noPlatform), "nowhere") != null);
    try t.expectEqualStrings(p ++ "cannot list ``: the directory cannot be listed\n", try refusal(a, world, listFails));
    try t.expectEqualStrings(p ++ "the list of edited paths: `../x` has a `..` part; a path of the tree never leaves the directory it names\n", try refusal(a, world, badEdited));
    try t.expect(std.mem.startsWith(u8, try refusal(a, world, unknownBase), p ++ "cannot read the base graph: "));
}

test "command: a delta on a base that is not the trunk before it, or that no `graph build` wrote, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const world = try kit.world(a);
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var first: Harness = undefined;
    try first.init(a, world, &store);
    try t.expectEqual(command.exit_ok, command.run(first.io()));
    const base = try manifestOf(first.out.written());

    var skipped: Harness = undefined;
    try skipped.init(a, world, &store);
    var io = skipped.io();
    io.trunk = 3;
    io.base = .{ .digest = base, .edited = "" };
    try t.expectEqual(command.exit_fail, command.run(io));
    try t.expectEqualStrings("buildrules: graph build: the trunk is not the one after the base graph's: the base is trunk 1\n", skipped.err.written());

    // A graph of graphstore's `from-buck2` records no `validity` table.
    var bare = try bg.from_buck2.rows(t.allocator, .{ .nodes = &.{}, .packages = &.{} }, null);
    defer bare.deinit();
    const w = try bg.from_buck2.writeBase(t.allocator, store.store(), "bare", 1, &bare);
    var other: Harness = undefined;
    try other.init(a, world, &store);
    var other_io = other.io();
    other_io.space = "bare";
    other_io.trunk = 2;
    other_io.base = .{ .digest = w.digest, .edited = "" };
    try t.expectEqual(command.exit_fail, command.run(other_io));
    try t.expectEqualStrings("buildrules: graph build: the base graph lists no `validity` table: a delta is made on a graph `graph build` wrote\n", other.err.written());
}

/// A store that reads as `inner` does and refuses to write.
const PutFails = struct {
    inner: gs.ObjectStore,

    fn store(p: *PutFails) gs.ObjectStore {
        return .{ .ctx = p, .vtable = &vtable };
    }

    const vtable = gs.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn cast(ctx: *anyopaque) *PutFails {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        return cast(ctx).inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        return cast(ctx).inner.get_range(key, offset, out);
    }

    fn putCreateOnly(_: *anyopaque, _: []const u8, _: []const u8) anyerror!void {
        return error.AccessDenied;
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: gs.object_store.Tag) anyerror!void {
        return cast(ctx).inner.put_replace(key, bytes, if_match);
    }
};

test "command: a store that cannot be written is refused with the reason, and nothing is reported" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var fails: PutFails = .{ .inner = store.store() };
    var h: Harness = undefined;
    try h.init(a, try kit.world(a), &store);
    var io = h.io();
    io.store = fails.store();
    try t.expectEqual(command.exit_fail, command.run(io));
    try t.expectEqualStrings("buildrules: graph build: cannot write the graph: AccessDenied\n", h.err.written());
    try t.expectEqualStrings("", h.out.written());
}

test "command: a report that cannot be written keeps the exit code, and a run with no memory exits 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var h: Harness = undefined;
    try h.init(a, try kit.world(a), &store);
    var buf: [4]u8 = undefined;
    var out = kit.failingWriter(&buf);
    var io = h.io();
    io.out = &out;
    try t.expectEqual(command.exit_ok, command.run(io));
    try t.expectEqualStrings("", h.err.written());

    var none: [0]u8 = undefined;
    var no_err = kit.failingWriter(&none);
    var fault: Harness = undefined;
    try fault.init(a, try kit.adding(a, try kit.world(a), "bad/BUCK", "fail(\"boom\")\n"), &store);
    var fault_io = fault.io();
    fault_io.space = "other";
    fault_io.out = &out;
    fault_io.err = &no_err;
    try t.expectEqual(command.exit_ok, command.run(fault_io));

    var starved = h.io();
    starved.gpa = t.failing_allocator;
    try t.expectEqual(command.exit_fail, command.run(starved));
    try t.expectEqualStrings("buildrules: graph build: out of memory\n", h.err.written());
}

test "command: a message the error stream cannot take is dropped, and the usage error is said, then the usage, and exits 2" {
    var empty: [0]u8 = undefined;
    var none = kit.failingWriter(&empty);
    try t.expectEqual(command.exit_fail, command.fail(&none, &.{ "a", "b" }));
    try t.expectEqual(command.exit_usage, command.usage(&none, "why"));
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var err: std.Io.Writer.Allocating = .init(arena.allocator());
    try t.expectEqual(command.exit_usage, command.usage(&err.writer, "unknown argument -x"));
    try t.expectEqualStrings("buildrules: graph build: unknown argument -x\n" ++ command.usage_text, err.written());
}

/// What `parse` says of `argv`: the usage error, or the arguments, one per line.
fn parsed(a: Allocator, argv: []const []const u8) ![]const u8 {
    switch (try command.parse(a, argv)) {
        .usage => |why| return std.mem.concat(a, u8, &.{ "usage: ", why }),
        .args => |x| {
            var out: std.Io.Writer.Allocating = .init(a);
            try out.writer.print("tree {s}\ntrunk {d}\nout {s}\nspace {s}\nconfigure {}\nplatform {s}\n", .{ x.tree, x.trunk, x.out, x.space, x.configure, x.target_platform orelse "-" });
            if (x.base) |b| try out.writer.print("base {x} {s}\n", .{ b.digest[0..], b.edited });
            for (x.config) |c| try out.writer.print("config {s} {s} {s}\n", .{ c.section, c.key, c.value });
            for (x.cell_dirs) |c| try out.writer.print("cell {s} {s}\n", .{ c.cell, c.dir });
            return out.written();
        },
    }
}

test "command: the arguments are read in any order, --config and --cell-dir as often as given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    try t.expectEqualStrings(
        "tree t\ntrunk 7\nout o\nspace main\nconfigure false\nplatform -\n",
        try parsed(a, &.{ "--tree", "t", "--trunk", "7", "--out", "o" }),
    );
    try t.expectEqualStrings(
        "tree t\ntrunk 7\nout o\nspace s.1\nconfigure true\nplatform //cfg:linux\n" ++
            "base " ++ digest ++ " e.txt\n" ++
            "config buildrules_re mode local\nconfig a b.c d=e\ncell prelude /x/prelude\ncell lib /y\n",
        try parsed(a, &.{
            "--out",             "o",                   "--config",   "buildrules_re.mode=local", "--space",   "s.1",
            "--cell-dir",        "prelude=/x/prelude",  "--trunk",    "7",                        "--configure", "--target-platform",
            "//cfg:linux",       "--base",              digest,       "--edited",                 "e.txt",     "--config",
            "a.b.c=d=e",         "--cell-dir",          "lib=/y",     "--tree",                   "t",
        }),
    );
}

test "command: each argument the command cannot take is a usage error that says which" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = [_][]const u8{ "--tree", "t", "--trunk", "1", "--out", "o" };
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{"-x"}, .why = "unknown argument -x" },
        .{ .argv = &.{"--tree"}, .why = "--tree needs a value" },
        .{ .argv = &.{ "--tree", "a", "--tree", "b" }, .why = "--tree given twice" },
        .{ .argv = &.{ "--configure", "--configure" }, .why = "--configure given twice" },
        .{ .argv = &.{}, .why = "give the trunk: --trunk N" },
        .{ .argv = &.{ "--trunk", "x" }, .why = "--trunk takes a number, not x" },
        .{ .argv = &.{ "--trunk", "1", "--space", ".x" }, .why = "--space takes a name, not .x" },
        .{ .argv = &.{ "--trunk", "1", "--base", "ab", "--edited", "f" }, .why = "--base takes a manifest digest (64 hex digits), not ab" },
        .{ .argv = &.{ "--trunk", "1", "--base", "zz23456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", "--edited", "f" }, .why = "--base takes a manifest digest (64 hex digits), not zz23456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" },
        .{ .argv = &.{ "--trunk", "1", "--edited", "f" }, .why = "give --base and --edited together, or neither" },
        .{ .argv = &.{ "--trunk", "1", "--base", "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }, .why = "give --base and --edited together, or neither" },
        .{ .argv = &.{ "--trunk", "1", "--target-platform", "//a:b" }, .why = "--target-platform needs --configure" },
        .{ .argv = &.{ "--trunk", "1", "--config", "nodot=1" }, .why = "--config takes SECTION.KEY=VALUE, not nodot=1" },
        .{ .argv = &.{ "--trunk", "1", "--config", "a.b" }, .why = "--config takes SECTION.KEY=VALUE, not a.b" },
        .{ .argv = &.{ "--trunk", "1", "--config", ".b=1" }, .why = "--config takes SECTION.KEY=VALUE, not .b=1" },
        .{ .argv = &.{ "--trunk", "1", "--config", "a.=1" }, .why = "--config takes SECTION.KEY=VALUE, not a.=1" },
        .{ .argv = &.{ "--trunk", "1", "--cell-dir", "ab" }, .why = "--cell-dir takes CELL=DIR, not ab" },
        .{ .argv = &.{ "--trunk", "1", "--cell-dir", "=d" }, .why = "--cell-dir takes CELL=DIR, not =d" },
        .{ .argv = &.{ "--trunk", "1", "--cell-dir", "c=" }, .why = "--cell-dir takes CELL=DIR, not c=" },
        .{ .argv = &.{ "--trunk", "1", "--cell-dir", "c=d", "--cell-dir", "c=e" }, .why = "--cell-dir names the cell c twice" },
        .{ .argv = &.{ "--trunk", "1" }, .why = "give the checkout: --tree DIR" },
        .{ .argv = &.{ "--trunk", "1", "--tree", "t" }, .why = "give the store: --out DIR" },
    };
    for (cases) |c| try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "usage: ", c.why }), try parsed(a, c.argv));
    // The arguments with nothing wrong are read.
    try t.expect(std.mem.startsWith(u8, try parsed(a, &base), "tree t\n"));
}

test "command: a delta that cannot read a path an edit names is refused, naming the path, and writes nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var first: Harness = undefined;
    try first.init(a, before, &store);
    try t.expectEqual(command.exit_ok, command.run(first.io()));
    const d = try manifestOf(first.out.written());
    const objects = store.objects.count();

    var second: Harness = undefined;
    try second.init(a, before, &store);
    second.fault = .{ .inner = second.repo.tree(), .digest = "p/base.c" };
    var io = second.io();
    io.repo = second.fault.asTree();
    io.trunk = 2;
    io.base = .{ .digest = d, .edited = "p/base.c\n" };
    try t.expectEqual(command.exit_fail, command.run(io));
    try t.expectEqualStrings("buildrules: graph build: cannot read `p/base.c`: refused by the test\n", second.err.written());
    try t.expectEqualStrings("", second.out.written());
    try t.expectEqual(objects, store.objects.count());
}

test "command: a report that fits the buffer of an output stream that cannot be flushed is dropped, and the exit code is still 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var h: Harness = undefined;
    try h.init(a, try kit.world(a), &store);
    var buffer: [8192]u8 = undefined;
    var out = kit.failingWriter(&buffer);
    var io = h.io();
    io.out = &out;
    try t.expectEqual(command.exit_ok, command.run(io));
    try t.expectEqualStrings("", h.err.written());
    // The graph was written all the same.
    var r = try gs.GraphReader.open(t.allocator, store.store(), "main", .head);
    defer r.deinit();
    try t.expectEqual(@as(u64, 1), r.manifest().trunk);
}

/// `parse` of every flag, and of an argument it refuses, each allocation refused in turn.
const SweptParse = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        const digest = "0123456789abcdef" ** 4;
        const every = [_][]const u8{
            "--tree",      "t",           "--trunk",     "3",      "--out",      "o",      "--space",    "s",
            "--base",      digest,        "--edited",    "e",      "--configure", "--target-platform", "//cfg:linux",
            "--config",    "a.b=c",       "--config",    "d.e=f",  "--cell-dir", "x=y",    "--cell-dir", "z=w",
        };
        const given = try command.parse(a, &every);
        const wrong = try command.parse(a, &.{"--tree"});
        if (refused) return;
        try t.expectEqual(@as(usize, 2), given.args.config.len);
        try t.expectEqual(@as(usize, 2), given.args.cell_dirs.len);
        try t.expectEqualStrings("--tree needs a value", wrong.usage);
    }
};

test "command: with each allocation refused in turn, the arguments are read or run out of memory" {
    try kit.sweep({}, SweptParse.run);
}

/// A run of the command with each allocation refused in turn: its own allocations, the sessions of the packages, and the evaluation's. The
/// checkout, the store and the streams are made in memory the sweep does not refuse.
const SweptRun = struct {
    files: []const kit.File,
    configure: bool,
    /// The text of `--target-platform`.
    platform: []const u8 = "root//cfg:linux",
    /// The store that holds the graph a delta is made on (copied for each run); null: there is none to copy.
    origin: ?*const query.write_graph.MemoryStore = null,
    /// `--base`, and the text of the file `--edited` names; null: the run makes a base graph.
    base: ?gs.Digest = null,
    edited: []const u8 = "",
    trunk: u64 = 1,
    /// The exit code of a run no allocation is refused in.
    code: u8 = command.exit_ok,

    fn run(s: SweptRun, a: Allocator, refused: bool) !void {
        var scratch = std.heap.ArenaAllocator.init(t.allocator);
        defer scratch.deinit();
        var store: query.write_graph.MemoryStore = .{ .a = scratch.allocator() };
        if (s.origin) |o| store.objects = try o.objects.clone(scratch.allocator());
        var h: Harness = undefined;
        try h.init(scratch.allocator(), s.files, &store);
        var io = h.io();
        io.gpa = a;
        io.trunk = s.trunk;
        if (s.configure) io.configure = .{ .platform = s.platform, .engine = "engine 1" };
        if (s.base) |d| io.base = .{ .digest = d, .edited = s.edited };
        const code = try command.runIn(a, io);
        if (refused) return;
        try t.expectEqual(s.code, code);
    }
};

test "command: with each allocation refused in turn, a base graph is written or the command runs out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try kit.mini(a);
    try kit.sweep(SweptRun{ .files = files, .configure = true }, SweptRun.run);
    try kit.sweep(SweptRun{ .files = files, .configure = false }, SweptRun.run);
}

test "command: with each allocation refused in turn, a delta is written, or refused for its trunk, or the command runs out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.mini(a);
    var origin: query.write_graph.MemoryStore = .{ .a = a };
    var first: Harness = undefined;
    try first.init(a, before, &origin);
    var io = first.io();
    io.configure = .{ .platform = "root//cfg:linux", .engine = "engine 1" };
    try t.expectEqual(command.exit_ok, command.run(io));
    const d = try manifestOf(first.out.written());
    // `m` keeps its rows, `n` is new and `x`, which failed, is evaluated again.
    var after = try kit.replacing(a, before, "m/a.c", "int b;\n");
    after = try kit.adding(a, after, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\", deps = [\"//m:b\"])\n");
    const edited = "m/a.c\r\n\r\nn/BUCK\n";
    try kit.sweep(SweptRun{ .files = after, .configure = true, .origin = &origin, .base = d, .edited = edited, .trunk = 2 }, SweptRun.run);
    try kit.sweep(SweptRun{ .files = after, .configure = false, .origin = &origin, .base = d, .edited = edited, .trunk = 2 }, SweptRun.run);
    // The base is trunk 1: a delta as trunk 5 is refused.
    try kit.sweep(SweptRun{ .files = after, .configure = true, .origin = &origin, .base = d, .edited = edited, .trunk = 5, .code = command.exit_fail }, SweptRun.run);
}

test "command: with each allocation refused in turn, a platform that is no label and a path that is no path of the tree are refused, or the command runs out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try kit.mini(a);
    try kit.sweep(SweptRun{ .files = files, .configure = true, .platform = "not a label", .code = command.exit_fail }, SweptRun.run);
    // The list of edited paths is read before the base graph it is a delta on.
    try kit.sweep(SweptRun{ .files = files, .configure = false, .base = @as(gs.Digest, @splat(9)), .edited = "m/a.c\n../x\n", .trunk = 2, .code = command.exit_fail }, SweptRun.run);
}
