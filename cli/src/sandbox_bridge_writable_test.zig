//! The tests of the sandbox bridge (sandbox_bridge.zig) for a request that writes a directory of an input, starting from what a tree of the
//! store holds (`Request.writable`: an `npm_scripts` command). The first runs a request of that shape in the real sandbox, the static
//! program `act` standing in for node, and is skipped, saying so, where the host refuses a user namespace; the others run the bridge's own
//! code against the runner of `Case` (sandbox_bridge_kit_test.zig).

const std = @import("std");
const t = std.testing;
const executor = @import("job").executor;
const sb = @import("sandbox");
const testkit = @import("testkit.zig");
const kit = @import("sandbox_bridge_kit_test.zig");

const Case = kit.Case;
const Pair = kit.Pair;
const dir = kit.dir;
const file = kit.file;
const dirOf = kit.dirOf;
const entry = kit.entry;
const expectFile = kit.expectFile;
const expectMissing = kit.expectMissing;
const expectOutputs = kit.expectOutputs;
const expectStatus = kit.expectStatus;
const linkOf = kit.linkOf;

/// The package's directory in the tree input `out/tree`.
const at = "out/tree/node_modules/a";

/// A request shaped as an `npm_scripts` command: the inputs a tree at `out/tree` (the package `a`, a package `b` and its bin beside it, a
/// workspace member linked from `node_modules`, a bin that leads into `a`) and node at `tools/node`; it starts in the package's directory,
/// which it writes and which starts as `start`, and its `PATH` is relative to it.
fn scriptsRequest(c: *Case, node: []const u8, args: []const []const u8, start: executor.Digest) !executor.Request {
    const a = c.a();
    const in_tree = try c.tree(0o755, &.{.{ .file = .{ .name = "package.json", .bytes = "in the tree" } }});
    const b = try c.tree(0o755, &.{.{ .file = .{ .name = "cli.js", .mode = 0o755, .bytes = "b's cli" } }});
    const bins = try c.tree(0o755, &.{
        .{ .link = .{ .name = "a", .target = "../a/package.json" } },
        .{ .link = .{ .name = "b", .target = "../b/cli.js" } },
    });
    const modules = try c.tree(0o755, &.{
        .{ .dir = .{ .name = ".bin", .digest = bins } },
        .{ .dir = .{ .name = "a", .digest = in_tree } },
        .{ .dir = .{ .name = "b", .digest = b } },
        .{ .link = .{ .name = "member", .target = "../packages/member" } },
    });
    const member = try c.tree(0o755, &.{.{ .file = .{ .name = "m.txt", .bytes = "the member" } }});
    const packages = try c.tree(0o755, &.{.{ .dir = .{ .name = "member", .digest = member } }});
    const tree = try c.tree(0o755, &.{ .{ .dir = .{ .name = "node_modules", .digest = modules } }, .{ .dir = .{ .name = "packages", .digest = packages } } });
    const node_bin = try c.tree(0o755, &.{.{ .file = .{ .name = "node", .mode = 0o755, .bytes = node } }});
    const node_dir = try c.tree(0o755, &.{.{ .dir = .{ .name = "bin", .digest = node_bin } }});
    const inputs = try a.dupe(executor.Input, &.{ Case.dirIn("out/tree", tree), Case.dirIn("tools/node", node_dir) });
    var req = c.request(try std.mem.concat(a, []const u8, &.{ &.{"tools/node/bin/node"}, args }), inputs, try a.dupe(kit.Out, &.{dir(at)}));
    req.env = try a.dupe(Pair, &.{.{ .key = "PATH", .value = "../../../../tools/node/bin:node_modules/.bin:../.bin" }});
    req.cwd = at;
    req.writable = .{ .at = at, .start = start };
    return req;
}

test "sandbox bridge: an npm_scripts command starts in its package's directory holding the start tree's files, writes there, reads the links beside it, finds node through its relative PATH, and gives the directory back without HOME and TMPDIR" {
    const c = try Case.real();
    defer c.destroy();
    const lib = try c.tree(0o755, &.{.{ .file = .{ .name = "old.js", .bytes = "old" } }});
    const start = try c.tree(0o755, &.{
        .{ .file = .{ .name = "package.json", .bytes = "started" } },
        .{ .dir = .{ .name = "lib", .digest = lib } },
        .{ .link = .{ .name = "main.js", .target = "lib/old.js" } },
    });
    const script = try c.commands(&.{
        &.{"cwd"},
        &.{ "ls", "." },
        &.{ "cat", "package.json" },
        &.{ "cat", "../.bin/a" },
        &.{ "cat", "../.bin/b" },
        &.{ "cat", "../member/m.txt" },
        &.{ "write", "built.js", "built" },
        &.{ "chmod", "built.js", "755" },
        &.{ "write", "lib/new.js", "new" },
        &.{ "exec", "node", "write", "by-path.txt", "node ran" },
    });
    const done = try c.run(try scriptsRequest(c, try c.actBytes(), script[1..], start));
    try expectStatus(.{ .exited = 0 }, done);
    try t.expectEqualStrings("", done.stderr);
    // The bin that leads into the package reads the started file, not the tree's: the directory is over the input's.
    try t.expectEqualStrings("/project/" ++ at ++ "\n.home\n.tmp\nlib\nmain.js\npackage.json\nstartedstartedb's clithe member", done.stdout);
    try expectOutputs(done, 1);
    const got = done.outputs[0];
    try t.expectEqual(@as(usize, 5), (try dirOf(got)).len);
    try expectFile("started", 0o644, try entry(got, "package.json"));
    try expectFile("built", 0o755, try entry(got, "built.js"));
    try expectFile("node ran", 0o644, try entry(got, "by-path.txt"));
    try t.expectEqualStrings("lib/old.js", try linkOf(try entry(got, "main.js")));
    const got_lib = try entry(got, "lib");
    try t.expectEqual(@as(usize, 2), (try dirOf(got_lib)).len);
    try expectFile("old", 0o644, try entry(got_lib, "old.js"));
    try expectFile("new", 0o644, try entry(got_lib, "new.js"));
    try c.expectScratchEmpty();
}

/// Checks the start tree is what the outputs directory holds, then leaves what a script could: a file, a directory with a `.tmp` of its own,
/// a link that stays, one that leaves, and something in the two directories the sandbox makes.
fn scriptRan(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    try t.expectEqualStrings("started", try out.readFileAlloc(c.a(), "package.json", 100));
    for ([_][]const u8{ ".home", ".tmp", "lib", "lib/.tmp" }) |name| try out.makeDir(name);
    try out.writeFile(.{ .sub_path = ".home/npmrc", .data = "h" });
    try out.writeFile(.{ .sub_path = ".tmp/t", .data = "t" });
    try out.writeFile(.{ .sub_path = "lib/.tmp/kept", .data = "k" });
    try out.symLink("lib/.tmp/kept", "stays", .{});
    try out.symLink("../b/cli.js", "leaves", .{});
}

fn packageStart(c: *Case) !executor.Digest {
    return c.tree(0o755, &.{.{ .file = .{ .name = "package.json", .bytes = "started" } }});
}

test "sandbox bridge: a request's writable directory is the spec's outputs directory, started from the start tree laid out, over the whole tree input, and all but the sandbox's own two directories comes back" {
    const c = try Case.create();
    defer c.destroy();
    c.make = scriptRan;
    const done = try c.run(try scriptsRequest(c, "node", &.{"install.js"}, try packageStart(c)));
    const spec = try c.specOf();
    const run_dir = std.fs.path.dirname(spec.dir) orelse return error.TestUnexpectedResult;
    try t.expectEqualStrings("/project/" ++ at, spec.out_path);
    try t.expectEqualStrings("/project/" ++ at, spec.cwd);
    try t.expectEqualStrings(try std.fs.path.join(c.a(), &.{ run_dir, "start" }), spec.out_start orelse return error.TestUnexpectedResult);
    try t.expectEqual(@as(usize, 0), spec.outputs.len);
    try t.expectEqual(@as(usize, 2), spec.inputs.len);
    try t.expectEqualStrings("/project/out/tree", spec.inputs[0].path);
    try t.expectEqual(sb.spec.InputKind.directory, spec.inputs[0].kind);
    try t.expectEqualStrings("/project/tools/node/bin/node", spec.argv[0]);
    try expectOutputs(done, 1);
    const got = done.outputs[0];
    try t.expectEqual(@as(usize, 4), (try dirOf(got)).len);
    try expectFile("started", 0o644, try entry(got, "package.json"));
    // The two names are the sandbox's only at the top.
    try expectFile("k", 0o644, try entry(try entry(try entry(got, "lib"), ".tmp"), "kept"));
    try t.expectEqualStrings("lib/.tmp/kept", try linkOf(try entry(got, "stays")));
    try expectMissing(try entry(got, "leaves"));
    try c.expectScratchEmpty();
}

test "sandbox bridge: a command that fails gives no writable directory back, and one with no writable directory has no start" {
    const c = try Case.create();
    defer c.destroy();
    c.make = scriptRan;
    c.status = .{ .exited = 1 };
    var req = try scriptsRequest(c, "node", &.{}, try packageStart(c));
    const done = try c.run(req);
    try expectStatus(.{ .exited = 1 }, done);
    try expectOutputs(done, 1);
    try expectMissing(done.outputs[0]);
    try c.expectScratchEmpty();
    c.make = null;
    req.writable = null;
    req.outputs = &.{file("out/o/f")};
    _ = try c.run(req);
    try t.expectEqual(@as(?[]const u8, null), (try c.specOf()).out_start);
}

test "sandbox bridge: a writable directory that is not a path below a directory input is refused naming it, before anything is laid out" {
    const c = try Case.create();
    defer c.destroy();
    var req = try scriptsRequest(c, "node", &.{}, try packageStart(c));
    req.inputs = try std.mem.concat(c.a(), executor.Input, &.{ req.inputs, &.{try c.fileIn("data/f", 0o644, "f")} });
    for ([_][]const u8{ "", "out", "out/tree", "out/trees/a", "other/a", "data/f/a", "out/tree/../x", "out/tree/a/" }) |bad| {
        req.writable = .{ .at = bad, .start = req.writable.?.start };
        req.outputs = &.{dir(bad)};
        const message = "the writable directory `{s}` is not a path below a directory input of the action, in its one spelling";
        try c.expectRefused(error.WritableNotInInput, try std.fmt.allocPrint(c.a(), message, .{bad}), req);
    }
}

test "sandbox bridge: a writable directory that is not the one output is refused naming it, and so is an input inside it" {
    const c = try Case.create();
    defer c.destroy();
    var req = try scriptsRequest(c, "node", &.{}, try packageStart(c));
    const message = "the writable directory `" ++ at ++ "` is not the one output of the action";
    for ([_][]const kit.Out{ &.{dir("out/other")}, &.{file(at ++ "/f")}, &.{ dir(at), dir("out/other") } }) |outputs| {
        req.outputs = outputs;
        try c.expectRefused(error.WritableNotOutput, message, req);
    }
    req.outputs = &.{dir(at)};
    req.inputs = try std.mem.concat(c.a(), executor.Input, &.{ req.inputs, &.{try c.fileIn(at ++ "/in.txt", 0o644, "in")} });
    try c.expectRefused(
        error.InputInOutputDir,
        "the input `" ++ at ++ "/in.txt` is inside the outputs directory `" ++ at ++ "` or holds it, and the sandbox mounts its inputs read-only " ++
            "apart from it: write the action's outputs to a directory of their own",
        req,
    );
}

test "sandbox bridge: a start tree that holds .home or .tmp, whatever it is, or that the store lacks, is refused naming the writable directory, nothing runs and the run directory is removed" {
    const c = try Case.create();
    defer c.destroy();
    const empty = try c.tree(0o755, &.{});
    const holding = [_]struct { []const u8, executor.Digest }{
        .{ ".home", try c.tree(0o755, &.{.{ .dir = .{ .name = ".home", .digest = empty } }}) },
        .{ ".tmp", try c.tree(0o755, &.{.{ .file = .{ .name = ".tmp", .bytes = "f" } }}) },
        .{ ".tmp", try c.tree(0o755, &.{.{ .link = .{ .name = ".tmp", .target = "nowhere" } }}) },
    };
    for (holding) |h| {
        try t.expectError(error.WritableReserved, c.run(try scriptsRequest(c, "node", &.{}, h[1])));
        const want = try std.fmt.allocPrint(c.a(), "the directory `" ++ at ++ "` holds `{s}`, which the sandbox makes there for HOME or TMPDIR", .{h[0]});
        try t.expectEqualStrings(want, c.bridge.why());
        try c.expectScratchEmpty();
    }
    try t.expectError(error.InputMissing, c.run(try scriptsRequest(c, "node", &.{}, @splat(7))));
    try t.expectEqualStrings("the store holds no object of the input `" ++ at ++ "`", c.bridge.why());
    try c.expectScratchEmpty();
    try t.expectEqual(@as(usize, 0), c.calls);
}

test "sandbox bridge: an allocation that fails while a request with a writable directory is run fails it with out of memory, whichever it is, and leaves no run directory" {
    const c = try Case.create();
    defer c.destroy();
    const req = try scriptsRequest(c, "node", &.{"install.js"}, try packageStart(c));
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = k });
        var arena = std.heap.ArenaAllocator.init(failing.allocator());
        defer arena.deinit();
        c.bridge.gpa = failing.allocator();
        if (c.bridge.sandbox().run(arena.allocator(), req)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        try c.expectScratchEmpty();
        testkit.saturateCounters();
    }
    try t.expect(k > 10);
    try c.expectScratchEmpty();
}
