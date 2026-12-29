//! The paths and the extra files of a target's input tree (input_paths.zig): which calls of the package and which reads of the key bring a
//! path in, the order and the once of the paths, the extras from file outputs and from directory outputs walked through folder records
//! held by hand in a store, the refusals by exact message, the hand-over of the result to `inputTree`, and the failures of the allocator
//! and of the store in turn.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const key = @import("key");
const tree = @import("tree");
const store = @import("store");
const ac = store.ac_record;
const tstr = store.tstr;
const input_tree = store.input_tree;
const input_paths = @import("input_paths.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const Call = tree.Recording.Record;
const Read = key.validity.Read;

fn call(op: tree.Recording.Op, path: []const u8, seen: tree.Recording.Seen) Call {
    return .{ .op = op, .path = path, .seen = seen };
}

fn digestCall(op: tree.Recording.Op, path: []const u8) Call {
    return call(op, path, .{ .digest = kit.sha(path) });
}

/// Stores `bytes` as the folder record they are, under the key of their digest, and gives the digest.
fn put(a: Allocator, s: ObjectStore, bytes: []const u8) !tstr.Digest {
    const d = tstr.digestOf(bytes);
    const k = tstr.keyOf(d);
    try s.put_create_only(&k, try a.dupe(u8, bytes));
    return d;
}

/// The folder records the scenarios use, as bytes with their digests, made the same way each time.
const Records = struct {
    deep: []u8,
    sub: []u8,
    good: []u8,
    sub_link: []u8,
    with_link: []u8,
    empty: []u8,
    nested_empty: []u8,
    deep_d: tstr.Digest,
    sub_d: tstr.Digest,
    good_d: tstr.Digest,
    sub_link_d: tstr.Digest,
    with_link_d: tstr.Digest,
    empty_d: tstr.Digest,
    nested_empty_d: tstr.Digest,
    absent_d: tstr.Digest,
    damaged: []const u8,
    damaged_d: tstr.Digest,

    /// `good` holds `a.txt`, and `sub` with `b.txt` and `deep` with `c.txt`.
    fn make(a: Allocator) !Records {
        var r: Records = undefined;
        r.deep = try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "c.txt", .mode = 0o600, .bytes = "cc" } }});
        r.deep_d = tstr.digestOf(r.deep);
        r.sub = try kit.folder(a, 0o755, &.{
            .{ .file = .{ .name = "b.txt", .mode = 0o755, .bytes = "b" } },
            .{ .dir = .{ .name = "deep", .digest = r.deep_d } },
        });
        r.sub_d = tstr.digestOf(r.sub);
        r.good = try kit.folder(a, 0o755, &.{
            .{ .file = .{ .name = "a.txt", .mode = 0o644, .bytes = "aaa" } },
            .{ .dir = .{ .name = "sub", .digest = r.sub_d } },
        });
        r.good_d = tstr.digestOf(r.good);
        r.sub_link = try kit.folder(a, 0o755, &.{.{ .symlink = .{ .name = "l", .target = "a.txt" } }});
        r.sub_link_d = tstr.digestOf(r.sub_link);
        r.with_link = try kit.folder(a, 0o755, &.{
            .{ .file = .{ .name = "a.txt", .mode = 0o644, .bytes = "aaa" } },
            .{ .dir = .{ .name = "sub", .digest = r.sub_link_d } },
        });
        r.with_link_d = tstr.digestOf(r.with_link);
        r.empty = try kit.folder(a, 0o755, &.{});
        r.empty_d = tstr.digestOf(r.empty);
        r.nested_empty = try kit.folder(a, 0o755, &.{.{ .dir = .{ .name = "e", .digest = r.empty_d } }});
        r.nested_empty_d = tstr.digestOf(r.nested_empty);
        r.absent_d = kit.sha("a folder record nobody stored");
        r.damaged = "nonsense";
        r.damaged_d = tstr.digestOf(r.damaged);
        return r;
    }

    fn stock(r: Records, a: Allocator, s: ObjectStore) !void {
        for ([_][]const u8{ r.deep, r.sub, r.good, r.sub_link, r.with_link, r.empty, r.nested_empty, r.damaged }) |bytes| _ = try put(a, s, bytes);
    }
};

fn dirOut(path: []const u8, d: tstr.Digest) ac.Output {
    return .{ .path = path, .what = .{ .directory = d } };
}

fn fileOut(path: []const u8, mode: tstr.Mode, bytes: []const u8) ac.Output {
    return .{ .path = path, .what = .{ .file = .{ .mode = mode, .blob = kit.blobOf(bytes) } } };
}

fn extra(path: []const u8, mode: tstr.Mode, bytes: []const u8) input_tree.Extra {
    return .{ .path = path, .sha256 = kit.sha(bytes), .size = bytes.len, .mode = mode };
}

const empty_validity: key.Validity = .{ .package = &.{}, .reads = &.{} };

test "input paths: an empty validity set and no dependencies give RULES.toml alone" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var m: kit.MemStore = .{ .a = ar.allocator() };
    var refusal: input_paths.Refusal = .{};
    const p = try input_paths.of(ar.allocator(), m.store(), .{ .package = &.{}, .reads = &.{} }, &.{}, &refusal);
    try t.expectEqual(@as(usize, 1), p.paths.len);
    try t.expectEqualStrings("RULES.toml", p.paths[0]);
    try t.expectEqual(@as(usize, 0), p.extras.len);
}

test "input paths: only the package's reads that saw a digest and the key's reads of what is there bring a path in (a link among them); a stat, a listing, a failed or an unknown read bring none" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var m: kit.MemStore = .{ .a = ar.allocator() };
    var refusal: input_paths.Refusal = .{};
    const package = [_]Call{
        digestCall(.read, "p/RULES"),
        digestCall(.list, "p/listed"),
        digestCall(.stat, "p/statted"),
        digestCall(.digest, "p/digested"),
        call(.read, "p/unknown", .unknown),
        call(.read, "p/missing", .{ .failed = .not_found }),
        digestCall(.read, "defs/lib.bzl"),
    };
    const reads = [_]Read{
        .{ .path = "p/a.c", .seen = .{ .file = kit.sha("a") } },
        .{ .path = "p/inc", .seen = .{ .directory = kit.sha("listing") } },
        .{ .path = "p/link", .seen = .{ .other = kit.sha("link") } },
        .{ .path = "p/gone.c", .seen = .{ .failed = .not_found } },
    };
    const got = try input_paths.of(ar.allocator(), m.store(), .{ .package = &package, .reads = &reads }, &.{}, &refusal);
    try t.expectEqual(@as(usize, 6), got.paths.len);
    try t.expectEqualStrings("RULES.toml", got.paths[0]);
    try t.expectEqualStrings("defs/lib.bzl", got.paths[1]);
    try t.expectEqualStrings("p/RULES", got.paths[2]);
    try t.expectEqualStrings("p/a.c", got.paths[3]);
    try t.expectEqualStrings("p/inc", got.paths[4]);
    try t.expectEqualStrings("p/link", got.paths[5]);
}

test "input paths: the paths are sorted bytewise and each is once, however often and in what order they were read (defect: paths in the order read, or a path twice, or RULES.toml not in its sorted place)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var m: kit.MemStore = .{ .a = ar.allocator() };
    var refusal: input_paths.Refusal = .{};
    const package = [_]Call{
        digestCall(.read, "p/b.c"),
        digestCall(.read, "RULES.toml"),
        digestCall(.read, "p/b.c"),
        digestCall(.read, "a/RULES"),
    };
    const reads = [_]Read{
        .{ .path = "p/b.c", .seen = .{ .file = kit.sha("b") } },
        .{ .path = "a/RULES", .seen = .{ .file = kit.sha("r") } },
        .{ .path = "a", .seen = .{ .directory = kit.sha("a") } },
        .{ .path = "RULES.toml", .seen = .{ .file = kit.sha("t") } },
    };
    const got = try input_paths.of(ar.allocator(), m.store(), .{ .package = &package, .reads = &reads }, &.{}, &refusal);
    const want = [_][]const u8{ "RULES.toml", "a", "a/RULES", "p/b.c" };
    try t.expectEqual(want.len, got.paths.len);
    for (want, got.paths) |w, g| try t.expectEqualStrings(w, g);
}

test "input paths: a file output is an extra with its path, digest, size and mode, and extras are sorted by path across dependencies (defect: mode or size dropped, extras in the order of the dependencies)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var m: kit.MemStore = .{ .a = ar.allocator() };
    var refusal: input_paths.Refusal = .{};
    const first = [_]ac.Output{ fileOut("out/z.o", 0o755, "zed"), fileOut("out/empty", 0o644, "") };
    const second = [_]ac.Output{fileOut("gen/x.h", 0o600, "header text")};
    const got = try input_paths.of(ar.allocator(), m.store(), empty_validity, &.{ &first, &.{}, &second }, &refusal);
    try t.expectEqualDeep(@as([]const input_tree.Extra, &.{
        extra("gen/x.h", 0o600, "header text"),
        extra("out/empty", 0o644, ""),
        extra("out/z.o", 0o755, "zed"),
    }), got.extras);
}

test "input paths: a directory output is walked through its folder records into one extra per file, at its path below the directory, in sorted order (defect: only the top level walked, paths not joined with the directory's, a file lost)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    const r = try Records.make(a);
    try r.stock(a, m.store());
    var refusal: input_paths.Refusal = .{};
    const first = [_]ac.Output{dirOut("out/d", r.good_d)};
    const second = [_]ac.Output{fileOut("out/f.o", 0o644, "obj")};
    const got = try input_paths.of(a, m.store(), empty_validity, &.{ &first, &second }, &refusal);
    try t.expectEqualDeep(@as([]const input_tree.Extra, &.{
        extra("out/d/a.txt", 0o644, "aaa"),
        extra("out/d/sub/b.txt", 0o755, "b"),
        extra("out/d/sub/deep/c.txt", 0o600, "cc"),
        extra("out/f.o", 0o644, "obj"),
    }), got.extras);
}

const Which = enum { symlink, with_link, empty, nested_empty, absent, deep_lost, damaged };

fn outputOf(r: Records, w: Which) ac.Output {
    return switch (w) {
        .symlink => .{ .path = "out/l", .what = .{ .symlink = "target" } },
        .with_link => dirOut("out/d", r.with_link_d),
        .empty => dirOut("out/e", r.empty_d),
        .nested_empty => dirOut("out/d", r.nested_empty_d),
        .absent => dirOut("out/d", r.absent_d),
        .deep_lost => dirOut("out/d", r.good_d),
        .damaged => dirOut("out/d", r.damaged_d),
    };
}

fn expectRefused(w: Which, want: []const u8) !void {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    const r = try Records.make(a);
    try r.stock(a, m.store());
    if (w == .deep_lost) m.remove(&tstr.keyOf(r.deep_d));
    const outs = [_]ac.Output{outputOf(r, w)};
    var refusal: input_paths.Refusal = .{};
    try t.expectError(error.ExtraRefused, input_paths.of(a, m.store(), empty_validity, &.{&outs}, &refusal));
    try t.expectEqualStrings(want, refusal.message);
}

test "input paths: a symlink output is refused, naming its path (defect: left out of the list, or taken as a file)" {
    try expectRefused(.symlink, "`out/l`, an output of a dependency, is a link, which an input tree's extra file cannot be");
}

test "input paths: a symlink inside a directory output is refused, naming its path below the directory (defect: the link skipped, or the directory's path named)" {
    try expectRefused(.with_link, "`out/d/sub/l`, an output of a dependency, is a link, which an input tree's extra file cannot be");
}

test "input paths: an empty directory output is refused, as is an empty directory inside one (defect: an empty directory gives no extras and no error)" {
    try expectRefused(.empty, "`out/e`, an output of a dependency, is an empty directory, which an input tree's extra files cannot make");
    try expectRefused(.nested_empty, "`out/d/e`, an output of a dependency, is an empty directory, which an input tree's extra files cannot make");
}

test "input paths: a folder record the store lacks is refused, naming the directory's path, at the top and below (defect: a missing record read as an empty directory, or the store's NotFound passed on)" {
    try expectRefused(.absent, "`out/d`: the store lacks its folder record");
    try expectRefused(.deep_lost, "`out/d/sub/deep`: the store lacks its folder record");
}

test "input paths: a folder record that is not one is refused, naming the directory's path and the parse error (defect: a damaged record taken as empty, or its error passed on bare)" {
    try expectRefused(.damaged, "`out/d`: its folder record is not one (BadMagic)");
}

test "input paths: the paths and extras, handed to inputTree over a tree's folder records, give the input tree of those paths and extras alone (defect: a path of the tree not read by the job is brought in, or an extra lost)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    const s = m.store();
    const p_dir = try kit.folder(a, 0o755, &.{
        .{ .file = .{ .name = "RULES", .mode = 0o644, .bytes = "rules of p" } },
        .{ .file = .{ .name = "a.c", .mode = 0o644, .bytes = "int a;" } },
        .{ .file = .{ .name = "b.c", .mode = 0o644, .bytes = "int b;" } },
    });
    const p_d = try put(a, s, p_dir);
    const root = try kit.folder(a, 0o755, &.{
        .{ .file = .{ .name = "RULES.toml", .mode = 0o644, .bytes = "cells" } },
        .{ .file = .{ .name = "other.txt", .mode = 0o644, .bytes = "unrelated" } },
        .{ .dir = .{ .name = "p", .digest = p_d } },
    });
    const root_d = try put(a, s, root);

    const package = [_]Call{ digestCall(.read, "p/RULES"), digestCall(.stat, "other.txt") };
    const reads = [_]Read{
        .{ .path = "p/a.c", .seen = .{ .file = kit.sha("int a;") } },
        .{ .path = "p/nothere.c", .seen = .{ .failed = .not_found } },
    };
    const dep = [_]ac.Output{fileOut("lib.o", 0o644, "object bytes")};
    var refusal: input_paths.Refusal = .{};
    const got = try input_paths.of(a, s, .{ .package = &package, .reads = &reads }, &.{&dep}, &refusal);

    var r1: input_tree.Refusal = .{};
    const built = try input_tree.inputTree(a, s, root_d, got.paths, got.extras, &r1);
    var r2: input_tree.Refusal = .{};
    const expected = try input_tree.inputTree(a, s, root_d, &.{ "RULES.toml", "p/RULES", "p/a.c" }, &.{extra("lib.o", 0o644, "object bytes")}, &r2);
    try t.expectEqualSlices(u8, expected.bytes, built.bytes);
    try t.expectEqualSlices(u8, &expected.digest, &built.digest);
    try t.expectEqualSlices(u8, &expected.key, &built.key);
    try t.expect(std.mem.indexOf(u8, built.bytes, "b.c") == null);
    try t.expect(std.mem.indexOf(u8, built.bytes, "other.txt") == null);
    try t.expect(std.mem.indexOf(u8, built.bytes, "a.c") != null);
    try t.expect(std.mem.indexOf(u8, built.bytes, "lib.o") != null);
}

/// Each scenario: a validity set with every kind of read, and the outputs of one dependency, run over a store holding the folder records.
const Scenario = struct {
    outs: enum { ok, symlink, with_link, empty, absent, damaged },

    fn want(c: Scenario) ?[]const u8 {
        return switch (c.outs) {
            .ok => null,
            .symlink => "`out/l`, an output of a dependency, is a link, which an input tree's extra file cannot be",
            .with_link => "`out/d/sub/l`, an output of a dependency, is a link, which an input tree's extra file cannot be",
            .empty => "`out/d`, an output of a dependency, is an empty directory, which an input tree's extra files cannot make",
            .absent => "`out/d`: the store lacks its folder record",
            .damaged => "`out/d`: its folder record is not one (BadMagic)",
        };
    }

    pub fn setup(_: Scenario, a: Allocator, s: ObjectStore) !void {
        const r = try Records.make(a);
        try r.stock(a, s);
    }

    pub fn run(c: Scenario, y: Allocator, s: ObjectStore) !void {
        const r = try Records.make(y);
        const package = [_]Call{ digestCall(.read, "p/RULES"), digestCall(.list, "p"), call(.read, "p/gone", .unknown) };
        const reads = [_]Read{
            .{ .path = "p/a.c", .seen = .{ .file = kit.sha("a") } },
            .{ .path = "p/link", .seen = .{ .other = kit.sha("l") } },
            .{ .path = "p/gone.c", .seen = .{ .failed = .not_found } },
        };
        const file_outs = [_]ac.Output{fileOut("out/f.o", 0o644, "obj")};
        const special = switch (c.outs) {
            .ok => dirOut("out/d", r.good_d),
            .symlink => ac.Output{ .path = "out/l", .what = .{ .symlink = "x" } },
            .with_link => dirOut("out/d", r.with_link_d),
            .empty => dirOut("out/d", r.empty_d),
            .absent => dirOut("out/d", r.absent_d),
            .damaged => dirOut("out/d", r.damaged_d),
        };
        const dir_outs = [_]ac.Output{special};
        var refusal: input_paths.Refusal = .{};
        const got = input_paths.of(y, s, .{ .package = &package, .reads = &reads }, &.{ &file_outs, &dir_outs }, &refusal) catch |e| {
            if (e == error.ExtraRefused) {
                try t.expectEqualStrings(c.want() orelse return e, refusal.message);
                return;
            }
            return e;
        };
        try t.expect(c.want() == null);
        try t.expectEqual(@as(usize, 4), got.paths.len);
        try t.expectEqual(@as(usize, 4), got.extras.len);
    }
};

const scenarios = [_]Scenario{
    .{ .outs = .ok },
    .{ .outs = .symlink },
    .{ .outs = .with_link },
    .{ .outs = .empty },
    .{ .outs = .absent },
    .{ .outs = .damaged },
};

test "input paths: every allocation failing in turn gives OutOfMemory, in each scenario, and the last run gives its paths or its refusal" {
    for (scenarios) |c| try kit.everyAllocationFails(c);
}

test "input paths: every store call failing in turn gives the store's error unchanged, in each scenario, and the last run gives its paths or its refusal" {
    for (scenarios) |c| try kit.everyStoreCallFails(c);
}
