//! What an overlay refuses, each by its message: a base graph `graph build` did not write, an edit it cannot make, a base graph whose rows
//! do not hold together, names of the new rows with the h64 of another one of the base, an analysis it cannot read, and a store or a tree
//! that fails.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const bg = @import("buck2_graph");
const kit = @import("kit_test.zig");
const ok = @import("overlay_kit_test.zig");
const analysis = @import("analysis.zig");
const overlay = @import("overlay.zig");
const gs = bg.graph;
const vt = bg.validity;
const at = bg.attrs;
const gt = bg.tables;
const h64 = gs.table.keys.h64;
const t = std.testing;

/// The overlay of `edited` on `digest` (the run's base when null) refused with the message `want`.
fn expectRefused(a: Allocator, run: *ok.Run, digest: ?gs.Digest, edited: []const []const u8, analyzer: ?overlay.Analyzer, want: []const u8) !void {
    var why: []const u8 = "";
    try t.expectError(error.Refused, run.overlayOn(a, digest orelse run.base, run.store.store(), edited, analyzer, &why));
    try t.expectEqualStrings(want, why);
}

/// A run over the checkout of kit.zig's `world`, the checkout after it with `q`'s build file given another target, `fresh`, whose source
/// `q/f.c` is new too.
fn freshRun(a: Allocator, run: *ok.Run) !void {
    const before = try kit.world(a);
    const q = try std.mem.concat(a, u8, &.{ kit.q_build, "lib(name = \"fresh\", srcs = [\"f.c\"])\n" });
    try run.init(a, before, try kit.adding(a, try kit.replacing(a, before, "q/BUCK", q), "q/f.c", "int f;\n"));
}

test "overlay refuses: a base graph that does not list table validity, which graphstore's producer of Buck2's output does not write (defect: an overlay made on a graph that records no validity)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var run: ok.Run = undefined;
    try freshRun(a, &run);
    var r = try gs.GraphReader.open(t.allocator, run.store.store(), ok.space, .{ .manifest = run.base });
    var schema: std.ArrayList(gs.manifest.SchemaEntry) = .empty;
    for (r.manifest().schema) |s| {
        if (!std.mem.eql(u8, s.table, vt.name)) try schema.append(a, .{ .table = try a.dupe(u8, s.table), .version = s.version });
    }
    r.deinit();
    const without = try ok.withSchema(a, run.store.store(), run.base, schema.items);
    try expectRefused(a, &run, without, &.{"q/BUCK"}, null, "the base graph does not list table `validity` at version 1: an overlay is made on a graph `graph build` wrote");
}

test "overlay refuses: an edit of RULES.toml, and an edited path that is not a path of a tree (defect: an overlay that answers for every package's evaluation with the old RULES.toml)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var run: ok.Run = undefined;
    try freshRun(a, &run);
    try expectRefused(a, &run, null, &.{ "q/BUCK", "RULES.toml" }, null, "an edit of RULES.toml changes what every package is evaluated with: make the graph of the tree in full (`graph build`)");
    var why: []const u8 = "";
    try t.expectError(error.Refused, run.overlayOf(a, &.{"../outside"}, null, &why));
    var tf: tree.Failure = .{};
    try t.expectError(error.TreeFailed, tree.checkPath(a, "../outside", &tf));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the edited path `../outside`: {s}", .{tf.message}), why);
}

test "overlay refuses: a validity row that does not decode, a package that is no cell//path, and one of a cell RULES.toml does not declare (defect: a base package the overlay cannot place taken as clean)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var run: ok.Run = undefined;
    try freshRun(a, &run);
    const store = run.store.store();
    const bad = try ok.rewritten(a, store, run.base, vt.name, &vt.key(h64("root//q")), "\x00");
    try expectRefused(a, &run, bad, &.{"q/BUCK"}, null, "the row of `a package` in table `validity` of the base graph does not decode: BadRow");
    for ([_][2][]const u8{
        .{ "nocell", "the base graph has a package `nocell` that is no `cell//path`" },
        .{ "zz//p", "the base graph has the package `zz//p`, whose cell RULES.toml does not declare" },
    }) |c| {
        const row = try vt.encodePackage(a, .{ .package = c[0], .build_file = "x", .outcome = .{ .failed = "m" } });
        const d = try ok.rewritten(a, store, run.base, vt.name, &vt.key(h64(c[0])), row);
        try expectRefused(a, &run, d, &.{"q/BUCK"}, null, c[1]);
    }
}

test "overlay refuses: a package evaluated again whose package row, or a target its package row names, the base graph lacks or cannot decode (defect: the old rows of a package left without tombstones)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var run: ok.Run = undefined;
    try freshRun(a, &run);
    const store = run.store.store();
    const package_key = at.key(at.package_row, h64("root//q"));
    const solo = h64("root//q:solo");
    for ([_]struct { name: []const u8, key: []const u8, value: ?[]const u8, want: []const u8 }{
        .{ .name = "attrs", .key = &package_key, .value = null, .want = "the base graph has no `attrs` row of the package `root//q`" },
        .{ .name = "attrs", .key = &package_key, .value = "\x00", .want = "the row of `root//q` in table `attrs` of the base graph does not decode: BadRow" },
        .{ .name = "targets", .key = &solo, .value = null, .want = "the base graph has no `targets` row of `root//q:solo`, which its package row names" },
        .{ .name = "targets", .key = &solo, .value = "\x00", .want = "the row of `root//q:solo` in table `targets` of the base graph does not decode: BadRow" },
    }) |c| {
        const d = try ok.rewritten(a, store, run.base, c.name, c.key, c.value);
        try expectRefused(a, &run, d, &.{"q/BUCK"}, null, c.want);
    }
}

test "overlay refuses: a new target, a new package or a new path with the h64 of a label, a package or a path of the base graph it keeps (defect: a row of the base overwritten by another name's)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var run: ok.Run = undefined;
    try freshRun(a, &run);
    const store = run.store.store();
    const other = try gt.encodeTarget(a, .{ .label = "root//z:other", .kind = "lib", .deps = &.{}, .srcs = &.{} });
    const taken = try ok.rewritten(a, store, run.base, "targets", &h64("root//q:fresh"), other);
    try expectRefused(a, &run, taken, &.{"q/BUCK"}, null, "`root//q:fresh` and `root//z:other` of the base graph have one h64");
    const broken = try ok.rewritten(a, store, run.base, "targets", &h64("root//q:fresh"), "\x00");
    try expectRefused(a, &run, broken, &.{"q/BUCK"}, null, "the row of `a target` in table `targets` of the base graph does not decode: BadRow");
    const file = try gt.encodeFile(a, .{ .path = "zz.c", .owners = &.{}, .language = "c", .state = .absent, .sha256 = @splat(0), .symbols = 0 });
    const path = try ok.rewritten(a, store, run.base, "files", &h64("q/f.c"), file);
    try expectRefused(a, &run, path, &.{"q/BUCK"}, null, "the path `q/f.c` and a path of the base graph have one h64");

    // A new package: the base's row under its key is of another package, which failed there (and fails again: it has no build file).
    var added: ok.Run = undefined;
    const before = try kit.world(a);
    try added.init(a, before, try kit.adding(a, before, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\")\n"));
    const row = try vt.encodePackage(a, .{ .package = "root//zz", .build_file = "root//zz/BUCK", .outcome = .{ .failed = "m" } });
    const d = try ok.rewritten(a, added.store.store(), added.base, vt.name, &vt.key(h64("root//n")), row);
    try expectRefused(a, &added, d, &.{"n/BUCK"}, null, "the new package `root//n` and a package of the base graph have one h64");
}

test "overlay refuses: a files row that does not decode or names an owner that is no label or whose package has no package row, and a load edge that does not decode (defect: a broken row of the base read as no row)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var run: ok.Run = undefined;
    try run.init(a, before, try kit.replacing(a, before, "p/base.c", "int bass;\n"));
    const store = run.store.store();
    const key = h64("p/base.c");
    const broken = try ok.rewritten(a, store, run.base, "files", &key, "\x00");
    try expectRefused(a, &run, broken, &.{"p/base.c"}, null, "the row of `p/base.c` in table `files` of the base graph does not decode: BadRow");
    const file = try gt.encodeFile(a, .{ .path = "p/base.c", .owners = &.{"notalabel"}, .language = "c", .state = .file, .sha256 = @splat(0), .symbols = 0 });
    const owner = try ok.rewritten(a, store, run.base, "files", &key, file);
    try expectRefused(a, &run, owner, &.{"p/base.c"}, null, "the `files` row of `p/base.c` in the base graph names `notalabel`, which is no label");
    const gone = try gt.encodeFile(a, .{ .path = "p/base.c", .owners = &.{"root//zz:t"}, .language = "c", .state = .file, .sha256 = @splat(0), .symbols = 0 });
    const orphan = try ok.rewritten(a, store, run.base, "files", &key, gone);
    try expectRefused(a, &run, orphan, &.{"p/base.c"}, null, "the base graph has no `attrs` row of the package `root//zz`, which a `files` row names an owner of");

    // `p` and `q` load `lib.bzl`; `p` stops: whether `q` still follows the edge from `lib.bzl` is read of the loads of `lib.bzl`.
    var world = try kit.adding(a, before, "lib.bzl", "load(\"//:defs.bzl\", _lib = \"lib\")\nlib = _lib\n");
    world = try kit.replacing(a, world, "p/BUCK", try std.mem.replaceOwned(u8, a, kit.p_build, "load(\"//:defs.bzl\", \"gen\", \"lib\")", "load(\"//:defs.bzl\", \"gen\")\nload(\"//:lib.bzl\", \"lib\")"));
    world = try kit.replacing(a, world, "q/BUCK", try std.mem.replaceOwned(u8, a, kit.q_build, "load(\"//:defs.bzl\", \"lib\")", "load(\"//:lib.bzl\", \"lib\")"));
    var loads: ok.Run = undefined;
    try loads.init(a, world, try kit.replacing(a, world, "p/BUCK", kit.p_build));
    const edge = gt.edgeKey(gt.edge_load, h64("root//lib.bzl"), h64("root//q/BUCK"));
    const d = try ok.rewritten(a, loads.store.store(), loads.base, gt.loads_name, &edge, "\x07");
    try expectRefused(a, &loads, d, &.{"p/BUCK"}, null, "the row of `root//lib.bzl` in table `loads` of the base graph does not decode: UnknownRowVersion");
}

test "overlay refuses: an analysis that cannot be read, that is of another package, or that the analyzer cannot make (defect: a job's answer taken for the package it was asked for)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var run: ok.Run = undefined;
    try freshRun(a, &run);
    var c: ok.Counting = .{ .o = run.after.options(t.allocator, null), .a = a, .answer = "\x01" };
    try expectRefused(a, &run, null, &.{"q/BUCK"}, c.analyzer(), "the analysis of root//q: the analysis of a package does not start with the version byte 0x00");
    c.answer = try analysis.run(a, c.o, try @import("check_corpus").evaluate.natives(a), .{ .cell = "root", .path = "p" });
    try expectRefused(a, &run, null, &.{"q/BUCK"}, c.analyzer(), "the analysis of root//q is the analysis of root//p");
    c.answer = null;
    c.refuse = "the farm has no worker";
    try expectRefused(a, &run, null, &.{"q/BUCK"}, c.analyzer(), "the farm has no worker");
}

test "overlay refuses: a store whose reads of the base or writes of the overlay fail, and a tree that cannot read an edited path (defect: a half-written overlay answered as made)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var run: ok.Run = undefined;
    try freshRun(a, &run);
    var why: []const u8 = "";
    // Reads: the manifest is read when the reader opens, the tables when the overlay reads them.
    var reads: ok.Failing = .{ .inner = run.store.store() };
    var reader = try gs.GraphReader.open(t.allocator, reads.store(), ok.space, .{ .manifest = run.base });
    defer reader.deinit();
    reads.fail_reads = true;
    try t.expectError(error.Refused, overlay.overlay(a, .{ .produce = run.after.options(t.allocator, null) }, &reader, reads.store(), ok.space, &.{"q/BUCK"}, &why));
    try t.expectEqualStrings("cannot read table `validity` of the base graph: Unavailable", why);
    // Writes: of the first delta table, and of the manifest, written after every table.
    const tables = (try run.overlayOf(a, &.{"q/BUCK"}, null, &why)).tables.len;
    for ([_]usize{ 0, tables }) |put| {
        var writes: ok.Failing = .{ .inner = run.store.store(), .fail_put = put };
        try t.expectError(error.Refused, run.overlayOn(a, run.base, writes.store(), &.{"q/BUCK"}, null, &why));
        try t.expectEqualStrings("cannot write the overlay: Unavailable", why);
    }
    // The tree: the edited source's digest cannot be read (evaluation stats it and does not read its digest: only its `files` row does).
    const before = try kit.world(a);
    var source: ok.Run = undefined;
    try source.init(a, before, try kit.replacing(a, before, "p/base.c", "int bass;\n"));
    var fault: kit.Fault = .{ .inner = source.after.repo.tree(), .digest = "p/base.c" };
    var o = source.after.options(t.allocator, null);
    o.repository = fault.asTree();
    var r = try gs.GraphReader.open(t.allocator, source.store.store(), ok.space, .{ .manifest = source.base });
    defer r.deinit();
    try t.expectError(error.Refused, overlay.overlay(a, .{ .produce = o }, &r, source.store.store(), ok.space, &.{"p/base.c"}, &why));
    try t.expectEqualStrings("cannot read `p/base.c`: refused by the test", why);
}

/// The checkouts the sweep refuses each allocation of: kit.zig's `mini` with a new target and a new package; `world` with a source that
/// changes size, a new package, a removed one, an edited build file in a directory RULES.toml ignores, and its root build file; a source
/// edit that keeps its size (its package held) and a path of another cell; the rule-file chain of overlay_kit_test.zig, which `p` stops; a
/// directory named as a source, a file added in it; and two refusals, of the overlay (an edit of RULES.toml) and of its rows (a new target
/// with the h64 of a target of the base).
const Scenario = enum { mini, world, held, shared_load, directory, refusals };

/// The overlay of `edited` on `digest` refused, whatever the reason: out of memory is passed on.
fn refused(a: Allocator, run: *ok.Run, digest: gs.Digest, edited: []const []const u8) !void {
    var why: []const u8 = "";
    if (run.overlayOn(a, digest, run.store.store(), edited, null, &why)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
}

fn sweepOverlay(scenario: Scenario, a: Allocator, _: bool) !void {
    var run: ok.Run = undefined;
    var why: []const u8 = "";
    switch (scenario) {
        .mini => {
            const before = try kit.mini(a);
            const m = try std.mem.concat(a, u8, &.{ kit.textOf(before, "m/BUCK").?, "lib(name = \"c\", srcs = [\"c.c\"], deps = [\":b\"])\n" });
            var after = try kit.replacing(a, before, "m/BUCK", m);
            after = try kit.adding(a, after, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"n\", deps = [\"//m:a\"])\n");
            try run.init(a, before, after);
            const made = try run.overlayOf(a, &.{ "m/BUCK", "n/BUCK", "m/a.c" }, null, &why);
            try t.expectEqual(@as(usize, 3), made.counts.evaluated());
        },
        .world => {
            const before = try kit.world(a);
            var after = try kit.replacing(a, before, "p/base.c", "int base; int more;\n");
            after = try kit.adding(a, after, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\", srcs = [\"f.c\"], deps = [\"//p:base\"])\n");
            after = try kit.adding(a, after, "n/f.c", "int f;\n");
            after = try kit.removing(a, after, "q/BUCK");
            // A build file where RULES.toml ignores the directory is no new package; the root's build file names the package `root//`.
            after = try kit.replacing(a, after, "skip/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"hidden\")\n");
            try run.init(a, before, after);
            const made = try run.overlayOf(a, &.{ "p/base.c", "n/BUCK", "n/f.c", "q/BUCK", "skip/BUCK", "BUCK" }, null, &why);
            try t.expectEqual(@as(usize, 1), made.counts.added);
        },
        .held => {
            const before = try kit.world(a);
            try run.init(a, before, try kit.replacing(a, before, "p/base.c", "int bass;\n"));
            const made = try run.overlayOf(a, &.{ "p/base.c", "other/notes.txt" }, null, &why);
            try t.expectEqual(@as(usize, 1), made.counts.held);
        },
        .shared_load => {
            const c = try ok.chain(a, .root);
            try run.init(a, c[0], c[1]);
            _ = try run.overlayOf(a, &.{"p/BUCK"}, null, &why);
        },
        .directory => {
            // Paths beside and below the named ones: longer than a name and not under it, and under a name's text but not its directory.
            const before = try ok.directoryWorld(a);
            var after = try kit.adding(a, before, "q/data/three.txt", "three\n");
            after = try kit.adding(a, after, "q/dataset.txt", "set\n");
            after = try kit.adding(a, after, "q/data/one.txt.bak", "bak\n");
            try run.init(a, before, after);
            _ = try run.overlayOf(a, &.{ "q/data/three.txt", "q/dataset.txt", "q/data/one.txt.bak" }, null, &why);
        },
        .refusals => {
            try freshRun(a, &run);
            try refused(a, &run, run.base, &.{ "q/BUCK", "RULES.toml" });
            const other = try gt.encodeTarget(a, .{ .label = "root//z:other", .kind = "lib", .deps = &.{}, .srcs = &.{} });
            try refused(a, &run, try ok.rewritten(a, run.store.store(), run.base, "targets", &h64("root//q:fresh"), other), &.{"q/BUCK"});
        },
    }
}

test "overlay: each allocation of an overlay refused in turn is out of memory, and no other error (defect: an allocation failure answered as a refusal)" {
    for (std.enums.values(Scenario)) |scenario| try kit.sweep(scenario, sweepOverlay);
}

/// The overlay of `edited` on the run's base with each read of the base's tables, from the first on, failing with `err` in turn, until one
/// overlay needs no more reads than the store gave: each is refused naming the table, or is out of memory for `error.OutOfMemory`.
fn eachReadFails(a: Allocator, run: *ok.Run, edited: []const []const u8, err: anyerror) !void {
    var k: usize = 0;
    while (true) : (k += 1) {
        var reads: ok.Failing = .{ .inner = run.store.store(), .read_error = err };
        var reader = try gs.GraphReader.open(t.allocator, reads.store(), ok.space, .{ .manifest = run.base });
        defer reader.deinit();
        reads.reads = 0;
        reads.fail_read = k;
        var why: []const u8 = "";
        _ = overlay.overlay(a, .{ .produce = run.after.options(t.allocator, null) }, &reader, run.store.store(), ok.space, edited, &why) catch |e| {
            if (err == error.OutOfMemory) {
                try t.expectEqual(error.OutOfMemory, e);
            } else {
                try t.expectEqual(error.Refused, e);
                try t.expect(std.mem.startsWith(u8, why, "cannot read table `"));
                try t.expect(std.mem.endsWith(u8, why, "` of the base graph: Unavailable"));
            }
            continue;
        };
        if (reads.reads > k) return error.TestUnexpectedResult;
        return;
    }
}

test "overlay: each read of the base graph that fails, in turn, is refused naming its table, or is out of memory, and no read failure is taken for an absent row (defect: a failed read of a row answered as no row)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A new package (its validity key read), a changed build file (its rows read) and a shared load edge it stops following (table `loads` scanned).
    const before = try kit.world(a);
    var world = try kit.adding(a, before, "lib.bzl", "load(\"//:defs.bzl\", _lib = \"lib\")\nlib = _lib\n");
    world = try kit.replacing(a, world, "p/BUCK", try std.mem.replaceOwned(u8, a, kit.p_build, "load(\"//:defs.bzl\", \"gen\", \"lib\")", "load(\"//:defs.bzl\", \"gen\")\nload(\"//:lib.bzl\", \"lib\")"));
    world = try kit.replacing(a, world, "q/BUCK", try std.mem.replaceOwned(u8, a, kit.q_build, "load(\"//:defs.bzl\", \"lib\")", "load(\"//:lib.bzl\", \"lib\")"));
    var after = try kit.replacing(a, world, "p/BUCK", kit.p_build);
    after = try kit.adding(a, after, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\")\n");
    var run: ok.Run = undefined;
    try run.init(a, world, after);
    for ([_]anyerror{ error.Unavailable, error.OutOfMemory }) |err| try eachReadFails(a, &run, &.{ "p/BUCK", "n/BUCK" }, err);
}
