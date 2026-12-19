//! The target job's (target_job.zig) refusals, errors and rarer outcomes, over a repository in memory: each kind of refusal with its message
//! and the step it came in, an error of the sandbox, a target with dynamic steps, early cutoff on a hit and on a build, a result found in
//! the shared namespace by an untrusted job, a result record that exists whose objects were lost, and the actions found in the cache; and
//! two sweeps over a set of scenarios, every allocation of the job refused in turn and every call of the store failing in turn.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const store = @import("store");
const records = store.records;
const ac = store.ac_record;
const executor = @import("executor.zig");
const target_job = @import("target_job.zig");
const kit = @import("kit_test.zig");
const rk = @import("repo_kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The repositories: `rk.files` with some paths left out and some replaced.

/// A rule whose implementation fails.
const failing_defs =
    \\def _lib(ctx):
    \\    fail("boom")
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule whose providers hold a lambda, which a store cannot keep.
const lambda_defs =
    \\Info = provider(fields = ["f"])
    \\def _lib(ctx):
    \\    return [DefaultInfo(), Info(f = lambda x: x)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule whose one action downloads a file, which the job does not run.
const download_defs =
    \\def _lib(ctx):
    \\    out = ctx.actions.download_file("a.bin", "https://example.invalid/a.bin", sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    \\    return [DefaultInfo(default_output = out)]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A rule with a dynamic step that reads the file an action wrote, and a copy of what the step writes.
const dynamic_defs =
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
const bare_build =
    \\load("//p:defs.bzl", "lib")
    \\lib(name = "a")
    \\
;

/// `//p:a` reads a source that is a link (`linkSource` adds it).
const link_build =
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
fn filesWith(a: Allocator, skip: []const []const u8, extra: []const [2][]const u8) ![]const [2][]const u8 {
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
const Lossy = struct {
    m: *kit.MemStore,
    hide_get: bool = false,
    hide_range: bool = false,

    fn store(x: *Lossy) graph.ObjectStore {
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
const two_cells_rules =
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
fn linkSource(r: *rk.Repo) anyerror!void {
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

test "target job failures: a failed action with no identifier is named by its category alone (defect: an empty identifier printed after the category)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, directory_defs, bare_build);
    r.fake.behave = kit.fails;
    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .failed);
    try t.expectEqualStrings("mk", o.failed.action);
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

test "target job failures: an error of the sandbox is error.SandboxFailed with the action named, and nothing is written (defect: a broken sandbox read as a failed command)" {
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
    try t.expectEqual(@as(usize, 1), r.fake.runs);
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
    try t.expectEqual(@as(usize, 0), r.count("/ac/"));
}

test "target job failures: a target with a dynamic step runs what it can, names the step and the deferred action, and writes no result (defect: a result stored for a build that is not done)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, dynamic_defs, bare_build);
    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .pending);
    const p = o.pending;
    try t.expectEqual(@as(usize, 1), p.steps.len);
    try t.expectEqual(@as(u32, 0), p.steps[0].index);
    try t.expectEqualStrings("f", p.steps[0].function);
    try rk.expectContains(p.steps[0].module, "defs.bzl");
    try t.expectEqual(@as(usize, 1), p.deferred.len);
    try rk.expectContains(p.deferred[0], "copy");
    // The write of `mid.txt` ran; the copy that waits for the step did not.
    try t.expectEqual(@as(usize, 1), p.ran);
    try t.expectEqual(@as(usize, 1), r.count("/ac/"));
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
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
fn loseOutput(r: *rk.Repo) anyerror!void {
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
fn removeRecord(r: *rk.Repo) void {
    var found: ?[]const u8 = null;
    for (r.m.objects.keys()) |k| {
        if (std.mem.indexOf(u8, k, "/tr/") != null) found = k;
    }
    r.m.remove(found.?);
}

/// Builds `//p:a` and `//p:b`, then loses both their result records: the keys a caller gives for them name no record.
fn loseDepRecords(r: *rk.Repo) anyerror!void {
    try buildDeps(r);
    while (r.count("/tr/") != 0) removeRecord(r);
}

/// Builds `//p:a`, then loses its result record alone: its action's record stays.
fn loseRecord(r: *rk.Repo) anyerror!void {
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

// ---------------------------------------------------------------------------------------------------------------------------------
// The sweeps: scenarios, each run with every allocation refused in turn, and with every call of the store failing in turn.

fn buildSelf(r: *rk.Repo) anyerror!void {
    _ = try r.build("//p:a", rk.trusted);
}

fn buildDeps(r: *rk.Repo) anyerror!void {
    _ = try r.build("//p:a", rk.trusted);
    _ = try r.build("//p:b", rk.trusted);
}

fn forgetProviders(r: *rk.Repo) anyerror!void {
    try buildDeps(r);
    r.table.entries.clearRetainingCapacity();
}

fn commandsFail(r: *rk.Repo, _: *target_job.Inputs) void {
    r.fake.behave = kit.fails;
}

fn sandboxBreaks(r: *rk.Repo, _: *target_job.Inputs) void {
    r.fake.fail_run = 0;
}

fn repeatRuns(r: *rk.Repo, in: *target_job.Inputs) void {
    r.fake.behave = kit.stamp;
    in.executor = .{ .verify_repeat = true };
}

const Mode = enum { job, final_key };

/// What a scenario's run must give.
const Want = union(enum) {
    hit,
    built,
    pending,
    failed,
    refused: target_job.Refusal,
    err: anyerror,
    key,
    key_refused: target_job.Refusal,
};

/// A scenario: the repository, what is done to it and to the job's inputs, and what the job gives.
const Case = struct {
    name: []const u8,
    /// Files of `rk.files` left out, and files that replace or join them.
    skip: []const []const u8 = &.{},
    extra: []const [2][]const u8 = &.{},
    prep: ?*const fn (r: *rk.Repo) anyerror!void = null,
    tweak: ?*const fn (r: *rk.Repo, in: *target_job.Inputs) void = null,
    /// Whether the job reads the store through `Lossy`, which answers a blob as lost while its record still names it.
    hide_blobs: bool = false,
    target: []const u8 = "//p:a",
    who: target_job.Who = rk.trusted,
    /// Whether the job is given the key the target has at the tree, as it is once `prep` has run.
    right_key: bool = true,
    mode: Mode = .job,
    want: Want,
};

/// What a run gave.
const Gave = union(enum) {
    outcome: target_job.Outcome,
    keyed: target_job.Keyed,
    err: anyerror,
};

/// The repository of `c` after its `prep`, and the inputs of its job.
fn setup(c: Case, a: Allocator, r: *rk.Repo) !target_job.Inputs {
    try r.init(a, try filesWith(a, c.skip, c.extra));
    if (c.prep) |p| try p(r);
    const expected = if (c.right_key) try r.keyOf(c.target, c.who) else kit.sha("a key no target has");
    var in = r.inputs(c.target, c.who, expected);
    if (c.tweak) |tw| tw(r, &in);
    if (c.hide_blobs) {
        const lossy = try a.create(Lossy);
        lossy.* = .{ .m = r.m, .hide_get = true };
        in.store = lossy.store();
    }
    return in;
}

fn attemptCase(c: Case, a: Allocator, in: target_job.Inputs) Gave {
    var failure: target_job.Failure = .{};
    switch (c.mode) {
        .job => {
            const o = target_job.run(a, in, &failure) catch |e| return .{ .err = e };
            return .{ .outcome = o };
        },
        .final_key => {
            const k = target_job.finalKey(a, in, &failure) catch |e| return .{ .err = e };
            return .{ .keyed = k };
        },
    }
}

fn matches(w: Want, g: Gave) bool {
    return switch (g) {
        .err => |e| std.meta.activeTag(w) == .err and w.err == e,
        .outcome => |o| switch (o) {
            .hit => std.meta.activeTag(w) == .hit,
            .built => std.meta.activeTag(w) == .built,
            .pending => std.meta.activeTag(w) == .pending,
            .failed => std.meta.activeTag(w) == .failed,
            .refused => |x| std.meta.activeTag(w) == .refused and w.refused == x.kind,
        },
        .keyed => |k| switch (k) {
            .key => std.meta.activeTag(w) == .key,
            .refused => |x| std.meta.activeTag(w) == .key_refused and w.key_refused == x.kind,
        },
    };
}

fn describe(g: Gave) []const u8 {
    return switch (g) {
        .err => |e| @errorName(e),
        .outcome => |o| @tagName(o),
        .keyed => |k| @tagName(k),
    };
}

/// What a run that met a refused allocation may give: the error, or a refusal of the graph or of the analysis, which name an allocation
/// the interpreter could not make; or what the scenario gives.
fn acceptable(c: Case, g: Gave) bool {
    if (matches(c.want, g)) return true;
    return switch (g) {
        .err => |e| e == error.OutOfMemory,
        .outcome => |o| o == .refused and (o.refused.kind == .graph or o.refused.kind == .analysis),
        .keyed => |k| k == .refused and (k.refused.kind == .graph or k.refused.kind == .analysis),
    };
}

/// An allocator over `under` that counts its allocations and refuses each from the `refuse_from`th on, and every resize and remap. With
/// `stacks`, it appends there (in `stacks_a`) a hash of the call stack of each allocation it makes.
const Refuser = struct {
    under: Allocator,
    refuse_from: ?usize = null,
    stacks: ?*std.ArrayList(u64) = null,
    stacks_a: Allocator = undefined,
    count: usize = 0,
    refused: bool = false,
    failed: bool = false,

    fn allocator(r: *Refuser) Allocator {
        return .{ .ptr = r, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        if (r.refuse_from) |from| if (r.count >= from) {
            r.refused = true;
            return null;
        };
        if (r.stacks) |s| s.append(r.stacks_a, stackHash()) catch {
            r.failed = true;
        };
        r.count += 1;
        return r.under.rawAlloc(len, alignment, ret);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        r.under.rawFree(memory, alignment, ret);
    }
};

/// A hash of the return addresses of the calls on the stack, by its frame pointers (the tests are built in Debug, which keeps them).
fn stackHash() u64 {
    var h = std.hash.Wyhash.init(0);
    var it = std.debug.StackIterator.init(null, null);
    defer it.deinit();
    while (it.next()) |address| h.update(std.mem.asBytes(&address));
    return h.final();
}

/// Runs `c` once refusing nothing, then once for each allocation of the job made from a call stack no earlier allocation had, refusing that
/// allocation and every one after it: each run that meets a refusal must give what `acceptable` says, and the first must give what `c` says.
fn sweepAllocations(c: Case) !void {
    var plan = arena();
    defer plan.deinit();
    var stacks: std.ArrayList(u64) = .empty;
    {
        kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var r: rk.Repo = undefined;
        const in = try setup(c, ar.allocator(), &r);
        var refuser: Refuser = .{ .under = ar.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
        const g = attemptCase(c, refuser.allocator(), in);
        if (refuser.failed) return error.OutOfMemory;
        if (!matches(c.want, g)) {
            std.debug.print("case `{s}` gave {s}\n", .{ c.name, describe(g) });
            return error.TestUnexpectedResult;
        }
    }
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (stacks.items, 0..) |stack, i| {
        if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
        kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var r: rk.Repo = undefined;
        const in = try setup(c, ar.allocator(), &r);
        var refuser: Refuser = .{ .under = ar.allocator(), .refuse_from = i };
        const g = attemptCase(c, refuser.allocator(), in);
        if (!refuser.refused or !acceptable(c, g)) {
            std.debug.print("case `{s}`, allocation {d} refused: {s}\n", .{ c.name, i, describe(g) });
            return error.TestUnexpectedResult;
        }
    }
}

/// Runs `c` with the store failing from its first call on, then from its second, and so on until a run makes no call that fails: each run
/// that meets one must give the store's error, unchanged, and the last must give what `c` says.
fn sweepStoreCalls(c: Case) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var r: rk.Repo = undefined;
        const in = try setup(c, ar.allocator(), &r);
        r.m.calls = 0;
        r.m.fail_at = n;
        const g = attemptCase(c, ar.allocator(), in);
        switch (g) {
            .err => |e| if (e == error.Transport) {
                if (n > 4000) return error.TestUnexpectedResult;
                continue;
            },
            else => {},
        }
        if (!matches(c.want, g)) {
            std.debug.print("case `{s}`, store failing from call {d}: {s}\n", .{ c.name, n, describe(g) });
            return error.TestUnexpectedResult;
        }
        try t.expect(r.m.calls <= n);
        return;
    }
}

const dynamic_files: []const [2][]const u8 = &.{ .{ "p/defs.bzl", dynamic_defs }, .{ "p/RULES", bare_build } };

/// The scenarios whose every allocation is refused in turn: each outcome of the job, and each refusal that does not need a command.
const allocation_cases = [_]Case{
    .{ .name = "a build with a source", .want = .built },
    .{ .name = "a build with dependencies", .target = "//p:app", .prep = buildDeps, .want = .built },
    .{ .name = "a hit", .prep = buildSelf, .want = .hit },
    .{ .name = "an untrusted hit in the shared namespace", .prep = buildSelf, .who = rk.alice, .want = .hit },
    .{ .name = "a failed command", .tweak = commandsFail, .want = .failed },
    .{ .name = "a broken sandbox", .tweak = sandboxBreaks, .want = .{ .err = error.SandboxFailed } },
    .{ .name = "a dynamic step", .extra = dynamic_files, .want = .pending },
    .{ .name = "a result record whose blob was lost", .prep = loseOutput, .want = .built },
    .{ .name = "a result record that was lost", .prep = loseRecord, .want = .built },
    .{ .name = "a key that is not the target's", .right_key = false, .want = .{ .refused = .key_mismatch } },
    .{ .name = "no RULES.toml", .skip = &.{"RULES.toml"}, .right_key = false, .want = .{ .refused = .rules } },
    .{ .name = "a target label that is not one", .target = "//p:", .right_key = false, .want = .{ .refused = .label } },
    .{ .name = "an unknown target", .target = "//p:nope", .right_key = false, .want = .{ .refused = .graph } },
    .{ .name = "a dependency with no key", .target = "//p:app", .right_key = false, .want = .{ .refused = .dep_key } },
    .{ .name = "a dependency whose record the store lacks", .target = "//p:app", .prep = loseDepRecords, .right_key = false, .want = .{ .refused = .dep_record } },
    .{ .name = "a dependency whose providers the store lost", .target = "//p:app", .prep = buildDeps, .hide_blobs = true, .right_key = false, .want = .{ .refused = .dep_record } },
    .{ .name = "providers that cannot be read back", .target = "//p:app", .prep = forgetProviders, .right_key = false, .want = .{ .refused = .dep_providers } },
    .{ .name = "a source past another cell", .extra = &.{.{ "RULES.toml", two_cells_rules }}, .want = .built },
    .{ .name = "an analysis that fails", .extra = &.{ .{ "p/defs.bzl", failing_defs }, .{ "p/RULES", bare_build } }, .right_key = false, .want = .{ .refused = .analysis } },
    .{ .name = "providers a store cannot keep", .extra = &.{ .{ "p/defs.bzl", lambda_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .unstorable } },
    .{ .name = "a source that is a link", .extra = &.{.{ "p/RULES", link_build }}, .prep = linkSource, .want = .{ .refused = .input } },
    .{ .name = "a download", .extra = &.{ .{ "p/defs.bzl", download_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .action } },
    .{ .name = "a repeated run that differs", .tweak = repeatRuns, .want = .{ .refused = .action } },
    .{ .name = "the key of a target with dependencies", .target = "//p:app", .prep = buildDeps, .mode = .final_key, .want = .key },
    .{ .name = "the key of a target the package lacks", .target = "//p:nope", .right_key = false, .mode = .final_key, .want = .{ .key_refused = .graph } },
};

/// The scenarios whose every call of the store fails in turn: those that reach the store.
const store_cases = [_]Case{
    .{ .name = "a build with a source", .want = .built },
    .{ .name = "a build with dependencies", .target = "//p:app", .prep = buildDeps, .want = .built },
    .{ .name = "a hit", .prep = buildSelf, .want = .hit },
    .{ .name = "an untrusted hit in the shared namespace", .prep = buildSelf, .who = rk.alice, .want = .hit },
    .{ .name = "a failed command", .tweak = commandsFail, .want = .failed },
    .{ .name = "a broken sandbox", .tweak = sandboxBreaks, .want = .{ .err = error.SandboxFailed } },
    .{ .name = "a dynamic step", .extra = dynamic_files, .want = .pending },
    .{ .name = "a result record whose blob was lost", .prep = loseOutput, .want = .built },
    .{ .name = "a result record that was lost", .prep = loseRecord, .want = .built },
    .{ .name = "a key that is not the target's", .prep = buildDeps, .target = "//p:app", .right_key = false, .want = .{ .refused = .key_mismatch } },
    .{ .name = "providers that cannot be read back", .target = "//p:app", .prep = forgetProviders, .right_key = false, .want = .{ .refused = .dep_providers } },
    .{ .name = "providers a store cannot keep", .extra = &.{ .{ "p/defs.bzl", lambda_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .unstorable } },
    .{ .name = "a source that is a link", .extra = &.{.{ "p/RULES", link_build }}, .prep = linkSource, .want = .{ .refused = .input } },
    .{ .name = "a download", .extra = &.{ .{ "p/defs.bzl", download_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .action } },
    .{ .name = "a repeated run that differs", .tweak = repeatRuns, .want = .{ .refused = .action } },
    .{ .name = "the key of a target with dependencies", .target = "//p:app", .prep = buildDeps, .mode = .final_key, .want = .key },
};

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (defect: an allocation failure swallowed or answered as another refusal)" {
    for (allocation_cases) |c| try sweepAllocations(c);
}

test "target job failures: with each call of the store failing in turn, a run gives the store's error unchanged until the first that meets no failure, which gives the scenario's outcome (defect: a store error turned into a miss or a refusal)" {
    for (store_cases) |c| try sweepStoreCalls(c);
}
