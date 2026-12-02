//! buck2_graph_errors_propagate: every failure under the producer and the verifier reaches the caller as the error it was, and leaves nothing
//! allocated. An allocation that fails at each point in turn of `build`, `writeBase`, `writeDelta`, the reads of `verify`, `parseAnswers`,
//! `sample` and the row decoders is `OutOfMemory`; a store call that fails at each point in turn of `writeBase` and `writeDelta` is that
//! store's error. Once nothing fails, each call gives what it gives without failures.
const std = @import("std");
const Allocator = std.mem.Allocator;
const mf = @import("manifest.zig");
const R = @import("reader.zig");
const gt = @import("graph_tables.zig");
const fb = @import("from_buck2.zig");
const vf = @import("verify.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

const BuildIn = struct { repo: std.fs.Dir, json: []const u8 };

fn buildOom(gpa: Allocator, in: BuildIn) anyerror!void {
    var p = fb.Problem{};
    var g = try fb.build(gpa, in.json, in.repo, .{ .cell = B.cell }, &p);
    g.deinit();
}

/// Sources met first in a list, and first as the key of a dict: the first source of a target is the one that allocates its list.
const sources_first =
    \\{"buildrules//p:list":{"buck.type":"x","buck.deps":[],"srcs":["buildrules//p/a.zig","buildrules//p/b.zig"]},
    \\ "buildrules//q:dict":{"buck.type":"x","buck.deps":[],"mapped_srcs":{"buildrules//q/c.zig":"c.zig"}}}
;

test "buck2_graph_errors_propagate: an allocation that fails anywhere in build is OutOfMemory" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    try B.sweepOom(BuildIn{ .repo = x.repo, .json = B.next }, buildOom);
    try B.sweepOom(BuildIn{ .repo = x.repo, .json = sources_first }, buildOom);
}

const Fixture = struct {
    x: B.Tmp,
    g1: fb.Graph,
    g2: fb.Graph,
    /// The graph with no target.
    empty: fb.Graph,

    fn init() !Fixture {
        var x = try B.Tmp.init(1);
        errdefer x.deinit();
        var g1 = try B.build(t.allocator, B.subset, x.repo);
        errdefer g1.deinit();
        var g2 = try B.build(t.allocator, B.next, x.repo);
        errdefer g2.deinit();
        return .{ .x = x, .g1 = g1, .g2 = g2, .empty = try B.build(t.allocator, "{}", x.repo) };
    }

    fn deinit(f: *Fixture) void {
        f.empty.deinit();
        f.g2.deinit();
        f.g1.deinit();
        f.x.deinit();
    }
};

fn writeBaseOom(gpa: Allocator, f: *Fixture) anyerror!void {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    _ = try fb.writeBase(gpa, ms.store(), B.space, 1, &f.g1);
}

const Step = struct { from: *const fb.Graph, to: *const fb.Graph };

fn writeDeltaOom(gpa: Allocator, s: Step) anyerror!void {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const b = try fb.writeBase(t.allocator, ms.store(), B.space, 1, s.from);
    _ = try fb.writeDelta(gpa, ms.store(), B.space, 2, s.to, b.digest);
}

test "buck2_graph_errors_propagate: an allocation that fails anywhere in writeBase or writeDelta is OutOfMemory" {
    var f = try Fixture.init();
    defer f.deinit();
    try B.sweepOom(&f, writeBaseOom);
    // A delta of changed rows and tombstones; one of tombstones only (to the empty graph); one of new rows only (from it).
    try B.sweepOom(Step{ .from = &f.g1, .to = &f.g2 }, writeDeltaOom);
    try B.sweepOom(Step{ .from = &f.g1, .to = &f.empty }, writeDeltaOom);
    try B.sweepOom(Step{ .from = &f.empty, .to = &f.g1 }, writeDeltaOom);
}

test "buck2_graph_errors_propagate: a store call that fails anywhere in writeBase or writeDelta is that call's error" {
    var f = try Fixture.init();
    defer f.deinit();
    var k: usize = 1;
    while (true) : (k += 1) {
        var ms: G.MemStore = .{ .fail_at = k };
        defer ms.deinit();
        const r = fb.writeBase(t.allocator, ms.store(), B.space, 1, &f.g1);
        if (ms.calls < k) {
            _ = try r;
            break;
        }
        try t.expectError(error.InjectedStoreFailure, r);
    }
    // The base is written into a store that fails nothing; then the delta's calls fail in turn.
    k = 1;
    while (true) : (k += 1) {
        var ms: G.MemStore = .{};
        defer ms.deinit();
        const b = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &f.g1);
        ms.fail_at = ms.calls + k;
        const r = fb.writeDelta(t.allocator, ms.store(), B.space, 2, &f.g2, b.digest);
        if (ms.calls < ms.fail_at) {
            _ = try r;
            break;
        }
        try t.expectError(error.InjectedStoreFailure, r);
    }
}

const Verified = struct {
    g: *const fb.Graph,
    ms: *G.MemStore,
    digest: mf.Digest,
    deps: *const vf.Answers,
    rdeps: *const vf.Answers,
    owner: *const vf.Answers,
};

fn verifyOom(gpa: Allocator, v: *Verified) anyerror!void {
    var arena = @import("bulk.zig").Bulk.init(gpa);
    defer arena.deinit();
    const s = try vf.sample(arena.allocator(), v.g, 200);
    var r = try R.GraphReader.open(gpa, v.ms.store(), B.space, .{ .manifest = v.digest });
    defer r.deinit();
    var log: std.Io.Writer.Allocating = .init(t.allocator);
    defer log.deinit();
    const rep = try vf.verify(gpa, &r, .{ .labels = s.labels, .paths = s.paths, .deps = v.deps, .rdeps = v.rdeps, .owner = v.owner }, &log.writer);
    try t.expectEqual(@as(usize, 0), rep.mismatches());
    try t.expectEqualStrings("", log.written());
}

fn parseOom(gpa: Allocator, json: []const u8) anyerror!void {
    var x = try vf.parseAnswers(gpa, json);
    x.deinit();
}

test "buck2_graph_errors_propagate: an allocation that fails anywhere in sample, verify or parseAnswers is OutOfMemory" {
    var f = try Fixture.init();
    defer f.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const d = (try fb.writeBase(t.allocator, ms.store(), B.space, 1, &f.g1)).digest;
    var deps = try vf.parseAnswers(t.allocator, B.subset_deps);
    defer deps.deinit();
    var rdeps = try vf.parseAnswers(t.allocator, B.subset_rdeps);
    defer rdeps.deinit();
    var owner = try vf.parseAnswers(t.allocator, B.subset_owner);
    defer owner.deinit();
    var v = Verified{ .g = &f.g1, .ms = &ms, .digest = d, .deps = &deps, .rdeps = &rdeps, .owner = &owner };
    try B.sweepOom(&v, verifyOom);
    try B.sweepOom(@as([]const u8, B.subset_owner), parseOom);
}

fn decodeOom(gpa: Allocator, g: *const fb.Graph) anyerror!void {
    for (g.of(.targets)) |row| gt.freeTarget(gpa, try gt.decodeTarget(gpa, row.value));
    for (g.of(.files)) |row| {
        const file = try gt.decodeFile(gpa, row.value);
        gpa.free(file.owners);
    }
}

test "buck2_graph_errors_propagate: an allocation that fails in a row decoder is OutOfMemory, with nothing left allocated" {
    var f = try Fixture.init();
    defer f.deinit();
    try B.sweepOom(@as(*const fb.Graph, &f.g1), decodeOom);
}

fn encodeOom(gpa: Allocator, _: void) anyerror!void {
    const owners = [_][]const u8{ "buildrules//a:a", "buildrules//b:b" };
    const v1 = try gt.encodeTarget(gpa, .{ .label = "buildrules//a:a", .kind = "zig_test", .deps = &owners, .srcs = &.{"a/a.zig"} });
    defer gpa.free(v1);
    const v2 = try gt.encodeEdge(gpa, "buildrules//b:b");
    defer gpa.free(v2);
    const v3 = try gt.encodeFile(gpa, .{ .path = "a/a.zig", .owners = &owners, .language = "zig", .state = .file, .sha256 = @splat(7), .symbols = 300 });
    gpa.free(v3);
}

test "buck2_graph_errors_propagate: an allocation that fails in a row encoder is OutOfMemory" {
    try B.sweepOom({}, encodeOom);
}

/// A base of the pinned input at trunk 1 in a store in memory, and Buck2's answers for it.
const Written = struct {
    f: Fixture,
    ms: G.MemStore,
    digest: mf.Digest,

    fn init(f: Fixture) !Written {
        var w = Written{ .f = f, .ms = .{}, .digest = undefined };
        w.digest = (try fb.writeBase(t.allocator, w.ms.store(), B.space, 1, &w.f.g1)).digest;
        return w;
    }

    fn deinit(w: *Written) void {
        w.ms.deinit();
        w.f.deinit();
    }
};

test "buck2_graph_errors_propagate: a log that fails at any byte fails the verification with its error" {
    var f = try Fixture.init();
    defer f.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const d = (try fb.writeBase(t.allocator, ms.store(), B.space, 1, &f.g1)).digest;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try vf.sample(a, &f.g1, 200);
    // Buck2's answers with one more dependency of the first target than the tables hold, and no rdeps or owner answers at all: lines that
    // name a missing label among ones both have, an extra label, and `(none)`.
    var deps = try vf.parseAnswers(t.allocator, B.subset_deps);
    defer deps.deinit();
    const first = s.labels[0];
    // Named twice: an answer is a set.
    const more = try std.mem.concat(a, []const u8, &.{ deps.get(first).?, &.{ "buildrules//zzz:fake", "buildrules//zzz:fake" } });
    try deps.map.put(deps.arena.allocator(), first, more);
    var none = try vf.parseAnswers(t.allocator, "{}");
    defer none.deinit();
    var r = try R.GraphReader.open(t.allocator, ms.store(), B.space, .{ .manifest = d });
    defer r.deinit();
    const in = vf.Inputs{ .labels = s.labels, .paths = s.paths, .deps = &deps, .rdeps = &none, .owner = &none };

    var full: std.Io.Writer.Allocating = .init(t.allocator);
    defer full.deinit();
    const want = try vf.verify(t.allocator, &r, in, &full.writer);
    try t.expect(want.mismatches() > 0);
    try t.expect(std.mem.indexOf(u8, full.written(), "missing buildrules//zzz:fake; extra (none)\n") != null);
    try t.expect(std.mem.indexOf(u8, full.written(), ": missing (none); extra ") != null);
    const buf = try t.allocator.alloc(u8, full.written().len);
    defer t.allocator.free(buf);
    for (0..full.written().len) |n| {
        var w = std.Io.Writer.fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, vf.verify(t.allocator, &r, in, &w));
    }
    var w = std.Io.Writer.fixed(buf);
    try t.expectEqual(want, try vf.verify(t.allocator, &r, in, &w));
}

test "buck2_graph_errors_propagate: a store call that fails anywhere in a verification or a dump is that call's error" {
    var wr = try Written.init(try Fixture.init());
    defer wr.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const s = try vf.sample(arena.allocator(), &wr.f.g1, 200);
    var deps = try vf.parseAnswers(t.allocator, B.subset_deps);
    defer deps.deinit();
    var rdeps = try vf.parseAnswers(t.allocator, B.subset_rdeps);
    defer rdeps.deinit();
    var owner = try vf.parseAnswers(t.allocator, B.subset_owner);
    defer owner.deinit();
    var k: usize = 1;
    while (true) : (k += 1) {
        wr.ms.fail_at = 0;
        var r = try R.GraphReader.open(t.allocator, wr.ms.store(), B.space, .{ .manifest = wr.digest });
        defer r.deinit();
        wr.ms.fail_at = wr.ms.calls + k;
        var log: std.Io.Writer.Allocating = .init(t.allocator);
        defer log.deinit();
        const got = vf.verify(t.allocator, &r, .{ .labels = s.labels, .paths = s.paths, .deps = &deps, .rdeps = &rdeps, .owner = &owner }, &log.writer);
        if (wr.ms.calls < wr.ms.fail_at) {
            try t.expectEqual(@as(usize, 0), (try got).mismatches());
            break;
        }
        try t.expectError(error.InjectedStoreFailure, got);
    }
    k = 1;
    while (true) : (k += 1) {
        wr.ms.fail_at = 0;
        var r = try R.GraphReader.open(t.allocator, wr.ms.store(), B.space, .{ .manifest = wr.digest });
        defer r.deinit();
        wr.ms.fail_at = wr.ms.calls + k;
        var out: std.Io.Writer.Allocating = .init(t.allocator);
        defer out.deinit();
        const got = gt.dump(&r, &out.writer);
        if (wr.ms.calls < wr.ms.fail_at) {
            try got;
            break;
        }
        try t.expectError(error.InjectedStoreFailure, got);
    }
}

test "buck2_graph_errors_propagate: a dump to a writer that fails is that writer's error" {
    var wr = try Written.init(try Fixture.init());
    defer wr.deinit();
    var r = try R.GraphReader.open(t.allocator, wr.ms.store(), B.space, .{ .manifest = wr.digest });
    defer r.deinit();
    var w: std.Io.Writer = .failing;
    try t.expectError(error.WriteFailed, gt.dump(&r, &w));
}

/// A copy of `g` whose rows of table `id` all have the value `v`. Not deinited: it borrows `g`'s rows' keys.
fn withValues(a: Allocator, g: *const fb.Graph, id: gt.Id, v: []const u8) !fb.Graph {
    const rows = try a.dupe(@import("table.zig").Entry, g.of(id));
    for (rows) |*e| e.value = v;
    var out = g.*;
    out.rows[@intFromEnum(id)] = rows;
    return out;
}

test "buck2_graph_errors_propagate: a row the verifier cannot decode fails the verification by name" {
    var f = try Fixture.init();
    defer f.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try vf.sample(a, &f.g1, 200);
    var none = try vf.parseAnswers(t.allocator, "{}");
    defer none.deinit();
    const cases = [_]struct { id: gt.Id, value: []const u8, err: anyerror }{
        .{ .id = .edges, .value = "\x01", .err = error.UnknownRowVersion },
        .{ .id = .files, .value = "\x00\x05ab", .err = error.BadRow },
    };
    for (cases) |c| {
        const bad = try withValues(a, &f.g1, c.id, c.value);
        var ms: G.MemStore = .{};
        defer ms.deinit();
        const d = (try fb.writeBase(t.allocator, ms.store(), B.space, 1, &bad)).digest;
        var r = try R.GraphReader.open(t.allocator, ms.store(), B.space, .{ .manifest = d });
        defer r.deinit();
        var log: std.Io.Writer.Allocating = .init(t.allocator);
        defer log.deinit();
        try t.expectError(c.err, vf.verify(t.allocator, &r, .{ .labels = s.labels, .paths = s.paths, .deps = &none, .rdeps = &none, .owner = &none }, &log.writer));
    }
}
