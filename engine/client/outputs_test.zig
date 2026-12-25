//! What outputs.zig gives a request beyond the plain default output, and what tested.zig does with the tests a pattern selects: a command
//! line that hides an output, one that names a sub-target's own, one the renderer refuses, one whose output or hidden input no record
//! holds, outputs whose paths start alike, a provider with no list of default outputs; a `test_suite`, a test that names a dependency's
//! output, a test whose dependency failed or was not built, a test the runner refuses, and a selection it refuses. The failures of the
//! store and of the allocator on those paths are outputs_fail_test.zig's; the packages and the checks both use are outputs_kit_test.zig's.
//!
//! A test of this file never indexes a result it has not checked: a batch, a target, a test or a placed path that is not there prints what
//! the request answered and fails the test, so the log says what the runner did.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const runner = @import("runner");
const job = @import("job");
const executor = job.executor;
const analysis = @import("analysis");
const eval = @import("starlark_eval");
const store_mod = @import("store");
const tr = store_mod.tr_record;
const ac = store_mod.ac_record;
const tstr = store_mod.tstr;
const kit = @import("local_kit_test.zig");
const plan = @import("plan.zig");
const outputs = @import("outputs.zig");
const request = @import("request.zig");
const tested_mod = @import("tested.zig");
const okit = @import("outputs_kit_test.zig");
const rkit = @import("request_kit_test.zig");
const t = std.testing;

const files = okit.files;
const arena = okit.arena;
const open = okit.open;
const pick = okit.pick;
const expectStatus = okit.expectStatus;
const expectEndsWith = okit.expectEndsWith;
const pathAt = okit.pathAt;
const runWords = okit.runWords;
const testNamed = okit.testNamed;
const expectTests = okit.expectTests;
const expectPlaced = okit.expectPlaced;
const countWord = okit.countWord;
const outputOf = okit.outputOf;
const keysWith = okit.keysWith;
const refusalOf = okit.refusalOf;
const begun = okit.begun;
const entryOf = rkit.entryOf;

// ---------------------------------------------------------------------------------------------------------------------------------
// Outputs.

test "outputs: run writes an output its command line hides, as well as the one the command line names (defect: a hidden input of the command not written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "withextra")};
    const rq = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .ran);
    // Only the output the target names by default is its output; the hidden one is no word of the command line.
    try t.expectEqual(@as(usize, 1), x.outputs.len);
    const main = try pathAt(bs, x, 0);
    try expectEndsWith(main, "/main");
    const words = try runWords(bs, x, 1);
    try t.expectEqualStrings(main, words[0]);
    try expectPlaced(s.host, "/main", 1);
    try expectPlaced(s.host, "/extra", 1);
}

test "outputs: run of a sub-target gives the command line of the sub-target's RunInfo, and the target's gives its own (defect: a sub-target's command line taken from the target)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.targetSub("o", "multi", &.{"go"}), kit.target("o", "multi") };
    const rq = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const go = try pick(bs, 0, 0);
    try t.expectEqualStrings("root//o:multi[go]", go.label);
    const go_words = try runWords(bs, go, 2);
    try t.expectEqualStrings(try pathAt(bs, go, 0), go_words[0]);
    try t.expectEqualStrings("--go", go_words[1]);
    const whole = try pick(bs, 1, 0);
    const whole_words = try runWords(bs, whole, 2);
    try t.expectEqualStrings(try pathAt(bs, whole, 0), whole_words[0]);
    try t.expectEqualStrings("--whole", whole_words[1]);
    try expectPlaced(s.host, "/bin", 1);
}

test "outputs: a command line the renderer refuses fails the target with the renderer's message and gives no command line (defect: a refused command line taken for a crash or for rendered)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    // The path the command line writes is the path of the output, which a build of the target alone gives.
    const path = try outputOf(a, co, "o", "unrenderable");
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "unrenderable")};
    const rq = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .failed);
    try t.expectEqualStrings("root//o:unrenderable", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "Path `{s}` does not have 50 parent(s)", .{path}), x.message);
    try t.expect(x.run == null);
    try t.expectEqual(@as(usize, 0), x.outputs.len);
}

test "outputs: an output the command line names that no result record holds is a failed target that names it (defect: an output of the command line looked for nowhere and taken for written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const path = try outputOf(a, co, "o", "a");
    var m: kit.MemStore = .{ .a = a };
    const patterns = [_]labels.Pattern{kit.target("o", "tool")};
    {
        var built_once: kit.Setup = undefined;
        try built_once.init(a, co, .{ .store = m.store() });
        defer built_once.deinit();
        const rq_build = kit.requestOf(.build, &patterns);
        const bs_build = try kit.buildAll(a, built_once.rn(), &rq_build);
        _ = try expectStatus(bs_build, 0, 0, .ran);
    }
    // The record of the dependency, as a store that lost what it recorded would hold it: the same key, no outputs.
    var emptied: usize = 0;
    for (try keysWith(a, &m, "ns/shared/tr/")) |k| {
        const record = try tr.decode(a, m.objects.get(k) orelse return error.TestUnexpectedResult);
        if (record.outputs.len == 0) continue;
        var lost = record;
        lost.outputs = &.{};
        const bytes = try tr.encode(a, lost);
        m.remove(k);
        try m.store().put_create_only(k, bytes);
        emptied += 1;
    }
    try t.expect(emptied != 0);

    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .store = m.store(), .request = "req2" });
    defer s.deinit();
    const rq_run = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq_run);
    const x = try expectStatus(bs, 0, 0, .failed);
    try t.expectEqualStrings("root//o:tool", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the output `{s}` is in no result record", .{path}), x.message);
    try t.expect(x.run == null);
    try expectPlaced(s.host, "/a.o", 0);
}

test "outputs: run refuses a hidden input of the command line that no result record holds, naming it, once it wrote the output the command line names (defect: a hidden input looked for nowhere and taken for written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    var m: kit.MemStore = .{ .a = a };
    const patterns = [_]labels.Pattern{kit.target("o", "withextra")};
    // The path the hidden output is written at, from a run that wrote it.
    var hidden: []const u8 = "";
    {
        var built_once: kit.Setup = undefined;
        try built_once.init(a, co, .{ .store = m.store() });
        defer built_once.deinit();
        const rq_first = kit.requestOf(.run, &patterns);
        const bs_first = try kit.buildAll(a, built_once.rn(), &rq_first);
        _ = try expectStatus(bs_first, 0, 0, .ran);
        hidden = (try kit.some(kit.Place, kit.placedAt(built_once.host, "/extra"), "the write of the hidden output")).path;
    }
    // The record of the target, as a store that lost what it recorded of that output would hold it: the same key, without the output.
    var edited: usize = 0;
    for (try keysWith(a, &m, "ns/shared/tr/")) |k| {
        const record = try tr.decode(a, m.objects.get(k) orelse return error.TestUnexpectedResult);
        var kept: std.ArrayList(ac.Output) = .empty;
        for (record.outputs) |o| {
            if (!std.mem.eql(u8, o.path, hidden)) try kept.append(a, o);
        }
        if (kept.items.len == record.outputs.len) continue;
        var lost = record;
        lost.outputs = kept.items;
        const bytes = try tr.encode(a, lost);
        m.remove(k);
        try m.store().put_create_only(k, bytes);
        edited += 1;
    }
    try t.expect(edited != 0);

    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .store = m.store(), .request = "req2" });
    defer s.deinit();
    const rq_run = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq_run);
    const x = try expectStatus(bs, 0, 0, .failed);
    try t.expectEqualStrings("root//o:withextra", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the output `{s}` is in no result record", .{hidden}), x.message);
    try t.expect(x.run == null);
    try t.expectEqual(@as(usize, 0), x.outputs.len);
    // What the command line names was written before the hidden input was looked for; the hidden output was not.
    try expectPlaced(s.host, "/main", 1);
    try expectPlaced(s.host, "/extra", 0);
}

test "outputs: an output whose path starts the path of another is written as itself, and each once (defect: an output found in the record of its namesake with a longer name)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "twin")};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .ran);
    try t.expectEqual(@as(usize, 2), x.outputs.len);
    try expectEndsWith(try pathAt(bs, x, 0), "/x");
    try expectEndsWith(try pathAt(bs, x, 1), "/xy");
    try expectPlaced(s.host, "/x", 1);
    try expectPlaced(s.host, "/xy", 1);
}

/// The resolver of the cells of the memory fixture; when the plan is refused, prints why and fails.
fn resolverOf(a: Allocator, co: kit.Checkout) !*const labels.Resolver {
    const made = try plan.make(a, co.tree, kit.linux, &.{});
    switch (made) {
        .plan => |p| return p.resolver,
        .refused => |why| {
            std.debug.print("the plan was refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
    }
}

test "outputs: a default output that is no artifact is left out, not trusted (defect: a value that is no artifact read as one)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const resolver = try resolverOf(a, co);
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    var placed: std.StringHashMapUnmanaged(void) = .empty;
    const env: outputs.Env = .{
        .a = a,
        .request = a,
        .store = s.host.store,
        .host = s.host.host(),
        .resolver = resolver,
        .placed = &placed,
        .records = &.{},
    };
    // A DefaultInfo whose list of default outputs holds a string and a None.
    const provider = analysis.builtin.named("DefaultInfo");
    const values = try a.alloc(eval.value.Value, provider.fields.len);
    @memset(values, .none);
    var at: ?usize = null;
    for (provider.fields, 0..) |f, i| {
        if (std.mem.eql(u8, f.name, "default_outputs")) at = i;
    }
    const k = at orelse {
        std.debug.print("the provider DefaultInfo has no field default_outputs\n", .{});
        return error.TestUnexpectedResult;
    };
    const list = try a.create(eval.value.List);
    list.* = .{};
    try list.items.append(a, .{ .string = "not an artifact" });
    try list.items.append(a, .none);
    values[k] = .{ .list = list };
    const info = try a.create(analysis.Instance);
    info.* = .{ .provider = provider, .values = values };
    const providers = [_]*analysis.Instance{info};
    const c: analysis.Collection = .{ .providers = &providers };
    for ([_]bool{ false, true }) |want_run| {
        const got = try outputs.collect(env, &c, &.{}, "root//o:x", want_run);
        switch (got) {
            .found => |f| {
                try t.expectEqual(@as(usize, 0), f.outputs.len);
                try t.expect(f.run == null);
            },
            .refused => |why| {
                std.debug.print("expected the target found with no output, it was refused: {s}\n", .{why});
                return error.TestUnexpectedResult;
            },
        }
    }
    try t.expectEqual(@as(usize, 0), s.host.places.items.len);
}

test "outputs: a DefaultInfo whose provider has no field for default outputs is refused as one with no list is, and nothing is written (defect: an unchecked optional on a provider with fewer fields than DefaultInfo has)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const resolver = try resolverOf(a, co);
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    var placed: std.StringHashMapUnmanaged(void) = .empty;
    const env: outputs.Env = .{
        .a = a,
        .request = a,
        .store = s.host.store,
        .host = s.host.host(),
        .resolver = resolver,
        .placed = &placed,
        .records = &.{},
    };
    // A provider the collection finds as DefaultInfo (the same name, the same file), and which has no field at all.
    const bare = try a.create(analysis.Provider);
    bare.* = .{ .name = "DefaultInfo", .file = "", .fields = &.{} };
    const info = try a.create(analysis.Instance);
    info.* = .{ .provider = bare, .values = &.{} };
    const providers = [_]*analysis.Instance{info};
    const c: analysis.Collection = .{ .providers = &providers };
    for ([_]bool{ false, true }) |want_run| {
        const got = try outputs.collect(env, &c, &.{}, "root//o:x", want_run);
        try t.expectEqualStrings("its DefaultInfo has no list of default outputs", try refusalOf(got));
    }
    try t.expectEqual(@as(usize, 0), s.host.places.items.len);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Tests.

test "tested: a test_suite runs each of its members in its order, and a failing member fails the request (defect: a suite that runs no member, or one that stops at a failure)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "suite")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 2);
    try t.expectEqualStrings("root//p:good_test", got.tests[0].label);
    try t.expectEqualStrings("root//p:bad_test", got.tests[1].label);
    _ = try testNamed(got, "root//p:good_test", .pass);
    const failed = try testNamed(got, "root//p:bad_test", .fail);
    try kit.expectContains(failed.message, "stdout ");
    try t.expect(!got.ok());
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "pass"));
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "fail"));
}

test "tested: a test whose command names a dependency's output runs with that output laid out (defect: a dependency's output missing from the test's inputs)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("t", "dep_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 1);
    const passed = try testNamed(got, "root//t:dep_test", .pass);
    try t.expectEqualStrings("", passed.message);
    try t.expect(got.ok());
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "cc"));
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "pass"));
}

test "tested: a test whose dependency failed is not run and has no result, and the other tests of the pattern are run (defect: a test run over a failed dependency, or the pattern's other tests dropped)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.pkg("t")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 2);
    _ = try testNamed(got, "root//t:ok_test", .pass);
    _ = try testNamed(got, "root//t:dep_test", .pass);
    try t.expectEqual(@as(runner.Status, .failed), try kit.statusOf(got.batch, "root//t:blocked_test"));
    try t.expectEqual(@as(runner.Status, .failed), try kit.statusOf(got.batch, "root//t:bad"));
    try t.expectEqual(@as(usize, 2), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}

test "tested: a pattern whose every test's dependency failed answers its build alone, with no test result (defect: a test run over a failed dependency, or a test result made up)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("t", "blocked_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 0);
    const one = [_]runner.Batch{got.batch};
    const x = try expectStatus(&one, 0, 0, .failed);
    try t.expectEqualStrings("root//t:blocked_test", x.label);
    try t.expectEqualStrings("its dependency root//t:bad failed", x.message);
    try t.expectEqual(@as(usize, 0), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}

test "tested: a test the runner refuses is a refused result under its own label, and the other tests of the pattern are run (defect: one refused test ending the request or hiding the others)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.pkg("u")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 2);
    _ = try testNamed(got, "root//u:ok_test", .pass);
    const refused = try testNamed(got, "root//u:no_command_test", .refused);
    try kit.expectContains(refused.message, "root//u:no_command_test");
    try expectEndsWith(refused.message, ": its ExternalRunnerTestInfo gives no command");
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}

test "tested: a selection the runner refuses is one refused result under the pattern's own text, and no test runs (defect: a refused selection run in part, or its reason lost)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("v", "mixed")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 1);
    const refused = try testNamed(got, "root//v:mixed", .refused);
    try kit.expectContains(refused.message, "root//v:plain");
    try kit.expectContains(refused.message, "root//v:mixed");
    try expectEndsWith(refused.message, " is not a test: it gives no ExternalRunnerTestInfo");
    // What the pattern built is built: only its selection was refused.
    const one = [_]runner.Batch{got.batch};
    _ = try expectStatus(&one, 0, 0, .ran);
    try t.expectEqual(@as(usize, 0), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}

test "tested: a dependency the request did not build is left out of what the runner is shown, and the test that reads its output is refused for that input (defect: a dependency that was not built shown to the runner as built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("t", "dep_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const req = try begun(a, &s, &rq);
    const batch = try req.build(a, patterns[0], false);
    const named = try kit.some([]const plan.Named, req.last, "the targets the pattern named");
    // The test was built; its dependency, as the request's table has it now, was not.
    const dep = try entryOf(req, "root//t:lib_a");
    req.slots[dep] = .{ .failed = "its build failed" };
    const got = try tested_mod.run(req, a, patterns[0], batch, named);
    try s.rn().end(a);
    try expectTests(got, 1);
    const refused = try testNamed(got, "root//t:dep_test", .refused);
    try kit.expectContains(refused.message, ": an input of its command: ");
    try expectEndsWith(refused.message, " is an output of neither this target nor its dependencies' results");
    try t.expectEqual(@as(usize, 0), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}
