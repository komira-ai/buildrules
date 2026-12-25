//! The table of analyses (analyses.zig): what a child `job-build`, which holds no table, reads for its dependencies' providers, and what it
//! answers for a dependency it cannot analyse.
const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const job = @import("job");
const analysis = @import("analysis");
const target_job = job.target_job;
const local = @import("local.zig");
const analyses = @import("analyses.zig");
const kit = @import("local_kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// The configured label `cell//package:name (platform#hash)` as the label of a dependency.
fn configured(text: []const u8) !labels.ConfiguredLabel {
    const open = std.mem.indexOf(u8, text, " (") orelse return notConfigured(text);
    const slashes = std.mem.indexOf(u8, text, "//") orelse return notConfigured(text);
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return notConfigured(text);
    if (text[text.len - 1] != ')' or slashes + 2 > colon or colon > open) return notConfigured(text);
    const target = text[0..open];
    const cfg = text[open + 2 .. text.len - 1];
    const hash = std.mem.indexOfScalar(u8, cfg, '#');
    return .{
        .label = .{ .cell = target[0..slashes], .package = target[slashes + 2 .. colon], .name = target[colon + 1 ..] },
        .cfg = .{ .name = if (hash) |h| cfg[0..h] else cfg, .hash = if (hash) |h| cfg[h + 1 ..] else null },
    };
}

fn notConfigured(text: []const u8) error{TestUnexpectedResult} {
    std.debug.print("`{s}` is not `cell//package:name (platform#hash)`\n", .{text});
    return error.TestUnexpectedResult;
}

/// A fixture built with children, and the table a child of `app` makes: the keys the runner gave it, and the labels they are for.
const Fixture = struct {
    s: kit.Setup,
    deps: []target_job.DepKey,
    texts: []const []const u8,
    base: target_job.Inputs,

    fn init(f: *Fixture, a: Allocator) !void {
        try f.s.init(a, try kit.Checkout.memory(a, &kit.files), .{});
        errdefer f.s.deinit();
        const patterns = [_]labels.Pattern{kit.target("p", "app")};
        var rq = kit.requestOf(.build, &patterns);
        rq.jobs = 2;
        const bs = try kit.buildAll(a, f.s.rn(), &rq);
        // The children are `a`, `b` and then `app`, which is given the keys of both: the third child's argv is the table's input.
        try kit.expectStarts(f.s.host, 3, bs);
        const argv = try kit.argvOf(f.s.host, 2);
        f.deps = try kit.depsOf(a, argv);
        const texts = try a.alloc([]const u8, f.deps.len);
        for (f.deps, texts) |d, *o| o.* = d.label;
        f.texts = texts;
        if (f.deps.len != 2) {
            std.debug.print("the third child was given {d} dependency key(s), expected 2\n", .{f.deps.len});
            return error.TestUnexpectedResult;
        }
        f.base = .{
            .tree = f.s.host.co.tree,
            .store = f.s.host.store,
            .target = "",
            .platform = "",
            .who = local.who,
            .expected = @splat(0),
            .deps = f.deps,
            .engine = kit.Host.engine,
            .project_root = f.s.host.co.root,
            .sandbox = f.s.host.sandbox,
            .providers = undefined,
        };
    }

    fn deinit(f: *Fixture) void {
        f.s.deinit();
    }
};

test "analyses: a dependency the table does not hold is analysed from its key, once (defect: a child that cannot read its dependencies' providers)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    try t.expectEqual(@as(usize, 2), f.texts.len);
    var table = analyses.Analyses.init(a, f.base);
    const p = table.providers();
    const dep = try configured(f.texts[0]);
    const one = try kit.some(*const target_job.Collection, try p.read(p.ctx, a, dep, ""), "the providers of the first dependency");
    const again = try kit.some(*const target_job.Collection, try p.read(p.ctx, a, dep, ""), "the providers of the first dependency, asked again");
    try t.expectEqual(one, again);
    try t.expect(one.get(analysis.builtin.named("DefaultInfo")) != null);
    // Kept by the runner, a target's providers need no analysis: the table answers with what it was given.
    var kept = analyses.Analyses.init(a, f.base);
    try kept.keep(f.texts[1], one);
    const q = kept.providers();
    const kept_back = try kit.some(*const target_job.Collection, try q.read(q.ctx, a, try configured(f.texts[1]), ""), "the providers the table was given");
    try t.expectEqual(one, kept_back);
}

test "analyses: a dependency that is not one of the given, with another key, with no platform hash or an execution configuration, is null (defect: providers handed over for a dependency the job was not given)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    var table = analyses.Analyses.init(a, f.base);
    const p = table.providers();
    const dep = try configured(f.texts[0]);

    // Not one of the keys the job was given.
    var other = dep;
    other.label.name = "c";
    try t.expect((try p.read(p.ctx, a, other, "")) == null);
    // The platform's configuration with no hash, or an execution configuration.
    var bare = dep;
    bare.cfg.hash = null;
    try t.expect((try p.read(p.ctx, a, bare, "")) == null);
    var exec = dep;
    exec.exec = dep.cfg;
    try t.expect((try p.read(p.ctx, a, exec, "")) == null);

    // Another key for the label: the analysis does not make it.
    const wrong = try a.dupe(target_job.DepKey, f.deps);
    wrong[0].key[0] ^= 0xff;
    var base = f.base;
    base.deps = wrong;
    var table2 = analyses.Analyses.init(a, base);
    const p2 = table2.providers();
    try t.expect((try p2.read(p2.ctx, a, dep, "")) == null);
}

test "analyses: a dependency whose target the tree does not hold is null, not an error (defect: the job failing on a dependency that is not there)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    var dep = try configured(f.texts[0]);
    dep.label.name = "gone";
    const text = try dep.text(a);
    const keys = try a.dupe(target_job.DepKey, &.{.{ .label = text, .key = f.deps[0].key }});
    var base = f.base;
    base.deps = keys;
    var table = analyses.Analyses.init(a, base);
    const p = table.providers();
    try t.expect((try p.read(p.ctx, a, dep, "")) == null);
    // A dependency of another label than the one it was asked for: also null. The tree holds `b`; the key is `a`'s.
    const b = try configured(f.texts[1]);
    const as_b = try b.text(a);
    const mismatch = try a.dupe(target_job.DepKey, &.{.{ .label = as_b, .key = f.deps[0].key }});
    base.deps = mismatch;
    var table2 = analyses.Analyses.init(a, base);
    const p2 = table2.providers();
    try t.expect((try p2.read(p2.ctx, a, b, "")) == null);
}

test "analyses: every allocation that fails is out of memory (defect: an allocation failure taken for a dependency that cannot be analysed)" {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        const a = ar.allocator();
        var f: Fixture = undefined;
        try f.init(a);
        defer f.deinit();
        var failing = t.FailingAllocator.init(a, .{ .fail_index = index });
        var table = analyses.Analyses.init(failing.allocator(), f.base);
        const p = table.providers();
        const got = p.read(p.ctx, a, try configured(f.texts[0]), "") catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expect(got != null);
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

/// A fixture whose last target, `top`, forwards `fwd`, which forwards `a`: the child of `top` is given the keys of `fwd` and of `a`, and
/// the analysis of `fwd` reads `a`. The store is the fixture's own, so a test can fail its calls.
const Chain = struct {
    m: kit.MemStore,
    s: kit.Setup,
    deps: []target_job.DepKey,
    fwd: labels.ConfiguredLabel,
    fwd_text: []const u8,
    a_text: []const u8,
    base: target_job.Inputs,

    fn init(f: *Chain, a: Allocator) !void {
        f.m = .{ .a = a };
        const fs = try kit.filesWith(a, "p/RULES", kit.p_build ++ "fwd(name = \"top\", dep = \":fwd\")\n");
        try f.s.init(a, try kit.Checkout.memory(a, fs), .{ .store = f.m.store() });
        errdefer f.s.deinit();
        const patterns = [_]labels.Pattern{kit.target("p", "top")};
        var rq = kit.requestOf(.build, &patterns);
        rq.jobs = 2;
        const bs = try kit.buildAll(a, f.s.rn(), &rq);
        // The children are `a`, `fwd` and then `top`, whose argv is the table's input.
        try kit.expectStarts(f.s.host, 3, bs);
        const argv = try kit.argvOf(f.s.host, 2);
        try kit.expectContains(try kit.flagOf(argv, "--target"), "top");
        f.deps = try kit.depsOf(a, argv);
        var fwd: ?[]const u8 = null;
        var first: ?[]const u8 = null;
        for (f.deps) |d| {
            if (std.mem.indexOf(u8, d.label, "p:fwd (") != null) fwd = d.label;
            if (std.mem.indexOf(u8, d.label, "p:a (") != null) first = d.label;
        }
        if (f.deps.len != 2 or fwd == null or first == null) {
            std.debug.print("the child of `top` was given {d} dependency key(s), expected those of `fwd` and `a`:\n", .{f.deps.len});
            for (f.deps) |d| std.debug.print("  {s}\n", .{d.label});
            return error.TestUnexpectedResult;
        }
        f.fwd_text = fwd orelse return error.TestUnexpectedResult;
        f.a_text = first orelse return error.TestUnexpectedResult;
        f.fwd = try configured(f.fwd_text);
        f.base = .{
            .tree = f.s.host.co.tree,
            .store = f.s.host.store,
            .target = "",
            .platform = "",
            .who = local.who,
            .expected = @splat(0),
            .deps = f.deps,
            .engine = kit.Host.engine,
            .project_root = f.s.host.co.root,
            .sandbox = f.s.host.sandbox,
            .providers = undefined,
        };
    }

    fn deinit(f: *Chain) void {
        f.s.deinit();
    }
};

test "analyses: a dependency that has a dependency is analysed after it, and both are kept for the next read (defect: a chain of dependencies read as one level)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f: Chain = undefined;
    try f.init(a);
    defer f.deinit();
    var table = analyses.Analyses.init(a, f.base);
    const p = table.providers();
    const got = try kit.some(*const target_job.Collection, try p.read(p.ctx, a, f.fwd, ""), "the providers of `fwd`");
    try t.expect(got.get(analysis.builtin.named("DefaultInfo")) != null);
    const kept_fwd = try kit.some(*const target_job.Collection, table.by_label.get(f.fwd_text), "the providers kept for `fwd`");
    try t.expectEqual(got, kept_fwd);
    const kept_a = try kit.some(*const target_job.Collection, table.by_label.get(f.a_text), "the providers kept for `a`");
    try t.expectEqual(@as(usize, 2), table.by_label.count());
    const a_dep = try configured(f.a_text);
    const a_again = try kit.some(*const target_job.Collection, try p.read(p.ctx, a, a_dep, ""), "the providers of `a`, asked again");
    try t.expectEqual(kept_a, a_again);
}

test "analyses: a store that fails while a dependency's own dependency is read gives null, and the next read analyses it (defect: a store error handed to the job as a dependency's providers)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f: Chain = undefined;
    try f.init(a);
    defer f.deinit();
    var table = analyses.Analyses.init(a, f.base);
    const p = table.providers();
    const asked = f.m.calls;
    f.m.fail_at = asked;
    try t.expect((try p.read(p.ctx, a, f.fwd, "")) == null);
    try t.expect(f.m.calls > asked);
    try t.expectEqual(@as(usize, 0), table.by_label.count());
    f.m.fail_at = null;
    const again = try p.read(p.ctx, a, f.fwd, "");
    const got = try kit.some(*const target_job.Collection, again, "the providers of `fwd`, once the store answers");
    try t.expect(got.get(analysis.builtin.named("DefaultInfo")) != null);
}

test "analyses: a dependency whose configuration hash is not the platform's is null, though its key is the given one (defect: providers handed over for a label the analysis does not make)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    var dep = try configured(f.texts[0]);
    const real = try kit.some([]const u8, dep.cfg.hash, "the hash of the configuration of the first dependency");
    if (real.len == 0) return error.TestUnexpectedResult;
    const forged = try a.dupe(u8, real);
    forged[0] = if (forged[0] == '0') '1' else '0';
    dep.cfg.hash = forged;
    const text = try dep.text(a);
    try t.expect(!std.mem.eql(u8, text, f.texts[0]));
    var base = f.base;
    base.deps = try a.dupe(target_job.DepKey, &.{.{ .label = text, .key = f.deps[0].key }});
    var table = analyses.Analyses.init(a, base);
    const p = table.providers();
    try t.expect((try p.read(p.ctx, a, dep, "")) == null);
    try t.expectEqual(@as(usize, 0), table.by_label.count());
}
