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

test "a machine without unprivileged user namespaces has no Linux sandbox: error.NoUserNamespaces, nothing made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try t.expectError(error.NoUserNamespaces, sys.linuxWith(a, "toolbox", try pathIn(a, tmp, "scratch"), no));
    try t.expectError(error.FileNotFound, tmp.dir.access("scratch", .{}));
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
    const unknown = try sb.run(a, .{ .argv = &.{ "sh", "-c", "true" }, .env = &.{}, .inputs = none, .tools = &.{}, .outputs = &.{}, .timeout_seconds = null });
    try t.expectEqual(executor.Status{ .exited = 127 }, unknown.status);
    try t.expectEqualStrings("sh: not a program of the sandbox (it has cp, false and true)\n", unknown.stderr);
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
