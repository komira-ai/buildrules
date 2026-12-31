//! local_host.zig: the host of the local runner over this machine. The store directory is opened where it is told (or where the injected
//! home says), the outputs are written below the project's root replacing what is there, the children run in the project's root with
//! their output kept and are waited for oldest first, and each of them fails the way its error says with an allocation or a file that
//! fails. The children are `act` (fixture/act.zig), which the test action copies to BUILDRULES_TEST_WORK.

const std = @import("std");
const kit = @import("testkit.zig");
const outside_scratch = @import("outside_scratch");
const local_host = @import("local_host.zig");
const sandbox_bridge = @import("sandbox_bridge.zig");
const client = @import("client");
const bkit = @import("sandbox_bridge_kit_test.zig");
const executor = @import("job").executor;
const events = @import("events");
const t = std.testing;
const Allocator = std.mem.Allocator;
const LocalHost = local_host.LocalHost;
const local = client.local;

/// A host over the harness's directory.
fn hostOf(h: *kit.Harness) !LocalHost {
    return LocalHost.init(t.allocator, h.tmp.dir, try h.tmp.dir.realpathAlloc(h.a(), "."));
}

fn file(bytes: []const u8) local.Placed {
    return .{ .file = .{ .bytes = bytes, .executable = false } };
}

/// What the injected home answers, set by the test that uses it.
const Home = struct {
    var value: ?[]const u8 = null;

    fn get(_: Allocator) Allocator.Error!?[]const u8 {
        return value;
    }
};

fn expectFails(r: anytype) !void {
    if (r) |_| return error.ExpectedAFailure else |_| {}
}

test "local_host: open makes the store directory and the directories leading to it, and gives its absolute path, a store over it and the bridge for its scratch directory (defect: a store that is not where --store says)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const opened = try lh.host().open(h.a(), "a/b/store");
    const want = try std.fs.path.join(h.a(), &.{ lh.root, "a/b/store" });
    try t.expectEqualStrings(want, opened.path);
    try opened.store.put_create_only("ns/shared/x", "bytes");
    try t.expectEqualStrings("bytes", h.read("a/b/store/ns/shared/x"));
    const bridge: *sandbox_bridge.Bridge = @ptrCast(@alignCast(opened.sandbox.ctx));
    try t.expectEqualStrings(try std.fs.path.join(h.a(), &.{ want, ".run" }), bridge.scratch);
    try t.expectEqualStrings(lh.root, bridge.project_root);

    // A second open of another directory leaves the first as it was; the first store is still readable.
    const second = try lh.host().open(h.a(), "other");
    try t.expectEqualStrings(try std.fs.path.join(h.a(), &.{ lh.root, "other" }), second.path);
    try t.expectEqualStrings("bytes", h.read("a/b/store/ns/shared/x"));
    // An absolute directory is taken as it is.
    const absolute = try lh.host().open(h.a(), second.path);
    try t.expectEqualStrings(second.path, absolute.path);
}

test "local_host: what the bridge says of a request it refuses is what the opened store's why gives, the writable directory of an npm_scripts command that no input holds and the reason (defect: the reason kept in the bridge, and the local runner's message naming only the action)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const opened = try lh.host().open(h.a(), "store");
    const why = opened.why orelse return error.ExpectedTheBridgeToSayWhy;
    try t.expectEqualStrings("", why.*);
    const req: executor.Request = .{
        .argv = &.{"tools/act"},
        .env = &.{},
        .inputs = &.{},
        .tools = &.{},
        .outputs = &.{bkit.dir("tree/node_modules/a")},
        .timeout_seconds = null,
        .writable = .{ .at = "tree/node_modules/a", .start = @splat(0) },
    };
    try t.expectError(error.WritableNotInInput, opened.sandbox.run(h.a(), req));
    try t.expectEqualStrings("the writable directory `tree/node_modules/a` is not a path below a directory input of the action, in its one spelling", why.*);
}

test "local_host: with no directory the store is .cache/buildrules of the home, and with no home, or an empty one, opening fails saying to give --store (defect: a store made in the working directory when HOME is unset)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    lh.home = Home.get;
    defer Home.value = null;
    Home.value = try std.fs.path.join(h.a(), &.{ lh.root, "home" });
    const opened = try lh.host().open(h.a(), null);
    try t.expectEqualStrings(try std.fs.path.join(h.a(), &.{ lh.root, "home/.cache/buildrules" }), opened.path);
    try t.expect(h.has("home/.cache/buildrules"));

    Home.value = null;
    try t.expectError(error.HomeNotSetGiveStore, lh.host().open(h.a(), null));
    Home.value = "";
    try t.expectError(error.HomeNotSetGiveStore, lh.host().open(h.a(), null));
}

test "local_host: a store directory that is a file cannot be opened, and the host stays usable" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    try h.put("afile", "x");
    try expectFails(lh.host().open(h.a(), "afile"));
    try expectFails(lh.host().open(h.a(), "afile/inside"));
    _ = try lh.host().open(h.a(), "store");
}

test "local_host: the environment variable reader gives a variable that is set, null for one that is not, and an allocation failure as its own error" {
    const h = try kit.Harness.create();
    defer h.destroy();
    // BUILDRULES_TEST_WORK is where the children of these tests are found.
    try t.expect((try local_host.envVar(h.a(), "BUILDRULES_TEST_WORK")) != null);
    try t.expect((try local_host.envVar(h.a(), "BUILDRULES_NO_SUCH_VARIABLE")) == null);
    var fa = t.FailingAllocator.init(h.a(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, local_host.envVar(fa.allocator(), "BUILDRULES_TEST_WORK"));
    // HOME is the platform's: a test action gives it a directory of its own.
    try t.expectEqualDeep(try local_host.envVar(h.a(), "HOME"), try local_host.homeFromEnv(h.a()));
}

const OpenCall = struct {
    dir: std.fs.Dir,
    root: []const u8,

    pub fn call(self: OpenCall, a: Allocator) !bool {
        var lh = LocalHost.init(a, self.dir, self.root);
        defer lh.deinit();
        _ = lh.host().open(a, "sweep/store") catch return false;
        return true;
    }
};

test "local_host: an allocation that fails while the store is opened is the open's error, whichever allocation it is" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try kit.sweepOom(OpenCall{ .dir = h.tmp.dir, .root = try h.tmp.dir.realpathAlloc(h.a(), ".") }, true);
}

/// What the injected home answers in the sweep below: a copy made in the allocator it is given, as the platform's is.
fn homeCopy(a: Allocator) Allocator.Error!?[]const u8 {
    return try a.dupe(u8, Home.value.?);
}

const DefaultOpenCall = struct {
    dir: std.fs.Dir,
    root: []const u8,

    pub fn call(self: DefaultOpenCall, a: Allocator) !bool {
        var lh = LocalHost.init(a, self.dir, self.root);
        defer lh.deinit();
        lh.home = homeCopy;
        _ = lh.host().open(a, null) catch return false;
        return true;
    }
};

test "local_host: an allocation that fails while the home is read or the default store's path is made is the open's error (defect: an open that goes on with no store path)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    defer Home.value = null;
    const root = try h.tmp.dir.realpathAlloc(h.a(), ".");
    Home.value = try std.fs.path.join(h.a(), &.{ root, "home" });
    try kit.sweepOom(DefaultOpenCall{ .dir = h.tmp.dir, .root = root }, true);
    try t.expect(h.has("home/.cache/buildrules"));
}

test "local_host: place writes a file with its parent directories, 0o644 or 0o755, and replaces what is there; nothing is left beside it (defect: an executable output that is not executable, a stale file kept)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    try host.place(h.a(), "out/deep/data.txt", file("one"));
    try t.expectEqualStrings("one", h.read("out/deep/data.txt"));
    try host.place(h.a(), "out/deep/data.txt", file("two, longer"));
    try t.expectEqualStrings("two, longer", h.read("out/deep/data.txt"));
    try host.place(h.a(), "top.txt", file(""));
    try t.expectEqualStrings("", h.read("top.txt"));
    try host.place(h.a(), "out/bin", .{ .file = .{ .bytes = "#!x", .executable = true } });
    const mode = (try h.tmp.dir.statFile("out/bin")).mode & 0o777;
    try t.expectEqual(@as(std.fs.File.Mode, 0o755), mode);
    // A file that was executable and is not any more.
    try host.place(h.a(), "out/bin", file("plain"));
    try t.expectEqual(@as(std.fs.File.Mode, 0o644), (try h.tmp.dir.statFile("out/bin")).mode & 0o777);
    try t.expect(!h.has("out/bin.buildrules-tmp"));
    try t.expect(!h.has("out/deep/data.txt.buildrules-tmp"));
    try t.expect(!h.has("top.txt.buildrules-tmp"));
}

test "local_host: a file replaces a link without writing through it, and a directory with what is in it (defect: the target of a stale link overwritten)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    try h.put("o/elsewhere", "kept");
    try h.tmp.dir.symLink("elsewhere", "o/link", .{});
    try host.place(h.a(), "o/link", file("new"));
    try t.expectEqualStrings("new", h.read("o/link"));
    try t.expectEqualStrings("kept", h.read("o/elsewhere"));
    var buf: [64]u8 = undefined;
    try t.expectError(error.NotLink, h.tmp.dir.readLink("o/link", &buf));

    try h.put("d/inner/x", "1");
    try host.place(h.a(), "d", file("now a file"));
    try t.expectEqualStrings("now a file", h.read("d"));
}

test "local_host: a directory is made with its parents and left as it is when it is there; a file or a link in its place is replaced (defect: a directory output that fails because an old file is in the way)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    try host.place(h.a(), "a/b/c", .directory);
    try h.put("a/b/c/keep", "k");
    try host.place(h.a(), "a/b/c", .directory);
    try t.expectEqualStrings("k", h.read("a/b/c/keep"));

    try h.put("was_file", "x");
    try host.place(h.a(), "was_file", .directory);
    var dir = try h.tmp.dir.openDir("was_file", .{});
    dir.close();

    try h.tmp.dir.makePath("real");
    try h.put("real/inside", "i");
    try h.tmp.dir.symLink("real", "was_link", .{});
    try host.place(h.a(), "was_link", .directory);
    var buf: [64]u8 = undefined;
    try t.expectError(error.NotLink, h.tmp.dir.readLink("was_link", &buf));
    // The link's target is not touched, nor made the new directory.
    try t.expectEqualStrings("i", h.read("real/inside"));
    try t.expect(!h.has("was_link/inside"));
}

test "local_host: a symbolic link is made with its text, replacing a link, a file or a directory, and a stale link at its temporary name does not stop it" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    var buf: [64]u8 = undefined;
    try host.place(h.a(), "l/first", .{ .symlink = "../target" });
    try t.expectEqualStrings("../target", try h.tmp.dir.readLink("l/first", &buf));
    try host.place(h.a(), "l/first", .{ .symlink = "other" });
    try t.expectEqualStrings("other", try h.tmp.dir.readLink("l/first", &buf));
    try h.put("l/was_file", "x");
    try host.place(h.a(), "l/was_file", .{ .symlink = "t" });
    try t.expectEqualStrings("t", try h.tmp.dir.readLink("l/was_file", &buf));
    try h.put("l/was_dir/x", "x");
    try host.place(h.a(), "l/was_dir", .{ .symlink = "u" });
    try t.expectEqualStrings("u", try h.tmp.dir.readLink("l/was_dir", &buf));
    try h.tmp.dir.symLink("stale", "l/stale_tmp.buildrules-tmp", .{});
    try host.place(h.a(), "l/stale_tmp", .{ .symlink = "fresh" });
    try t.expectEqualStrings("fresh", try h.tmp.dir.readLink("l/stale_tmp", &buf));
    try t.expect(!h.has("l/stale_tmp.buildrules-tmp"));
}

test "local_host: a place that cannot be made is an error that leaves what was there as it was and no temporary file (defect: an output half written)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    // A parent that is a file.
    try h.put("afile", "x");
    try expectFails(host.place(h.a(), "afile/inside", file("data")));
    try expectFails(host.place(h.a(), "afile/inside", .{ .symlink = "t" }));
    try expectFails(host.place(h.a(), "afile/inside", .directory));
    try t.expectEqualStrings("x", h.read("afile"));
    // A temporary name that is a directory.
    try h.put("keep", "old");
    try h.tmp.dir.makePath("keep.buildrules-tmp");
    try expectFails(host.place(h.a(), "keep", file("new")));
    try t.expectEqualStrings("old", h.read("keep"));
    try h.put("lnk", "old");
    try h.tmp.dir.makePath("lnk.buildrules-tmp");
    try expectFails(host.place(h.a(), "lnk", .{ .symlink = "t" }));
    try t.expectEqualStrings("old", h.read("lnk"));
}

const PlaceCall = struct {
    host: local.Host,

    pub fn call(self: PlaceCall, a: Allocator) !bool {
        self.host.place(a, "sweep/f", file("data")) catch return false;
        return true;
    }
};

test "local_host: an allocation that fails while a file is placed is its error, and leaves no temporary file" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    try kit.sweepOom(PlaceCall{ .host = lh.host() }, true);
    try t.expectEqualStrings("data", h.read("sweep/f"));
    try t.expect(!h.has("sweep/f.buildrules-tmp"));
}

const LinkCall = struct {
    host: local.Host,

    pub fn call(self: LinkCall, a: Allocator) !bool {
        self.host.place(a, "sweep/l", .{ .symlink = "target" }) catch return false;
        return true;
    }
};

test "local_host: an allocation that fails while a link is placed is its error, and leaves no temporary link (defect: a link made at the temporary name and left there)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    try kit.sweepOom(LinkCall{ .host = lh.host() }, true);
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("target", try h.tmp.dir.readLink("sweep/l", &buf));
    try t.expect(!h.has("sweep/l.buildrules-tmp"));
}

/// Skips the test, saying why, when the user is the superuser: the permission bits the test sets do not bind it.
fn notSuperuser() !void {
    if (std.posix.geteuid() == 0) {
        std.debug.print("skipped: the superuser is not held back by the permissions this test leaves on a directory ", .{});
        return error.SkipZigTest;
    }
}

test "local_host: what is in the way of an output and cannot be taken away is the place's error and stays as it was (defect: an output written over what could not be removed)" {
    try notSuperuser();
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    try h.put("ro/f", "file");
    try h.tmp.dir.makePath("ro/d");
    // Opened for iteration: the mode of a directory is set through a handle that is not a bare path.
    var ro = try h.tmp.dir.openDir("ro", .{ .iterate = true });
    defer ro.close();
    try ro.chmod(0o500);
    defer ro.chmod(0o755) catch {};
    // A file where a directory is wanted: it cannot be deleted from a directory that cannot be written.
    try expectFails(host.place(h.a(), "ro/f", .directory));
    try t.expectEqualStrings("file", h.read("ro/f"));
    // A directory where a file is wanted: it cannot be taken away, and the file is not written beside it.
    try expectFails(host.place(h.a(), "ro/d", file("data")));
    var d = try h.tmp.dir.openDir("ro/d", .{});
    d.close();
    try t.expect(!h.has("ro/d.buildrules-tmp"));
}

/// `act` (fixture/act.zig, copied to BUILDRULES_TEST_WORK by the BUCK file's `data`) at its absolute path, then `args`: the child every
/// test below starts, in place of a shell and the system's utilities.
fn act(a: Allocator, args: []const []const u8) ![]const []const u8 {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const path = try std.fs.cwd().realpathAlloc(a, try std.fs.path.join(a, &.{ work, "act" }));
    return std.mem.concat(a, []const u8, &.{ &.{path}, args });
}

test "local_host: a child runs in the project's root, and wait gives its exit code and what it wrote to stdout and to stderr, kept apart" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    const id = try host.start(h.a(), try act(h.a(), &.{ "echo", "out\n", "err\n", "3" }));
    const ended = try host.wait(h.a());
    try t.expectEqual(id, ended.id);
    try t.expectEqual(@as(?u8, 3), ended.code);
    try t.expectEqualStrings("out\n", ended.stdout);
    try t.expectEqualStrings("err\n", ended.stderr);

    _ = try host.start(h.a(), try act(h.a(), &.{"cwd"}));
    const where = try host.wait(h.a());
    try t.expectEqual(@as(?u8, 0), where.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "{s}\n", .{lh.root}), where.stdout);
}

test "local_host: wait gives the child started first, whichever ended first, and each has its own handle (defect: output of one child given as another's)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    const first = try host.start(h.a(), try act(h.a(), &.{ "echo", "first\n", "", "0" }));
    const second = try host.start(h.a(), try act(h.a(), &.{ "echo", "second\n", "", "7" }));
    try t.expect(first != second);
    const a = try host.wait(h.a());
    try t.expectEqual(first, a.id);
    try t.expectEqualStrings("first\n", a.stdout);
    try t.expectEqual(@as(?u8, 0), a.code);
    const b = try host.wait(h.a());
    try t.expectEqual(second, b.id);
    try t.expectEqualStrings("second\n", b.stdout);
    try t.expectEqual(@as(?u8, 7), b.code);
    try t.expectError(error.NoChildStarted, host.wait(h.a()));
}

test "local_host: a child killed by a signal has no exit code, and a program that cannot be started is an error and no child" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    _ = try host.start(h.a(), try act(h.a(), &.{"kill"}));
    const killed = try host.wait(h.a());
    try t.expectEqual(@as(?u8, null), killed.code);
    try t.expectError(error.FileNotFound, host.start(h.a(), &.{"buildrules-no-such-program"}));
    try t.expectError(error.NoChildStarted, host.wait(h.a()));
}

test "local_host: a child that writes more than a pipe holds to both streams is read to its end (defect: a child blocked on a full pipe while the host waits for the other)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    _ = try host.start(h.a(), try act(h.a(), &.{ "fill", "2", "300000", "+", "fill", "1", "300000" }));
    const ended = try host.wait(h.a());
    try t.expectEqual(@as(?u8, 0), ended.code);
    try t.expectEqual(@as(usize, 300000), ended.stdout.len);
    try t.expectEqual(@as(usize, 300000), ended.stderr.len);
}

test "local_host: a child that writes more than the host keeps is ended and the wait is its error; a child still running when the host ends is ended with it" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    lh.max_output = 4;
    _ = try host.start(h.a(), try act(h.a(), &.{ "fill", "1", "10", "+", "hang" }));
    try t.expectError(error.StdoutStreamTooLong, host.wait(h.a()));
    try t.expectError(error.NoChildStarted, host.wait(h.a()));
    _ = try host.start(h.a(), try act(h.a(), &.{"hang"}));
}

test "local_host: a child that was ended and reaped by another is still read to the limit, and its wait is the read's error; the host's end gives its handle up without a second kill (defect: an output limit passed over because the child could not be ended again)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    lh.max_output = 4;
    _ = try host.start(h.a(), try act(h.a(), &.{ "echo", "0123456789", "", "0" }));
    // The child is gone before the host looks at it: ending it again is refused, and that does not hide the output that was too long.
    _ = std.posix.waitpid(lh.live.items[0].child.id, 0);
    try t.expectError(error.StdoutStreamTooLong, host.wait(h.a()));
    try t.expectError(error.NoChildStarted, host.wait(h.a()));

    lh.max_output = 64 << 20;
    _ = try host.start(h.a(), try act(h.a(), &.{ "echo", "x", "", "0" }));
    const child = lh.live.items[0].child;
    _ = std.posix.waitpid(child.id, 0);
    child.stdout.?.close();
    child.stderr.?.close();
    // `deinit` finds no process to end, and goes on to free the child.
}

test "local_host: a child whose own wait fails is that wait's error, and no child is left in the list (defect: an error of the wait taken as an exit code)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var lh = try hostOf(h);
    defer lh.deinit();
    const host = lh.host();
    _ = try host.start(h.a(), try act(h.a(), &.{ "echo", "x", "", "0" }));
    const pid = lh.live.items[0].child.id;
    // The child's record holds an error, which is how `Child.wait` reports one: no other state of a child that ran makes its wait fail.
    lh.live.items[0].child.term = error.AccessDenied;
    try t.expectError(error.AccessDenied, host.wait(h.a()));
    try t.expectError(error.NoChildStarted, host.wait(h.a()));
    _ = std.posix.waitpid(pid, 0);
}

const StartCall = struct {
    dir: std.fs.Dir,
    root: []const u8,
    /// `act` that writes `done` and ends with exit 0.
    argv: []const []const u8,

    pub fn call(self: StartCall, a: Allocator) !bool {
        var lh = LocalHost.init(a, self.dir, self.root);
        defer lh.deinit();
        const host = lh.host();
        _ = host.start(a, self.argv) catch return false;
        const ended = host.wait(a) catch return false;
        return ended.code == 0 and std.mem.eql(u8, ended.stdout, "done\n");
    }
};

test "local_host: an allocation that fails while a child is started or waited for is that call's error, and no child is left running" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try kit.sweepOom(StartCall{ .dir = h.tmp.dir, .root = try h.tmp.dir.realpathAlloc(h.a(), "."), .argv = try act(h.a(), &.{ "echo", "done\n", "", "0" }) }, true);
}

test "local_host: the clock is this machine's, in microseconds since the epoch" {
    const c = local_host.systemClock();
    // 1.6e15 microseconds since the epoch: a clock that reads seconds, or 0, is not this one.
    try t.expect(c.now() > 1_600_000_000_000_000);
}

test "local_host: a request id is local- and the clock's time, then four random bytes, lowercase hexadecimal, and a valid id" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var us: u64 = 255;
    const fixed = events.writer.Clock{ .ctx = &us, .now_us = struct {
        fn now(ctx: *anyopaque) u64 {
            const p: *u64 = @ptrCast(@alignCast(ctx));
            return p.*;
        }
    }.now };
    const id = try local_host.requestId(h.a(), fixed);
    try t.expect(std.mem.startsWith(u8, id.name, "local-ff-"));
    try t.expectEqual(@as(usize, "local-ff-".len + 8), id.name.len);
    for (id.name["local-ff-".len..]) |c| try t.expect(std.ascii.isDigit(c) or (c >= 'a' and c <= 'f'));
    _ = try events.writer.Id.init(id.name);
    var fa = t.FailingAllocator.init(h.a(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, local_host.requestId(fa.allocator(), fixed));
}

test "local_host: the downloads hand the runner a fetcher over the one network client, which is closed with them" {
    var d: local_host.Downloads = undefined;
    d.init(t.allocator);
    defer d.deinit();
    const f = d.fetcher();
    try t.expect(f.ctx == @as(*anyopaque, &d.get));
}

test "local_host: a session is the working directory, its path, this program and an id of a request, and ends with its directory closed" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var s: local_host.Session = undefined;
    try s.open(&h.ctx, "9.9-test");
    defer s.close();
    const cfg = s.local.config;
    try t.expectEqualStrings(try h.tmp.dir.realpathAlloc(h.a(), "."), cfg.project_root);
    try t.expectEqualStrings("9.9-test", cfg.engine);
    try t.expectEqualStrings(try std.fs.selfExePathAlloc(h.a()), cfg.program);
    try t.expect(std.mem.startsWith(u8, cfg.request.name, "local-"));
    try t.expect(cfg.fetcher != null);
    _ = s.runner();
}

const SessionCall = struct {
    ctx: @import("ctx.zig").Ctx,

    pub fn call(self: SessionCall, a: Allocator) !bool {
        var c = self.ctx;
        c.a = a;
        var s: local_host.Session = undefined;
        s.open(&c, "v") catch return false;
        s.close();
        return true;
    }
};

test "local_host: an allocation that fails while a session is opened is the open's error and leaks no directory" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try kit.sweepOom(SessionCall{ .ctx = h.ctx }, true);
}

test "local_host: a working directory the session cannot open to read is the open's error, AccessDenied, and nothing is opened (defect: a session over a directory it cannot list)" {
    if (std.posix.geteuid() == 0) {
        std.debug.print("skipped: the superuser is not held back by a directory with no permissions ", .{});
        return error.SkipZigTest;
    }
    const h = try kit.Harness.create();
    defer h.destroy();
    // Outside the checkout (tools/testkit/README.md): in a local run buck2's file watcher fails the next command on a directory below the
    // root that it may not list, or whose entries it may not stat.
    var out = try outside_scratch.tmpDir();
    defer out.cleanup();
    try out.dir.makeDir("shut");
    var shut = try out.dir.openDir("shut", .{});
    defer shut.close();
    // By name through its parent: `shut` is open without iteration, a handle that cannot change the mode itself. Read but no search: opening
    // `.` below the handle needs search, so the open is refused, while the directory stays readable.
    try outside_scratch.lock(out.dir, "shut", 0o400);
    defer std.posix.fchmodat(out.dir.fd, "shut", 0o700, 0) catch {};
    try std.posix.faccessat(out.dir.fd, "shut", std.posix.R_OK, 0);
    var c = h.ctx;
    c.dir = shut;
    var s: local_host.Session = undefined;
    try t.expectError(error.AccessDenied, s.open(&c, "v"));
}
