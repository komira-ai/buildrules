//! The target job's (target_job.zig) two sweeps over a set of scenarios: every allocation of the job refused in turn, and every call of the
//! store failing in turn. The repositories, stores and preparations they share with the job's refusals are in
//! target_job_failures_test.zig.
const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const target_job = @import("target_job.zig");
const kit = @import("kit_test.zig");
const rk = @import("repo_kit_test.zig");
const reads = @import("target_job_reads_test.zig");
const tf = @import("target_job_failures_test.zig");
const t = std.testing;

const arena = tf.arena;
const filesWith = tf.filesWith;
const failing_defs = tf.failing_defs;
const lambda_defs = tf.lambda_defs;
const download_defs = tf.download_defs;
const dynamic_defs = tf.dynamic_defs;
const nested_defs = tf.nested_defs;
const endless_defs = tf.endless_defs;
const failing_step_defs = tf.failing_step_defs;
const directory_step_defs = tf.directory_step_defs;
const chained_defs = tf.chained_defs;
const cycle_step_defs = tf.cycle_step_defs;
const source_step_files = tf.source_step_files;
const bare_build = tf.bare_build;
const link_build = tf.link_build;
const two_cells_rules = tf.two_cells_rules;
const Lossy = tf.Lossy;
const linkSource = tf.linkSource;
const loseOutput = tf.loseOutput;
const loseRecord = tf.loseRecord;
const removeRecord = tf.removeRecord;

fn buildSelf(r: *rk.Repo) anyerror!void {
    _ = try r.build("//p:a", rk.trusted);
}

fn buildDeps(r: *rk.Repo) anyerror!void {
    _ = try r.build("//p:a", rk.trusted);
    _ = try r.build("//p:b", rk.trusted);
}

/// Builds `//p:a` and `//p:b`, then loses both their result records: the keys a caller gives for them name no record.
fn loseDepRecords(r: *rk.Repo) anyerror!void {
    try buildDeps(r);
    while (r.count("/tr/") != 0) removeRecord(r);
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

/// The job's tree lacks the source of `//p:a`.
fn dropSource(r: *rk.Repo, in: *target_job.Inputs) void {
    const mem = r.a.create(tree.MemTree) catch @panic("out of memory");
    mem.* = tree.MemTree.init(r.a) catch @panic("out of memory");
    for (rk.files) |f| if (!std.mem.eql(u8, f[0], "p/a.c")) mem.addFile(f[0], f[1]) catch @panic("out of memory");
    in.tree = mem.tree();
}

/// `aux//q:a` reads a source of its cell, whose directory is `aux`.
const other_cell_files: []const [2][]const u8 = &.{
    .{ "RULES.toml", two_cells_rules },
    .{ "aux/q/RULES", "load(\"@root//p:defs.bzl\", \"lib\")\nlib(name = \"a\", src = \"a.c\")\n" },
    .{ "aux/q/a.c", "int a;\n" },
};

/// `//p:a` reads a source below its package's directory.
const below_files: []const [2][]const u8 = &.{
    .{ "p/RULES", "load(\"//p:defs.bzl\", \"lib\")\nlib(name = \"a\", src = \"src/a.c\")\n" },
    .{ "p/src/a.c", "int a;\n" },
};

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
pub const Refuser = struct {
    under: Allocator,
    refuse_from: ?usize = null,
    stacks: ?*std.ArrayList(u64) = null,
    stacks_a: Allocator = undefined,
    count: usize = 0,
    refused: bool = false,
    failed: bool = false,

    pub fn allocator(r: *Refuser) Allocator {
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
const nested_files: []const [2][]const u8 = &.{ .{ "p/defs.bzl", nested_defs }, .{ "p/RULES", bare_build } };
const endless_files: []const [2][]const u8 = &.{ .{ "p/defs.bzl", endless_defs }, .{ "p/RULES", bare_build } };
const chained_files: []const [2][]const u8 = &.{ .{ "p/defs.bzl", chained_defs }, .{ "p/RULES", bare_build } };
const cycle_files: []const [2][]const u8 = &.{ .{ "p/defs.bzl", cycle_step_defs }, .{ "p/RULES", bare_build } };

fn threeRounds(_: *rk.Repo, in: *target_job.Inputs) void {
    in.max_rounds = 3;
}

/// The scenarios whose every allocation is refused in turn: each outcome of the job, and each refusal that does not need a command.
const allocation_cases = [_]Case{
    .{ .name = "a build with a source", .want = .built },
    .{ .name = "a build with dependencies", .target = "//p:app", .prep = buildDeps, .want = .built },
    .{ .name = "a hit", .prep = buildSelf, .want = .hit },
    .{ .name = "an untrusted hit in the shared namespace", .prep = buildSelf, .who = rk.alice, .want = .hit },
    .{ .name = "a failed command", .tweak = commandsFail, .want = .failed },
    .{ .name = "a broken sandbox", .tweak = sandboxBreaks, .want = .{ .err = error.SandboxFailed } },
    .{ .name = "a dynamic step", .extra = dynamic_files, .want = .built },
    .{ .name = "a dynamic step whose file the store lost", .extra = dynamic_files, .hide_blobs = true, .want = .pending },
    .{ .name = "a step a step registers", .extra = nested_files, .want = .built },
    .{ .name = "a step that waits for a step", .extra = chained_files, .hide_blobs = true, .want = .pending },
    .{ .name = "a step that waits for its source", .extra = source_step_files, .hide_blobs = true, .want = .pending },
    .{ .name = "actions that read from each other through a step", .extra = cycle_files, .want = .{ .refused = .input } },
    .{ .name = "steps past the round cap", .extra = endless_files, .tweak = threeRounds, .want = .{ .refused = .dynamic_rounds } },
    .{ .name = "a step that fails", .extra = &.{ .{ "p/defs.bzl", failing_step_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .analysis } },
    .{ .name = "a step that reads a directory", .extra = &.{ .{ "p/defs.bzl", directory_step_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .input } },
    .{ .name = "a result record whose blob was lost", .prep = loseOutput, .want = .built },
    .{ .name = "a result record that was lost", .prep = loseRecord, .want = .built },
    .{ .name = "a key that is not the target's", .right_key = false, .want = .{ .refused = .key_mismatch } },
    .{ .name = "no RULES.toml", .skip = &.{"RULES.toml"}, .right_key = false, .want = .{ .refused = .rules } },
    .{ .name = "a RULES.toml that cannot be parsed", .extra = &.{.{ "RULES.toml", "execution_platforms = [" }}, .right_key = false, .want = .{ .refused = .rules } },
    .{ .name = "a target label that is not one", .target = "//p:", .right_key = false, .want = .{ .refused = .label } },
    .{ .name = "an unknown target", .target = "//p:nope", .right_key = false, .want = .{ .refused = .graph } },
    .{ .name = "a dependency with no key", .target = "//p:app", .right_key = false, .want = .{ .refused = .dep_key } },
    .{ .name = "a dependency whose record the store lacks", .target = "//p:app", .prep = loseDepRecords, .right_key = false, .want = .{ .refused = .dep_record } },
    .{ .name = "a dependency whose providers the store lost", .target = "//p:app", .prep = buildDeps, .hide_blobs = true, .right_key = false, .want = .{ .refused = .dep_record } },
    .{ .name = "providers that cannot be read back", .target = "//p:app", .prep = forgetProviders, .right_key = false, .want = .{ .refused = .dep_providers } },
    .{ .name = "a source past another cell", .extra = &.{.{ "RULES.toml", two_cells_rules }}, .want = .built },
    .{ .name = "a source of a cell in a directory of its own", .extra = other_cell_files, .target = "aux//q:a", .want = .built },
    .{ .name = "a source the job's tree lacks", .tweak = dropSource, .want = .{ .refused = .graph } },
    .{ .name = "an analysis that fails", .extra = &.{ .{ "p/defs.bzl", failing_defs }, .{ "p/RULES", bare_build } }, .right_key = false, .want = .{ .refused = .analysis } },
    .{ .name = "providers a store cannot keep", .extra = &.{ .{ "p/defs.bzl", lambda_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .unstorable } },
    .{ .name = "a source that is a link", .extra = &.{.{ "p/RULES", link_build }}, .prep = linkSource, .want = .{ .refused = .input } },
    .{ .name = "a download", .extra = &.{ .{ "p/defs.bzl", download_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .action } },
    .{ .name = "a repeated run that differs", .tweak = repeatRuns, .want = .{ .refused = .action } },
    .{ .name = "the key of a target with dependencies", .target = "//p:app", .prep = buildDeps, .mode = .final_key, .want = .key },
    .{ .name = "the key of a target whose source is below its package's directory", .extra = below_files, .mode = .final_key, .want = .key },
    .{ .name = "the key of a target with a tool", .extra = &reads.tool_files, .target = "//m:a", .prep = reads.keepTool, .mode = .final_key, .want = .key },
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
    .{ .name = "a dynamic step", .extra = dynamic_files, .want = .built },
    .{ .name = "a dynamic step whose file the store lost", .extra = dynamic_files, .hide_blobs = true, .want = .pending },
    .{ .name = "a step a step registers", .extra = nested_files, .want = .built },
    .{ .name = "a step that waits for a step", .extra = chained_files, .hide_blobs = true, .want = .pending },
    .{ .name = "a step that waits for its source", .extra = source_step_files, .hide_blobs = true, .want = .pending },
    .{ .name = "actions that read from each other through a step", .extra = cycle_files, .want = .{ .refused = .input } },
    .{ .name = "steps past the round cap", .extra = endless_files, .tweak = threeRounds, .want = .{ .refused = .dynamic_rounds } },
    .{ .name = "a step that fails", .extra = &.{ .{ "p/defs.bzl", failing_step_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .analysis } },
    .{ .name = "a step that reads a directory", .extra = &.{ .{ "p/defs.bzl", directory_step_defs }, .{ "p/RULES", bare_build } }, .want = .{ .refused = .input } },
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

/// How many cases share `allocation_cases`, each a share of its own, so that they run at once (engine/job/BUCK, `shards`).
const allocation_shares = 8;

/// Sweeps every `allocation_shares`-th scenario of `allocation_cases` from the `k`-th on.
fn sweepShare(k: usize) !void {
    for (allocation_cases, 0..) |c, i| if (i % allocation_shares == k - 1) try sweepAllocations(c);
}

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (scenarios 1 of 8) (defect: an allocation failure swallowed or answered as another refusal)" {
    try sweepShare(1);
}

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (scenarios 2 of 8) (defect: an allocation failure swallowed or answered as another refusal)" {
    try sweepShare(2);
}

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (scenarios 3 of 8) (defect: an allocation failure swallowed or answered as another refusal)" {
    try sweepShare(3);
}

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (scenarios 4 of 8) (defect: an allocation failure swallowed or answered as another refusal)" {
    try sweepShare(4);
}

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (scenarios 5 of 8) (defect: an allocation failure swallowed or answered as another refusal)" {
    try sweepShare(5);
}

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (scenarios 6 of 8) (defect: an allocation failure swallowed or answered as another refusal)" {
    try sweepShare(6);
}

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (scenarios 7 of 8) (defect: an allocation failure swallowed or answered as another refusal)" {
    try sweepShare(7);
}

test "target job failures: with each allocation refused in turn, a run gives error.OutOfMemory or the refusal of the interpreter that names it, never a partial answer (scenarios 8 of 8) (defect: an allocation failure swallowed or answered as another refusal)" {
    try sweepShare(8);
}

test "target job failures: with each call of the store failing in turn, a run gives the store's error unchanged until the first that meets no failure, which gives the scenario's outcome (defect: a store error turned into a miss or a refusal)" {
    for (store_cases) |c| try sweepStoreCalls(c);
}
