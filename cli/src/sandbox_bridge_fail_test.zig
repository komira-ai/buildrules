//! The tests of the sandbox bridge (sandbox_bridge.zig) where something fails: an input the store lacks or holds wrongly, a read of the
//! store or an allocation that fails, whichever it is, a scratch directory or a run directory that cannot be made, a directory, file or
//! link of an input that the file system will not make while the inputs are laid out, an output that cannot be read; and the states a
//! run is read in without the real sandbox. Each runs the bridge's own code against a runner of its own (`Case.bridge.runner`,
//! sandbox_bridge_kit_test.zig) and checks that no run directory is left.

const std = @import("std");
const builtin = @import("builtin");
const t = std.testing;
const Allocator = std.mem.Allocator;
const sandbox_bridge = @import("sandbox_bridge.zig");
const testkit = @import("testkit.zig");
const outside_scratch = @import("outside_scratch");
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

test "sandbox bridge: an input the store lacks, a folder record that is not the digest's and one nested too deep are refused naming the input, and the run directory is removed (defect: a half-laid-out input run, a record trusted over its digest)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const absent = executor.Blob{ .size = 3, .sha256 = tstr.digestOf("not stored") };
    const lacking: executor.Input = .{ .path = "data/x", .mode = 0o644, .what = .{ .file = absent } };
    var req = c.request(&.{"tools/act"}, &.{ tool, lacking }, &.{file("out/o")});
    try t.expectError(error.InputMissing, c.run(req));
    try t.expectEqualStrings("the store holds no object of the input `data/x`", c.bridge.why());
    try c.expectScratchEmpty();
    try t.expectEqual(@as(usize, 0), c.calls);

    const nowhere = Case.dirIn("data/dir", tstr.digestOf("not a record"));
    req = c.request(&.{"tools/act"}, &.{ tool, nowhere }, &.{file("out/o")});
    try t.expectError(error.InputMissing, c.run(req));
    try t.expectEqualStrings("the store holds no object of the input `data/dir`", c.bridge.why());

    // A record stored under the key of another's digest: the digest says what the bytes must be.
    const other = try c.tree(0o755, &.{.{ .file = .{ .name = "g", .bytes = "g" } }});
    const swapped = tstr.digestOf("swapped");
    const key = tstr.keyOf(swapped);
    const other_key = tstr.keyOf(other);
    const other_bytes = try c.ds.store().get(c.a(), &other_key);
    try c.ds.store().put_create_only(&key, other_bytes);
    req = c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data/dir", swapped) }, &.{file("out/o")});
    try t.expectError(error.TreeWrongDigest, c.run(req));
    try t.expectEqualStrings("the store's folder record of the input `data/dir` is not the one its digest names", c.bridge.why());

    // A chain of records one directory in the next, deeper than the bridge lays out.
    var digest = try c.tree(0o755, &.{});
    for (0..sandbox_bridge.max_input_depth + 2) |_| digest = try c.tree(0o755, &.{.{ .dir = .{ .name = "d", .digest = digest } }});
    req = c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data/deep", digest) }, &.{file("out/o")});
    try t.expectError(error.InputTooDeep, c.run(req));
    try t.expectEqualStrings("the input `data/deep` holds directories nested deeper than 128", c.bridge.why());
    try c.expectScratchEmpty();

    // A blob whose bytes are not its digest's is the store's error, given unchanged.
    const bad = try c.blob("bad bytes");
    const key_bad = std.fmt.bytesToHex(bad.sha256, .lower);
    const object = try std.fmt.allocPrint(c.a(), "cas/l/{s}", .{key_bad});
    try c.store_dir.writeFile(.{ .sub_path = object, .data = "other bytes" });
    const wrong: executor.Input = .{ .path = "data/bad", .mode = 0o644, .what = .{ .file = bad } };
    try t.expectError(error.BlobWrongDigest, c.run(c.request(&.{"tools/act"}, &.{ tool, wrong }, &.{file("out/o")})));
    try c.expectScratchEmpty();
}

/// A store that fails its `fail_at`th read, for the sweep of the reads of a run.
const Flaky = struct {
    inner: ObjectStore,
    fail_at: usize,
    reads: usize = 0,

    fn store(f: *Flaky) ObjectStore {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *Flaky {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const f = of(ctx);
        f.reads += 1;
        if (f.reads - 1 == f.fail_at) return error.StoreDown;
        return f.inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        return of(ctx).inner.get_range(key, offset, out);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        return of(ctx).inner.put_create_only(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: graph.object_store.Tag) anyerror!void {
        return of(ctx).inner.put_replace(key, bytes, if_match);
    }
};

/// A case whose request holds a file, a directory with a nested one, and an output: the reads and allocations a run makes.
fn sweepCase(c: *Case) !executor.Request {
    const nested = try c.tree(0o755, &.{.{ .file = .{ .name = "y", .bytes = "deep" } }});
    const top = try c.tree(0o755, &.{ .{ .file = .{ .name = "x", .bytes = "x" } }, .{ .link = .{ .name = "l", .target = "x" } }, .{ .dir = .{ .name = "n", .digest = nested } } });
    const inputs = try c.a().dupe(executor.Input, &.{ try c.fileIn("tools/act", 0o755, "bin"), Case.dirIn("data/dir", top) });
    c.make = writeKinds;
    c.states = &.{ .present, .wrong_kind };
    var req = c.request(&.{"tools/act"}, inputs, try c.a().dupe(Out, &.{ file("out/plain"), either("out/d") }));
    // A working directory and an environment, so the sweep reaches the allocations of their copies too.
    req.cwd = "data/dir";
    req.env = try c.a().dupe(Pair, &.{ .{ .key = "A", .value = "1" }, .{ .key = "B", .value = "2" } });
    return req;
}

test "sandbox bridge: a read of the store that fails fails the run with that error, whichever read it is, and leaves no run directory (defect: a half-laid-out input run, a directory left behind)" {
    const c = try Case.create();
    defer c.destroy();
    const req = try sweepCase(c);
    var flaky: Flaky = .{ .inner = c.ds.store(), .fail_at = 0 };
    c.bridge.store = flaky.store();
    var failed: usize = 0;
    while (true) : (flaky.fail_at += 1) {
        flaky.reads = 0;
        if (c.run(req)) |_| break else |e| try t.expectEqual(error.StoreDown, e);
        failed += 1;
        try c.expectScratchEmpty();
        testkit.saturateCounters();
    }
    // The reads of the run: the tool's blob, the top record, the nested record and the two files' blobs.
    try t.expectEqual(@as(usize, 5), failed);
    try c.expectScratchEmpty();
}

test "sandbox bridge: an allocation that fails fails the run with out of memory, whichever it is, and leaves no run directory (defect: a run that goes on with what it could not make, a directory left behind)" {
    const c = try Case.create();
    defer c.destroy();
    const req = try sweepCase(c);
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

// ---------------------------------------------------------------------------------------------------------------------------------
// The failures of the file system, and the states a run is read in without the real sandbox.

/// Gives `name` below `out` the mode, with `lock`: the case's scratch directory, `out` among it, is outside the checkout.
fn lockPath(out: std.fs.Dir, name: []const u8, mode: std.posix.mode_t) !void {
    try outside_scratch.lock(out, name, mode);
}

fn writeModes(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.writeFile(.{ .sub_path = "x", .data = "run" });
    try lockPath(out, "x", 0o755);
    try out.writeFile(.{ .sub_path = "p", .data = "plain" });
    try lockPath(out, "p", 0o640);
    try out.makeDir("t");
    try out.writeFile(.{ .sub_path = "t/a", .data = "A" });
    try out.symLink("x", "ln", .{});
}

test "sandbox bridge: an output the sandbox found present is read as it is, the mode of a file reduced to its executable bit (defect: a mode left as the umask made it, a present directory or link not read)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeModes;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const outputs = [_]Out{ file("out/x"), file("out/p"), dir("out/t"), either("out/ln") };
    c.states = &.{ .present, .present, .present, .present };
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs));
    try expectStatus(.{ .exited = 0 }, done);
    try expectOutputs(done, 4);
    try expectFile("run", 0o755, done.outputs[0]);
    try expectFile("plain", 0o644, done.outputs[1]);
    try t.expectEqual(@as(usize, 1), (try dirOf(done.outputs[2])).len);
    try expectFile("A", 0o644, try entry(done.outputs[2], "a"));
    try t.expectEqualStrings("x", try linkOf(done.outputs[3]));
    try c.expectScratchEmpty();
}

test "sandbox bridge: a command that exits nonzero gives its status and logs and no output although the sandbox found them present (defect: outputs of a failed run read)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeOutputs;
    c.status = .{ .exited = 3 };
    c.states = &.{.present};
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/f")}));
    try expectStatus(.{ .exited = 3 }, done);
    try t.expectEqualStrings("out", done.stdout);
    try t.expectEqualStrings("err", done.stderr);
    try expectOutputs(done, 1);
    try expectMissing(done.outputs[0]);
    try c.expectScratchEmpty();
}

test "sandbox bridge: an action whose environment or command line the sandbox's check refuses is refused with the reason and no name (defect: a refusal that indexes an input or an output it is not about)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    var req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")});
    req.env = &[_]Pair{ .{ .key = "A", .value = "1" }, .{ .key = "A", .value = "2" } };
    try c.expectRefused(error.SandboxRefused, "the sandbox refuses the action: env_repeated (``)", req);
    req.env = &.{};
    req.argv = &.{ "tools/act", "a\x00b" };
    try c.expectRefused(error.SandboxRefused, "the sandbox refuses the action: nul_in_argv (``)", req);
}

test "sandbox bridge: a scratch directory that cannot be made, or one a run directory cannot be made in, fails the run with the file system's error and runs nothing (defect: a run that goes on with no directory)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")});
    try c.tmp.dir.writeFile(.{ .sub_path = "blocker", .data = "a file" });
    const parent = std.fs.path.dirname(c.scratch) orelse return fail("the scratch directory `{s}` has no parent", .{c.scratch});
    c.bridge.scratch = try std.fs.path.join(c.a(), &.{ parent, "blocker", "scratch" });
    try t.expectError(error.NotDir, c.run(req));
    try t.expectEqual(@as(usize, 0), c.calls);
    // A scratch directory the owner cannot write in: the run directory is the next thing made.
    try notSuperuser();
    c.bridge.scratch = c.scratch;
    try c.tmp.dir.makePath("scratch");
    try chmodPath(c.scratch, 0o500);
    defer chmodPath(c.scratch, 0o700) catch {};
    try t.expectError(error.AccessDenied, c.run(req));
    try t.expectEqual(@as(usize, 0), c.calls);
    try chmodPath(c.scratch, 0o700);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a record in the store that is its digest's but is not a folder record is refused with the parser's error, and the run directory is removed (defect: a record trusted for being the digest's)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const garbage = "not a folder record at all";
    const digest = tstr.digestOf(garbage);
    const key = tstr.keyOf(digest);
    try c.ds.store().put_create_only(&key, garbage);
    const req = c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data/dir", digest) }, &.{file("out/o")});
    try t.expectError(error.BadMagic, c.run(req));
    try t.expectEqual(@as(usize, 0), c.calls);
    try c.expectScratchEmpty();
}

fn removeOutDir(c: *Case, spec: sb.Spec, _: std.fs.Dir) anyerror!void {
    try std.fs.cwd().deleteTree(try std.fs.path.join(c.a(), &.{ spec.dir, "out" }));
}

fn writeUnreadable(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.writeFile(.{ .sub_path = "nofile", .data = "x" });
    try lockPath(out, "nofile", 0);
    try out.makeDir("nodir");
    try lockPath(out, "nodir", 0);
    try out.makeDir("half");
    try out.writeFile(.{ .sub_path = "half/bad", .data = "x" });
    try lockPath(out, "half/bad", 0);
}

test "sandbox bridge: an output that cannot be read fails the run with the file system's error, whichever part of it, and the run directory is removed (defect: an unreadable output given as an empty one, a directory left behind)" {
    try notSuperuser();
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    c.states = &.{.present};
    // The command exited 0 and the sandbox found the output present, but it is not there to look at.
    try t.expectError(error.FileNotFound, c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/absent")})));
    try c.expectScratchEmpty();
    // The outputs directory itself is gone.
    c.make = removeOutDir;
    try t.expectError(error.FileNotFound, c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/f")})));
    try c.expectScratchEmpty();
    // A file nobody can read, a directory nobody can open, and a directory holding such a file.
    c.make = writeUnreadable;
    const unreadable = [_]Out{ file("out/nofile"), dir("out/nodir"), dir("out/half") };
    for (unreadable) |o| {
        try t.expectError(error.AccessDenied, c.run(c.request(&.{"tools/act"}, &.{tool}, &.{o})));
        try c.expectScratchEmpty();
    }
}

/// A store that, at its `at`th read, makes the directory `sub` of the run's directory (the one entry of `scratch`) read-only: a file
/// system that refuses the next thing the bridge makes there, in the middle of laying the inputs out.
const Locking = struct {
    inner: ObjectStore,
    scratch: []const u8,
    at: usize,
    sub: []const u8,
    reads: usize = 0,
    locked: ?[]const u8 = null,
    buf: [std.fs.max_path_bytes]u8 = undefined,

    fn store(l: *Locking) ObjectStore {
        return .{ .ctx = l, .vtable = &.{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace } };
    }

    fn of(ctx: *anyopaque) *Locking {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const l = of(ctx);
        l.reads += 1;
        if (l.reads - 1 == l.at) {
            var d = try std.fs.cwd().openDir(l.scratch, .{ .iterate = true });
            defer d.close();
            var it = d.iterate();
            const run = (try it.next()) orelse return error.NoRunDirectory;
            const path = try std.fmt.bufPrint(&l.buf, "{s}/{s}/{s}", .{ l.scratch, run.name, l.sub });
            try chmodPath(path, 0o500);
            l.locked = path;
        }
        return l.inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        return of(ctx).inner.get_range(key, offset, out);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        return of(ctx).inner.put_create_only(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: graph.object_store.Tag) anyerror!void {
        return of(ctx).inner.put_replace(key, bytes, if_match);
    }

    /// Gives the locked directory its owner's permissions back and removes the run's directory, which the bridge could not remove.
    fn unlock(l: *Locking) !void {
        const path = l.locked orelse return;
        // The bridge's removal of the run may have taken the locked directory away already, when nothing was in it.
        chmodPath(path, 0o700) catch |e| if (e != error.FileNotFound) return e;
        l.locked = null;
        var d = try std.fs.cwd().openDir(l.scratch, .{ .iterate = true });
        defer d.close();
        var it = d.iterate();
        while (try it.next()) |e| try d.deleteTree(e.name);
    }
};

/// Runs `req` over a store that locks `sub` of the run's directory at its `at`th read; the run fails with `want` and runs nothing.
fn runLocked(c: *Case, req: executor.Request, at: usize, sub: []const u8, want: anyerror) !void {
    var l: Locking = .{ .inner = c.ds.store(), .scratch = c.scratch, .at = at, .sub = sub };
    c.bridge.store = l.store();
    defer c.bridge.store = c.ds.store();
    const got = c.run(req);
    defer l.unlock() catch {};
    if (l.locked == null) return fail("the store was read {d} times, and the read that locks `{s}` never came", .{ l.reads, sub });
    try t.expectError(want, got);
    try t.expectEqual(@as(usize, 0), c.calls);
    try l.unlock();
    try c.expectScratchEmpty();
}

test "sandbox bridge: a directory of an input the file system will not make, a file it will not create, and a directory or a link of a folder record it will not make each fail the run with the file system's error, and nothing runs (defect: a run started with an input half laid out)" {
    try notSuperuser();
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const plain = try c.fileIn("data/a", 0o644, "a");
    const out = [_]Out{file("out/o")};

    // The parent directory of the second input: `in` is locked when the first input's bytes are read.
    try runLocked(c, c.request(&.{"tools/act"}, &.{ tool, plain }, &out), 0, "in", error.AccessDenied);
    // The file of an input: its directory is locked when its own bytes are read.
    try runLocked(c, c.request(&.{"tools/act"}, &.{tool}, &out), 0, "in/tools", error.AccessDenied);
    // The directory of a directory input, in a parent that the input before it made.
    const empty = try c.tree(0o755, &.{});
    try runLocked(c, c.request(&.{"tools/act"}, &.{ plain, tool, Case.dirIn("data/dir", empty) }, &out), 1, "in/data", error.AccessDenied);
    // A directory, and a link, of a folder record: the input's directory is locked when its record is read.
    const nested = try c.tree(0o755, &.{.{ .dir = .{ .name = "n", .digest = empty } }});
    try runLocked(c, c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data/dir", nested) }, &out), 1, "in/data/dir", error.AccessDenied);
    const linked = try c.tree(0o755, &.{.{ .link = .{ .name = "l", .target = "x" } }});
    try runLocked(c, c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data/dir", linked) }, &out), 1, "in/data/dir", error.AccessDenied);
}

test "sandbox bridge: an input at the project's root itself, a name with no directory, is laid out at the root of the inputs and runs (defect: an input with no parent directory refused, or laid out nowhere)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("act", 0o755, "bin");
    c.states = &.{.present};
    c.make = writeOutputs;
    const done = try c.run(c.request(&.{"act"}, &.{tool}, &.{file("out/f")}));
    try expectStatus(.{ .exited = 0 }, done);
    const spec = try c.specOf();
    try t.expectEqualStrings("/project/act", spec.inputs[0].path);
    try t.expect(std.mem.endsWith(u8, spec.inputs[0].source, "/in/act"));
    try c.expectScratchEmpty();
}
