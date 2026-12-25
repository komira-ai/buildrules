//! What the farm runner (farm.zig) mounts for each job, over a repository in memory whose targets the job keyer analyses: the files the
//! job of that target reads and the outputs of its dependencies, and no input of another target of the request.
const std = @import("std");
const job = @import("job");
const runner = @import("runner");
const tree = @import("tree");
const engine_store = @import("store");
const farm = @import("farm.zig");
const kit = @import("farm_kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;
const ac = engine_store.ac_record;
const target_job = job.target_job;

/// `p:a` reads a.txt; `p:b` reads b.txt and depends on `p:a`; other.txt is no target's.
const repo = [_][2][]const u8{
    .{ "RULES.toml", "execution_platforms = [\"exec\"]\nglobals = \"prelude/prelude.bzl\"\n\n[cells]\nroot = \".\"\n\n[platforms]\nexec = \"root//cfg:exec\"\nlinux = \"root//cfg:linux\"\n" },
    .{ "prelude/prelude.bzl",
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\
    },
    .{ "cfg/RULES",
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
    },
    .{ "p/defs.bzl",
    \\def _keep(ctx):
    \\    out = ctx.actions.copy_file("o.txt", ctx.attrs.src)
    \\    return [DefaultInfo(default_output = out)]
    \\keep = rule(impl = _keep, attrs = {
    \\    "src": attrs.source(),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\
    },
    .{ "p/RULES",
    \\load("//p:defs.bzl", "keep")
    \\keep(name = "a", src = "a.txt")
    \\keep(name = "b", src = "b.txt", deps = [":a"])
    \\
    },
    .{ "p/a.txt", "the input of a" },
    .{ "p/b.txt", "the input of b" },
    .{ "p/other.txt", "the input of no target" },
};

const specs = [_]kit.Spec{
    .{ .label = "root//p:a" },
    .{ .label = "root//p:b", .deps = &.{"root//p:a"} },
};

/// The output of `p:a`, as its job's record names it.
const a_output = "out/root/p/a/o.txt";
const a_bytes = "what a built";

var none: u8 = 0;

fn noRun(_: *anyopaque, _: Allocator, _: job.executor.Request) anyerror!job.executor.Finished {
    return error.NoSandbox;
}

/// The providers of a dependency: a collection of none, which the rule `keep` never reads.
fn noneProvided(_: *anyopaque, a: Allocator, _: target_job.ConfiguredLabel, _: []const u8) Allocator.Error!?*const target_job.Collection {
    const c = try a.create(target_job.Collection);
    c.* = .{ .providers = &.{} };
    return c;
}

/// The inputs of a job over `files` and the store of `w`: the keyer's, and those of a job that runs.
fn inputs(files: tree.Tree, w: kit.World) target_job.Inputs {
    return .{
        .tree = files,
        .store = w.store.store(),
        .target = "",
        .platform = "root//cfg:linux",
        .who = kit.config().who,
        .expected = undefined,
        .engine = "engine 1",
        .project_root = "/project",
        .sandbox = .{ .ctx = &none, .vtable = &.{ .run = noRun } },
        .providers = .{ .ctx = &none, .read = noneProvided },
    };
}

/// A request over the repository, `p:a`'s job storing its output.
const Request = struct {
    w: kit.World,
    jk: farm.JobKeyer,
    client: kit.Client,

    fn init(q: *Request, a: Allocator, files: []const [2][]const u8) !void {
        const mem = try a.create(tree.MemTree);
        mem.* = try tree.MemTree.init(a);
        for (files) |x| try mem.addFile(x[0], x[1]);
        q.w = try kit.World.init(&specs);
        q.w.tree = q.w.store.repository(files);
        q.w.store.blob(a_bytes);
        const outs = try kit.keep.dupe(ac.Output, &.{.{ .path = a_output, .what = .{ .file = .{ .mode = 0o644, .blob = .{ .size = a_bytes.len, .sha256 = kit.sha(a_bytes) } } } }});
        try q.w.gateway.outputs.put(kit.keep, "root//p:a", outs);
        q.jk = .{ .inputs = inputs(mem.tree(), q.w) };
        q.client.init(q.w, kit.config(), null);
        q.client.farm.seams.keyer = q.jk.keyer();
        _ = try q.client.farm.runner().begin(a, &.{ .verb = .build, .tree = q.w.tree });
    }

    fn build(q: *Request, a: Allocator) !runner.Batch {
        return q.client.farm.runner().build(a, .{ .package = .{ .cell = "root", .path = "p" } });
    }
};

/// The files of the tree the job of the `i`-th submit is mounted.
fn mounted(a: Allocator, w: kit.World, i: usize) ![]const kit.Listed {
    const Spec = struct { spec: struct { mounts: []const struct { provider: ?struct { ref: []const u8 } = null } } };
    const spec = try std.json.parseFromSliceLeaky(Spec, a, (try w.gateway.specs(a))[i], .{ .ignore_unknown_fields = true });
    return kit.listed(a, try w.store.store().get(a, spec.spec.mounts[0].provider.?.ref));
}

fn expectPaths(want: []const []const u8, got: []const kit.Listed) !void {
    for (want, 0..) |x, i| try t.expectEqualStrings(x, if (i < got.len) got[i].path else "");
    try t.expectEqual(want.len, got.len);
}

test "farm inputs: the job of each target of a request is mounted its own declared inputs and its dependencies' outputs, not another target's inputs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var q: Request = undefined;
    try q.init(a, &repo);
    const b = try q.build(a);
    for (b.targets) |x| try t.expectEqualStrings("", x.message);
    try t.expectEqual(runner.Summary{ .jobs = 2, .ran = 2 }, b.jobs);
    try expectPaths(&.{ "RULES.toml", "cfg/RULES", "p/RULES", "p/a.txt", "p/defs.bzl", "prelude/prelude.bzl" }, try mounted(a, q.w, 0));
    const of_b = try mounted(a, q.w, 1);
    try expectPaths(&.{ "RULES.toml", "cfg/RULES", a_output, "p/RULES", "p/b.txt", "p/defs.bzl", "prelude/prelude.bzl" }, of_b);
    try t.expectEqual(kit.sha(a_bytes), of_b[2].sha256);
}

const lone = "root//p:a";

fn read(path: []const u8) std.meta.Elem(@FieldType(@FieldType(target_job.Reads, "validity"), "reads")) {
    return .{ .path = path, .seen = .{ .file = kit.sha(path) } };
}

/// A request for one target whose job reads `reads`, at the tree `root` (the world's own with none).
fn begun(a: Allocator, c: *kit.Client, reads: target_job.Reads, root: ?farm.Digest) !kit.World {
    const w = try kit.World.init(&.{.{ .label = lone }});
    try w.keyer.reads.put(kit.keep, lone, reads);
    c.init(w, kit.config(), null);
    _ = try c.farm.runner().begin(a, &.{ .verb = .build, .tree = root orelse w.tree });
    return w;
}

fn buildLone(a: Allocator, c: *kit.Client) !runner.Batch {
    return c.farm.runner().build(a, .{ .target = kit.label(lone) });
}

const link_out = [_]ac.Output{.{ .path = "out/l", .what = .{ .symlink = "x" } }};

test "farm inputs: a target whose dependency's output is a link fails saying so, with no job sent, and the request goes on" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: kit.Client = undefined;
    const w = try begun(a, &c, .{ .outputs = &.{&link_out} }, null);
    const b = try buildLone(a, &c);
    try t.expectEqual(runner.Status.failed, b.targets[0].status);
    try t.expectEqualStrings("root//p:a: `out/l`, an output of a dependency, is a link, which an input tree's extra file cannot be", b.targets[0].message);
    try t.expectEqual(@as(usize, 0), w.gateway.count(.submit));
}

test "farm inputs: a file the tree lacks, and a folder record the store lacks, are the request's error naming the target, the tree and what is missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: kit.Client = undefined;
    const w = try begun(a, &c, .{ .validity = .{ .package = &.{}, .reads = &.{read("p/gone.c")} } }, null);
    try t.expectError(error.FarmTreeUnreadable, buildLone(a, &c));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the input list of root//p:a at the tree {s} cannot be made: PathMissing p/gone.c", .{&kit.hex(w.tree)}), c.farm.message);

    // The root's record is there and `p`'s is not: `begin` passes, for it reads the root's alone.
    const absent = kit.sha("absent");
    const file: engine_store.tstr.Child = .{ .file = .{ .name = "RULES.toml", .mode = 0o644, .size = 0, .sha256 = kit.sha("") } };
    var fault: engine_store.tstr.Fault = .{};
    const root = try engine_store.tstr.encode(a, .{ .mode = 0o755, .children = &.{ file, .{ .dir = .{ .name = "p", .digest = absent } } } }, &fault);
    const digest = engine_store.tstr.digestOf(root);
    const w2 = try kit.World.init(&.{.{ .label = lone }});
    w2.store.put(&engine_store.tstr.keyOf(digest), root);
    try w2.keyer.reads.put(kit.keep, lone, .{ .validity = .{ .package = &.{}, .reads = &.{read("p/a.c")} } });
    c.init(w2, kit.config(), null);
    _ = try c.farm.runner().begin(a, &.{ .verb = .build, .tree = digest });
    try t.expectError(error.FarmTreeUnreadable, buildLone(a, &c));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the input list of root//p:a at the tree {s} cannot be made: RecordMissing {s}", .{ &kit.hex(digest), &engine_store.tstr.keyOf(absent) }), c.farm.message);
}

test "farm inputs: the store failing at each call of a request whose dependency gives a directory is the request's error, the store's own" {
    var pass: usize = 0;
    while (true) : (pass += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const w = try kit.World.init(&.{.{ .label = lone }});
        const dir = w.store.tree(&.{ "x.h", "y.h" });
        const outs = [_]ac.Output{.{ .path = "out/d", .what = .{ .directory = dir } }};
        try w.keyer.reads.put(kit.keep, lone, .{ .outputs = &.{&outs} });
        // The job fails, so that no job of the fake writes to the store.
        w.gateway.end(lone, &.{.{ .state = "JOB_STATE_FAILED", .exit = 1 }});
        var cfg = kit.config();
        cfg.request = "store";
        var c: kit.Client = undefined;
        c.init(w, cfg, null);
        w.store.fail = error.StoreBroke;
        w.store.pass = pass;
        if (c.farm.runner().begin(a, &.{ .verb = .build, .tree = w.tree })) |_| {} else |e| {
            try t.expectEqual(error.StoreBroke, e);
            continue;
        }
        const b = buildLone(a, &c) catch |e| {
            try t.expectEqual(error.StoreBroke, e);
            continue;
        };
        try t.expectEqual(runner.Status.failed, b.targets[0].status);
        w.store.fail = null;
        try expectPaths(&.{ "RULES.toml", "out/d/x.h", "out/d/y.h" }, try mounted(a, w, 0));
        return;
    }
}

test "farm inputs: every allocation failing in turn while a list is made, refused or not made is the request's OutOfMemory" {
    const reads = [_]target_job.Reads{
        .{ .validity = .{ .package = &.{}, .reads = &.{read("src")} } },
        .{ .outputs = &.{&link_out} },
        .{ .validity = .{ .package = &.{}, .reads = &.{read("p/gone.c")} } },
    };
    for (reads) |x| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var fa = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
            var c: kit.Client = undefined;
            const got: anyerror!void = blk: {
                _ = begun(fa.allocator(), &c, x, null) catch |e| break :blk e;
                _ = buildLone(fa.allocator(), &c) catch |e| break :blk e;
            };
            if (!fa.has_induced_failure) break;
            try t.expectError(error.OutOfMemory, got);
        }
    }
}
