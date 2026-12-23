//! The target job's (target_job.zig) refusals, errors and rarer outcomes, over a repository in memory: each kind of refusal with its message
//! and the step it came in, an error of the sandbox, dynamic steps that cannot run, early cutoff on a hit and on a build, a result found in
//! the shared namespace by an untrusted job, a result record that exists whose objects were lost, and the actions found in the cache. The
//! two sweeps over a set of scenarios are in target_job_sweep_test.zig, which takes its repositories and stores from this file.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const store = @import("store");
const records = store.records;
const ac = store.ac_record;
const tr = store.tr_record;
const executor = @import("executor.zig");
const target_job = @import("target_job.zig");
const kit = @import("kit_test.zig");
const rk = @import("repo_kit_test.zig");
const t = std.testing;

pub fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The repositories: `rk.files` with some paths left out and some replaced.

/// A rule whose implementation fails.
pub const failing_defs =
    \\def _lib(ctx):
    \\    fail("boom")
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule whose providers hold a lambda, which a store cannot keep.
pub const lambda_defs =
    \\Info = provider(fields = ["f"])
    \\def _lib(ctx):
    \\    return [DefaultInfo(), Info(f = lambda x: x)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule whose one action downloads a file, which the job does not run.
pub const download_defs =
    \\def _lib(ctx):
    \\    out = ctx.actions.download_file("a.bin", "https://example.invalid/a.bin", sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    \\    return [DefaultInfo(default_output = out)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule with a dynamic step that reads the file an action wrote, and a copy of what the step writes.
pub const dynamic_defs =
    \\def _lib(ctx):
    \\    out = ctx.actions.declare_output("out.txt")
    \\    mid = ctx.actions.write("mid.txt", "m")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), artifacts[mid].read_string())
    \\    ctx.actions.dynamic_output(dynamic = [mid], outputs = [out.as_output()], f = f)
    \\    copy = ctx.actions.copy_file("copy.txt", out)
    \\    return [DefaultInfo(default_output = copy)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// Two steps of `dynamic_output_new`: `_a` reads the file an action wrote, `_b` the providers `_a` returns.
pub const chained_defs =
    \\def _a(actions, src, out):
    \\    actions.write(out, src.read_string())
    \\    return []
    \\A = dynamic_actions(impl = _a, attrs = {"src": dynattrs.artifact_value(), "out": dynattrs.output()})
    \\def _b(actions, v, out):
    \\    actions.write(out, "after a")
    \\    return []
    \\B = dynamic_actions(impl = _b, attrs = {"v": dynattrs.dynamic_value(), "out": dynattrs.output()})
    \\def _lib(ctx):
    \\    mid = ctx.actions.write("mid.txt", "m")
    \\    a = ctx.actions.declare_output("a.txt")
    \\    b = ctx.actions.declare_output("b.txt")
    \\    va = ctx.actions.dynamic_output_new(A(src = mid, out = a.as_output()))
    \\    ctx.actions.dynamic_output_new(B(v = va, out = b.as_output()))
    \\    return [DefaultInfo(default_outputs = [a, b])]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A step that registers a step: `f` (step 0) writes `x` and registers `g` (step 2), which reads `x` and writes `a`; `h` (step 1) writes
/// `b`. `g` can run only once the write of `x` ran, a round after `f`.
pub const nested_defs =
    \\def _lib(ctx):
    \\    a = ctx.actions.declare_output("a")
    \\    b = ctx.actions.declare_output("b")
    \\    def f(ctx, artifacts, outputs):
    \\        x = ctx.actions.declare_output("x.txt")
    \\        ctx.actions.write(x, "from f")
    \\        def g(ctx, artifacts, outputs):
    \\            ctx.actions.write(outputs[a].as_output(), artifacts[x].read_string() + ", then g")
    \\        ctx.actions.dynamic_output(dynamic = [x], outputs = [outputs[a].as_output()], f = g)
    \\    def h(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[b].as_output(), "h")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [a.as_output()], f = f)
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [b.as_output()], f = h)
    \\    both = ctx.actions.declare_output("both.txt")
    \\    ctx.actions.run(cmd_args("cat", a, b, both.as_output()), category = "cat")
    \\    return [DefaultInfo(default_output = both)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// Two steps whose function registers the same function as a step again, for the output it was given: they never end.
pub const endless_defs =
    \\def _again(ctx, artifacts, outputs):
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [list(outputs.values())[0].as_output()], f = _again)
    \\def _lib(ctx):
    \\    out = ctx.actions.declare_output("out.txt")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = _again)
    \\    other = ctx.actions.declare_output("other.txt")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [other.as_output()], f = _again)
    \\    return [DefaultInfo(default_outputs = [out, other])]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule whose dynamic step reads its source `src`.
pub const source_step_defs =
    \\def _lib(ctx):
    \\    out = ctx.actions.declare_output("out.txt")
    \\    src = ctx.attrs.src
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), artifacts[src].read_string())
    \\    ctx.actions.dynamic_output(dynamic = [src], outputs = [out.as_output()], f = f)
    \\    return [DefaultInfo(default_output = out)]
    \\lib = rule(impl = _lib, attrs = {"src": attrs.source()})
    \\
;

/// A rule whose second dynamic step reads the output the first binds.
pub const step_reads_step_defs =
    \\def _lib(ctx):
    \\    a = ctx.actions.declare_output("a.txt")
    \\    b = ctx.actions.declare_output("b.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[a].as_output(), "a")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [a.as_output()], f = f)
    \\    def g(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[b].as_output(), artifacts[a].read_string() + "b")
    \\    ctx.actions.dynamic_output(dynamic = [a], outputs = [b.as_output()], f = g)
    \\    return [DefaultInfo(default_output = b)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule whose action `z` reads the output its dynamic step binds, and whose step's action reads what `z` writes: the two read from
/// each other.
pub const cycle_step_defs =
    \\def _lib(ctx):
    \\    x = ctx.actions.declare_output("x.txt")
    \\    z = ctx.actions.declare_output("z.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.run(cmd_args("cp", z, outputs[x].as_output()), category = "back")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [x.as_output()], f = f)
    \\    ctx.actions.run(cmd_args("cp", x, z.as_output()), category = "z")
    \\    return [DefaultInfo(default_output = z)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// `//p:a` of `source_step_defs`, and the source it reads.
pub const source_step_files: []const [2][]const u8 = &.{
    .{ "p/defs.bzl", source_step_defs },
    .{ "p/RULES", "load(\"//p:defs.bzl\", \"lib\")\nlib(name = \"a\", src = \"in.txt\")\n" },
    .{ "p/in.txt", "from the tree" },
};

/// `maker` binds its output to a dynamic step and gives it in `DynOut`; `user` copies the output its dependency gives.
pub const maker_defs =
    \\DynOut = provider(fields = ["out"])
    \\def _maker(ctx):
    \\    out = ctx.actions.declare_output("made.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), "made by a step")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    \\    return [DefaultInfo(default_output = out), DynOut(out = out)]
    \\maker = rule(impl = _maker, attrs = {})
    \\def _user(ctx):
    \\    out = ctx.actions.copy_file("used.txt", ctx.attrs.dep[DynOut].out)
    \\    return [DefaultInfo(default_output = out)]
    \\user = rule(impl = _user, attrs = {"dep": attrs.dep()})
    \\
;

pub const maker_build =
    \\load("//p:defs.bzl", "maker", "user")
    \\maker(name = "m")
    \\user(name = "u", dep = ":m")
    \\
;

/// A rule whose dynamic step fails.
pub const failing_step_defs =
    \\def _lib(ctx):
    \\    out = ctx.actions.declare_output("out.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        fail("no step today")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    \\    return [DefaultInfo(default_output = out)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule whose dynamic step reads the directory an action wrote.
pub const directory_step_defs =
    \\def _lib(ctx):
    \\    d = ctx.actions.declare_output("d", dir = True)
    \\    ctx.actions.run(cmd_args("mk", d.as_output()), category = "mk")
    \\    out = ctx.actions.declare_output("out.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), "x")
    \\    ctx.actions.dynamic_output(dynamic = [d], outputs = [out.as_output()], f = f)
    \\    return [DefaultInfo(default_output = out)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule whose one action writes a directory.
const directory_defs =
    \\def _lib(ctx):
    \\    out = ctx.actions.declare_output("d", dir = True)
    \\    ctx.actions.run(cmd_args("mk", out.as_output()), category = "mk")
    \\    return [DefaultInfo(default_output = out)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// The package `p` of the rules above: one target, `a`, no attributes.
pub const bare_build =
    \\load("//p:defs.bzl", "lib")
    \\lib(name = "a")
    \\
;

/// `//p:a` reads a source that is a link (`linkSource` adds it).
pub const link_build =
    \\load("//p:defs.bzl", "lib")
    \\lib(name = "a", src = "link.c")
    \\
;

/// `//p:a` is compatible with a platform that has the constraint of the execution platform only.
const incompatible_build =
    \\load("//p:defs.bzl", "lib")
    \\lib(name = "a", src = "a.c", target_compatible_with = ["//cfg:exec_os"])
    \\
;

/// The files of `rk.files` but `skip`, and `extra` in place of the files of the same paths.
pub fn filesWith(a: Allocator, skip: []const []const u8, extra: []const [2][]const u8) ![]const [2][]const u8 {
    var all: std.ArrayList([2][]const u8) = .empty;
    outer: for (rk.files) |f| {
        for (skip) |s| if (std.mem.eql(u8, s, f[0])) continue :outer;
        for (extra) |x| if (std.mem.eql(u8, x[0], f[0])) continue :outer;
        try all.append(a, f);
    }
    try all.appendSlice(a, extra);
    return all.items;
}

/// A repository whose package `p` has the rule `defs` and the targets `build`.
fn initPackage(r: *rk.Repo, a: Allocator, defs: []const u8, build: []const u8) !void {
    try r.init(a, try filesWith(a, &.{}, &.{ .{ "p/defs.bzl", defs }, .{ "p/RULES", build } }));
}

/// What a job gave, and the step it failed in.
const Attempt = struct { outcome: target_job.Outcome, failure: target_job.Failure };

fn attemptIn(a: Allocator, in: target_job.Inputs) !Attempt {
    var failure: target_job.Failure = .{};
    const o = try target_job.run(a, in, &failure);
    return .{ .outcome = o, .failure = failure };
}

/// The job of `target` for a trusted principal, given a key no target has: it refuses, or misses and builds.
fn attempt(a: Allocator, r: *rk.Repo, target: []const u8) !Attempt {
    return attemptIn(a, r.inputs(target, rk.trusted, kit.sha("a key no target has")));
}

/// The message of `o`, which must be a refusal of `kind`.
fn expectRefused(o: target_job.Outcome, kind: target_job.Refusal) ![]const u8 {
    if (o != .refused) {
        std.debug.print("outcome is {s}, not a refusal\n", .{@tagName(o)});
        return error.TestUnexpectedResult;
    }
    if (o.refused.kind != kind) std.debug.print("refused as {s}: {s}\n", .{ @tagName(o.refused.kind), o.refused.message });
    try t.expectEqual(kind, o.refused.kind);
    return o.refused.message;
}

fn expectStartsWith(hay: []const u8, prefix: []const u8) !void {
    if (!std.mem.startsWith(u8, hay, prefix)) {
        std.debug.print("`{s}` does not start with `{s}`\n", .{ hay, prefix });
        return error.TestExpectedEqual;
    }
}

fn expectEndsWith(hay: []const u8, suffix: []const u8) !void {
    if (!std.mem.endsWith(u8, hay, suffix)) {
        std.debug.print("`{s}` does not end with `{s}`\n", .{ hay, suffix });
        return error.TestExpectedEqual;
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Stores and sandboxes that misbehave.

/// A store over `m` that answers a blob (`cas/l/`) as missing to `get`, to `get_range`, or to both, though `m` holds it.
pub const Lossy = struct {
    m: *kit.MemStore,
    hide_get: bool = false,
    hide_range: bool = false,

    pub fn store(x: *Lossy) graph.ObjectStore {
        return .{ .ctx = x, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *Lossy {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, k: []const u8) anyerror![]u8 {
        const x = of(ctx);
        if (x.hide_get and std.mem.startsWith(u8, k, ac.blob_prefix)) return error.NotFound;
        return x.m.store().get(gpa, k);
    }

    fn getRange(ctx: *anyopaque, k: []const u8, offset: u64, buf: []u8) anyerror!void {
        const x = of(ctx);
        if (x.hide_range and std.mem.startsWith(u8, k, ac.blob_prefix)) return error.NotFound;
        return x.m.store().get_range(k, offset, buf);
    }

    fn put(ctx: *anyopaque, k: []const u8, bytes: []const u8) anyerror!void {
        return of(ctx).m.store().put_create_only(k, bytes);
    }

    fn putReplace(ctx: *anyopaque, k: []const u8, bytes: []const u8, tag: graph.object_store.Tag) anyerror!void {
        return of(ctx).m.store().put_replace(k, bytes, tag);
    }
};

/// A command that exits 0 and writes nothing.
fn writesNothing(_: *kit.Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    const outs = try a.alloc(executor.Produced, req.outputs.len);
    @memset(outs, .missing);
    return .{ .status = .{ .exited = 0 }, .outputs = outs };
}

/// A command that exits 0 and answers for no output.
fn answersNone(_: *kit.Fake, _: Allocator, _: executor.Request) anyerror!executor.Finished {
    return .{ .status = .{ .exited = 0 }, .outputs = &.{} };
}

/// A command whose directory output has an entry named `..`.
fn writesBadEntry(_: *kit.Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    const outs = try a.alloc(executor.Produced, req.outputs.len);
    for (outs) |*o| o.* = .{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{
        .{ .name = "..", .node = .{ .file = .{ .mode = 0o644, .bytes = "x" } } },
    }) } };
    return .{ .status = .{ .exited = 0 }, .outputs = outs };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Refusals before the actions.

test "target job failures: a RULES.toml that is missing, cannot be parsed or has no root cell refuses as rules (defect: a repository without its configuration built as an empty one)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();

    var missing: rk.Repo = undefined;
    try missing.init(a, try filesWith(a, &.{"RULES.toml"}, &.{}));
    const x = try attempt(a, &missing, "//p:a");
    try t.expectEqualStrings("RULES.toml: `RULES.toml` does not exist in the tree", try expectRefused(x.outcome, .rules));
    try t.expectEqualStrings("load", x.failure.step);
    try t.expectEqual(@as(usize, 0), missing.count("ns/"));

    var broken: rk.Repo = undefined;
    try broken.init(a, try filesWith(a, &.{}, &.{.{ "RULES.toml", "execution_platforms = [" }}));
    const y = try attempt(a, &broken, "//p:a");
    try expectStartsWith(try expectRefused(y.outcome, .rules), "RULES.toml:1: ");
    try t.expectEqualStrings("load", y.failure.step);

    var rootless: rk.Repo = undefined;
    try rootless.init(a, try filesWith(a, &.{}, &.{.{ "RULES.toml", "[cells]\nother = \"sub\"\n" }}));
    const z = try attempt(a, &rootless, "//p:a");
    try t.expectEqualStrings("RULES.toml: No cell name for the root path, add an entry for `.`", try expectRefused(z.outcome, .rules));
    try t.expectEqualStrings("load", z.failure.step);
}

test "target job failures: a target label and a platform label that are not labels refuse as label, naming the text (defect: a bad label looked up as a target)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);

    const x = try attempt(a, &r, "//p:");
    try expectStartsWith(try expectRefused(x.outcome, .label), "`//p:`: ");
    try t.expectEqualStrings("load", x.failure.step);

    var in = r.inputs("//p:a", rk.trusted, kit.sha("a key no target has"));
    in.platform = "//cfg:";
    const y = try attemptIn(a, in);
    try expectStartsWith(try expectRefused(y.outcome, .label), "`//cfg:`: ");
    try t.expectEqualStrings("load", y.failure.step);
}

test "target job failures: a target the package lacks, a platform the package lacks and a target the platform excludes refuse as graph (defect: a missing target configured as another)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);

    const x = try attempt(a, &r, "//p:nope");
    try t.expectEqualStrings("//p:nope: Unknown target `nope` from package `root//p`.", try expectRefused(x.outcome, .graph));
    try t.expectEqualStrings("load", x.failure.step);

    var in = r.inputs("//p:a", rk.trusted, kit.sha("a key no target has"));
    in.platform = "//cfg:nope";
    const y = try attemptIn(a, in);
    try rk.expectContains(try expectRefused(y.outcome, .graph), "`nope`");
    try t.expectEqualStrings("load", y.failure.step);

    var other: rk.Repo = undefined;
    try other.init(a, try filesWith(a, &.{}, &.{.{ "p/RULES", incompatible_build }}));
    const z = try attempt(a, &other, "//p:a");
    const message = try expectRefused(z.outcome, .graph);
    try expectStartsWith(message, "//p:a: ");
    try rk.expectContains(message, "is incompatible with");
    try t.expectEqual(@as(usize, 0), other.count("ns/"));
}

/// RULES.toml with the cell `aux` declared ahead of `root`.
pub const two_cells_rules =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\aux = "aux"
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

test "target job failures: a source of the root cell is read at its path when RULES.toml declares another cell first (defect: the first cell's directory taken for every cell's)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, try filesWith(a, &.{}, &.{.{ "RULES.toml", two_cells_rules }}));
    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .built);
    try t.expectEqual(@as(usize, 1), r.fake.runs);
    try t.expectEqual(@as(usize, 1), r.count("/tr/"));
}

test "target job failures: a finalKey that is refused names the refusal and the step, and writes nothing (defect: a refusal answered as a key)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    var failure: target_job.Failure = .{};
    const k = try target_job.finalKey(a, r.inputs("//p:nope", rk.trusted, undefined), &failure);
    try t.expect(k == .refused);
    try t.expectEqual(target_job.Refusal.graph, k.refused.kind);
    try t.expectEqualStrings("//p:nope: Unknown target `nope` from package `root//p`.", k.refused.message);
    try t.expectEqualStrings("load", failure.step);
    try t.expectEqual(@as(usize, 0), r.m.objects.count());
}

test "target job failures: providers the reader cannot read back refuse as dep_providers, naming the dependency (defect: a dependency analysed without its providers)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    _ = try r.build("//p:a", rk.trusted);
    _ = try r.build("//p:b", rk.trusted);
    const app = try r.keyed("//p:app", rk.trusted);
    // The table of the reader holds no providers: it cannot read any blob back.
    r.table.entries.clearRetainingCapacity();
    const x = try attempt(a, &r, "//p:app");
    try t.expectEqualStrings(
        try std.fmt.allocPrint(a, "{s}: the stored providers of its dependency `{s}` cannot be read back", .{ app.label, r.keys.items[0].label }),
        try expectRefused(x.outcome, .dep_providers),
    );
    try t.expectEqualStrings("dependencies", x.failure.step);
    try t.expectEqual(@as(usize, 2), r.count("ns/shared/tr/"));
}

test "target job failures: a dependency whose providers blob the store lost refuses as dep_record, naming it (defect: a lost blob read as empty providers)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    _ = try r.build("//p:a", rk.trusted);
    _ = try r.build("//p:b", rk.trusted);
    const app = try r.keyed("//p:app", rk.trusted);
    // The lookup of the record finds its blob held (a range read), the read of the blob finds nothing.
    var lossy: Lossy = .{ .m = r.m, .hide_get = true };
    var in = r.inputs("//p:app", rk.trusted, kit.sha("a key no target has"));
    in.store = lossy.store();
    const x = try attemptIn(a, in);
    try t.expectEqualStrings(
        try std.fmt.allocPrint(a, "{s}: the store lost the providers of its dependency `{s}`", .{ app.label, r.keys.items[0].label }),
        try expectRefused(x.outcome, .dep_record),
    );
    try t.expectEqualStrings("dependencies", x.failure.step);
}

test "target job failures: a rule whose implementation fails refuses as analysis, with its message (defect: a failed analysis built as no actions)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, failing_defs, bare_build);
    const x = try attempt(a, &r, "//p:a");
    const message = try expectRefused(x.outcome, .analysis);
    try expectStartsWith(message, "root//p:a (");
    try rk.expectContains(message, ": rule `lib`, implementation `_lib` at ");
    try rk.expectContains(message, "boom");
    // The diagnostic as Buck2 prints it comes with the refusal.
    try expectStartsWith(x.outcome.refused.rendered, "error: fail: boom");
    try t.expectEqualStrings("analysis", x.failure.step);
    try t.expectEqual(@as(usize, 0), r.count("ns/"));
}

test "target job failures: providers that hold a lambda refuse as unstorable, naming where, and write nothing (defect: a provider a store cannot keep stored)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, lambda_defs, bare_build);
    const o = try r.run("//p:a", rk.trusted);
    const message = try expectRefused(o, .unstorable);
    try expectStartsWith(message, "root//p:a (");
    try rk.expectContains(message, "returned providers a store cannot keep: `providers[Info].f` holds a lambda of ");
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Refusals and errors of the actions.

/// Adds the link `p/link.c` to the tree.
pub fn linkSource(r: *rk.Repo) anyerror!void {
    try r.mem.addSymlink("p/link.c", "a.c");
}

test "target job failures: a source that is a link refuses as input, naming the action and the path (defect: a link read as the file it points to)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, try filesWith(a, &.{}, &.{.{ "p/RULES", link_build }}));
    try linkSource(&r);
    const kd = try r.keyed("//p:a", rk.trusted);
    const o = try r.run("//p:a", rk.trusted);
    try t.expectEqualStrings(
        try std.fmt.allocPrint(a, "{s}: action `cc a`: `p/link.c` is a symlink, which the job does not read through its tree", .{kd.label}),
        try expectRefused(o, .input),
    );
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

test "target job failures: a download refuses as action, naming the action, before anything is written (defect: a download run as a command)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, download_defs, bare_build);
    const kd = try r.keyed("//p:a", rk.trusted);
    var failure: target_job.Failure = .{};
    const o = try target_job.run(a, r.inputs("//p:a", rk.trusted, kd.digest), &failure);
    const message = try expectRefused(o, .action);
    try expectStartsWith(message, try std.fmt.allocPrint(a, "{s}: action `download_file", .{kd.label}));
    try expectEndsWith(message, ": FetchAction ``");
    try t.expectEqualStrings("actions", failure.step);
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

/// One way a command, the store or the job's inputs can make the executor refuse the action `cc a` of `//p:a`.
const Spec = struct {
    /// The error's name, which the message gives.
    error_name: []const u8,
    behave: kit.Fake.Behave = kit.echo,
    verify_repeat: bool = false,
    hide_ranges: bool = false,
    duplicate_platform: bool = false,
    /// What the path the message names ends with.
    ends_with: []const u8 = "`",
};

fn expectActionRefused(a: Allocator, s: Spec) !void {
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    r.fake.behave = s.behave;
    const kd = try r.keyed("//p:a", rk.trusted);
    var lossy: Lossy = .{ .m = r.m, .hide_range = s.hide_ranges };
    var in = r.inputs("//p:a", rk.trusted, kd.digest);
    in.store = lossy.store();
    in.executor = .{ .verify_repeat = s.verify_repeat };
    if (s.duplicate_platform) in.platform_properties = &.{ .{ .key = "os", .value = "linux" }, .{ .key = "os", .value = "macos" } };
    const x = try attemptIn(a, in);
    const message = try expectRefused(x.outcome, .action);
    try expectStartsWith(message, try std.fmt.allocPrint(a, "{s}: action `cc a`: {s} `", .{ kd.label, s.error_name }));
    try expectEndsWith(message, s.ends_with);
    try t.expectEqualStrings("actions", x.failure.step);
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

test "target job failures: each way the executor refuses an action refuses the job as action, with the error and the path (defect: an executor refusal returned as an error of the store)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectActionRefused(a, .{ .error_name = "OutputMissing", .behave = writesNothing, .ends_with = "a.o`" });
    try expectActionRefused(a, .{ .error_name = "OutputsMismatch", .behave = answersNone });
    try expectActionRefused(a, .{ .error_name = "NotRepeatable", .behave = kit.stamp, .verify_repeat = true, .ends_with = "a.o`" });
    try expectActionRefused(a, .{ .error_name = "InputMissing", .hide_ranges = true, .ends_with = "p/a.c`" });
    try expectActionRefused(a, .{ .error_name = "PlatformNameTwice", .duplicate_platform = true });
}

test "target job failures: a file where a directory output was declared refuses as action OutputWrongKind (defect: a file stored as the directory)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, directory_defs, bare_build);
    r.fake.behave = kit.gives;
    r.fake.text = "a file";
    const kd = try r.keyed("//p:a", rk.trusted);
    const o = try r.run("//p:a", rk.trusted);
    const message = try expectRefused(o, .action);
    try expectStartsWith(message, try std.fmt.allocPrint(a, "{s}: action `mk`: OutputWrongKind `", .{kd.label}));
    try expectEndsWith(message, "/d`");
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

test "target job failures: a failed action with no identifier is named by its category alone, with its status and the digests of its log, which the store holds (defect: an empty identifier printed after the category, or the log of a failure not kept)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, directory_defs, bare_build);
    r.fake.behave = kit.fails;
    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .failed);
    try t.expectEqualStrings("mk", o.failed.action);
    try t.expectEqual(executor.Status{ .exited = 3 }, o.failed.status);
    try t.expectEqual(kit.blobOf("partial\n"), o.failed.stdout);
    try t.expectEqual(kit.blobOf("boom\n"), o.failed.stderr);
    try t.expectEqualStrings("partial\n", (try records.get_blob(a, r.m.store(), o.failed.stdout)).?);
    try t.expectEqualStrings("boom\n", (try records.get_blob(a, r.m.store(), o.failed.stderr)).?);
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

test "target job failures: a directory output with an entry that is no name refuses as action BadOutputEntry (defect: an entry named .. stored)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, directory_defs, bare_build);
    r.fake.behave = writesBadEntry;
    const kd = try r.keyed("//p:a", rk.trusted);
    const o = try r.run("//p:a", rk.trusted);
    const message = try expectRefused(o, .action);
    try expectStartsWith(message, try std.fmt.allocPrint(a, "{s}: action `mk`: BadOutputEntry `", .{kd.label}));
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

test "target job failures: an error of the sandbox is error.SandboxFailed with the action and the sandbox's own error named, and nothing is written (defect: a broken sandbox read as a failed command, or its cause lost)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    r.fake.fail_run = 0;
    var failure: target_job.Failure = .{};
    try t.expectError(error.SandboxFailed, target_job.run(a, r.inputs("//p:a", rk.trusted, try r.keyOf("//p:a", rk.trusted)), &failure));
    try t.expectEqualStrings("cc a", failure.action);
    try t.expectEqualStrings("actions", failure.step);
    try t.expectEqual(@as(?anyerror, error.SandboxBroke), failure.sandbox);
    try t.expectEqual(@as(usize, 1), r.fake.runs);
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
    try t.expectEqual(@as(usize, 0), r.count("/ac/"));
}

test "target job failures: a dynamic step whose file has no bytes in the store ends the job with each step not run, what it waits for, and each action not run, and writes no result (defect: a job that waits for ever, or stores a result for a build that is not done)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, dynamic_defs, bare_build);
    var in = r.inputs("//p:a", rk.trusted, try r.keyOf("//p:a", rk.trusted));
    // The write of mid.txt stores its bytes, which the store then answers as missing.
    var lossy: Lossy = .{ .m = r.m, .hide_get = true };
    in.store = lossy.store();
    const o = (try attemptIn(a, in)).outcome;
    try t.expect(o == .pending);
    const p = o.pending;
    try t.expectEqual(@as(usize, 1), p.steps.len);
    try t.expectEqual(@as(u32, 0), p.steps[0].index);
    try t.expectEqualStrings("f", p.steps[0].function);
    try t.expectEqualStrings("root//p/defs.bzl", p.steps[0].module);
    try expectEndsWith(p.steps[0].waits, "/mid.txt");
    try t.expectEqual(@as(usize, 1), p.deferred.len);
    try expectStartsWith(p.deferred[0], "copy ");
    // The write of `mid.txt` ran; the copy that waits for the step did not.
    try t.expectEqual(@as(usize, 1), p.ran);
    try t.expectEqual(@as(usize, 1), r.count("/ac/"));
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

test "target job failures: a step whose source file the store lost waits for it by its cell and path (defect: a source named as an output)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, try filesWith(a, &.{}, source_step_files));
    var in = r.inputs("//p:a", rk.trusted, try r.keyOf("//p:a", rk.trusted));
    var lossy: Lossy = .{ .m = r.m, .hide_get = true };
    in.store = lossy.store();
    const o = (try attemptIn(a, in)).outcome;
    try t.expect(o == .pending);
    try t.expectEqual(@as(usize, 1), o.pending.steps.len);
    try t.expectEqualStrings("root//p/in.txt", o.pending.steps[0].waits);
    try t.expectEqual(@as(usize, 0), o.pending.deferred.len);
    try t.expectEqual(@as(usize, 0), o.pending.ran);
}

test "target job failures: an action reading an output of its dependency's step that the dependency's result lacks ends the job with that action not run and no step (defect: the job waits for a step of its own that does not exist)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, maker_defs, maker_build);
    _ = try r.build("//p:m", rk.trusted);
    // The record of //p:m without its outputs.
    for (r.m.objects.keys(), r.m.objects.values()) |k, *v| {
        if (std.mem.indexOf(u8, k, "/tr/") == null) continue;
        var rec = try tr.decode(a, v.*);
        rec.outputs = &.{};
        v.* = try tr.encode(a, rec);
    }
    const o = try r.run("//p:u", rk.trusted);
    try t.expect(o == .pending);
    try t.expectEqual(@as(usize, 0), o.pending.steps.len);
    try t.expectEqual(@as(usize, 1), o.pending.deferred.len);
    try expectStartsWith(o.pending.deferred[0], "copy ");
    // The record of //p:m alone: none of //p:u.
    try t.expectEqual(@as(usize, 1), r.count("/tr/"));
}

test "target job failures: an action a step registers that reads an action reading the step's output is refused as a cycle, naming the output (defect: a job that plans the two actions round after round)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, cycle_step_defs, bare_build);
    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .refused);
    try t.expectEqual(target_job.Refusal.input, o.refused.kind);
    try expectEndsWith(o.refused.message, "/z.txt` and what it reads read from each other");
    try t.expectEqual(@as(usize, 0), r.fake.runs);
}

test "target job failures: a step that waits for the providers of a step that cannot run is reported as waiting for that step (defect: the wait named as a file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, chained_defs, bare_build);
    var in = r.inputs("//p:a", rk.trusted, try r.keyOf("//p:a", rk.trusted));
    var lossy: Lossy = .{ .m = r.m, .hide_get = true };
    in.store = lossy.store();
    const o = (try attemptIn(a, in)).outcome;
    try t.expect(o == .pending);
    const p = o.pending;
    try t.expectEqual(@as(usize, 2), p.steps.len);
    try expectEndsWith(p.steps[0].waits, "/mid.txt");
    try t.expectEqual(@as(u32, 1), p.steps[1].index);
    try t.expectEqualStrings("_b", p.steps[1].function);
    try t.expectEqualStrings("dynamic step 0", p.steps[1].waits);
    try t.expectEqual(@as(usize, 0), p.deferred.len);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Cutoff, namespaces and records the store lost.

/// A trusted build of `//p:a` in a fresh repository, with the trunk digest `trunk`.
fn buildWithTrunk(a: Allocator, trunk: ?rk.Digest) !target_job.Built {
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    var in = r.inputs("//p:a", rk.trusted, try r.keyOf("//p:a", rk.trusted));
    in.trunk = trunk;
    var failure: target_job.Failure = .{};
    const o = try target_job.run(a, in, &failure);
    try t.expect(o == .built);
    return o.built;
}

test "target job failures: a result is the trunk's when the digests are the same bytes, on a hit and on a build (defect: cutoff true for a changed result)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const first = try buildWithTrunk(a, null);
    try t.expectEqual(@as(?bool, null), first.cutoff);
    var other = first.digest;
    other[0] ^= 1;

    try t.expectEqual(@as(?bool, true), (try buildWithTrunk(a, first.digest)).cutoff);
    try t.expectEqual(@as(?bool, false), (try buildWithTrunk(a, other)).cutoff);

    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    _ = try r.build("//p:a", rk.trusted);
    const k = try r.keyOf("//p:a", rk.trusted);
    var in = r.inputs("//p:a", rk.trusted, k);
    var failure: target_job.Failure = .{};
    in.trunk = first.digest;
    const same = try target_job.run(a, in, &failure);
    try t.expect(same == .hit);
    try t.expectEqual(@as(?bool, true), same.hit.cutoff);
    in.trunk = other;
    const changed = try target_job.run(a, in, &failure);
    try t.expect(changed == .hit);
    try t.expectEqual(@as(?bool, false), changed.hit.cutoff);
}

test "target job failures: an untrusted job finds the shared result when its own namespace has none, and its own first when it has one (defect: a private lookup that skipped the shared namespace)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    const shared = try r.build("//p:a", rk.trusted);
    const k = try r.keyOf("//p:a", rk.alice);
    r.fake.runs = 0;
    var failure: target_job.Failure = .{};
    const o = try target_job.run(a, r.inputs("//p:a", rk.alice, k), &failure);
    try t.expect(o == .hit);
    try t.expect(o.hit.namespace == .shared);
    try t.expectEqualSlices(u8, &shared.digest, &o.hit.digest);
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try t.expectEqual(@as(usize, 0), r.count("ns/private/"));

    // Once alice has built it in her namespace, her lookup ends there.
    var mine: rk.Repo = undefined;
    try mine.init(a, &rk.files);
    _ = try mine.build("//p:a", rk.alice);
    const again = try mine.run("//p:a", rk.alice);
    try t.expect(again == .hit);
    try t.expect(again.hit.namespace == .private);
    try t.expectEqualStrings("alice", again.hit.namespace.private.name);
}

/// Builds `//p:a` with the command that writes the clock, then loses the blob of its output, which its result record and its action's
/// record name.
pub fn loseOutput(r: *rk.Repo) anyerror!void {
    r.fake.behave = kit.stamp;
    const b = try r.build("//p:a", rk.trusted);
    const lost = ac.blobKey(b.record.outputs[0].what.file.blob.sha256);
    r.m.remove(&lost);
}

test "target job failures: a result record whose output blob was lost is no hit, and a build under its key is its own answer beside the record that stays (defect: the unreadable record taken for the answer)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    r.fake.behave = kit.stamp;
    const first = try r.build("//p:a", rk.trusted);
    try t.expectEqual(@as(usize, 1), r.count("ns/shared/tr/"));
    const lost = ac.blobKey(first.record.outputs[0].what.file.blob.sha256);
    r.m.remove(&lost);
    r.fake.runs = 0;

    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .built);
    const second = o.built;
    // The action's record named the lost blob too: the command ran again, at the next tick of the clock.
    try t.expectEqual(@as(usize, 1), second.ran);
    try t.expectEqual(@as(usize, 1), r.fake.runs);
    try t.expectEqual(records.Put.existed, second.put);
    try t.expectEqualSlices(u8, &first.record.key, &second.record.key);
    try t.expectEqualSlices(u8, &kit.sha("time 1"), &second.record.outputs[0].what.file.blob.sha256);
    // Its own bytes are not the stored record's, which still names the lost blob and answers no lookup.
    try t.expect(!std.mem.eql(u8, &first.digest, &second.digest));
    try t.expectEqual(@as(usize, 1), r.count("ns/shared/tr/"));
    try t.expect(try records.get_target_result(a, r.m.store(), .shared, .{ .digest = first.record.key, .final = true }) == null);
}

/// Loses the result record in the store, which holds one.
pub fn removeRecord(r: *rk.Repo) void {
    var found: ?[]const u8 = null;
    for (r.m.objects.keys()) |k| {
        if (std.mem.indexOf(u8, k, "/tr/") != null) found = k;
    }
    r.m.remove(found.?);
}

/// Builds `//p:a`, then loses its result record alone: its action's record stays.
pub fn loseRecord(r: *rk.Repo) anyerror!void {
    _ = try r.build("//p:a", rk.trusted);
    removeRecord(r);
}

test "target job failures: a lost result record is written again from the action cache, with no command run (defect: an action run again for a result record that was lost)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    const first = try r.build("//p:a", rk.trusted);
    removeRecord(&r);
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
    r.fake.runs = 0;

    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .built);
    try t.expectEqual(@as(usize, 0), o.built.ran);
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try t.expectEqual(records.Put.written, o.built.put);
    try t.expectEqualSlices(u8, &first.digest, &o.built.digest);
    try t.expectEqual(@as(usize, 1), r.count("ns/shared/tr/"));
}
