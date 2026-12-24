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
fn configured(text: []const u8) labels.ConfiguredLabel {
    const open = std.mem.indexOf(u8, text, " (").?;
    const target = text[0..open];
    const cfg = text[open + 2 .. text.len - 1];
    const slashes = std.mem.indexOf(u8, target, "//").?;
    const colon = std.mem.indexOfScalar(u8, target, ':').?;
    const hash = std.mem.indexOfScalar(u8, cfg, '#');
    return .{
        .label = .{ .cell = target[0..slashes], .package = target[slashes + 2 .. colon], .name = target[colon + 1 ..] },
        .cfg = .{ .name = if (hash) |h| cfg[0..h] else cfg, .hash = if (hash) |h| cfg[h + 1 ..] else null },
    };
}

/// A fixture built with children, and the table a child of `app` makes: the keys the runner gave it, and the labels they are for.
const Fixture = struct {
    s: kit.Setup,
    deps: []target_job.DepKey,
    texts: []const []const u8,
    base: target_job.Inputs,

    fn init(f: *Fixture, a: Allocator) !void {
        try f.s.init(a, try kit.Checkout.memory(a, &kit.files), .{});
        const patterns = [_]labels.Pattern{kit.target("p", "app")};
        var rq = kit.requestOf(.build, &patterns);
        rq.jobs = 2;
        _ = try kit.buildAll(a, f.s.rn(), &rq);
        const argv = f.s.host.argvs.items[2];
        var deps: std.ArrayList(target_job.DepKey) = .empty;
        var texts: std.ArrayList([]const u8) = .empty;
        var i: usize = 0;
        while (i + 1 < argv.len) : (i += 1) {
            if (!std.mem.eql(u8, argv[i], "--dep")) continue;
            const eq = std.mem.lastIndexOfScalar(u8, argv[i + 1], '=').?;
            var k: [32]u8 = undefined;
            _ = try std.fmt.hexToBytes(&k, argv[i + 1][eq + 1 ..]);
            try deps.append(a, .{ .label = argv[i + 1][0..eq], .key = k });
            try texts.append(a, argv[i + 1][0..eq]);
        }
        f.deps = deps.items;
        f.texts = texts.items;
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
    const dep = configured(f.texts[0]);
    const one = (try p.read(p.ctx, a, dep, "")).?;
    const again = (try p.read(p.ctx, a, dep, "")).?;
    try t.expectEqual(one, again);
    try t.expect(one.get(analysis.builtin.named("DefaultInfo")) != null);
    // Kept by the runner, a target's providers need no analysis: the table answers with what it was given.
    var kept = analyses.Analyses.init(a, f.base);
    try kept.keep(f.texts[1], one);
    const q = kept.providers();
    try t.expectEqual(one, (try q.read(q.ctx, a, configured(f.texts[1]), "")).?);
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
    const dep = configured(f.texts[0]);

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
    var dep = configured(f.texts[0]);
    dep.label.name = "gone";
    const text = try dep.text(a);
    const keys = try a.dupe(target_job.DepKey, &.{.{ .label = text, .key = f.deps[0].key }});
    var base = f.base;
    base.deps = keys;
    var table = analyses.Analyses.init(a, base);
    const p = table.providers();
    try t.expect((try p.read(p.ctx, a, dep, "")) == null);
    // A dependency of another label than the one it was asked for: also null. The tree holds `b`; the key is `a`'s.
    const b = configured(f.texts[1]);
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
        const got = p.read(p.ctx, a, configured(f.texts[0]), "") catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expect(got != null);
        try t.expect(!failing.has_induced_failure);
        return;
    }
}
