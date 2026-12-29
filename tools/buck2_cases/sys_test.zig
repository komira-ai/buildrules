//! The real machine: a directory read as a tree, a missing one refused, the report written into its directory, and a
//! report that cannot be written refused; the Linux sandbox of the harness's builds over the staged toolbox, on a machine that lets an
//! unprivileged process make a user namespace (a farm job may; elsewhere those tests are skipped, saying why).

const std = @import("std");
const t = std.testing;
const sys = @import("sys.zig");
const tree = @import("testdata").tree;

/// The absolute path of `sub` in the test's own temporary directory (`.` for the directory itself).
fn pathIn(a: std.mem.Allocator, tmp: std.testing.TmpDir, sub: []const u8) ![]const u8 {
    return std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "."), sub });
}

test "a directory opens as a tree whose files read back; a missing one is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("d/sub");
    try tmp.dir.writeFile(.{ .sub_path = "d/sub/.buckconfig", .data = "[cells]\n" });
    const s = sys.real();
    const tr = try s.openTree(s.ctx, a, try pathIn(a, tmp, "d"));
    var f: tree.Failure = .{};
    try t.expectEqualStrings("[cells]\n", try tr.read(a, "sub/.buckconfig", &f));
    const entries = try tr.list(a, "sub", &f);
    try t.expectEqual(@as(usize, 1), entries.len);
    try t.expectEqualStrings(".buckconfig", entries[0].name);
    try t.expectError(error.FileNotFound, s.openTree(s.ctx, a, try pathIn(a, tmp, "missing")));
}

test "a directory opens only when the tree can be allocated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = 0 });
    const s = sys.real();
    try t.expectError(error.OutOfMemory, s.openTree(s.ctx, failing.allocator(), try pathIn(arena.allocator(), tmp, ".")));
}

test "the report is written into its existing directory; a missing directory, a file in the way or a directory at the path is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const s = sys.real();
    try s.writeFile(s.ctx, try pathIn(a, tmp, "report.txt"), "cases 1/1 excluded 0\n");
    try t.expectEqualStrings("cases 1/1 excluded 0\n", try tmp.dir.readFileAlloc(a, "report.txt", 1 << 10));
    try t.expectError(error.FileNotFound, s.writeFile(s.ctx, try pathIn(a, tmp, "out/report.txt"), ""));
    try t.expectError(error.NotDir, s.writeFile(s.ctx, try pathIn(a, tmp, "report.txt/x"), ""));
    try tmp.dir.makePath("out");
    try t.expectError(error.IsDir, s.writeFile(s.ctx, try pathIn(a, tmp, "out"), ""));
}

const testdata = @import("testdata");
const linux_sandbox = @import("linux_sandbox.zig");
const executor = testdata.executor;
const store = testdata.store;
const tstr = store.tstr;

fn no() bool {
    return false;
}

test "a machine without unprivileged user namespaces has no Linux sandbox, and the scratch directory, a declared output of the run, is made all the same (defect: Buck2's required output missing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try t.expectError(error.NoUserNamespaces, sys.linuxWith(a, "toolbox", try pathIn(a, tmp, "scratch"), no));
    var scratch = try tmp.dir.openDir("scratch", .{ .iterate = true });
    defer scratch.close();
    var it = scratch.iterate();
    try t.expectEqual(@as(?std.fs.Dir.Entry, null), try it.next());
}

test "the program over the real machine leaves its scratch directory in place, empty, whether or not the machine has user namespaces, for a group with no build case (defect: Buck2's required output missing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("vendored");
    try tmp.dir.writeFile(.{ .sub_path = "vendored/PINS.tsv", .data = "# file\tupstream\tcommit\tsha256\tsize\n" });
    try tmp.dir.makePath("tables");
    try tmp.dir.writeFile(.{ .sub_path = "tables/cases.tsv", .data = "# id\tdir\targv\tsetup\texit\tstream\tmatch\ttext\tsource\n" });
    try tmp.dir.writeFile(.{ .sub_path = "tables/exclusions.tsv", .data = "# id\tsource\treason\twhy\nx\tx.rs:1\tdaemon-only\tw\n" });
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const argv = [_][]const u8{
        "--vendored", try pathIn(a, tmp, "vendored"),
        "--tables",   try pathIn(a, tmp, "tables"),
        "--group",    "g",
        "--out",      try pathIn(a, tmp, "report.txt"),
        "--toolbox",  try std.fs.path.join(a, &.{ work, "toolbox" }),
        "--scratch",  try pathIn(a, tmp, "scratch"),
    };
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(testdata.exit_pass, testdata.entry(a, t.allocator, &argv, sys.real(), testdata.engine.real(), &err.writer));
    try t.expectEqualStrings("", err.written());
    try t.expectStringEndsWith(try tmp.dir.readFileAlloc(a, "report.txt", 1 << 12), "cases 0/0 excluded 1\n");
    var scratch = try tmp.dir.openDir("scratch", .{ .iterate = true });
    defer scratch.close();
    var it = scratch.iterate();
    try t.expectEqual(@as(?std.fs.Dir.Entry, null), try it.next());
}

test "the executor's status of each status of the sandbox" {
    try t.expectEqual(executor.Status{ .exited = 3 }, linux_sandbox.status(.{ .exited = 3 }));
    try t.expectEqual(executor.Status{ .signaled = 9 }, linux_sandbox.status(.{ .signaled = 9 }));
    try t.expectEqual(@as(executor.Status, .timed_out), linux_sandbox.status(.timed_out));
}

test "an output read back: a link not followed, a directory with its entries, a file with its mode; nothing is missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("d/e");
    try tmp.dir.writeFile(.{ .sub_path = "d/f", .data = "f", .flags = .{ .mode = 0o755 } });
    try tmp.dir.symLink("../f", "d/e/l", .{});
    const d = try linux_sandbox.read(a, try pathIn(a, tmp, "d"));
    try t.expectEqual(@as(usize, 2), d.directory.entries.len);
    for (d.directory.entries) |e| {
        if (std.mem.eql(u8, e.name, "f")) {
            try t.expectEqualStrings("f", e.node.file.bytes);
            try t.expectEqual(@as(u12, 0o755), e.node.file.mode);
        } else {
            try t.expectEqualStrings("e", e.name);
            try t.expectEqualStrings("../f", e.node.directory.entries[0].node.symlink);
        }
    }
    try t.expect(try linux_sandbox.read(a, try pathIn(a, tmp, "missing")) == .missing);
    try t.expectError(error.NotDir, linux_sandbox.read(a, try pathIn(a, tmp, "d/f/x")));
}

/// A store in memory holding the file `a.txt`'s bytes and a directory with a file `f` and a link `l` to it.
const Inputs = struct { m: *testdata.MemoryStore, file: executor.Blob, tool: executor.Blob, dir: tstr.Digest };

fn inputs(a: std.mem.Allocator) !Inputs {
    const m = try a.create(testdata.MemoryStore);
    m.* = .{ .a = a };
    const s = m.store();
    const file = try store.records.put_blob(s, "a bytes\n");
    const tool = try store.records.put_blob(s, "tool bytes");
    const f = try store.records.put_blob(s, "f bytes");
    var fault: tstr.Fault = .{};
    const rec = try tstr.encode(a, .{ .mode = 0o755, .children = &.{
        .{ .file = .{ .name = "f", .mode = 0o644, .size = f.size, .sha256 = f.sha256 } },
        .{ .symlink = .{ .name = "l", .target = "f" } },
    } }, &fault);
    const dir = tstr.digestOf(rec);
    try s.put_create_only(&tstr.keyOf(dir), rec);
    return .{ .m = m, .file = file, .tool = tool, .dir = dir };
}

/// The Linux sandbox over the staged toolbox, its runs below the test's own directory; null (and the test skipped, saying why) on a
/// machine without unprivileged user namespaces.
fn linuxSandbox(a: std.mem.Allocator, tmp: std.testing.TmpDir, s: testdata.ObjectStore) !executor.Sandbox {
    const work = std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK") catch {
        std.debug.print("the test target does not set BUILDRULES_TEST_WORK\n", .{});
        return error.TestEnvMissing;
    };
    const opener = sys.linuxWith(a, try std.fs.path.join(a, &.{ work, "toolbox" }), try pathIn(a, tmp, "scratch"), linux_sandbox.userNamespaces) catch |e| {
        if (e != error.NoUserNamespaces) return e;
        std.debug.print("skipped: this host does not let an unprivileged process make a user namespace, which the Linux sandbox needs (a farm job may) ", .{});
        return error.SkipZigTest;
    };
    return opener.open(opener.ctx, a, s);
}

test "the Linux sandbox: a declared input copied by the toolbox's cp, the output read back with its mode; the run's directory removed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const in = try inputs(a);
    const sb = try linuxSandbox(a, tmp, in.m.store());
    const r = try sb.run(a, .{
        .argv = &.{ "cp", "tool", "buck-out/t/out" },
        .env = &.{ .{ .key = "HOME", .value = "/nope" }, .{ .key = "X", .value = "1" } },
        .inputs = &.{
            .{ .path = "src/a.txt", .mode = 0o644, .what = .{ .file = in.file } },
            .{ .path = "tool", .mode = 0o755, .what = .{ .file = in.tool } },
        },
        .tools = &.{},
        .outputs = &.{ .{ .path = "buck-out/t/out", .type = .file, .content_based = false }, .{ .path = "buck-out/t/none", .type = .file, .content_based = false } },
        .timeout_seconds = 60,
    });
    try t.expectEqualStrings("", r.stderr);
    try t.expectEqual(executor.Status{ .exited = 0 }, r.status);
    try t.expectEqualStrings("tool bytes", r.outputs[0].file.bytes);
    try t.expectEqual(@as(u12, 0o755), r.outputs[0].file.mode);
    try t.expect(r.outputs[1] == .missing);
    var scratch = try tmp.dir.openDir("scratch", .{ .iterate = true });
    defer scratch.close();
    var it = scratch.iterate();
    try t.expectEqual(@as(?std.fs.Dir.Entry, null), try it.next());
}

test "the Linux sandbox: a directory input read through its link, a directory output not made is missing; a file of the host or an input not declared is not there (defect: the sandbox leaks the host's files)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const in = try inputs(a);
    const sb = try linuxSandbox(a, tmp, in.m.store());
    // A directory output the command does not make is missing: as Buck2, the sandbox makes only the directory an output is in.
    const dir = try sb.run(a, .{
        .argv = &.{ "cp", "d/l", "g" },
        .env = &.{},
        .inputs = &.{.{ .path = "d", .mode = 0o755, .what = .{ .directory = in.dir } }},
        .tools = &.{},
        .outputs = &.{ .{ .path = "g", .type = .file, .content_based = false }, .{ .path = "o", .type = .directory, .content_based = false } },
        .timeout_seconds = null,
    });
    try t.expectEqual(executor.Status{ .exited = 0 }, dir.status);
    try t.expectEqualStrings("f bytes", dir.outputs[0].file.bytes);
    try t.expect(dir.outputs[1] == .missing);

    // A file of the host, named by its absolute path, and a file of the store no input declares.
    try tmp.dir.writeFile(.{ .sub_path = "host.txt", .data = "host" });
    const host = try pathIn(a, tmp, "host.txt");
    for ([_][]const u8{ host, "src/a.txt" }) |src| {
        const r = try sb.run(a, .{
            .argv = &.{ "cp", src, "out" },
            .env = &.{},
            .inputs = &.{.{ .path = "tool", .mode = 0o755, .what = .{ .file = in.tool } }},
            .tools = &.{},
            .outputs = &.{.{ .path = "out", .type = .file, .content_based = false }},
            .timeout_seconds = null,
        });
        try t.expectEqual(executor.Status{ .exited = 1 }, r.status);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "cp: cannot stat '{s}': No such file or directory\n", .{src}), r.stderr);
        try t.expect(r.outputs[0] == .missing);
    }
}

test "the Linux sandbox: a program the toolbox lacks exits 127; a spec the sandbox refuses and an input the store lacks are errors" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const in = try inputs(a);
    const sb = try linuxSandbox(a, tmp, in.m.store());
    const none: []const executor.Input = &.{};
    const unknown = try sb.run(a, .{ .argv = &.{ "make", "all" }, .env = &.{}, .inputs = none, .tools = &.{}, .outputs = &.{}, .timeout_seconds = null });
    try t.expectEqual(executor.Status{ .exited = 127 }, unknown.status);
    try t.expectEqualStrings("make: not a program of the sandbox (it has cp, false and true)\n", unknown.stderr);
    // An environment variable whose name holds `=` is a spec the sandbox refuses.
    try t.expectError(error.InvalidSpec, sb.run(a, .{ .argv = &.{"true"}, .env = &.{.{ .key = "A=B", .value = "" }}, .inputs = none, .tools = &.{}, .outputs = &.{}, .timeout_seconds = null }));
    try t.expectError(error.InputMissing, sb.run(a, .{
        .argv = &.{"true"},
        .env = &.{},
        .inputs = &.{.{ .path = "x", .mode = 0o644, .what = .{ .file = .{ .size = 1, .sha256 = @splat(7) } } }},
        .tools = &.{},
        .outputs = &.{},
        .timeout_seconds = null,
    }));
}

const sandbox = @import("sandbox");
const spec = sandbox.spec;

/// What the fake runner below was given, and what it answers: `fail` makes it the runner's error, with a diagnostic.
const Faked = struct {
    var last: ?spec.Spec = null;
    var fail: bool = false;
    var in_bytes: []const u8 = "";
};

/// A runner that runs no process: for the command `cp SRC DST` it copies the input at `/i/SRC` (from where the sandbox wrote it) to
/// `DST` below the outputs directory, and makes each declared directory output with one file `f`; it exits 0, or, for another command,
/// exits 1 and makes nothing. Every output it does not make is missing.
fn fakeRun(_: sandbox.os.Os, a: std.mem.Allocator, s: spec.Spec, diag: *sandbox.linux.Diagnostic) sandbox.linux.Error!spec.Result {
    Faked.last = s;
    if (Faked.fail) {
        diag.* = .{ .call = .{ .what = .clone, .errno = 1 } };
        return error.RunFailed;
    }
    const states = try a.alloc(spec.OutputState, s.outputs.len);
    @memset(states, .missing);
    const copy = s.argv.len >= 3 and std.mem.eql(u8, s.argv[s.argv.len - 3], "cp");
    if (copy) {
        const src = try std.mem.concat(a, u8, &.{ "/i/", s.argv[s.argv.len - 2] });
        for (s.inputs) |in| {
            if (!std.mem.eql(u8, in.path, src)) continue;
            Faked.in_bytes = std.fs.cwd().readFileAlloc(a, in.source, 1 << 20) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.InputUnusable;
        }
        const out_dir = std.fs.path.join(a, &.{ s.dir, "out" }) catch return error.OutOfMemory;
        for (s.outputs, states) |o, *st| {
            const at = std.fs.path.join(a, &.{ out_dir, o.path }) catch return error.OutOfMemory;
            if (o.kind == .directory) {
                std.fs.cwd().makePath(at) catch return error.RunFailed;
                std.fs.cwd().writeFile(.{ .sub_path = try std.mem.concat(a, u8, &.{ at, "/f" }), .data = "f" }) catch return error.RunFailed;
                st.* = .present;
            } else if (std.mem.eql(u8, o.path, s.argv[s.argv.len - 1])) {
                std.fs.cwd().makePath(std.fs.path.dirname(at).?) catch return error.RunFailed;
                std.fs.cwd().writeFile(.{ .sub_path = at, .data = Faked.in_bytes, .flags = .{ .mode = 0o755 } }) catch return error.RunFailed;
                st.* = .present;
            }
        }
    }
    return .{ .status = .{ .exited = if (copy) 0 else 1 }, .stdout = try a.dupe(u8, "out"), .stderr = try a.dupe(u8, ""), .outputs = states };
}

/// The Linux sandbox of the program over `fakeRun`, its runs below the test's own directory.
fn fakeSandbox(a: std.mem.Allocator, tmp: std.testing.TmpDir, s: testdata.ObjectStore) !executor.Sandbox {
    try tmp.dir.makePath("scratch");
    const l = try a.create(linux_sandbox.Linux);
    l.* = .{ .toolbox = "/the/toolbox", .scratch = try pathIn(a, tmp, "scratch"), .runner = &fakeRun };
    const opener = l.opener();
    return opener.open(opener.ctx, a, s);
}

test "the Linux sandbox's spec of a run: the toolbox and each input below /i written from the store with its kind, a link input left to the toolbox, the environment without HOME and TMPDIR, the outputs read back, the run's directory removed (defect: a spec that drops an input or keeps the host's HOME)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const in = try inputs(a);
    const sb = try fakeSandbox(a, tmp, in.m.store());
    Faked.fail = false;
    const r = try sb.run(a, .{
        .argv = &.{ "cp", "src/a.txt", "buck-out/t/out" },
        .env = &.{ .{ .key = "HOME", .value = "/nope" }, .{ .key = "TMPDIR", .value = "/nope" }, .{ .key = "X", .value = "1" } },
        .inputs = &.{
            .{ .path = "src/a.txt", .mode = 0o644, .what = .{ .file = in.file } },
            .{ .path = "tool", .mode = 0o755, .what = .{ .file = in.tool } },
            .{ .path = "d", .mode = 0o755, .what = .{ .directory = in.dir } },
            .{ .path = "ln", .mode = 0o777, .what = .{ .symlink = "tool" } },
        },
        .tools = &.{},
        .outputs = &.{
            .{ .path = "buck-out/t/out", .type = .file, .content_based = false },
            .{ .path = "buck-out/t/dir", .type = .directory, .content_based = false },
            .{ .path = "buck-out/t/none", .type = .file, .content_based = false },
        },
        .timeout_seconds = 60,
    });
    const s = Faked.last.?;
    try t.expectEqualStrings("/toolbox", s.argv[0]);
    try t.expectEqualStrings("cp", s.argv[s.argv.len - 3]);
    try t.expectEqual(@as(usize, 4), s.inputs.len);
    try t.expectEqualStrings("/toolbox", s.inputs[0].path);
    try t.expectEqualStrings("/the/toolbox", s.inputs[0].source);
    try t.expectEqual(spec.InputKind.executable, s.inputs[0].kind);
    try t.expectEqualStrings("/i/src/a.txt", s.inputs[1].path);
    try t.expectEqual(spec.InputKind.file, s.inputs[1].kind);
    try t.expectEqual(spec.InputKind.executable, s.inputs[2].kind);
    try t.expectEqualStrings("/i/d", s.inputs[3].path);
    try t.expectEqual(spec.InputKind.directory, s.inputs[3].kind);
    try t.expectEqual(@as(usize, 1), s.env.len);
    try t.expectEqualStrings("X", s.env[0].name);
    try t.expectEqual(@as(?u64, 60 * std.time.ns_per_s), s.timeout_ns);
    try t.expectEqualStrings(testdata.build.project_root, s.cwd);
    try t.expectEqual(spec.OutputKind.directory, s.outputs[1].kind);
    // The input the command read is the store's bytes, as the sandbox wrote them.
    try t.expectEqualStrings("a bytes\n", Faked.in_bytes);
    try t.expectEqual(executor.Status{ .exited = 0 }, r.status);
    try t.expectEqualStrings("out", r.stdout);
    try t.expectEqualStrings("a bytes\n", r.outputs[0].file.bytes);
    try t.expectEqual(@as(u12, 0o755), r.outputs[0].file.mode);
    try t.expectEqualStrings("f", r.outputs[1].directory.entries[0].name);
    try t.expect(r.outputs[2] == .missing);
    var scratch = try tmp.dir.openDir("scratch", .{ .iterate = true });
    defer scratch.close();
    var it = scratch.iterate();
    try t.expectEqual(@as(?std.fs.Dir.Entry, null), try it.next());

    // A second run, with no timeout and a command that fails: its own directory, no timeout in the spec, nothing made.
    const failed = try sb.run(a, .{ .argv = &.{"false"}, .env = &.{}, .inputs = &.{}, .tools = &.{}, .outputs = &.{.{ .path = "o", .type = .file, .content_based = false }}, .timeout_seconds = null });
    try t.expectEqual(@as(?u64, null), Faked.last.?.timeout_ns);
    try t.expectEqual(executor.Status{ .exited = 1 }, failed.status);
    try t.expect(failed.outputs[0] == .missing);
    try t.expect(std.mem.endsWith(u8, Faked.last.?.dir, "/scratch/1/sb"));
}

test "the Linux sandbox: a run the runner cannot make is its error, the run's directory removed all the same (defect: a broken sandbox taken for a command that failed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const in = try inputs(a);
    const sb = try fakeSandbox(a, tmp, in.m.store());
    Faked.fail = true;
    defer Faked.fail = false;
    try t.expectError(error.RunFailed, sb.run(a, .{ .argv = &.{"true"}, .env = &.{}, .inputs = &.{}, .tools = &.{}, .outputs = &.{}, .timeout_seconds = null }));
    var scratch = try tmp.dir.openDir("scratch", .{ .iterate = true });
    defer scratch.close();
    var it = scratch.iterate();
    try t.expectEqual(@as(?std.fs.Dir.Entry, null), try it.next());
}

test "the Linux sandbox: inputs that cannot all be written below the run's directory (a file where a directory goes, a directory where a file goes, a link there already) are the file system's error, the run's directory removed all the same (defect: an input half written taken for the run's inputs)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const in = try inputs(a);
    const sb = try fakeSandbox(a, tmp, in.m.store());
    Faked.fail = false;
    const Case = struct { want: anyerror, inputs: []const executor.Input };
    const cases = [_]Case{
        // The directory of the second is the first, a file.
        .{ .want = error.NotDir, .inputs = &.{
            .{ .path = "a", .mode = 0o644, .what = .{ .file = in.file } },
            .{ .path = "a/b", .mode = 0o644, .what = .{ .file = in.file } },
        } },
        // The second is a file where the first made a directory.
        .{ .want = error.IsDir, .inputs = &.{
            .{ .path = "a/b", .mode = 0o644, .what = .{ .file = in.file } },
            .{ .path = "a", .mode = 0o644, .what = .{ .file = in.file } },
        } },
        // The second is a directory where the first is a file.
        .{ .want = error.NotDir, .inputs = &.{
            .{ .path = "x", .mode = 0o644, .what = .{ .file = in.file } },
            .{ .path = "x", .mode = 0o755, .what = .{ .directory = in.dir } },
        } },
        // The directory's link `l` is there from the first.
        .{ .want = error.PathAlreadyExists, .inputs = &.{
            .{ .path = "d", .mode = 0o755, .what = .{ .directory = in.dir } },
            .{ .path = "d", .mode = 0o755, .what = .{ .directory = in.dir } },
        } },
    };
    for (cases) |c| {
        Faked.last = null;
        try t.expectError(c.want, sb.run(a, .{ .argv = &.{"true"}, .env = &.{}, .inputs = c.inputs, .tools = &.{}, .outputs = &.{}, .timeout_seconds = null }));
        // The runner was never asked.
        try t.expect(Faked.last == null);
        var scratch = try tmp.dir.openDir("scratch", .{ .iterate = true });
        defer scratch.close();
        var it = scratch.iterate();
        try t.expectEqual(@as(?std.fs.Dir.Entry, null), try it.next());
    }
}

test "the Linux sandbox: a scratch directory that is a file is the file system's error before anything runs (defect: a run with nowhere to write its inputs)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const in = try inputs(a);
    try tmp.dir.writeFile(.{ .sub_path = "scratch", .data = "a file" });
    const l = try a.create(linux_sandbox.Linux);
    l.* = .{ .toolbox = "/the/toolbox", .scratch = try pathIn(a, tmp, "scratch"), .runner = &fakeRun };
    const opener = l.opener();
    const sb = try opener.open(opener.ctx, a, in.m.store());
    Faked.last = null;
    try t.expectError(error.NotDir, sb.run(a, .{ .argv = &.{"true"}, .env = &.{}, .inputs = &.{}, .tools = &.{}, .outputs = &.{}, .timeout_seconds = null }));
    try t.expect(Faked.last == null);
    try t.expectEqualStrings("a file", try tmp.dir.readFileAlloc(a, "scratch", 64));
    // linuxWith cannot make a scratch directory below a file either.
    try t.expectError(error.NotDir, sys.linuxWith(a, "/the/toolbox", try pathIn(a, tmp, "scratch/below"), yes));
}

fn yes() bool {
    return true;
}

test "a machine with user namespaces has the Linux sandbox over the toolbox and the scratch directory, both made absolute" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "toolbox", .data = "" });
    const opener = try sys.linuxWith(a, try pathIn(a, tmp, "toolbox"), try pathIn(a, tmp, "scratch"), yes);
    const l: *linux_sandbox.Linux = @ptrCast(@alignCast(opener.ctx));
    try t.expectEqualStrings(try pathIn(a, tmp, "toolbox"), l.toolbox);
    try t.expectEqualStrings(try pathIn(a, tmp, "scratch"), l.scratch);
    // A toolbox that is not there is the error of its path.
    try t.expectError(error.FileNotFound, sys.linuxWith(a, try pathIn(a, tmp, "nope"), try pathIn(a, tmp, "scratch"), yes));
}

/// An os for the user-namespace probe: each call it is asked answers as set, and it keeps the code the probe exited with.
const ProbeOs = struct {
    fork: usize = 0,
    unshare: usize = 0,
    open: usize = 3,
    write: usize = 4,
    wait: usize = 0,
    status: u32 = 0,
    exited: ?u8 = null,

    fn os(p: *ProbeOs) sandbox.os.Os {
        return .{ .ctx = p, .call = call };
    }

    fn call(ctx: *anyopaque, nr: std.os.linux.SYS, args: [6]usize) usize {
        const p: *ProbeOs = @ptrCast(@alignCast(ctx));
        return switch (nr) {
            .clone3 => p.fork,
            .unshare => p.unshare,
            .openat => p.open,
            .write => p.write,
            .wait4 => blk: {
                const status: *u32 = @ptrFromInt(args[1]);
                status.* = p.status;
                break :blk p.wait;
            },
            .exit_group => blk: {
                p.exited = @intCast(args[0]);
                break :blk 0;
            },
            else => sandbox.os.errRc(.NOSYS),
        };
    }
};

test "the user-namespace probe: the child exits 0 when it made the namespace and denied its setgroups, else the step that failed; the parent answers yes only for a child that exited 0 (defect: a machine without user namespaces given the Linux sandbox)" {
    const fail = sandbox.os.errRc(.PERM);
    // The child's part, run in this process by a fork that answers 0.
    const cases = [_]struct { p: ProbeOs, code: u8 }{
        .{ .p = .{}, .code = 0 },
        .{ .p = .{ .unshare = fail }, .code = 1 },
        .{ .p = .{ .open = fail }, .code = 2 },
        .{ .p = .{ .write = 2 }, .code = 3 },
    };
    for (cases) |c| {
        var p = c.p;
        try t.expect(!linux_sandbox.userNamespacesOn(p.os()));
        try t.expectEqual(@as(?u8, c.code), p.exited);
    }
    // The parent's part: a fork that fails, a wait that fails, a child that exited 0, one that exited 1, one a signal ended.
    var no_fork: ProbeOs = .{ .fork = fail };
    try t.expect(!linux_sandbox.userNamespacesOn(no_fork.os()));
    var no_wait: ProbeOs = .{ .fork = 7, .wait = fail };
    try t.expect(!linux_sandbox.userNamespacesOn(no_wait.os()));
    var ok: ProbeOs = .{ .fork = 7, .status = 0 };
    try t.expect(linux_sandbox.userNamespacesOn(ok.os()));
    var one: ProbeOs = .{ .fork = 7, .status = 1 << 8 };
    try t.expect(!linux_sandbox.userNamespacesOn(one.os()));
    var killed: ProbeOs = .{ .fork = 7, .status = 9 };
    try t.expect(!linux_sandbox.userNamespacesOn(killed.os()));
    try t.expectEqual(@as(?u8, null), killed.exited);
}

test "an output read back and a run of the Linux sandbox, under each allocation's failure in turn, are out of memory until the first with memory enough, which answers as one that had all it needs (defect: a failure taken for another answer)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("d/e");
    try tmp.dir.writeFile(.{ .sub_path = "d/f", .data = "f" });
    try tmp.dir.symLink("../f", "d/e/l", .{});
    const d = try pathIn(a, tmp, "d");
    var i: usize = 0;
    while (i < 10_000) : (i += 1) {
        var each = std.heap.ArenaAllocator.init(t.allocator);
        defer each.deinit();
        var failing = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = i });
        const got = linux_sandbox.read(failing.allocator(), d) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqual(@as(usize, 2), got.directory.entries.len);
        break;
    } else return error.TestNeverHadMemoryEnough;

    const in = try inputs(a);
    const sb = try fakeSandbox(a, tmp, in.m.store());
    Faked.fail = false;
    const req: executor.Request = .{
        .argv = &.{ "cp", "src/a.txt", "out" },
        .env = &.{ .{ .key = "HOME", .value = "/nope" }, .{ .key = "X", .value = "1" } },
        .inputs = &.{
            .{ .path = "src/a.txt", .mode = 0o644, .what = .{ .file = in.file } },
            .{ .path = "d", .mode = 0o755, .what = .{ .directory = in.dir } },
            .{ .path = "ln", .mode = 0o777, .what = .{ .symlink = "d" } },
        },
        .tools = &.{},
        .outputs = &.{ .{ .path = "out", .type = .file, .content_based = false }, .{ .path = "o/dir", .type = .directory, .content_based = false } },
        .timeout_seconds = 5,
    };
    i = 0;
    while (i < 10_000) : (i += 1) {
        var each = std.heap.ArenaAllocator.init(t.allocator);
        defer each.deinit();
        var failing = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = i });
        const got = sb.run(failing.allocator(), req) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqual(executor.Status{ .exited = 0 }, got.status);
        try t.expectEqualStrings("a bytes\n", got.outputs[0].file.bytes);
        try t.expectEqualStrings("f", got.outputs[1].directory.entries[0].name);
        break;
    } else return error.TestNeverHadMemoryEnough;
    var scratch = try tmp.dir.openDir("scratch", .{ .iterate = true });
    defer scratch.close();
    var it = scratch.iterate();
    try t.expectEqual(@as(?std.fs.Dir.Entry, null), try it.next());
}
