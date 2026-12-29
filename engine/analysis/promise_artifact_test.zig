//! Promise artifacts (artifact.zig): what one gives before and once its promise is fulfilled, the refusals, how a command line and a
//! store read one, and the checks of the artifact a promise was fulfilled with. The kit's `test_promise`, `test_fulfil` and `test_check`
//! stand for what engine/anon does; the `ctx.actions` is the kit's `Acting`.

const std = @import("std");
const kit = @import("kit_test.zig");
const at = @import("artifact_test.zig");
const analysis = @import("analysis.zig");
const t = std.testing;

/// An output `o.txt` (no content-based path), bound, and `cb.txt` (a content-based path), bound.
const outputs =
    \\    o = ctx.actions.write("o.txt", "x", has_content_based_path = False)
    \\    cb = ctx.actions.write("cb.txt", "y", has_content_based_path = True)
    \\
;

/// The calls of `outputs`, as `expectOut` finds them.
const write_o = "ctx.actions.write(\"o.txt\", \"x\", has_content_based_path = False)";
const write_cb = "ctx.actions.write(\"cb.txt\", \"y\", has_content_based_path = True)";

test "promise artifact: before its promise is fulfilled its type is Artifact, it is never a source, and it equals a value of the same promise" {
    const body = "    p = test_promise(\"id\", short_path = None)\n";
    try at.expectOut(body, "[repr(p), type(p), p.is_source, p == test_promise(\"id\"), p == test_promise(\"other\"), len(dict([(p, 1), (test_promise(\"id\"), 2)]))]", "//pkg:plain",
        \\["<promise artifact declared at @>", "Artifact", False, True, False, 1]
    , &.{"test_promise(\"id\", short_path = None)"});
}

test "promise artifact: before it is fulfilled, its short path, basename and extension are of the short path it promised" {
    const body = "    p = test_promise(\"id\", short_path = \"d/f.tar.gz\")\n    q = test_promise(\"id\", short_path = \"d/f\")\n";
    try at.expectOut(body, "[repr(p), p.short_path, p.basename, p.extension, q.extension, hasattr(p, \"nope\")]", "//pkg:plain",
        \\["<promise artifact declared at @ with short_path `d/f.tar.gz`>", "d/f.tar.gz", "f.tar.gz", ".gz", "", False]
    , &.{"test_promise(\"id\", short_path = \"d/f.tar.gz\")"});
}

test "promise artifact: before it is fulfilled, a short path not promised, its owner, and a promised path with no file are refused" {
    try at.expectFails("    test_promise(\"id\").short_path\n", "//pkg:plain",
        \\`short_path` was called on promise artifact (<promise artifact declared at @>), but no short path was promised. To access the short path on an unresolved promise artifact, `short_path` arg needs to be passed into `artifact_promise()`
    , &.{"test_promise(\"id\")"});
    try at.expectFails("    test_promise(\"id\").extension\n", "//pkg:plain",
        \\`short_path` was called on promise artifact (<promise artifact declared at @>), but no short path was promised. To access the short path on an unresolved promise artifact, `short_path` arg needs to be passed into `artifact_promise()`
    , &.{"test_promise(\"id\")"});
    try at.expectFails("    test_promise(\"id\", short_path = \"d/f\").owner\n", "//pkg:plain",
        \\cannot access owner on unresolved promise artifact (<promise artifact declared at @ with short_path `d/f`>)
    , &.{"test_promise(\"id\", short_path = \"d/f\")"});
    try at.expectFails("    test_promise(\"id\", short_path = \"\").basename\n", "//pkg:plain",
        \\The promise artifact (<promise artifact declared at @ with short_path ``>) short_path has no file name
    , &.{"test_promise(\"id\", short_path = \"\")"});
}

test "promise artifact: it is never an output, never projected, and never written as JSON" {
    try at.expectFails("    ctx.actions.run(outputs = [test_promise(\"id\").as_output()])\n", "//pkg:plain",
        \\attempted to use promise artifact <promise artifact declared at @> as the output of an action, but only declared artifacts can be used as an output
    , &.{"test_promise(\"id\")"});
    try at.expectFails("    ctx.actions.run(outputs = [test_promise(\"id\")])\n", "//pkg:plain",
        \\attempted to use promise artifact <promise artifact declared at @> as the output of an action, but only declared artifacts can be used as an output
    , &.{"test_promise(\"id\")"});
    try at.expectFails("    test_promise(\"id\").project(\"x\")\n", "//pkg:plain",
        \\promise artifact (<promise artifact declared at @>) cannot be projected
    , &.{"test_promise(\"id\")"});
    try at.expectFails("    json.encode(test_promise(\"id\"))\n", "//pkg:plain", "Operation `serde::serialize` not supported on type `Artifact`", &.{});
}

test "promise artifact: once fulfilled, it reads as the artifact it was fulfilled with, without that artifact's associated artifacts" {
    const body = outputs ++ "    p = test_promise(\"id\")\n    test_fulfil(p, test_associate(o, [cb]))\n";
    try at.expectOut(body, "[repr(p), p.short_path, p.basename, p.extension, p.owner == ctx.label, p.is_source, test_argv(cmd_args(p))]", "//pkg:plain",
        \\["<promise artifact declared at @ resolved to <build artifact o.txt declared at @ bound to root//pkg:plain ({L})>>", "o.txt", "o.txt", ".txt", True, False, ["out/plain/o.txt"]]
    , &.{ "test_promise(\"id\")", write_o });
}

test "promise artifact: it takes no associated artifacts and carries none, and it may be one an artifact carries, read once it is fulfilled" {
    try at.expectFails("    test_promise(\"id\").with_associated_artifacts([test_artifact(\"a.c\")])\n", "//pkg:plain",
        \\Promise artifacts do not support associated artifacts
    , &.{});
    const body = "    p = test_promise(\"id\")\n    q = ctx.actions.write(\"q.txt\", \"z\", has_content_based_path = False)\n    o = ctx.actions.write(\"o.txt\", \"x\", has_content_based_path = False)\n    x = o.with_associated_artifacts([p])\n    test_fulfil(p, q)\n";
    try at.expectOut(body, "[p.without_associated_artifacts() == p, render_args(cmd_args(x)).inputs, x == o, x == o.with_associated_artifacts([p])]", "//pkg:plain",
        \\[True, ["out/plain/o.txt", "out/plain/q.txt"], False, True]
    , &.{});
}

test "promise artifact: a command line that reads one before it is fulfilled is refused" {
    try at.expectFails("    test_argv(cmd_args(test_promise(\"id\")))\n", "//pkg:plain",
        \\tried to expand unresolved promise artifact `<promise artifact declared at @>` to command line args, this should only happen after starlark objects are frozen and promises are resolved
    , &.{"test_promise(\"id\")"});
}

test "promise artifact: a store keeps one only once it is fulfilled" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime at.repo("    p = test_promise(\"id\")\n", "p");
    const got = try kit.outcome(a, &fs, "//pkg:plain", true);
    try t.expect(std.mem.startsWith(u8, got, "storable false: "));
    const done = comptime at.repo(outputs ++ "    p = test_promise(\"id\")\n    test_fulfil(p, o)\n", "p");
    const got_done = try kit.outcome(a, &done, "//pkg:plain", true);
    try t.expect(std.mem.startsWith(u8, got_done, "storable true: "));
}

test "promise artifact: check refuses a source where the maker asks, then a content-based path not asserted, or asserted and absent" {
    try at.expectFails("    p = test_promise(\"id\")\n    test_fulfil(p, test_artifact(\"a.c\"))\n    test_check(p, source = True)\n", "//pkg:plain",
        \\Artifact promise resolved to a source artifact, this isn't allowed: an artifact promise must resolve to a build artifact
    , &.{});
    try at.expectFails(outputs ++ "    p = test_promise(\"id\")\n    test_fulfil(p, cb)\n    test_check(p, source = True)\n", "//pkg:plain",
        \\Artifact promise resolved to artifact that uses content based paths. Call `actions.assert_has_content_based_path` on the promised artifact to assert that.
        \\  Promise ID: id
        \\  Artifact: <build artifact cb.txt declared at @ bound to root//pkg:plain ({L})>
    , &.{write_cb});
    try at.expectFails(outputs ++ "    p = test_promise(\"id\")\n    test_fulfil(p, o)\n    test_check(p, content_based = True)\n", "//pkg:plain",
        \\Artifact promise resolved to artifact that does not use content based paths. Remove the `actions.assert_has_content_based_path` on the promised artifact.
        \\  Promise ID: id
        \\  Artifact: <build artifact o.txt declared at @ bound to root//pkg:plain ({L})>
    , &.{write_o});
    try at.expectFails(outputs ++ "    p = test_promise(\"id\")\n    test_fulfil(p, o)\n    test_check(p, short_path = \"x.txt\")\n", "//pkg:plain",
        \\assert_short_path() was called with `short_path = x.txt`, but it did not match the artifact's actual short path: `o.txt`
    , &.{});
}

test "promise artifact: check passes a source where the maker does not ask, and an artifact that is what was asserted" {
    const body = outputs ++
        \\    s = test_promise("s")
        \\    test_fulfil(s, test_artifact("a.c"))
        \\    test_check(s)
        \\    p = test_promise("p")
        \\    test_fulfil(p, cb)
        \\    test_check(p, short_path = "cb.txt", content_based = True, source = True)
        \\
    ;
    try at.expectOut(body, "[s.short_path, p.short_path]", "//pkg:plain", "[\"a.c\", \"cb.txt\"]", &.{});
}

test "promise artifact: every allocation of writing one, refused in turn, fails the write" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try a.create(analysis.artifact.Promise);
    p.* = .{ .id = "id" };
    try kit.expectWritten(try analysis.artifact.promiseValue(a, .{ .promise = p, .declared_at = "root//p:1:2", .short_path = "s" }));
    try kit.expectWritten(try analysis.artifact.promiseValue(a, .{ .promise = p, .declared_at = null }));
    // Resolved, it is written with the artifact it resolved to.
    const q = try a.create(analysis.artifact.Promise);
    q.* = .{ .id = "q", .resolved = analysis.Artifact.fromValue(try analysis.artifact.promiseValue(a, .{ .promise = p, .declared_at = null })).? };
    try kit.expectWritten(try analysis.artifact.promiseValue(a, .{ .promise = q, .declared_at = null }));
}

test "promise artifact: an analysis's promises hook sees what the implementation returned, and the analysis reads what it gives" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime at.repo("", "\"returned\"");
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    const Hook = struct {
        seen: usize = 0,
        fn call(ctx: *anyopaque, ev: *@import("starlark_eval").interp.Eval, returned: @import("starlark_eval").value.Value) @import("starlark_eval").interp.Error!@import("starlark_eval").value.Value {
            const h: *@This() = @ptrCast(@alignCast(ctx));
            h.seen += 1;
            _ = ev;
            return returned;
        }
    };
    var h: Hook = .{};
    f.promises = .{ .ctx = &h, .call = Hook.call };
    _ = try f.analyse("//pkg:plain");
    try t.expectEqual(@as(usize, 1), h.seen);
}

test "promise artifact: where one is: where the artifact it was fulfilled with is; an anon target's output below its digits" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime at.repo(outputs ++ "    p = test_promise(\"id\")\n    test_fulfil(p, o)\n", "[p, o]");
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    f.acting = true;
    const c = try f.analyse("//pkg:plain");
    const items = c.providers[1].values[0].list.items.items;
    const p = analysis.Artifact.fromValue(items[0]).?;
    const o = analysis.Artifact.fromValue(items[1]).?;
    const hash: []const u8 = &f.cfg.bound.hash;
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "out/root/pkg/plain__{s}/o.txt", .{hash}), (try analysis.artifact.location(a, p)).output);
    try t.expect(analysis.artifact.resolvedOf(p).? == o);
    try t.expect(p.output() == null);
    // The same output, had an anon target declared it: its digits in place of the configuration's hash.
    var owner = o.output().?.owner.*;
    owner.anon = "0123456789abcdef";
    try t.expectEqualStrings("out/root/pkg/plain__0123456789abcdef/o.txt", try analysis.artifact.outputPath(a, &owner, "o.txt"));
}

test "artifact: an output of an anon target has no owner, as Buck2 gives none (defect: the anon target's label given)" {
    const body = outputs ++ "    before = o.owner == ctx.label\n    test_anon(o, \"0123456789abcdef\")\n";
    try at.expectOut(body, "[before, o.owner]", "//pkg:plain", "[True, None]", &.{});
}

test "promise artifact: an analysis whose promises hook fails fails with the hook's message (defect: what the implementation returned taken)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime at.repo("", "\"returned\"");
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    const Hook = struct {
        fn call(_: *anyopaque, ev: *@import("starlark_eval").interp.Eval, _: @import("starlark_eval").value.Value) @import("starlark_eval").interp.Error!@import("starlark_eval").value.Value {
            return ev.fail("the hook refused", &.{});
        }
    };
    var unused: u8 = 0;
    f.promises = .{ .ctx = &unused, .call = Hook.call };
    try t.expectError(error.AnalysisFailed, f.analyse("//pkg:plain"));
    try t.expectEqualStrings("the hook refused", f.failure.message);
}

test "promise artifact: a command line relative to one before it is fulfilled is refused (defect: written relative to nothing)" {
    try at.expectFails(outputs ++ "    test_argv(cmd_args(o, relative_to = test_promise(\"id\")))\n", "//pkg:plain",
        \\tried to expand unresolved promise artifact `<promise artifact declared at @>` to command line args, this should only happen after starlark objects are frozen and promises are resolved
    , &.{"test_promise(\"id\")"});
}
