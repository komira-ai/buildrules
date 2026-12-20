//! The target job's dynamic steps (target_job.zig, step 7): a step run once the file it reads was made, the action reading its output after
//! it, a step a step registers run in a later round, the round cap, the result record holding the steps' actions, a dependent reading an
//! output a step of its dependency made; and two rules of this repository whose validation is a dynamic step, `run_check_validation`
//! (rules/core/run_check_validation.bzl) and `c_check` (rules/cxx/defs.bzl), built end to end with the fake sandbox. Their files are
//! staged by engine/job/BUCK (`data`) at their paths in a cell `buildrules`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const store = @import("store");
const records = store.records;
const ac = store.ac_record;
const target_job = @import("target_job.zig");
const kit = @import("kit_test.zig");
const rk = @import("repo_kit_test.zig");
const tf = @import("target_job_failures_test.zig");
const t = std.testing;

// ---------------------------------------------------------------------------------------------------------------------------------
// What the tests share.

/// A repository whose package `p` has the rule `defs` and the targets `build`.
fn initPackage(r: *rk.Repo, a: Allocator, defs: []const u8, build: []const u8) !void {
    try r.init(a, try tf.filesWith(a, &.{}, &.{ .{ "p/defs.bzl", defs }, .{ "p/RULES", build } }));
}

/// The job of `target` for a trusted principal with the right key, its rounds capped at `max_rounds`.
fn runCapped(r: *rk.Repo, target: []const u8, max_rounds: u32) !target_job.Outcome {
    var in = r.inputs(target, rk.trusted, try r.keyOf(target, rk.trusted));
    in.max_rounds = max_rounds;
    var failure: target_job.Failure = .{};
    return target_job.run(r.a, in, &failure);
}

fn expectBuilt(o: target_job.Outcome) !target_job.Built {
    switch (o) {
        .built => |b| return b,
        .refused => |x| std.debug.print("refused as {s}: {s}\n", .{ @tagName(x.kind), x.message }),
        else => std.debug.print("outcome is {s}, not built\n", .{@tagName(o)}),
    }
    return error.TestUnexpectedResult;
}

/// The bytes of the output of `b`'s record whose path ends in `/name`.
fn outputBytes(a: Allocator, r: *rk.Repo, b: target_job.Built, name: []const u8) ![]const u8 {
    const suffix = try std.mem.concat(a, u8, &.{ "/", name });
    for (b.record.outputs) |o| if (std.mem.endsWith(u8, o.path, suffix)) {
        return (try records.get_blob(a, r.m.store(), o.what.file.blob)).?;
    };
    std.debug.print("no output ends in `{s}`\n", .{suffix});
    return error.TestUnexpectedResult;
}

/// Every action key the store holds a record of, sorted: the keys the result record must list.
fn storedActionKeys(a: Allocator, r: *rk.Repo) ![]const rk.Digest {
    var out: std.ArrayList(rk.Digest) = .empty;
    for (r.m.objects.keys()) |k| {
        if (std.mem.indexOf(u8, k, "/ac/") == null) continue;
        var d: rk.Digest = undefined;
        _ = try std.fmt.hexToBytes(&d, k[k.len - 64 ..]);
        try out.append(a, d);
    }
    std.mem.sort(rk.Digest, out.items, {}, struct {
        fn less(_: void, x: rk.Digest, y: rk.Digest) bool {
            return std.mem.order(u8, &x, &y) == .lt;
        }
    }.less);
    return out.items;
}

fn expectSameKeys(want: []const rk.Digest, got: []const rk.Digest) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |x, y| try t.expectEqualSlices(u8, &x, &y);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The job's rounds.

test "dynamic steps: a step runs once the file it reads was written, given its bytes, then the action reading its output; the result record lists every action's key and output, the step's among them (defect: a step's actions left out of the result)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.dynamic_defs, tf.bare_build);
    const b = try expectBuilt(try r.run("//p:a", rk.trusted));
    // The write of mid.txt, the step's write of out.txt, and the copy of out.txt: all in-process.
    try t.expectEqual(@as(usize, 3), b.ran);
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try t.expectEqualStrings("m", try outputBytes(a, &r, b, "out.txt"));
    try t.expectEqualStrings("m", try outputBytes(a, &r, b, "copy.txt"));
    try t.expectEqual(@as(usize, 3), b.record.outputs.len);
    try expectSameKeys(try storedActionKeys(a, &r), b.record.actions);
    try t.expectEqual(@as(usize, 3), b.record.actions.len);
    try t.expectEqual(@as(usize, 1), r.count("/tr/"));

    // The next job finds the record, and runs neither the actions nor the step.
    const again = try r.run("//p:a", rk.trusted);
    try t.expect(again == .hit);
    try t.expectEqualSlices(u8, &b.digest, &again.hit.digest);
}

test "dynamic steps: a step that reads the providers of a step runs in the same round, after it (defect: a step's value read before the step ran)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.chained_defs, tf.bare_build);
    const b = try expectBuilt(try runCapped(&r, "//p:a", 1));
    try t.expectEqualStrings("m", try outputBytes(a, &r, b, "a.txt"));
    try t.expectEqualStrings("after a", try outputBytes(a, &r, b, "b.txt"));
    try t.expectEqual(@as(usize, 3), b.ran);
}

test "dynamic steps: a step a step registers runs in a later round, after the action it reads from, and the other step in the first; the action reading both runs last (defect: a step's own steps dropped, or run before what they read)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.nested_defs, tf.bare_build);
    r.fake.behave = kit.echo;
    const b = try expectBuilt(try r.run("//p:a", rk.trusted));
    try t.expectEqualStrings("from f, then g", try outputBytes(a, &r, b, "a"));
    try t.expectEqualStrings("h", try outputBytes(a, &r, b, "b"));
    try t.expectEqualStrings("from f", try outputBytes(a, &r, b, "x.txt"));
    // The writes of x.txt, b and a, and the run of `cat`, which read both.
    try t.expectEqual(@as(usize, 4), b.ran);
    try t.expectEqual(@as(usize, 1), r.fake.runs);
    try rk.expectContains(r.fake.last.?.argv[1], "/a");
    try expectSameKeys(try storedActionKeys(a, &r), b.record.actions);
    try t.expectEqual(@as(usize, 4), b.record.actions.len);
}

test "dynamic steps: two rounds build the target that needs two, and one refuses it as too many, naming the step not run (defect: the cap off by one)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.nested_defs, tf.bare_build);
    const o = try runCapped(&r, "//p:a", 1);
    try t.expect(o == .refused);
    try t.expectEqual(target_job.Refusal.dynamic_rounds, o.refused.kind);
    try t.expectEqualStrings("root//p:a (root//cfg:linux): its dynamic steps did not end within 1 rounds (--dynamic-max-rounds); not run: dynamic step 2 (root//p/defs.bzl g)", try withoutHash(a, o.refused.message));
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));

    var r2: rk.Repo = undefined;
    try initPackage(&r2, a, tf.nested_defs, tf.bare_build);
    _ = try expectBuilt(try runCapped(&r2, "//p:a", 2));
}

test "dynamic steps: steps that register themselves again are stopped at the round cap with a named refusal naming each step not run, and no result is stored (defect: a job that never ends)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.endless_defs, tf.bare_build);
    const o = try runCapped(&r, "//p:a", 3);
    try t.expect(o == .refused);
    try t.expectEqual(target_job.Refusal.dynamic_rounds, o.refused.kind);
    try t.expectEqualStrings("root//p:a (root//cfg:linux): its dynamic steps did not end within 3 rounds (--dynamic-max-rounds); not run: dynamic step 6 (root//p/defs.bzl _again), dynamic step 7 (root//p/defs.bzl _again)", try withoutHash(a, o.refused.message));
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

test "dynamic steps: a step whose function fails refuses the job, naming the step and the error (defect: a failed step taken for a step that ran)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.failing_step_defs, tf.bare_build);
    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .refused);
    try t.expectEqual(target_job.Refusal.analysis, o.refused.kind);
    try t.expectEqualStrings("root//p:a (root//cfg:linux): dynamic step 0 (root//p/defs.bzl f): fail: no step today", try withoutHash(a, o.refused.message));
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

test "dynamic steps: a step that reads a directory is refused, naming the step and the directory (defect: a directory read as the bytes of a file)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.directory_step_defs, tf.bare_build);
    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .refused);
    try t.expectEqual(target_job.Refusal.input, o.refused.kind);
    try rk.expectContains(o.refused.message, ": dynamic step 0 (root//p/defs.bzl f): `");
    try rk.expectContains(o.refused.message, "/d` is a directory, and a dynamic step reads the bytes of a file");
}

test "dynamic steps: a dependent's action reads an output its dependency's step made, from the dependency's result (defect: such an action deferred for a step of its own that does not exist)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.maker_defs, tf.maker_build);
    _ = try r.build("//p:m", rk.trusted);
    const b = try expectBuilt(try r.run("//p:u", rk.trusted));
    try t.expectEqual(@as(usize, 1), b.ran);
    try t.expectEqualStrings("made by a step", try outputBytes(a, &r, b, "used.txt"));
}

test "dynamic steps: a step that reads the output another step binds waits a round, until that step's action wrote it (defect: a step given an output no action made yet)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initPackage(&r, a, tf.step_reads_step_defs, tf.bare_build);
    const o = try runCapped(&r, "//p:a", 1);
    try t.expect(o == .refused);
    try t.expectEqualStrings("root//p:a (root//cfg:linux): its dynamic steps did not end within 1 rounds (--dynamic-max-rounds); not run: dynamic step 1 (root//p/defs.bzl g)", try withoutHash(a, o.refused.message));

    var r2: rk.Repo = undefined;
    try initPackage(&r2, a, tf.step_reads_step_defs, tf.bare_build);
    const b = try expectBuilt(try runCapped(&r2, "//p:a", 2));
    try t.expectEqualStrings("ab", try outputBytes(a, &r2, b, "b.txt"));
}

/// `text` with each configuration hash (the `#` and the hexadecimal digits after it, in a label) left out.
fn withoutHash(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '#') {
            while (i + 1 < text.len and std.ascii.isHex(text[i + 1])) i += 1;
            continue;
        }
        try out.append(a, text[i]);
    }
    return out.items;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Rules of this repository, staged at their paths in the cell `buildrules`.

const staged = [_][]const u8{
    "buildrules/rules/core/run_check_validation.bzl",
    "buildrules/rules/cxx/defs.bzl",
    "buildrules/rules/graph/graph.bzl",
};

const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\buildrules = "buildrules"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

/// The prelude of the repository kit, and `tool`: a target whose `RunInfo` runs a program of its name, with no action.
const prelude_bzl = rk.prelude_bzl ++
    \\def _tool(ctx):
    \\    return [DefaultInfo(), RunInfo(args = cmd_args(ctx.label.name))]
    \\tool = rule(impl = _tool, attrs = {})
    \\
;

/// `checked` runs its check in a sandbox and makes the run's stdout a validation with run_check_validation.bzl.
const checked_defs =
    \\load("@buildrules//rules/core:run_check_validation.bzl", "run_check_validation")
    \\def _checked(ctx):
    \\    stdout = ctx.actions.declare_output(ctx.label.name + ".stdout")
    \\    ctx.actions.run(cmd_args("run_check", stdout.as_output()), category = "run_check")
    \\    return run_check_validation(ctx, stdout, ctx.attrs.expected) + [DefaultInfo(default_output = stdout)]
    \\checked = rule(impl = _checked, attrs = {"expected": attrs.string()})
    \\
;

const p_build =
    \\load("@buildrules//rules/cxx:defs.bzl", "c_check")
    \\load("//p:defs.bzl", "checked")
    \\tool(name = "exe")
    \\c_check(name = "c", exe = ":exe", expected_stdout = "hello")
    \\checked(name = "r", expected = "hello\n")
    \\
;

/// A repository with the staged rules, the rules above, and the tool `c_check` runs by default.
fn initStaged(r: *rk.Repo, a: Allocator) !void {
    var files: std.ArrayList([2][]const u8) = .empty;
    try files.appendSlice(a, &.{
        .{ "RULES.toml", rules_src },
        .{ "prelude/prelude.bzl", prelude_bzl },
        .{ "cfg/RULES", rk.cfg_build },
        .{ "p/defs.bzl", checked_defs },
        .{ "p/RULES", p_build },
        .{ "buildrules/rules/check/RULES", "tool(name = \"check\", visibility = [\"PUBLIC\"])\n" },
    });
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    for (staged) |p| try files.append(a, .{ p, try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, p }), 1 << 20) });
    try r.init(a, files.items);
    r.fake.behave = kit.gives;
    r.fake.text = "hello\n";
}

/// Builds `target` configured for `platform` and keeps its key and providers for its dependents.
fn buildFor(r: *rk.Repo, target: []const u8, platform: []const u8) !void {
    var failure: target_job.Failure = .{};
    var in = r.inputs(target, rk.trusted, undefined);
    in.platform = platform;
    const k = try target_job.finalKey(r.a, in, &failure);
    in.expected = k.key.digest;
    try r.keep(try expectBuilt(try target_job.run(r.a, in, &failure)));
}

test "dynamic steps: rules/core/run_check_validation.bzl, built in the job: the check runs in the sandbox, then the step reads its stdout and writes the validation result (defect: the result written before the run it reads)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initStaged(&r, a);
    const b = try expectBuilt(try r.run("//p:r", rk.trusted));
    try t.expectEqualStrings(
        \\{"data":{"message":"run_check: root//p:r printed its expected_stdout (6 bytes)","status":"success"},"version":1}
    , try outputBytes(a, &r, b, "r.run_check.json"));
    try t.expectEqual(@as(usize, 1), r.fake.runs);
    try t.expectEqual(@as(usize, 2), b.ran);
    try expectSameKeys(try storedActionKeys(a, &r), b.record.actions);

    // A stdout that is not the expected one is a result that says so: the target still builds.
    var r2: rk.Repo = undefined;
    try initStaged(&r2, a);
    r2.fake.text = "goodbye\n";
    const b2 = try expectBuilt(try r2.run("//p:r", rk.trusted));
    try t.expectEqualStrings(
        \\{"data":{"message":"run_check: the stdout of root//p:r differs from its expected_stdout (8 bytes, want 6)","status":"failure"},"version":1}
    , try outputBytes(a, &r2, b2, "r.run_check.json"));
}

test "dynamic steps: rules/cxx/defs.bzl's c_check, built in the job after its two tools: `check expect` runs in the sandbox, then the step writes the result from its stdout (defect: a step of a target with dependencies not run)" {
    var ar = tf.arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try initStaged(&r, a);
    _ = try r.build("//p:exe", rk.trusted);
    try buildFor(&r, "buildrules//rules/check:check", "//cfg:exec");
    const b = try expectBuilt(try r.run("//p:c", rk.trusted));
    try t.expectEqualStrings(
        \\{"data":{"message":"c_check: root//p:c printed its expected_stdout (6 bytes)","status":"success"},"version":1}
    , try outputBytes(a, &r, b, "c.c_check.json"));
    try t.expectEqualStrings("hello\n", try outputBytes(a, &r, b, "c.stdout"));
    try t.expectEqual(@as(usize, 1), r.fake.runs);
    const argv = r.fake.last.?.argv;
    try t.expectEqualStrings("check", argv[0]);
    try t.expectEqualStrings("expect", argv[1]);
    try t.expectEqualStrings("exe", argv[argv.len - 1]);
    try t.expectEqual(@as(usize, 2), b.ran);
}
