//! The tests of the sandbox bridge (sandbox_bridge.zig). Those that run a command run it in the real sandbox, as the farm's jobs and the
//! public CI's runner give it (`userNamespaces`: where the host refuses a user namespace the test is skipped, saying so): the static
//! program `act` (fixture/act.zig, copied to BUILDRULES_TEST_WORK by the BUCK file's `data`) is an input of the action and does what its
//! command line says. The others run the bridge's own code against a runner of their own (`Case.bridge.runner`), which makes the outputs a
//! command would and says how it ended, so each state the sandbox reports and each refusal is driven here. What a store or an
//! allocation that fails does, and the failures of the file system, are sandbox_bridge_fail_test.zig's; `Case` and the checks both use
//! are sandbox_bridge_kit_test.zig's.

const std = @import("std");
const builtin = @import("builtin");
const t = std.testing;
const Allocator = std.mem.Allocator;
const sandbox_bridge = @import("sandbox_bridge.zig");
const testkit = @import("testkit.zig");
const Bridge = sandbox_bridge.Bridge;
const job = @import("job");
const executor = job.executor;
const sb = @import("sandbox");
const store_mod = @import("store");
const tstr = store_mod.tstr;
const records = store_mod.records;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const kit = @import("sandbox_bridge_kit_test.zig");

const Out = kit.Out;
const Pair = kit.Pair;
const file = kit.file;
const dir = kit.dir;
const either = kit.either;
const linuxOnly = kit.linuxOnly;
const Case = kit.Case;
const fail = kit.fail;
const dirOf = kit.dirOf;
const linkOf = kit.linkOf;
const entry = kit.entry;
const expectMissing = kit.expectMissing;
const expectFile = kit.expectFile;
const expectOutputs = kit.expectOutputs;
const expectStatus = kit.expectStatus;
const writeOutputs = kit.writeOutputs;
const writeKinds = kit.writeKinds;
const notSuperuser = kit.notSuperuser;
const chmodPath = kit.chmodPath;

// ---------------------------------------------------------------------------------------------------------------------------------
// The real sandbox.

test "sandbox bridge: a command reads a file, a directory and a link of its inputs and writes a file and a directory, which come back (defect: an input not laid out or an output not read)" {
    const c = try Case.real();
    defer c.destroy();
    const sub = try c.tree(0o755, &.{.{ .file = .{ .name = "c.txt", .bytes = "sea" } }});
    const data = try c.tree(0o755, &.{
        .{ .file = .{ .name = "b.txt", .bytes = "bee" } },
        .{ .link = .{ .name = "l", .target = "b.txt" } },
        .{ .dir = .{ .name = "sub", .digest = sub } },
    });
    const inputs = [_]executor.Input{ try c.actIn(), try c.fileIn("data/in.txt", 0o644, "hello\n"), Case.dirIn("data/dir", data) };
    const outputs = [_]Out{ file("out/dir/res.txt"), dir("out/dir/tree"), either("out/dir/either") };
    const argv = try c.commands(&.{
        &.{ "copy", "/project/data/in.txt", "/project/out/dir/res.txt" },
        &.{ "chmod", "/project/out/dir/res.txt", "600" },
        &.{ "mkdir", "/project/out/dir/tree" },
        &.{ "write", "/project/out/dir/tree/a.txt", "A" },
        &.{ "chmod", "/project/out/dir/tree/a.txt", "700" },
        &.{ "symlink", "a.txt", "/project/out/dir/tree/l" },
        &.{ "mkdir", "/project/out/dir/tree/sub" },
        &.{ "write", "/project/out/dir/tree/sub/b.txt", "B" },
        &.{ "copy", "/project/data/dir/l", "/project/out/dir/either" },
        &.{ "ls", "/project/data/dir" },
        &.{ "cat", "/project/data/dir/sub/c.txt" },
    });
    const done = try c.run(c.request(argv, &inputs, &outputs));
    try expectStatus(.{ .exited = 0 }, done);
    try t.expectEqualStrings("", done.stderr);
    try t.expectEqualStrings("b.txt\nl\nsub\nsea", done.stdout);
    try expectOutputs(done, 3);
    // The mode is the executable bit: a command's umask is not in the digest of what it wrote.
    try expectFile("hello\n", 0o644, done.outputs[0]);
    const tree = done.outputs[1];
    try t.expectEqual(@as(usize, 3), (try dirOf(tree)).len);
    try expectFile("A", 0o755, try entry(tree, "a.txt"));
    try t.expectEqualStrings("a.txt", try linkOf(try entry(tree, "l")));
    try expectFile("B", 0o644, try entry(try entry(tree, "sub"), "b.txt"));
    try expectFile("bee", 0o644, done.outputs[2]);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a command that exits nonzero gives its status and logs and no output, and its run directory is removed (defect: outputs of a failed run kept, a run directory left behind)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    const argv = try c.commands(&.{ &.{ "write", "/project/out/x", "X" }, &.{ "echo", "OUT", "ERR", "3" } });
    const done = try c.run(c.request(argv, &inputs, &.{file("out/x")}));
    try expectStatus(.{ .exited = 3 }, done);
    try t.expectEqualStrings("OUT", done.stdout);
    try t.expectEqualStrings("ERR", done.stderr);
    try expectOutputs(done, 1);
    try expectMissing(done.outputs[0]);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a command ended by a signal gives the signal (defect: a signal read as an exit code)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    const done = try c.run(c.request(try c.commands(&.{&.{"kill"}}), &inputs, &.{file("out/x")}));
    try expectStatus(.{ .signaled = 9 }, done);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a run the sandbox ends as timed out gives that status, no output and the request's timeout as the spec's, in nanoseconds (defect: a timeout passed in seconds as nanoseconds, a timed out run read as an exit)" {
    const c = try Case.create();
    defer c.destroy();
    c.status = .timed_out;
    c.states = &.{.present};
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    var req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/x")});
    const seconds: u32 = 7;
    req.timeout_seconds = seconds;
    const done = try c.run(req);
    try expectStatus(.timed_out, done);
    try expectOutputs(done, 1);
    try expectMissing(done.outputs[0]);
    const spec = try c.specOf();
    try t.expectEqual(@as(?u64, @as(u64, seconds) * std.time.ns_per_s), spec.timeout_ns);
    try c.expectScratchEmpty();
    // A timeout that is the largest the request can say does not overflow into a shorter one.
    req.timeout_seconds = std.math.maxInt(u32);
    _ = try c.run(req);
    try t.expectEqual(@as(?u64, @as(u64, std.math.maxInt(u32)) * std.time.ns_per_s), (try c.specOf()).timeout_ns);
}

test "sandbox bridge: HOME and TMPDIR of the request are dropped, the sandbox sets them, and the command starts in the project's root (defect: a request's HOME reaching the command)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    var req = c.request(try c.commands(&.{ &.{"env"}, &.{"cwd"} }), &inputs, &.{file("out/dir/x")});
    req.env = &[_]Pair{ .{ .key = "HOME", .value = "/evil" }, .{ .key = "A", .value = "1" }, .{ .key = "TMPDIR", .value = "/evil" } };
    const done = try c.run(req);
    try expectStatus(.{ .exited = 0 }, done);
    try t.expectEqualStrings("A=1\nHOME=/project/out/dir/.home\nTMPDIR=/project/out/dir/.tmp\n/project\n", done.stdout);
}

test "sandbox bridge: a command whose request names a working directory starts in it, below the project's root, so a relative path of its environment resolves from there (defect: every command started at the root, an npm script's relative PATH read from the wrong directory)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    var req = c.request(try c.commands(&.{&.{"cwd"}}), &inputs, &.{file("out/dir/x")});
    req.cwd = "out/dir";
    const done = try c.run(req);
    try expectStatus(.{ .exited = 0 }, done);
    try t.expectEqualStrings("/project/out/dir\n", done.stdout);
}

test "sandbox bridge: an output declared either way that is a directory is read as a directory, and one declared a file or a directory that is the other is missing (defect: a directory output of no declared type refused)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    const argv = try c.commands(&.{
        &.{ "mkdir", "/project/out/d" },
        &.{ "write", "/project/out/d/f", "F" },
        &.{ "mkdir", "/project/out/e" },
        &.{ "write", "/project/out/g", "G" },
        &.{ "symlink", "f", "/project/out/h" },
    });
    const outputs = [_]Out{ either("out/d"), file("out/e"), dir("out/g"), either("out/h") };
    const done = try c.run(c.request(argv, &inputs, &outputs));
    try expectStatus(.{ .exited = 0 }, done);
    try expectOutputs(done, 4);
    try expectFile("F", 0o644, try entry(done.outputs[0], "f"));
    try expectMissing(done.outputs[1]);
    try expectMissing(done.outputs[2]);
    // A link that stays in the outputs directory is the output of a declaration that allows one, its text.
    try t.expectEqualStrings("f", try linkOf(done.outputs[3]));
    try c.expectScratchEmpty();
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The bridge's own code, over a runner of the test's.

fn inspectLayout(c: *Case, spec: sb.Spec, _: std.fs.Dir) anyerror!void {
    const cwd = std.fs.cwd();
    if (spec.inputs.len != 3) return fail("expected 3 inputs in the spec, found {d}", .{spec.inputs.len});
    // The executable bit, and the owner's read bit even of a file recorded unreadable.
    const exe = try cwd.statFile(spec.inputs[0].source);
    try t.expect(exe.mode & 0o100 != 0);
    try t.expectEqualStrings("bin", try cwd.readFileAlloc(c.a(), spec.inputs[0].source, 100));
    const plain = try cwd.statFile(spec.inputs[1].source);
    try t.expect(plain.mode & 0o111 == 0);
    try t.expect(plain.mode & 0o400 != 0);
    try t.expectEqualStrings("txt", try cwd.readFileAlloc(c.a(), spec.inputs[1].source, 100));
    // A directory is its record: files with their bytes, a link as a link, directories with the record's permissions and the owner's bits.
    const top = spec.inputs[2].source;
    try t.expectEqualStrings("x", try cwd.readFileAlloc(c.a(), try std.fs.path.join(c.a(), &.{ top, "x" }), 100));
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("x", try cwd.readLink(try std.fs.path.join(c.a(), &.{ top, "l" }), &buf));
    const nested = try cwd.statFile(try std.fs.path.join(c.a(), &.{ top, "n" }));
    try t.expectEqual(@as(std.fs.File.Mode, 0o755), nested.mode & 0o777);
    const top_stat = try cwd.statFile(top);
    try t.expectEqual(@as(std.fs.File.Mode, 0o700), top_stat.mode & 0o777);
    try t.expectEqualStrings("deep", try cwd.readFileAlloc(c.a(), try std.fs.path.join(c.a(), &.{ top, "n", "y" }), 100));
}

test "sandbox bridge: each input is laid out at its source with its bytes, links and permissions, and the spec names it below the project's root (defect: a file with no execute bit, a link made a copy, a read-only directory that cannot be removed)" {
    const c = try Case.create();
    defer c.destroy();
    const nested = try c.tree(0o555, &.{.{ .file = .{ .name = "y", .bytes = "deep" } }});
    const top = try c.tree(0o500, &.{
        .{ .file = .{ .name = "x", .bytes = "x" } },
        .{ .link = .{ .name = "l", .target = "x" } },
        .{ .dir = .{ .name = "n", .digest = nested } },
    });
    c.make = inspectLayout;
    const inputs = [_]executor.Input{
        try c.fileIn("tools/act", 0o755, "bin"),
        try c.fileIn("data/in.txt", 0o200, "txt"),
        Case.dirIn("data/dir", top),
    };
    const done = try c.run(c.request(&.{ "tools/act", "x" }, &inputs, &.{file("out/x")}));
    try expectStatus(.{ .exited = 0 }, done);
    try c.expectScratchEmpty();
    const spec = try c.specOf();
    try t.expectEqual(@as(usize, 3), spec.inputs.len);
    const run_dir = std.fs.path.dirname(spec.dir) orelse return fail("the sandbox directory `{s}` has no parent", .{spec.dir});
    try t.expectEqualStrings(c.scratch, std.fs.path.dirname(run_dir) orelse return fail("the run directory `{s}` has no parent", .{run_dir}));
    try t.expect(std.mem.startsWith(u8, std.fs.path.basename(run_dir), "run-"));
    try t.expectEqualStrings("sb", std.fs.path.basename(spec.dir));
    const want = [_]struct { []const u8, []const u8, sb.spec.InputKind }{
        .{ "/project/tools/act", "tools/act", .executable },
        .{ "/project/data/in.txt", "data/in.txt", .file },
        .{ "/project/data/dir", "data/dir", .directory },
    };
    for (want, spec.inputs) |w, in| {
        try t.expectEqualStrings(w[0], in.path);
        try t.expectEqualStrings(try std.fs.path.join(c.a(), &.{ run_dir, "in", w[1] }), in.source);
        try t.expectEqual(w[2], in.kind);
    }
}

test "sandbox bridge: the spec holds the command at an absolute path, the request's environment but HOME and TMPDIR, the outputs below the deepest common directory and the timeout (defect: a relative argv[0], a reserved variable passed on, outputs named from the project's root)" {
    const c = try Case.create();
    defer c.destroy();
    const tools = try c.tree(0o755, &.{});
    const inputs = [_]executor.Input{ try c.fileIn("tools/act", 0o755, "bin"), Case.dirIn("tools/dir", tools) };
    var req = c.request(&.{ "tools/dir/bin/cc", "-c", "x" }, &inputs, &.{ file("a/b/o1"), dir("a/b/c/o2") });
    req.env = &[_]Pair{ .{ .key = "A", .value = "1" }, .{ .key = "HOME", .value = "/h" }, .{ .key = "TMPDIR", .value = "/t" }, .{ .key = "B", .value = "" } };
    req.timeout_seconds = 5;
    _ = try c.run(req);
    const spec = try c.specOf();
    try t.expectEqual(@as(usize, 3), spec.argv.len);
    try t.expectEqualStrings("/project/tools/dir/bin/cc", spec.argv[0]);
    try t.expectEqualStrings("-c", spec.argv[1]);
    try t.expectEqualStrings("x", spec.argv[2]);
    try t.expectEqual(@as(usize, 2), spec.env.len);
    try t.expectEqualStrings("A", spec.env[0].name);
    try t.expectEqualStrings("1", spec.env[0].value);
    try t.expectEqualStrings("B", spec.env[1].name);
    try t.expectEqualStrings("", spec.env[1].value);
    try t.expectEqualStrings("/project/a/b", spec.out_path);
    try t.expectEqualStrings("/project", spec.cwd);
    try t.expectEqual(@as(?u64, 5 * std.time.ns_per_s), spec.timeout_ns);
    try t.expectEqual(@as(usize, 2), spec.outputs.len);
    try t.expectEqualStrings("o1", spec.outputs[0].path);
    try t.expectEqual(sb.spec.OutputKind.file, spec.outputs[0].kind);
    try t.expectEqualStrings("c/o2", spec.outputs[1].path);
    try t.expectEqual(sb.spec.OutputKind.directory, spec.outputs[1].kind);
    // With no timeout the sandbox has none, and an absolute command that is an input is accepted.
    req.timeout_seconds = null;
    req.argv = &.{"/project/tools/act"};
    _ = try c.run(req);
    const again = try c.specOf();
    try t.expectEqual(@as(?u64, null), again.timeout_ns);
    try t.expectEqual(@as(usize, 1), again.argv.len);
    try t.expectEqualStrings("/project/tools/act", again.argv[0]);
}

test "sandbox bridge: the spec starts the command in the request's working directory below the project's root, and at the root when it names none (defect: Request.cwd dropped)" {
    const c = try Case.create();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.fileIn("tools/act", 0o755, "bin")};
    var req = c.request(&.{"tools/act"}, &inputs, &.{file("out/o")});
    req.cwd = "pkg/sub";
    _ = try c.run(req);
    try t.expectEqualStrings("/project/pkg/sub", (try c.specOf()).cwd);
    req.cwd = "";
    _ = try c.run(req);
    try t.expectEqualStrings("/project", (try c.specOf()).cwd);
}

test "sandbox bridge: a working directory that is not a path below the project's root is refused naming it, and nothing runs (defect: a command started above the root, or at a path in two spellings)" {
    const c = try Case.create();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.fileIn("tools/act", 0o755, "bin")};
    for ([_][]const u8{ "../up", "/abs", "a//b", "a/" }) |bad| {
        var req = c.request(&.{"tools/act"}, &inputs, &.{file("out/o")});
        req.cwd = bad;
        try c.expectRefused(error.CwdBad, try std.fmt.allocPrint(c.a(), "the working directory `{s}` is not a path below the project's root in its one spelling", .{bad}), req);
    }
}

test "sandbox bridge: a request that writes a directory of an input from what it holds (npm_scripts) is refused naming the directory, and nothing is laid out or run (defect: an install script run in an empty directory, or its package's files lost)" {
    const c = try Case.create();
    defer c.destroy();
    const pkg = try c.tree(0o755, &.{.{ .file = .{ .name = "package.json", .bytes = "{}" } }});
    const inputs = [_]executor.Input{ try c.fileIn("tools/act", 0o755, "bin"), Case.dirIn("tree", pkg) };
    var req = c.request(&.{"tools/act"}, &inputs, &.{dir("tree/node_modules/a")});
    req.cwd = "tree/node_modules/a";
    req.writable = .{ .at = "tree/node_modules/a", .start = pkg };
    try c.expectRefused(
        error.WritableUnsupported,
        "the action writes the directory `tree/node_modules/a` of an input, starting from what it holds (npm_scripts); the sandbox makes its " ++
            "one writable directory empty and refuses one inside an input, so it runs here once engine/sandbox can start that directory from a tree",
        req,
    );
}

test "sandbox bridge: the output directory is the parent of one output and what the parents of several share (defect: an output directory above or below the outputs, which an input could then be in)" {
    const Probe = struct { paths: []const []const u8, want: []const u8 };
    const cases = [_]Probe{
        .{ .paths = &.{"a/b/o"}, .want = "a/b" },
        .{ .paths = &.{"o"}, .want = "" },
        .{ .paths = &.{ "a/b/x", "a/b/y" }, .want = "a/b" },
        .{ .paths = &.{ "a/b/x", "a/b/c/y" }, .want = "a/b" },
        .{ .paths = &.{ "a/b/c/y", "a/b/x" }, .want = "a/b" },
        .{ .paths = &.{ "a/bc/x", "a/b/y" }, .want = "a" },
        .{ .paths = &.{ "a/b/x", "z/y" }, .want = "" },
        .{ .paths = &.{ "x", "a/b/y" }, .want = "" },
    };
    for (cases) |k| {
        var outs: [4]Out = undefined;
        for (k.paths, 0..) |p, i| outs[i] = file(p);
        const req: executor.Request = .{ .argv = &.{}, .env = &.{}, .inputs = &.{}, .tools = &.{}, .outputs = outs[0..k.paths.len], .timeout_seconds = null };
        try t.expectEqualStrings(k.want, sandbox_bridge.outputDir(req));
    }
}

test "sandbox bridge: an input inside the outputs directory or holding it, or any input when an output is at the project's root, is refused naming it and the directory (defect: the sandbox's own refusal, which names neither, or an input hidden by the outputs directory)" {
    const c = try Case.create();
    defer c.destroy();
    const empty = try c.tree(0o755, &.{});
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const message = "the input `{s}` is inside the outputs directory `{s}` or holds it, and the sandbox mounts its inputs read-only apart from it: write the action's outputs to a directory of their own";
    const inside = [_]executor.Input{ tool, try c.fileIn("out/dir/in.txt", 0o644, "in") };
    try c.expectRefused(error.InputInOutputDir, try std.fmt.allocPrint(c.a(), message, .{ "out/dir/in.txt", "out/dir" }), c.request(&.{"tools/act"}, &inside, &.{file("out/dir/o")}));
    const holding = [_]executor.Input{ tool, Case.dirIn("out", empty) };
    try c.expectRefused(error.InputInOutputDir, try std.fmt.allocPrint(c.a(), message, .{ "out", "out/dir" }), c.request(&.{"tools/act"}, &holding, &.{file("out/dir/o")}));
    const same = [_]executor.Input{ tool, Case.dirIn("out/dir", empty) };
    try c.expectRefused(error.InputInOutputDir, try std.fmt.allocPrint(c.a(), message, .{ "out/dir", "out/dir" }), c.request(&.{"tools/act"}, &same, &.{file("out/dir/o")}));
    // An output at the project's root makes the root the outputs directory, which holds every input.
    try c.expectRefused(error.InputInOutputDir, try std.fmt.allocPrint(c.a(), message, .{ "tools/act", "." }), c.request(&.{"tools/act"}, &.{tool}, &.{file("o")}));
    // Beside it, and in a directory whose name only starts with its name, is not inside.
    c.states = &.{.missing};
    const beside = [_]executor.Input{ tool, try c.fileIn("out/dirs/in.txt", 0o644, "in"), try c.fileIn("out/dir.txt", 0o644, "in") };
    _ = try c.run(c.request(&.{"tools/act"}, &beside, &.{file("out/dir/o")}));
    try t.expectEqual(@as(usize, 1), c.calls);
}

test "sandbox bridge: an input that is a symbolic link is refused by name (defect: a link followed or mounted as if it were a file)" {
    const c = try Case.create();
    defer c.destroy();
    const link: executor.Input = .{ .path = "data/l", .mode = 0o777, .what = .{ .symlink = "x" } };
    try c.expectRefused(
        error.InputIsSymlink,
        "the input `data/l` is a symbolic link, and the sandbox mounts files and directories",
        c.request(&.{"tools/act"}, &.{ try c.fileIn("tools/act", 0o755, "bin"), link }, &.{file("out/o")}),
    );
}

test "sandbox bridge: a command that is not an input, nor below a directory input, is refused naming it (defect: a run that fails at exec in the sandbox with a status the person cannot read)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const inputs = [_]executor.Input{tool};
    const message = "the command `{s}` is not an input of the action, nor below a directory input";
    for ([_][]const u8{ "/bin/true", "/project/other", "tools/other", "/project", "/projects/tools/act", "tools/ac", "act" }) |argv0| {
        try c.expectRefused(error.ArgvNotInput, try std.fmt.allocPrint(c.a(), message, .{argv0}), c.request(&.{argv0}, &inputs, &.{file("out/o")}));
    }
    // A name too long for the message the bridge keeps is said so, and still refused.
    const long = try c.a().alloc(u8, 2000);
    @memset(long, 'x');
    try c.expectRefused(error.ArgvNotInput, "(the message is longer than the bridge keeps)", c.request(&.{long}, &inputs, &.{file("out/o")}));
}

test "sandbox bridge: an action with no command, no output or a path that is not below the project's root is refused (defect: an index past an empty list, a run with nowhere to write)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    try c.expectRefused(error.NoCommand, "the action has no command", c.request(&.{}, &.{tool}, &.{file("out/o")}));
    try c.expectRefused(error.NoOutputs, "the action declares no output", c.request(&.{"tools/act"}, &.{tool}, &.{}));
    const up = try c.fileIn("../x", 0o644, "x");
    try c.expectRefused(error.InputPathBad, "the input `../x` is not a path below the project's root in its one spelling", c.request(&.{"tools/act"}, &.{ tool, up }, &.{file("out/o")}));
    const twice = try c.fileIn("a//b", 0o644, "x");
    try c.expectRefused(error.InputPathBad, "the input `a//b` is not a path below the project's root in its one spelling", c.request(&.{"tools/act"}, &.{ tool, twice }, &.{file("out/o")}));
}

test "sandbox bridge: a scratch directory or a project's root that is not absolute is refused (defect: run directories made below the working directory)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")});
    c.bridge.scratch = "scratch";
    try t.expectError(error.ScratchNotAbsolute, c.run(req));
    try t.expectEqualStrings("the scratch directory `scratch` is not an absolute path", c.bridge.why());
    c.bridge.scratch = c.scratch;
    for ([_][]const u8{ "project", "/", "/project/", "/a/../b" }) |bad| {
        c.bridge.project_root = bad;
        try t.expectError(error.ProjectRootNotAbsolute, c.run(req));
        try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "the project's root `{s}` is not an absolute path in its one spelling", .{bad}), c.bridge.why());
    }
    try t.expectEqual(@as(usize, 0), c.calls);
}

test "sandbox bridge: what the sandbox's own check refuses is refused before anything is laid out, naming the input or the output (defect: a refusal after a toolchain was copied, or one that names nothing)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const empty = try c.tree(0o755, &.{});
    try c.expectRefused(
        error.SandboxRefused,
        "the sandbox refuses the action: input_overlaps_input (`data/x`)",
        c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data", empty), try c.fileIn("data/x", 0o644, "x") }, &.{file("out/o")}),
    );
    try c.expectRefused(
        error.SandboxRefused,
        "the sandbox refuses the action: output_path_reserved (`out/.home`)",
        c.request(&.{"tools/act"}, &.{tool}, &.{ file("out/o"), file("out/.home") }),
    );
}

test "sandbox bridge: a failure of the sandbox is given with what it says, and its run directory is removed (defect: a failure that names nothing, a directory left for the next run)" {
    const c = try Case.create();
    defer c.destroy();
    c.err = error.RunFailed;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    try t.expectError(error.RunFailed, c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")})));
    try t.expectEqual(@as(usize, 1), c.calls);
    try c.expectScratchEmpty();
    // The system's own sandbox names its call: a directory that exists is the first thing it refuses.
    const spec: sb.Spec = .{ .argv = &.{"/bin/x"}, .dir = c.scratch };
    try c.tmp.dir.makePath("scratch");
    try t.expectError(error.RunFailed, sandbox_bridge.kernel(&c.bridge, c.a(), spec));
    try t.expect(std.mem.startsWith(u8, c.bridge.why(), "the sandbox failed: RunFailed "));
}

test "sandbox bridge: the outputs of a run are read for a state the sandbox calls present, and any other state is missing (defect: a link out of the outputs directory, a device or a missing file read as an output)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeOutputs;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const outputs = [_]Out{ file("out/f"), file("out/m"), file("out/w"), file("out/e"), file("out/s"), file("out/t") };
    c.states = &.{ .present, .missing, .wrong_kind, .escapes, .special, .too_deep };
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs));
    try t.expectEqualStrings("out", done.stdout);
    try t.expectEqualStrings("err", done.stderr);
    try expectOutputs(done, 6);
    try expectFile("F", 0o644, done.outputs[0]);
    for (done.outputs[1..]) |o| try expectMissing(o);
    // A run that did not exit 0 reads none, whatever the states say, and its status is mapped as the sandbox's.
    c.states = &.{};
    c.status = .{ .signaled = 11 };
    try expectStatus(.{ .signaled = 11 }, try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs)));
    c.status = .timed_out;
    const late = try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs));
    try expectStatus(.timed_out, late);
    try expectOutputs(late, 6);
    for (late.outputs) |o| try expectMissing(o);
}

test "sandbox bridge: an output the sandbox judged for another kind is read by what it is, a link that leaves it, a fifo or a name too deep an entry that is missing (defect: a link out of an output followed or stored, a fifo opened and waited on)" {
    try linuxOnly("making a fifo for the output to hold");
    const c = try Case.create();
    defer c.destroy();
    c.make = writeKinds;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const outputs = [_]Out{ either("out/d"), either("out/lnk"), either("out/esc"), either("out/plain") };
    c.states = &.{ .wrong_kind, .wrong_kind, .wrong_kind, .wrong_kind };
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs));
    try expectOutputs(done, 4);
    const d = done.outputs[0];
    try t.expectEqual(@as(usize, 6), (try dirOf(d)).len);
    try expectFile("ok", 0o644, try entry(d, "ok"));
    try t.expectEqualStrings("ok", try linkOf(try entry(d, "stays")));
    try expectMissing(try entry(d, "leaves"));
    try expectMissing(try entry(d, "absolute"));
    try expectMissing(try entry(d, "fifo"));
    const sub = try entry(d, "sub");
    try t.expectEqualStrings("../ok", try linkOf(try entry(sub, "up")));
    try expectMissing(try entry(sub, "out"));
    // A link at the output's own path is its text when it stays in the outputs directory, and missing when it leaves.
    try t.expectEqualStrings("d/ok", try linkOf(done.outputs[1]));
    try expectMissing(done.outputs[2]);
    // A file the sandbox found wrong for a kind it was not told is read as it is.
    try expectFile("p", 0o644, done.outputs[3]);
    // Declared a file or a directory, the same state is not read.
    const exact = [_]Out{ file("out/d"), dir("out/plain") };
    c.states = &.{ .wrong_kind, .wrong_kind };
    const wrong = try c.run(c.request(&.{"tools/act"}, &.{tool}, &exact));
    try expectOutputs(wrong, 2);
    for (wrong.outputs) |o| try expectMissing(o);
}

fn writeDeep(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    var path: std.ArrayList(u8) = .empty;
    defer path.deinit(t.allocator);
    try path.appendSlice(t.allocator, "d");
    for (0..sb.outputs.max_depth + 3) |_| try path.appendSlice(t.allocator, "/d");
    try out.makePath(path.items);
}

test "sandbox bridge: a directory output nested deeper than the sandbox walks is cut where it is too deep, not followed to the bottom (defect: a stack of a recursion that no depth bounds)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeDeep;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    c.states = &.{.wrong_kind};
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &.{either("out/d")}));
    try expectOutputs(done, 1);
    var levels: usize = 0;
    var at = done.outputs[0];
    while (at == .directory and at.directory.entries.len == 1) : (levels += 1) at = at.directory.entries[0].node;
    try t.expect(at == .missing);
    try t.expectEqual(sb.outputs.max_depth + 1, levels);
}

fn writeLocked(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.makePath("ro/inner");
    try out.writeFile(.{ .sub_path = "ro/inner/f", .data = "f" });
    try out.makeDir("shut");
    try out.writeFile(.{ .sub_path = "shut/f", .data = "f" });
    try out.symLink("shut", "ro/link", .{});
    var inner = try out.openDir("ro/inner", .{ .iterate = true });
    defer inner.close();
    try inner.chmod(0o500);
    var ro = try out.openDir("ro", .{ .iterate = true });
    defer ro.close();
    try ro.chmod(0o500);
    var shut = try out.openDir("shut", .{ .iterate = true });
    defer shut.close();
    try shut.chmod(0o000);
}

test "sandbox bridge: a run directory is removed although the command left directories it cannot be removed from (defect: a read-only tree copied by a command left in the scratch directory for good)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeLocked;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    _ = try c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/f")}));
    try c.expectScratchEmpty();
}

test "sandbox bridge: removing a run whose sandbox directory has no out directory, or a path too long to name its out directory, still removes the run directory (defect: a run directory left behind when the unlock step cannot start)" {
    const c = try Case.create();
    defer c.destroy();
    try c.tmp.dir.makePath("scratch/run-a/sb");
    try c.tmp.dir.writeFile(.{ .sub_path = "scratch/run-a/f", .data = "f" });
    sandbox_bridge.removeRun(try std.fs.path.join(c.a(), &.{ c.scratch, "run-a" }), try std.fs.path.join(c.a(), &.{ c.scratch, "run-a", "sb" }), 4096);
    try c.expectScratchEmpty();
    try c.tmp.dir.makePath("scratch/run-b/sb/out");
    try c.tmp.dir.writeFile(.{ .sub_path = "scratch/run-b/sb/out/f", .data = "f" });
    const long = try c.a().alloc(u8, std.fs.max_path_bytes + 16);
    @memset(long, 'x');
    sandbox_bridge.removeRun(try std.fs.path.join(c.a(), &.{ c.scratch, "run-b" }), long, 4096);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a directory the owner cannot make usable is left, and the run directory goes once it can be (defect: a failed permission change ending the removal of the other directories, or removing what it could not enter)" {
    try notSuperuser();
    const c = try Case.create();
    defer c.destroy();
    try c.tmp.dir.makePath("scratch/run-c/sb/out/c");
    try c.tmp.dir.writeFile(.{ .sub_path = "scratch/run-c/sb/out/c/f", .data = "f" });
    const run_dir = try std.fs.path.join(c.a(), &.{ c.scratch, "run-c" });
    const sandbox_dir = try std.fs.path.join(c.a(), &.{ run_dir, "sb" });
    const out_dir = try std.fs.path.join(c.a(), &.{ sandbox_dir, "out" });
    // The outputs directory can be read but not searched, so the permissions of the directory in it cannot be changed.
    try chmodPath(out_dir, 0o400);
    sandbox_bridge.removeRun(run_dir, sandbox_dir, 4096);
    try t.expectEqualStrings(run_dir, try c.onlyRun());
    try chmodPath(out_dir, 0o700);
    sandbox_bridge.removeRun(run_dir, sandbox_dir, 4096);
    try c.expectScratchEmpty();
}

fn writeNested(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.makePath("a/b/c/locked");
    try out.writeFile(.{ .sub_path = "a/b/c/locked/f", .data = "f" });
    var locked = try out.openDir("a/b/c/locked", .{ .iterate = true });
    defer locked.close();
    try locked.chmod(0o500);
}

test "sandbox bridge: the removal of a run makes usable the directories down to its depth bound and no further (defect: a bound off by one level, a walk with no bound)" {
    try notSuperuser();
    const c = try Case.create();
    defer c.destroy();
    c.make = writeNested;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/f")});
    // The locked directory is an entry of the directory the walk reaches at depth 3 (out is 0, then a, b, c): bound 2 stops before it.
    c.bridge.max_unlock_depth = 2;
    _ = try c.run(req);
    const left = try c.onlyRun();
    try chmodPath(try std.fs.path.join(c.a(), &.{ left, "sb/out/a/b/c/locked" }), 0o700);
    try std.fs.cwd().deleteTree(left);
    try c.expectScratchEmpty();
    // Bound 3 reaches it.
    c.bridge.max_unlock_depth = 3;
    _ = try c.run(req);
    try c.expectScratchEmpty();
}
