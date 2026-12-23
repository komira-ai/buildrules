//! The test runner (runner.zig) over targets the target job built (kit_test.zig) and a fake sandbox: a pass and its record, a failure
//! that fails the request with its log, a second run that finds the record and runs nothing, `rerun`, a timeout, a `test_suite` whose
//! members run once each, the namespace an untrusted request writes, the statuses, and the test key and the value of `rerun`.
const std = @import("std");
const runner = @import("runner.zig");
const tst = @import("test_record.zig");
const rules_toml = @import("rules_toml");
const store = @import("store");
const records = store.records;
const ac = store.ac_record;
const kit = @import("kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// The test result record of the action cache record under `key` in `ns`, read back as a later run would.
fn stored(k: *kit.Kit, ns: records.Namespace, key: kit.Digest) !?tst.Record {
    const hit = try records.get_ac(k.a, k.m.store(), ns, .{ .digest = key }) orelse return null;
    try t.expectEqual(@as(usize, 1), hit.record.outputs.len);
    try t.expectEqualStrings(runner.result_path, hit.record.outputs[0].path);
    const bytes = (try records.get_blob(k.a, k.m.store(), hit.record.outputs[0].what.file.blob)).?;
    return try tst.decode(bytes);
}

test "runner: a test that passes runs once, its result record stored under its test key, and the request passes" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const rep = try k.report(kit.trusted, &.{"//t:t1"});
    try t.expect(rep.ok());
    try t.expectEqual(@as(usize, 1), rep.results.len);
    try t.expectEqual(@as(usize, 1), rep.ran());
    try t.expectEqual(@as(usize, 1), k.fake.runs);
    try t.expectEqualStrings(k.label("//t:t1"), rep.results[0].label);
    const d = try kit.doneOf(rep.results[0]);
    try t.expect(d.ran);
    try t.expectEqual(records.Namespace.shared, d.namespace);
    try t.expectEqual(tst.Status.pass, d.record.status);
    try t.expectEqual(tst.End{ .exited = 0 }, d.record.end);
    try t.expectEqual(@as(u64, 40), d.record.duration_us);
    try t.expectEqualDeep(kit.sha("ok\n"), d.record.stdout.sha256);
    try t.expectEqualDeep(ac.Blob.empty, d.record.stderr);
    try t.expectEqualDeep(d.record, (try stored(k, .shared, d.key)).?);
    // The record's exit code and log are the run's.
    const hit = (try records.get_ac(k.a, k.m.store(), .shared, .{ .digest = d.key })).?;
    try t.expectEqual(@as(i32, 0), hit.record.exit_code);
    try t.expectEqualDeep(d.record.stdout, hit.record.stdout);
}

test "runner: the sandbox is handed the rendered command, its environment and inputs, the timeout, and no output" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    _ = try k.report(kit.trusted, &.{"//t:t2"});
    const req = k.fake.last.?;
    try t.expectEqual(@as(usize, 4), req.argv.len);
    try kit.expectContains(req.argv[0], "run_tool");
    try t.expectEqualStrings("t/t2.txt", req.argv[3]);
    try t.expectEqualStrings("MODE", req.env[0].key);
    try t.expectEqual(@as(usize, 3), req.inputs.len);
    try t.expectEqual(@as(usize, 0), req.outputs.len);
    try t.expectEqual(@as(usize, 0), req.tools.len);
    // t2's label timeout=9.
    try t.expectEqual(@as(?u32, 9), req.timeout_seconds);
    for (req.inputs) |in| try t.expect(in.what == .file);
}

test "runner: a directory source and a link the target wrote are laid out as inputs of their kinds" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    _ = try k.odd("dirs");
    const rep = try k.report(kit.trusted, &.{"//o:dirs"});
    try t.expect(rep.ok());
    const req = k.fake.last.?;
    try t.expectEqual(@as(usize, 3), req.argv.len);
    try t.expectEqualStrings("o/d", req.argv[1]);
    var dirs: usize = 0;
    var links: usize = 0;
    for (req.inputs) |in| switch (in.what) {
        .directory => dirs += 1,
        .symlink => links += 1,
        .file => {},
    };
    try t.expectEqual(@as(usize, 1), dirs);
    try t.expectEqual(@as(usize, 1), links);
}

test "runner: a failing test fails the request, with its log's digests in its result (defect: a failed test lets the request exit 0)" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    k.fake.behave = kit.fails;
    const rep = try k.report(kit.trusted, &.{"//t:t1"});
    try t.expect(!rep.ok());
    const d = try kit.doneOf(rep.results[0]);
    try t.expectEqual(tst.Status.fail, d.record.status);
    try t.expectEqual(tst.End{ .exited = 1 }, d.record.end);
    try t.expectEqualDeep(kit.sha("case 1\n"), d.record.stdout.sha256);
    try t.expectEqualDeep(kit.sha("assertion failed\n"), d.record.stderr.sha256);
    // The log is in the store under those digests.
    try t.expectEqualStrings("assertion failed\n", (try records.get_blob(k.a, k.m.store(), d.record.stderr)).?);
    const hit = (try records.get_ac(k.a, k.m.store(), .shared, .{ .digest = d.key })).?;
    try t.expectEqual(@as(i32, 1), hit.record.exit_code);
}

test "runner: a second run at the same key finds the record and runs no process (defect: a test run again with nothing changed)" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const first = try k.report(kit.trusted, &.{"//t:t1"});
    try t.expectEqual(@as(usize, 1), k.fake.runs);
    const objects = k.m.objects.count();
    const second = try k.report(kit.trusted, &.{"//t:t1"});
    try t.expectEqual(@as(usize, 1), k.fake.runs);
    try t.expectEqual(@as(usize, 0), second.ran());
    try t.expect(second.ok());
    const d = try kit.doneOf(second.results[0]);
    try t.expect(!d.ran);
    try t.expectEqualDeep((try kit.doneOf(first.results[0])).record, d.record);
    try t.expectEqual(objects, k.m.objects.count());
}

test "runner: a failure is a record too: a second run finds it, runs nothing and fails the request again" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    k.fake.behave = kit.passesFirst;
    k.fake.runs = 1;
    _ = try k.report(kit.trusted, &.{"//t:t1"});
    const again = try k.report(kit.trusted, &.{"//t:t1"});
    try t.expectEqual(@as(usize, 2), k.fake.runs);
    try t.expect(!again.ok());
    const d = try kit.doneOf(again.results[0]);
    try t.expect(!d.ran);
    try t.expectEqual(tst.Status.fail, d.record.status);
}

test "runner: a changed rerun value makes a new test key and runs the test again (defect: rerun does not bypass the record)" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    var in = k.inputs(kit.trusted);
    in.rerun = "r1";
    const first = try kit.reportOf(try k.runWith(in, &.{"//t:t1"}));
    _ = try kit.reportOf(try k.runWith(in, &.{"//t:t1"}));
    try t.expectEqual(@as(usize, 1), k.fake.runs);
    in.rerun = "r2";
    const second = try kit.reportOf(try k.runWith(in, &.{"//t:t1"}));
    try t.expectEqual(@as(usize, 2), k.fake.runs);
    try t.expectEqual(@as(usize, 1), second.ran());
    const k1 = (try kit.doneOf(first.results[0])).key;
    const k2 = (try kit.doneOf(second.results[0])).key;
    try t.expect(!std.mem.eql(u8, &k1, &k2));
    // Both records stay; the first value finds its own again.
    in.rerun = "r1";
    _ = try kit.reportOf(try k.runWith(in, &.{"//t:t1"}));
    try t.expectEqual(@as(usize, 2), k.fake.runs);
}

test "runner: a test that runs out of time is recorded as timeout and fails the request; the runner's timeout reaches the sandbox" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    k.fake.behave = kit.slow;
    var in = k.inputs(kit.trusted);
    in.timeout_seconds = 3;
    const rep = try kit.reportOf(try k.runWith(in, &.{"//t:t1"}));
    try t.expectEqual(@as(?u32, 3), k.fake.last.?.timeout_seconds);
    try t.expect(!rep.ok());
    const d = try kit.doneOf(rep.results[0]);
    try t.expectEqual(tst.Status.timeout, d.record.status);
    try t.expectEqual(tst.End.timed_out, d.record.end);
    try t.expectEqualDeep(d.record, (try stored(k, .shared, d.key)).?);
    const hit = (try records.get_ac(k.a, k.m.store(), .shared, .{ .digest = d.key })).?;
    try t.expectEqual(@as(i32, -1), hit.record.exit_code);
    // Another timeout is another key: the test runs again.
    in.timeout_seconds = 30;
    _ = try k.runWith(in, &.{"//t:t1"});
    try t.expectEqual(@as(usize, 2), k.fake.runs);
}

test "runner: a test_suite runs each of its members once, a member reached twice too (defect: a member run twice or not at all)" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const rep = try k.report(kit.trusted, &.{ "//t:outer", "//t:t1" });
    try t.expectEqual(@as(usize, 3), k.fake.runs);
    try t.expectEqual(@as(usize, 3), rep.results.len);
    try t.expectEqualStrings(k.label("//t:t1"), rep.results[0].label);
    try t.expectEqualStrings(k.label("//t:t2"), rep.results[1].label);
    try t.expectEqualStrings(k.label("//t:t3"), rep.results[2].label);
    try t.expect(rep.ok());
}

test "runner: an untrusted request writes its principal's namespace only, and a trusted one does not find it (defect: an untrusted pass shared)" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const before = k.m.count("ns/shared/ac/");
    const mine = try k.report(kit.alice, &.{"//t:t1"});
    const d = try kit.doneOf(mine.results[0]);
    try t.expectEqualStrings("alice", d.namespace.private.name);
    try t.expectEqual(@as(?tst.Record, null), try stored(k, .shared, d.key));
    try t.expectEqual(before, k.m.count("ns/shared/ac/"));
    try t.expectEqual(@as(usize, 1), k.m.count("ns/private/alice/ac/"));
    // A trusted request misses and runs the test; alice finds her own record and runs nothing.
    const shared = try k.report(kit.trusted, &.{"//t:t1"});
    try t.expectEqual(@as(usize, 2), k.fake.runs);
    try t.expectEqual(records.Namespace.shared, (try kit.doneOf(shared.results[0])).namespace);
    _ = try k.report(kit.alice, &.{"//t:t1"});
    try t.expectEqual(@as(usize, 2), k.fake.runs);
}

test "runner: an untrusted request finds a trusted request's record in the shared namespace and runs nothing" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    _ = try k.report(kit.trusted, &.{"//t:t1"});
    const rep = try k.report(kit.alice, &.{"//t:t1"});
    try t.expectEqual(@as(usize, 1), k.fake.runs);
    try t.expectEqual(records.Namespace.shared, (try kit.doneOf(rep.results[0])).namespace);
    try t.expectEqual(@as(usize, 0), k.m.count("ns/private/alice/ac/"));
}

test "runner: a test that skips itself (exit 77) lets the request pass; one killed by a signal fails it" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    k.fake.behave = kit.skips;
    const skipped = try k.report(kit.trusted, &.{"//t:t1"});
    try t.expect(skipped.ok());
    try t.expectEqual(tst.Status.skip, (try kit.doneOf(skipped.results[0])).record.status);
    k.fake.behave = kit.killed;
    const killed = try k.report(kit.trusted, &.{"//t:t2"});
    try t.expect(!killed.ok());
    const d = try kit.doneOf(killed.results[0]);
    try t.expectEqual(tst.Status.fail, d.record.status);
    try t.expectEqual(tst.End{ .signaled = 9 }, d.record.end);
}

test "runner: a refused test fails the request, names why, and the others still run" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const rep = try k.report(kit.trusted, &.{ "//t:junit", "//t:t1" });
    try t.expect(!rep.ok());
    try t.expectEqual(@as(usize, 1), k.fake.runs);
    try kit.expectContains(rep.results[0].outcome.refused, "its test type is `junit`");
    try t.expect(rep.results[1].ok());
    try t.expectEqual(@as(usize, 1), rep.ran());
}

test "runner: a refused selection runs no test" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const o = try k.runWith(k.inputs(kit.trusted), &.{ "//t:t1", "//t:gone" });
    try t.expectEqualStrings("`//t:gone` has no result: the runner tests only targets that were built", o.refused);
    try t.expectEqual(@as(usize, 0), k.fake.runs);
}

test "runner: a request that selects no test passes and runs nothing" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const rep = try k.report(kit.trusted, &.{"//t:lib"});
    try t.expectEqual(@as(usize, 0), rep.results.len);
    try t.expect(rep.ok());
}

test "runner: the labels and include_tests reach the selection" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    var in = k.inputs(kit.trusted);
    in.filter = .{ .include_tests = true, .exclude = &.{"slow"} };
    const rep = try kit.reportOf(try k.runWith(in, &.{"//t:lib"}));
    try t.expectEqual(@as(usize, 1), rep.results.len);
    try t.expectEqualStrings(k.label("//t:t1"), rep.results[0].label);
}

test "runner: the test key changes with the target's key, the action's key, the timeout and rerun, and with nothing else" {
    const x: kit.Digest = @splat(1);
    const y: kit.Digest = @splat(2);
    const base = runner.testKey(x, y, null, "");
    try t.expectEqualDeep(base, runner.testKey(x, y, null, ""));
    const others = [_]kit.Digest{
        runner.testKey(y, y, null, ""),
        runner.testKey(x, x, null, ""),
        runner.testKey(x, y, 0, ""),
        runner.testKey(x, y, 1, ""),
        runner.testKey(x, y, null, "a"),
        runner.testKey(x, y, null, "\x00"),
    };
    for (others, 0..) |o, i| {
        try t.expect(!std.mem.eql(u8, &base, &o));
        for (others[0..i]) |p| try t.expect(!std.mem.eql(u8, &p, &o));
    }
}

test "runner: rerun is the value given, else RULES.toml's default; a value needs the key declared, as a string" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var rf: rules_toml.Refusal = .{};
    const declared = try rules_toml.load(a, "RULES.toml", kit.rules_rerun_src, &rf);
    try t.expectEqualStrings("r1", try runner.rerunOf(&declared, null));
    try t.expectEqualStrings("again", try runner.rerunOf(&declared, "again"));
    const plain = try rules_toml.load(a, "RULES.toml", kit.rules_src, &rf);
    try t.expectEqualStrings("", try runner.rerunOf(&plain, null));
    try t.expectError(error.Undeclared, runner.rerunOf(&plain, "again"));
    const int_src = kit.rules_src ++ "\n[config.rerun]\ntype = \"int\"\ndefault = 1\ndoc = \"An int.\"\n[config.other]\ntype = \"string\"\ndefault = \"\"\ndoc = \"Another key.\"\n";
    const as_int = try rules_toml.load(a, "RULES.toml", int_src, &rf);
    try t.expectError(error.NotAString, runner.rerunOf(&as_int, null));
}
