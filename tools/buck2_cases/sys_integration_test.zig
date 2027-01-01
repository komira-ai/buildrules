//! The Linux sandbox of the harness's builds over the real machine: the staged toolbox run in it, a declared input there and nothing
//! else of the host or the store, a spec it refuses, and the program over the real machine. A farm job lets an unprivileged process make
//! a user namespace; elsewhere the tests that run the sandbox are skipped, saying why. These tests fork into the sandbox, so they are not
//! run under coverage (engine/sandbox/BUCK says why); sys_test.zig covers the same code over a fake runner and a fake machine.

const std = @import("std");
const t = std.testing;
const sys = @import("sys.zig");
const testdata = @import("testdata");
const sandbox = @import("sandbox");
const executor = testdata.executor;
const store = testdata.store;
const tstr = store.tstr;

/// The absolute path of `sub` in the test's own temporary directory (`.` for the directory itself).
fn pathIn(a: std.mem.Allocator, tmp: std.testing.TmpDir, sub: []const u8) ![]const u8 {
    return std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "."), sub });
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

/// The Linux sandbox over the staged toolbox, its runs below the test's own directory; the test skipped, saying why, on a machine
/// without unprivileged user namespaces.
fn linuxSandbox(a: std.mem.Allocator, tmp: std.testing.TmpDir, s: testdata.ObjectStore) !executor.Sandbox {
    const work = std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK") catch {
        std.debug.print("the test target does not set BUILDRULES_TEST_WORK\n", .{});
        return error.TestEnvMissing;
    };
    const opener = sys.linuxWith(a, try std.fs.path.join(a, &.{ work, "toolbox" }), try pathIn(a, tmp, "scratch"), sandbox.os.kernel) catch |e| {
        if (e != error.NoUserNamespaces) return e;
        std.debug.print("skipped: this host does not let an unprivileged process make a user namespace, which the Linux sandbox needs (a farm job may) ", .{});
        return error.SkipZigTest;
    };
    return opener.open(opener.ctx, a, s);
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
