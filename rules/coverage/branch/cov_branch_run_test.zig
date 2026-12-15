//! Unit tests of `cov_branch run` (cov_branch_run.zig), run by `zig test` as a build action (`:cov_branch_unit`). The test binary and
//! llvm-profdata are a stand-in (`Fake`, a Runner) that writes what the real program would (raw profiles, the merged profile, `show`'s
//! listing, an exit status), so every decision of the subcommand is reached without a test or LLVM. The shipped executable is run as a
//! process by cov_branch_run_exe_test.zig; what a real run does end to end is the branch records of examples/mojo/branches.

const std = @import("std");
const proc = @import("proc.zig");
const common = @import("cov_branch_common.zig");
const r = @import("cov_branch_run.zig");
const testing = std.testing;

const SHOW_OK = "Counters:\n  main:\n    Hash: 0x1\n    Counters: 2\n    Block counts: [1, 0]\nInstrumentation level: IR  entry_first = 0\nFunction count: 1\nTotal number of blocks: 2\nTotal count: 1\nTotal functions: 1\n";

/// A raw profile header: the 64-bit magic, the version and the variant flags.
fn raw(version: u32, flags: u32) [16]u8 {
    var b: [16]u8 = undefined;
    std.mem.writeInt(u64, b[0..8], r.RAW_MAGIC, .little);
    std.mem.writeInt(u32, b[8..12], version, .little);
    std.mem.writeInt(u32, b[12..16], flags, .little);
    return b;
}

const Fake = struct {
    /// The test binary's exit status, and the raw profiles it writes (name -> bytes) under LLVM_PROFILE_FILE's directory.
    test_status: proc.Status = .{ .exited = 0 },
    raws: []const []const u8 = &.{"a.profraw"},
    raw_bytes: []const u8 = "",
    merge_status: proc.Status = .{ .exited = 0 },
    merge_log: []const u8 = "",
    show_status: proc.Status = .{ .exited = 0 },
    show_text: []const u8 = SHOW_OK,
    /// The step whose start fails (error.ForkFailed), or none.
    fail_start: ?[]const u8 = null,
    /// The error the failing start reports.
    start_error: anyerror = error.ForkFailed,
    /// Paths relative to the test's working directory that the stand-in test reads while it runs (`seen` gets one `path=<contents>` line each, or
    /// `path=<missing>`), as the real test reads its files; and, for the directories TMPDIR and HOME name, whether they were there and empty.
    probe: []const []const u8 = &.{},
    /// When set, the stand-in's own allocations come from it, whatever allocator the subcommand passes (a test that makes the subcommand's allocator fail).
    fixed: ?std.mem.Allocator = null,
    seen: std.ArrayList(u8),
    calls: std.ArrayList(proc.Spec),

    fn init() Fake {
        return .{ .calls = std.ArrayList(proc.Spec).empty, .seen = std.ArrayList(u8).empty };
    }

    fn look(self: *Fake, alloc: std.mem.Allocator, spec: proc.Spec) !void {
        const w = self.seen.writer(alloc);
        for (self.probe) |rel| {
            const path = try std.fs.path.join(alloc, &.{ spec.cwd.?, rel });
            if (std.fs.cwd().readFileAlloc(alloc, path, 1 << 20)) |bytes| {
                try w.print("{s}={s}\n", .{ rel, bytes });
            } else |_| try w.print("{s}=<missing>\n", .{rel});
        }
        try w.print("binary={s}\n", .{if (std.fs.cwd().access(spec.argv[0], .{})) |_| "there" else |_| "<missing>"});
        for ([_][]const u8{ "TMPDIR", "TEST_TMPDIR", "HOME" }) |name| {
            const dir = envValue(spec.env, name) orelse {
                try w.print("{s}=<unset>\n", .{name});
                continue;
            };
            var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch {
                try w.print("{s}=<missing>\n", .{name});
                continue;
            };
            defer d.close();
            var it = d.iterate();
            try w.print("{s}={s}\n", .{ name, if ((try it.next()) == null) "empty" else "not empty" });
        }
    }

    fn runner(self: *Fake) common.Runner {
        return .{ .ptr = self, .runFn = &run };
    }

    fn write(path: []const u8, data: []const u8) !void {
        var f = try std.fs.cwd().createFile(path, .{});
        defer f.close();
        try f.writeAll(data);
    }

    fn envValue(env: []const []const u8, name: []const u8) ?[]const u8 {
        for (env) |e| if (std.mem.startsWith(u8, e, name) and e.len > name.len and e[name.len] == '=') return e[name.len + 1 ..];
        return null;
    }

    fn run(ptr: *anyopaque, alloc_in: std.mem.Allocator, spec: proc.Spec) anyerror!proc.Outcome {
        const self: *Fake = @ptrCast(@alignCast(ptr));
        const alloc = self.fixed orelse alloc_in;
        var copy = spec;
        copy.argv = try alloc.dupe([]const u8, spec.argv);
        copy.env = try alloc.dupe([]const u8, spec.env);
        try self.calls.append(alloc, copy);
        const is_test = spec.argv.len == 1;
        const step: []const u8 = if (is_test) "test" else spec.argv[1];
        if (self.fail_start) |f| if (std.mem.eql(u8, f, step)) return self.start_error;
        if (is_test) {
            try self.look(alloc, spec);
            // The profile file name template, as the runtime expands %p.
            const tmpl = envValue(spec.env, "LLVM_PROFILE_FILE").?;
            const dir = std.fs.path.dirname(tmpl).?;
            for (self.raws) |name| {
                const path = try std.fs.path.join(alloc, &.{ dir, name });
                if (std.fs.path.dirname(path)) |d| try std.fs.cwd().makePath(d);
                try write(path, self.raw_bytes);
            }
            return .{ .status = self.test_status };
        }
        if (std.mem.eql(u8, step, "merge")) {
            try write(spec.stdout_path.?, self.merge_log);
            if (self.merge_status == .exited and self.merge_status.exited == 0) try write(spec.argv[3], "indexed");
            return .{ .status = self.merge_status };
        }
        try write(spec.stdout_path.?, self.show_text);
        return .{ .status = self.show_status };
    }
};

const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    root: []const u8 = "",
    err: std.ArrayList(u8) = undefined,

    fn init() !Case {
        var c = Case{ .arena = std.heap.ArenaAllocator.init(testing.allocator), .tmp = testing.tmpDir(.{}) };
        c.root = try c.tmp.dir.realpathAlloc(c.arena.allocator(), ".");
        c.err = std.ArrayList(u8).empty;
        try c.put("tc/compiler/lib/libKGENCompilerRTShared.so", "so");
        try c.put("share/tests/test_one.mojo", "def main(): pass\n");
        try c.put("bin/test_one", "binary");
        try c.tmp.dir.makePath("llvm/bin");
        try c.tmp.dir.writeFile(.{ .sub_path = "llvm/bin/llvm-profdata", .data = "#!", .flags = .{ .mode = 0o755 } });
        try c.tmp.dir.makePath("out");
        return c;
    }

    fn put(self: *Case, path: []const u8, data: []const u8) !void {
        if (std.fs.path.dirname(path)) |d| try self.tmp.dir.makePath(d);
        try self.tmp.dir.writeFile(.{ .sub_path = path, .data = data });
    }

    fn deinit(self: *Case) void {
        self.tmp.cleanup();
        self.arena.deinit();
    }

    fn a(self: *Case) std.mem.Allocator {
        return self.arena.allocator();
    }

    fn p(self: *Case, rel: []const u8) []const u8 {
        return std.fmt.allocPrint(self.a(), "{s}/{s}", .{ self.root, rel }) catch unreachable;
    }

    fn where(self: *Case) common.Where {
        return .{ .cwd = self.root, .k = self.p("scratch/cov_branch_run"), .env = &.{ "HOME=/h/user", "PATH=/usr/bin:/bin", "ZED=1" } };
    }

    /// The flags, every path absolute (the access check on llvm-profdata reads the process's own working directory).
    fn argv(self: *Case) []const []const u8 {
        return self.a().dupe([]const u8, &.{ "--compiler", self.p("tc/compiler"), "--share", self.p("share"), "--label", "//pkg:test_one", "--profdata", self.p("llvm/bin/llvm-profdata"), "--raw-version", "11", "--binary", self.p("bin/test_one"), "--out", self.p("out/test_one.profdata") }) catch unreachable;
    }

    fn go(self: *Case, fake: *Fake) !u8 {
        return r.cli(self.a(), self.argv(), self.where(), fake.runner(), &self.err);
    }

    fn has(self: *Case, s: []const u8) !void {
        if (std.mem.indexOf(u8, self.err.items, s) == null) {
            std.debug.print("message does not hold '{s}':\n{s}\n", .{ s, self.err.items });
            return error.TestUnexpectedResult;
        }
    }

    fn exists(self: *Case, rel: []const u8) bool {
        self.tmp.dir.access(rel, .{}) catch return false;
        return true;
    }
};

fn good() [16]u8 {
    return raw(11, r.IR_BIT);
}

test "a run: the test in its tree with exactly its environment, then merge and show; the profile written, no message, the scratch removed" {
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    const b = good();
    fake.raw_bytes = &b;
    fake.probe = &.{"tests/test_one.mojo"};
    try testing.expectEqual(@as(u8, 0), try c.go(&fake));
    try testing.expectEqualStrings("", c.err.items);
    try testing.expectEqual(@as(usize, 3), fake.calls.items.len);
    const k = c.p("scratch/cov_branch_run");

    const t = fake.calls.items[0];
    try testing.expectEqual(@as(usize, 1), t.argv.len);
    try testing.expectEqualStrings(c.p("bin/test_one"), t.argv[0]);
    try testing.expectEqualStrings(c.p("share"), t.cwd.?);
    // Nothing of this tool's own environment reaches the test (its HOME=/h/user least of all): TMPDIR, TEST_TMPDIR and HOME are the run's own,
    // <scratch>/buildrules_test.<random>/{tmp,home}, in the default layout as in the installed one.
    try testing.expectEqual(@as(usize, 6), t.env.len);
    try testing.expectEqualStrings("PATH=/usr/bin:/bin", t.env[0]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "LD_LIBRARY_PATH={s}/lib", .{c.p("tc/compiler")}), t.env[1]);
    const tmp = envOf(t, "TMPDIR");
    const dir = std.fs.path.dirname(tmp).?;
    try testing.expect(std.mem.startsWith(u8, dir, try std.fmt.allocPrint(c.a(), "{s}/buildrules_test.", .{k})));
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "TMPDIR={s}/tmp", .{dir}), t.env[2]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "TEST_TMPDIR={s}/tmp", .{dir}), t.env[3]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "HOME={s}/home", .{dir}), t.env[4]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "LLVM_PROFILE_FILE={s}/prof/%p.profraw", .{k}), t.env[5]);
    // What the test found while it ran: its source in its working directory, and the three directories there and empty.
    try testing.expectEqualStrings("tests/test_one.mojo=def main(): pass\n\nbinary=there\nTMPDIR=empty\nTEST_TMPDIR=empty\nHOME=empty\n", fake.seen.items);

    const m = fake.calls.items[1];
    try testing.expectEqual(@as(usize, 5), m.argv.len);
    try testing.expectEqualStrings(c.p("llvm/bin/llvm-profdata"), m.argv[0]);
    try testing.expectEqualStrings("merge", m.argv[1]);
    try testing.expectEqualStrings("-o", m.argv[2]);
    try testing.expectEqualStrings(c.p("out/test_one.profdata"), m.argv[3]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "{s}/prof/a.profraw", .{k}), m.argv[4]);
    try testing.expectEqual(@as(usize, 1), m.env.len);
    try testing.expectEqualStrings("LC_ALL=C", m.env[0]);
    try testing.expect(m.stderr_to_stdout);

    const s = fake.calls.items[2];
    try testing.expectEqualStrings("show", s.argv[1]);
    try testing.expectEqualStrings(c.p("out/test_one.profdata"), s.argv[2]);

    try testing.expectEqualStrings("indexed", try c.tmp.dir.readFileAlloc(c.a(), "out/test_one.profdata", 100));
    try testing.expect(!c.exists("scratch/cov_branch_run"));
}

test "the test's --env entries come before LLVM_PROFILE_FILE, which is always the run's own" {
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    const b = good();
    fake.raw_bytes = &b;
    var full = std.ArrayList([]const u8).empty;
    try full.appendSlice(c.a(), c.argv());
    try full.appendSlice(c.a(), &.{ "--env", "A=1", "--env", "B=two words" });
    try testing.expectEqual(@as(u8, 0), try r.cli(c.a(), full.items, c.where(), fake.runner(), &c.err));
    const env = fake.calls.items[0].env;
    try testing.expectEqual(@as(usize, 8), env.len);
    try testing.expectEqualStrings("A=1", env[2]);
    try testing.expectEqualStrings("B=two words", env[3]);
    try testing.expect(std.mem.startsWith(u8, env[4], "TMPDIR="));
    try testing.expect(std.mem.startsWith(u8, env[7], "LLVM_PROFILE_FILE="));
}

test "each --lib-dir follows the compiler's lib on the library path, in the order given and made absolute; the rest of the environment is as it was" {
    // Defect caught: a shared native library the instrumented binary loads that the run cannot find (an ordinary test finds it in the lib/ beside
    // it), or that shadows the compiler's runtime library (the compiler's directory comes first).
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    const b = good();
    fake.raw_bytes = &b;
    var full = std.ArrayList([]const u8).empty;
    try full.appendSlice(c.a(), c.argv());
    try full.appendSlice(c.a(), &.{ "--lib-dir", c.p("natives"), "--env", "A=1", "--lib-dir", "rel/libs" });
    try testing.expectEqual(@as(u8, 0), try r.cli(c.a(), full.items, c.where(), fake.runner(), &c.err));
    const env = fake.calls.items[0].env;
    try testing.expectEqual(@as(usize, 7), env.len);
    try testing.expectEqualStrings("PATH=/usr/bin:/bin", env[0]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "LD_LIBRARY_PATH={s}/lib:{s}:{s}/rel/libs", .{ c.p("tc/compiler"), c.p("natives"), c.root }), env[1]);
    try testing.expectEqualStrings("A=1", env[2]);
    try testing.expect(std.mem.startsWith(u8, env[6], "LLVM_PROFILE_FILE="));
}

test "--lib-dir is repeatable, and an empty one is a usage error" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const full = [_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "11", "--binary", "b", "--out", "o" };
    const none =(try r.parseArgs(a, &full, &why)).?;
    try testing.expectEqual(@as(usize, 0), none.lib_dirs.len);
    const two = (try r.parseArgs(a, &([_][]const u8{ "--lib-dir", "x" } ++ full ++ [_][]const u8{ "--lib-dir", "y" }), &why)).?;
    try testing.expectEqual(@as(usize, 2), two.lib_dirs.len);
    try testing.expectEqualStrings("x", two.lib_dirs[0]);
    try testing.expectEqualStrings("y", two.lib_dirs[1]);
    try testing.expect((try r.parseArgs(a, &(full ++ [_][]const u8{ "--lib-dir", "" }), &why)) == null);
    try testing.expectEqualStrings("--lib-dir is empty", why);
    try testing.expect((try r.parseArgs(a, &(full ++ [_][]const u8{"--lib-dir"}), &why)) == null);
    try testing.expectEqualStrings("unknown argument --lib-dir", why);
}

test "--data-env names the tree the test runs in, absolute, after the --env entries and the library path; the test's working directory is that tree" {
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    const b = good();
    fake.raw_bytes = &b;
    var full = std.ArrayList([]const u8).empty;
    try full.appendSlice(c.a(), c.argv());
    try full.appendSlice(c.a(), &.{ "--lib-dir", c.p("natives"), "--env", "A=1", "--data-env", "BUILDRULES_TEST_DATA" });
    try testing.expectEqual(@as(u8, 0), try r.cli(c.a(), full.items, c.where(), fake.runner(), &c.err));
    const t = fake.calls.items[0];
    try testing.expectEqual(@as(usize, 8), t.env.len);
    try testing.expectEqualStrings("A=1", t.env[2]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "BUILDRULES_TEST_DATA={s}", .{c.p("share")}), t.env[3]);
    try testing.expectEqualStrings(c.p("share"), t.cwd.?);
    try testing.expect(std.mem.startsWith(u8, t.env[4], "TMPDIR="));
    try testing.expect(std.mem.startsWith(u8, t.env[7], "LLVM_PROFILE_FILE="));
}

test "--data-env: a name the run sets itself, an empty one, one with '=' and a repeat are usage errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const full = [_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "11", "--binary", "b", "--out", "o" };
    for ([_][]const u8{ "PATH", "LD_LIBRARY_PATH", "LLVM_PROFILE_FILE", "", "A=B" }) |n| {
        try testing.expect((try r.parseArgs(a, &(full ++ [_][]const u8{ "--data-env", n }), &why)) == null);
        try testing.expectEqualStrings(try std.fmt.allocPrint(a, "--data-env '{s}' is not a variable name a branch coverage run may set", .{n}), why);
    }
    try testing.expect((try r.parseArgs(a, &(full ++ [_][]const u8{ "--data-env", "X", "--data-env", "Y" }), &why)) == null);
    try testing.expectEqualStrings("--data-env given twice", why);
    const ok = (try r.parseArgs(a, &(full ++ [_][]const u8{ "--data-env", "X" }), &why)).?;
    try testing.expectEqualStrings("X", ok.data_env);
}

test "a test that fails fails the action with its own exit status, the label and the reason; nothing is merged" {
    for ([_]struct { st: proc.Status, rc: u8 }{ .{ .st = .{ .exited = 3 }, .rc = 3 }, .{ .st = .{ .signaled = 11 }, .rc = 139 } }) |cs| {
        var c = try Case.init();
        defer c.deinit();
        var fake = Fake.init();
        fake.test_status = cs.st;
        try testing.expectEqual(cs.rc, try c.go(&fake));
        try c.has("BRANCH COVERAGE RUN FAILED: //pkg:test_one\n");
        try c.has(try std.fmt.allocPrint(c.a(), "The test failed instrumented for branch coverage (exit {d})", .{cs.rc}));
        try testing.expectEqual(@as(usize, 1), fake.calls.items.len);
        try testing.expect(!c.exists("out/test_one.profdata"));
        // The run's private directories are kept in the scratch directory for the failure's reader, with what the test wrote there.
        try std.fs.cwd().access(envOf(fake.calls.items[0], "TMPDIR"), .{});
        try std.fs.cwd().access(envOf(fake.calls.items[0], "HOME"), .{});
    }
}

test "a test that wrote no profile fails the action, saying where it looked" {
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    fake.raws = &.{};
    try testing.expectEqual(@as(u8, 1), try c.go(&fake));
    try c.has("The test passed but wrote no .profraw under ");
    try c.has("/prof (LLVM_PROFILE_FILE)");
    try testing.expectEqual(@as(usize, 1), fake.calls.items.len);
}

test "every raw profile is checked, found at any depth and in order; a child's profile counts" {
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    const b = good();
    fake.raw_bytes = &b;
    fake.raws = &.{ "b.profraw", "sub/a.profraw", "c.txt" };
    try testing.expectEqual(@as(u8, 0), try c.go(&fake));
    const m = fake.calls.items[1];
    // c.txt is no profile; sub/a.profraw sorts after b.profraw by path.
    try testing.expectEqual(@as(usize, 6), m.argv.len);
    try testing.expect(std.mem.endsWith(u8, m.argv[4], "/prof/b.profraw"));
    try testing.expect(std.mem.endsWith(u8, m.argv[5], "/prof/sub/a.profraw"));
}

test "a raw profile of another magic, version or without the IR bit is refused, naming it" {
    const v10 = raw(10, r.IR_BIT);
    const no_ir = raw(11, 0);
    const whole = raw(11, r.IR_BIT);
    const cases = [_]struct { bytes: []const u8, msg: []const u8 }{
        .{ .bytes = "", .msg = "a.profraw does not start with the 64-bit raw profile magic" },
        .{ .bytes = "\x81rpr", .msg = "a.profraw does not start with the 64-bit raw profile magic" },
        .{ .bytes = &v10, .msg = "a.profraw has raw profile version 10, not 11" },
        .{ .bytes = &no_ir, .msg = "a.profraw has variant flags 0x00000000, without the IR-instrumentation bit" },
        // A header cut short is refused at the field it lacks, however its bytes read.
        .{ .bytes = whole[0..12], .msg = "a.profraw has variant flags 0x00000000" },
        .{ .bytes = whole[0..10], .msg = "a.profraw has raw profile version 11, not 11" },
    };
    for (cases) |cs| {
        var c = try Case.init();
        defer c.deinit();
        var fake = Fake.init();
        fake.raw_bytes = cs.bytes;
        try testing.expectEqual(@as(u8, 1), try c.go(&fake));
        try c.has("BRANCH COVERAGE RUN FAILED: //pkg:test_one\n");
        try c.has(cs.msg);
        try testing.expectEqual(@as(usize, 1), fake.calls.items.len);
    }
}

test "a merge that fails: a version mismatch says which version llvm-profdata expects; any other refusal says how many profiles" {
    {
        var c = try Case.init();
        defer c.deinit();
        var fake = Fake.init();
        const b = good();
        fake.raw_bytes = &b;
        fake.merge_status = .{ .exited = 1 };
        fake.merge_log = "warning: x.profraw: raw profile version mismatch: Profile uses raw profile format version = 12; expected version = 11\nerror: no profile can be merged\n";
        try testing.expectEqual(@as(u8, 1), try c.go(&fake));
        try c.has("llvm-profdata refused a raw profile of version 11: it expects 11: warning: x.profraw: raw profile version mismatch");
        try testing.expectEqual(@as(usize, 2), fake.calls.items.len);
    }
    {
        var c = try Case.init();
        defer c.deinit();
        var fake = Fake.init();
        const b = good();
        fake.raw_bytes = &b;
        fake.merge_status = .{ .signaled = 9 };
        fake.merge_log = "one\ntwo\nthree\nfour\n";
        try testing.expectEqual(@as(u8, 1), try c.go(&fake));
        try c.has("llvm-profdata merge failed on 1 raw profile(s): one two three ");
        try testing.expect(std.mem.indexOf(u8, c.err.items, "four") == null);
    }
}

test "mergeRefusal lists each expected version once, sorted; a trailing mismatch line without digits is skipped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const log = "raw profile version mismatch; expected version = 12\nraw profile version mismatch; expected version = 11\nraw profile version mismatch; expected version = 12\nraw profile version mismatch; expected version = \n";
    const got = try r.mergeRefusal(a, log, 13, 2);
    try testing.expect(std.mem.indexOf(u8, got, "refused a raw profile of version 13: it expects 11 12: ") != null);
}

test "a show that fails, or that is not an IR profile with one positive function count, is refused" {
    const cases = [_]struct { st: proc.Status, text: []const u8, msg: []const u8 }{
        .{ .st = .{ .exited = 1 }, .text = "error: bad\nmore\nlast\n", .msg = "llvm-profdata show failed on the merged profile: error: bad more " },
        .{ .st = .{ .exited = 0 }, .text = "Instrumentation level: Front-end\nTotal functions: 1\n", .msg = "the merged profile is not an IR-instrumentation profile: Instrumentation level: Front-end" },
        .{ .st = .{ .exited = 0 }, .text = "Instrumentation level: IR\nTotal functions: 0\n", .msg = "the merged profile has no function: Instrumentation level: IR Total functions: 0 " },
        .{ .st = .{ .exited = 0 }, .text = "Instrumentation level: IR\n", .msg = "the merged profile has no function" },
        .{ .st = .{ .exited = 0 }, .text = "Instrumentation level: IR\nTotal functions: 1\nTotal functions: 2\n", .msg = "the merged profile has no function" },
    };
    for (cases) |cs| {
        var c = try Case.init();
        defer c.deinit();
        var fake = Fake.init();
        const b = good();
        fake.raw_bytes = &b;
        fake.show_status = cs.st;
        fake.show_text = cs.text;
        try testing.expectEqual(@as(u8, 1), try c.go(&fake));
        try c.has(cs.msg);
    }
}

test "a program that cannot start is exit 2, naming it" {
    for ([_][]const u8{ "test", "merge", "show" }) |step| {
        var c = try Case.init();
        defer c.deinit();
        var fake = Fake.init();
        const b = good();
        fake.raw_bytes = &b;
        fake.fail_start = step;
        try testing.expectEqual(@as(u8, 2), try c.go(&fake));
        const who = c.p(if (std.mem.eql(u8, step, "test")) "bin/test_one" else "llvm/bin/llvm-profdata");
        try c.has(try std.fmt.allocPrint(c.a(), "cov_branch run: cannot run {s}: ForkFailed", .{who}));
    }
}

test "an llvm-profdata that is not there is a usage error, before the test runs" {
    var c = try Case.init();
    defer c.deinit();
    try c.tmp.dir.deleteFile("llvm/bin/llvm-profdata");
    var fake = Fake.init();
    try testing.expectEqual(@as(u8, 2), try c.go(&fake));
    try c.has(try std.fmt.allocPrint(c.a(), "cov_branch run: {s} is missing", .{c.p("llvm/bin/llvm-profdata")}));
    try testing.expectEqual(@as(usize, 0), fake.calls.items.len);
}

test "usage errors: a missing, repeated, empty, unknown or valueless flag, a bad version, a bad --env" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const full = [_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "11", "--binary", "b", "--out", "o" };
    var i: usize = 0;
    while (i < full.len) : (i += 2) {
        var v = std.ArrayList([]const u8).empty;
        try v.appendSlice(a, full[0..i]);
        try v.appendSlice(a, full[i + 2 ..]);
        try testing.expect((try r.parseArgs(a, v.items, &why)) == null);
        try testing.expectEqualStrings(try std.fmt.allocPrint(a, "{s} is missing", .{full[i]}), why);
    }
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &(full ++ [_][]const u8{ "--out", "p" }), .why = "--out given twice" },
        .{ .argv = &(full ++ [_][]const u8{ "--gate", "g" }), .why = "unknown argument --gate" },
        .{ .argv = &(full ++ [_][]const u8{"--env"}), .why = "unknown argument --env" },
        .{ .argv = &(full ++ [_][]const u8{ "--env", "NOEQUALS" }), .why = "--env 'NOEQUALS' is not NAME=VALUE" },
        .{ .argv = &(full ++ [_][]const u8{ "--env", "=v" }), .why = "--env '=v' is not NAME=VALUE" },
        .{ .argv = &(full ++ [_][]const u8{ "--env", "LLVM_PROFILE_FILE=/x" }), .why = "--env LLVM_PROFILE_FILE: a branch coverage run sets it itself (where the test's profile is written)" },
        .{ .argv = &([_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "0", "--binary", "b", "--out", "o" }), .why = "--raw-version is '0', not a version" },
        .{ .argv = &([_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "011", "--binary", "b", "--out", "o" }), .why = "--raw-version is '011', not a version" },
        .{ .argv = &([_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "1x", "--binary", "b", "--out", "o" }), .why = "--raw-version is '1x', not a version" },
        .{ .argv = &([_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "99999999999", "--binary", "b", "--out", "o" }), .why = "--raw-version is '99999999999', not a version" },
        .{ .argv = &([_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "", "--binary", "b", "--out", "o" }), .why = "--raw-version is empty" },
    };
    for (cases) |cs| {
        try testing.expect((try r.parseArgs(a, cs.argv, &why)) == null);
        try testing.expectEqualStrings(cs.why, why);
    }
    const ok = (try r.parseArgs(a, &(full ++ [_][]const u8{ "--env", "A=1", "--env", "B=" }), &why)).?;
    try testing.expectEqual(@as(u32, 11), ok.raw_version);
    try testing.expectEqual(@as(usize, 2), ok.env.len);
    try testing.expectEqualStrings("B=", ok.env[1]);
    // Through cli: the message and the usage line, exit 2, nothing run.
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    try testing.expectEqual(@as(u8, 2), try r.cli(c.a(), &.{ "--share", "s" }, c.where(), fake.runner(), &c.err));
    try c.has("cov_branch run: usage error: --compiler is missing\n" ++ r.USAGE ++ "\n");
    try testing.expectEqual(@as(usize, 0), fake.calls.items.len);
}

test "headJoined: the first N lines, each that ended in a newline followed by a space; a last line without a newline is kept as it is" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("", try r.headJoined(a, "", 3));
    try testing.expectEqualStrings("a b ", try r.headJoined(a, "a\nb\nc\n", 2));
    try testing.expectEqualStrings("a b", try r.headJoined(a, "a\nb", 3));
    try testing.expectEqualStrings("a ", try r.headJoined(a, "a\n", 3));
}

/// The installed flags after the common ones, and the stand-in test's view of the run: the layout the test finds, read while the test runs.
fn installedArgs(c: *Case, extra: []const []const u8) ![]const []const u8 {
    var full = std.ArrayList([]const u8).empty;
    try full.appendSlice(c.a(), c.argv());
    try full.appendSlice(c.a(), &.{ "--installed", "--data", c.p("data"), "--data-env", "BUILDRULES_TEST_DATA", "--env", "A=1" });
    try full.appendSlice(c.a(), extra);
    return full.items;
}

fn envOf(spec: proc.Spec, name: []const u8) []const u8 {
    return Fake.envValue(spec.env, name).?;
}

test "installed: the test is started as <root>/bin/<name> in <root>, which holds the sources; its data is <root>/share; TMPDIR, TEST_TMPDIR and HOME are private and empty" {
    var c = try Case.init();
    defer c.deinit();
    try c.put("data/golden/greeting.txt", "hello");
    try c.put("bin/lib/libn.so", "native beside the binary");
    var fake = Fake.init();
    const b = good();
    fake.raw_bytes = &b;
    fake.probe = &.{ "tests/test_one.mojo", "share/golden/greeting.txt", "bin/lib/libn.so", "bin/test_one", "data" };
    try testing.expectEqual(@as(u8, 0), try r.cli(c.a(), try installedArgs(&c, &.{}), c.where(), fake.runner(), &c.err));
    try testing.expectEqualStrings("", c.err.items);
    const t = fake.calls.items[0];

    // The program is the installed copy: <scratch>/buildrules_test.<random>/root/bin/test_one, and its directory's parent is the working directory.
    const exe = t.argv[0];
    try testing.expect(std.mem.startsWith(u8, exe, c.p("scratch/cov_branch_run/buildrules_test.")));
    try testing.expect(std.mem.endsWith(u8, exe, "/root/bin/test_one"));
    const root = std.fs.path.dirname(std.fs.path.dirname(exe).?).?;
    try testing.expectEqualStrings(root, t.cwd.?);

    // What the test found: the sources and the data in the root, the library beside the binary, the binary itself; nothing of the data tree's own name.
    try testing.expectEqualStrings("binary=there\nTMPDIR=empty\nTEST_TMPDIR=empty\nHOME=empty\n", fake.seen.items[std.mem.indexOf(u8, fake.seen.items, "binary=").?..]);
    try testing.expect(std.mem.startsWith(u8, fake.seen.items, "tests/test_one.mojo=def main(): pass\n\nshare/golden/greeting.txt=hello\nbin/lib/libn.so=native beside the binary\nbin/test_one=binary\ndata=<missing>\n"));

    // The environment: the data variable names <root>/share, the scratch variables the private directories, the profile file still last.
    try testing.expectEqual(@as(usize, 8), t.env.len);
    try testing.expectEqualStrings("A=1", t.env[2]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "BUILDRULES_TEST_DATA={s}/share", .{root}), t.env[3]);
    const scratch = std.fs.path.dirname(root).?;
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "{s}/tmp", .{scratch}), envOf(t, "TMPDIR"));
    try testing.expectEqualStrings(envOf(t, "TMPDIR"), envOf(t, "TEST_TMPDIR"));
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "{s}/home", .{scratch}), envOf(t, "HOME"));
    try testing.expect(std.mem.startsWith(u8, t.env[7], "LLVM_PROFILE_FILE="));

    // The tree and the binary it was made from are as they were, and a success takes the layout away with the scratch directory.
    try testing.expect(!c.exists("share/bin"));
    try testing.expect(!c.exists("share/share"));
    try testing.expect(!c.exists("scratch/cov_branch_run"));
    try testing.expectEqualStrings("indexed", try c.tmp.dir.readFileAlloc(c.a(), "out/test_one.profdata", 100));
}

test "installed: a failed test leaves its layout in the scratch directory, and without --data the root/share it finds is empty" {
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    fake.test_status = .{ .exited = 3 };
    var full = std.ArrayList([]const u8).empty;
    try full.appendSlice(c.a(), c.argv());
    try full.appendSlice(c.a(), &.{ "--installed", "--data-env", "BUILDRULES_TEST_DATA" });
    try testing.expectEqual(@as(u8, 3), try r.cli(c.a(), full.items, c.where(), fake.runner(), &c.err));
    const t = fake.calls.items[0];
    const root = std.fs.path.dirname(std.fs.path.dirname(t.argv[0]).?).?;
    try testing.expectEqualStrings(try std.fmt.allocPrint(c.a(), "BUILDRULES_TEST_DATA={s}/share", .{root}), t.env[2]);
    var share = try std.fs.cwd().openDir(try std.fmt.allocPrint(c.a(), "{s}/share", .{root}), .{ .iterate = true });
    defer share.close();
    var it = share.iterate();
    try testing.expect((try it.next()) == null);
    try std.fs.cwd().access(t.argv[0], .{});
}

test "installed: a tree that holds a bin or a share is refused with exit 1, the test never starts, and no private directory is left" {
    for ([_][]const u8{ "bin", "share" }) |name| {
        var c = try Case.init();
        defer c.deinit();
        try c.put(try std.fmt.allocPrint(c.a(), "share/{s}/f", .{name}), "x");
        try c.put("data/f", "y");
        var fake = Fake.init();
        try testing.expectEqual(@as(u8, 1), try r.cli(c.a(), try installedArgs(&c, &.{}), c.where(), fake.runner(), &c.err));
        try c.has("cov_branch run: cannot stage the run in ");
        try c.has("TreeHoldsLayoutName");
        try testing.expectEqual(@as(usize, 0), fake.calls.items.len);
        var k = try c.tmp.dir.openDir("scratch/cov_branch_run", .{ .iterate = true });
        defer k.close();
        var it = k.iterate();
        while (try it.next()) |e| try testing.expectEqualStrings("prof", e.name);
    }
}

test "installed: data or a binary that is not there is a staging error, exit 1" {
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    try testing.expectEqual(@as(u8, 1), try r.cli(c.a(), try installedArgs(&c, &.{}), c.where(), fake.runner(), &c.err));
    try c.has("cov_branch run: cannot stage the run in ");
    try c.has("FileNotFound");
    try testing.expectEqual(@as(usize, 0), fake.calls.items.len);
}

test "--installed takes no value, in any place among the flags; --data takes a directory and needs --installed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const full = [_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "11", "--binary", "b", "--out", "o" };
    const before = (try r.parseArgs(a, &([_][]const u8{"--installed"} ++ full), &why)).?;
    const middle = (try r.parseArgs(a, &(full[0..6].* ++ [_][]const u8{"--installed"} ++ full[6..].*), &why)).?;
    const after = (try r.parseArgs(a, &(full ++ [_][]const u8{ "--installed", "--data", "d" }), &why)).?;
    try testing.expect(before.installed and middle.installed and after.installed);
    try testing.expectEqualStrings("o", before.out);
    try testing.expectEqualStrings("o", middle.out);
    try testing.expectEqualStrings("s", middle.share);
    try testing.expectEqualStrings("d", after.data);
    const plain = (try r.parseArgs(a, &full, &why)).?;
    try testing.expect(!plain.installed);
    try testing.expectEqualStrings("", plain.data);

    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &(full ++ [_][]const u8{ "--data", "d" }), .why = "--data needs --installed" },
        .{ .argv = &(full ++ [_][]const u8{ "--installed", "--installed" }), .why = "--installed given twice" },
        .{ .argv = &(full ++ [_][]const u8{ "--installed", "--data", "d", "--data", "e" }), .why = "--data given twice" },
        .{ .argv = &(full ++ [_][]const u8{ "--installed", "--data", "" }), .why = "--data is empty" },
        .{ .argv = &(full ++ [_][]const u8{ "--installed", "--data" }), .why = "unknown argument --data" },
    };
    for (cases) |cs| {
        try testing.expect((try r.parseArgs(a, cs.argv, &why)) == null);
        try testing.expectEqualStrings(cs.why, why);
    }
}

test "TMPDIR, TEST_TMPDIR and HOME are the run's own in either layout, so --env and --data-env may not name them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const full = [_][]const u8{ "--compiler", "c", "--share", "s", "--label", "l", "--profdata", "p", "--raw-version", "11", "--binary", "b", "--out", "o" };
    for ([_][]const []const u8{ &.{}, &.{"--installed"} }) |layout| {
        for ([_][]const u8{ "TMPDIR", "TEST_TMPDIR", "HOME" }) |n| {
            var v = std.ArrayList([]const u8).empty;
            try v.appendSlice(a, &full);
            try v.appendSlice(a, layout);
            const base = v.items.len;
            try v.appendSlice(a, &.{ "--env", try std.fmt.allocPrint(a, "{s}=/x", .{n}) });
            try testing.expect((try r.parseArgs(a, v.items, &why)) == null);
            try testing.expectEqualStrings(try std.fmt.allocPrint(a, "--env {s}=/x: a branch coverage run sets {s} itself (its private scratch directories)", .{ n, n }), why);
            v.shrinkRetainingCapacity(base);
            try v.appendSlice(a, &.{ "--data-env", n });
            try testing.expect((try r.parseArgs(a, v.items, &why)) == null);
            try testing.expectEqualStrings(try std.fmt.allocPrint(a, "--data-env '{s}' is a variable the run sets itself", .{n}), why);
        }
    }
    // A name that only starts like one of them is the test's own.
    const ok = (try r.parseArgs(a, &(full ++ [_][]const u8{ "--env", "HOMEDIR=/x", "--data-env", "TMPDIRS" }), &why)).?;
    try testing.expectEqualStrings("HOMEDIR=/x", ok.env[0]);
    try testing.expectEqualStrings("TMPDIRS", ok.data_env);
}

test "testEnv of the default layout: TMPDIR, TEST_TMPDIR and HOME are set once each, absolute, existing, empty, private to the run and never under /tmp" {
    // A branch coverage run of a test without the installed layout got none of the three, so the test fell back to /tmp, which can be a small
    // tmpfs: a test that writes files of tens of MiB there failed for want of space in this run alone.
    var c = try Case.init();
    defer c.deinit();
    var why: []const u8 = "";
    const args = (try r.parseArgs(c.a(), c.argv(), &why)).?;
    try testing.expect(!args.installed);
    const k = c.p("scratch/cov_branch_run");
    const one = try r.stage(c.a(), args, c.root, k);
    const two = try r.stage(c.a(), args, c.root, k);
    var tmps: [2][]const u8 = undefined;
    for ([_]r.Staged{ one, two }, 0..) |st, i| {
        // The default layout: the tree and the binary where they are.
        try testing.expectEqualStrings(c.p("share"), st.tree);
        try testing.expectEqualStrings(c.p("bin/test_one"), st.binary);
        const env = try r.testEnv(c.a(), args, c.root, k, st);
        for ([_][]const u8{ "TMPDIR", "TEST_TMPDIR", "HOME" }) |name| {
            var count: usize = 0;
            for (env) |e| {
                if (std.mem.startsWith(u8, e, name) and e.len > name.len and e[name.len] == '=') count += 1;
            }
            try testing.expectEqual(@as(usize, 1), count);
            const v = Fake.envValue(env, name).?;
            try testing.expect(std.fs.path.isAbsolute(v));
            try testing.expect(!std.mem.eql(u8, v, "/tmp") and !std.mem.startsWith(u8, v, "/tmp/"));
            try testing.expect(std.mem.startsWith(u8, v, try std.fmt.allocPrint(c.a(), "{s}/buildrules_test.", .{k})));
            var d = try std.fs.cwd().openDir(v, .{ .iterate = true });
            defer d.close();
            var it = d.iterate();
            try testing.expect((try it.next()) == null);
        }
        try testing.expectEqualStrings(Fake.envValue(env, "TMPDIR").?, Fake.envValue(env, "TEST_TMPDIR").?);
        try testing.expect(!std.mem.eql(u8, Fake.envValue(env, "TMPDIR").?, Fake.envValue(env, "HOME").?));
        tmps[i] = Fake.envValue(env, "TMPDIR").?;
    }
    // Two runs never share them.
    try testing.expect(!std.mem.eql(u8, tmps[0], tmps[1]));
}

const RULE = "==================================================================";

/// The text `runAll` prints for a refusal of the fixed label `//pkg:test_one` with `msg`.
fn bannerText(alloc: std.mem.Allocator, msg: []const u8) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}\nBRANCH COVERAGE RUN FAILED: //pkg:test_one\n{s}\n{s}\n", .{ RULE, msg, RULE });
}

/// A runner that cannot start `step` (out of memory): status 2 and exactly "cannot run <named>: OutOfMemory".
fn runnerOutOfMemory(step: []const u8, named: []const u8) !void {
    var c = try Case.init();
    defer c.deinit();
    var fake = Fake.init();
    const b = good();
    fake.raw_bytes = &b;
    fake.fail_start = step;
    fake.start_error = error.OutOfMemory;
    try testing.expectEqual(@as(u8, 2), try c.go(&fake));
    const want = try std.fmt.allocPrint(c.a(), "cov_branch run: cannot run {s}: OutOfMemory\n", .{c.p(named)});
    try testing.expectEqualStrings(want, c.err.items);
}

// Catches the runner failing to start the test (out of memory) being reported with another status or text.
test "a runner out of memory starting the test: status 2 and 'cannot run <binary>: OutOfMemory'" {
    try runnerOutOfMemory("test", "bin/test_one");
}

// Catches the runner failing to start llvm-profdata merge (out of memory) being reported with another status or text.
test "a runner out of memory starting llvm-profdata merge: status 2 and 'cannot run <llvm-profdata>: OutOfMemory'" {
    try runnerOutOfMemory("merge", "llvm/bin/llvm-profdata");
}

// Catches the runner failing to start llvm-profdata show (out of memory) being reported with another status or text.
test "a runner out of memory starting llvm-profdata show: status 2 and 'cannot run <llvm-profdata>: OutOfMemory'" {
    try runnerOutOfMemory("show", "llvm/bin/llvm-profdata");
}

const GOOD_RAW = raw(11, r.IR_BIT);

/// An outcome the run's own code gives when an allocation fails where it swallows the failure: `readHead` and `readAll` (cov_branch_run.zig) turn an
/// allocation failure into an empty read (`catch ""`), so the step reports a refusal of the empty text, with status 1, in place of OutOfMemory.
const Swallow = enum {
    /// readHead: the raw profile reads as empty, so it "does not start with the magic".
    head,
    /// readAll of the merge log: a failed merge reports an empty log.
    merge_log,
    /// readAll of show's output: a failed show reports empty output.
    show_failed,
    /// readAll of show's output: an empty listing "is not an IR-instrumentation profile".
    show_empty,

    fn text(self: Swallow, alloc: std.mem.Allocator) ![]const u8 {
        return bannerText(alloc, switch (self) {
            .head => "a.profraw does not start with the 64-bit raw profile magic (got '0000000000000000')",
            .merge_log => "llvm-profdata merge failed on 1 raw profile(s): ",
            .show_failed => "llvm-profdata show failed on the merged profile: ",
            .show_empty => "the merged profile is not an IR-instrumentation profile: ",
        });
    }
};

const Sweep = struct {
    name: []const u8,
    extra: []const []const u8 = &.{},
    expect: u8,
    /// False when the run ends before it stages (usage error, llvm-profdata missing).
    staged: bool = true,
    /// The swallowed failures this scenario can reach.
    swallows: []const Swallow = &.{},
    test_status: proc.Status = .{ .exited = 0 },
    raws: []const []const u8 = &.{"a.profraw"},
    raw_bytes: []const u8 = &GOOD_RAW,
    merge_status: proc.Status = .{ .exited = 0 },
    show_status: proc.Status = .{ .exited = 0 },
    show_text: []const u8 = SHOW_OK,
    fail_start: ?[]const u8 = null,
    drop_profdata: bool = false,
};

fn removeIfThere(dir: std.fs.Dir, path: []const u8, tree: bool) !void {
    const gone = if (tree) dir.deleteTree(path) else dir.deleteFile(path);
    gone catch |e| if (e != error.FileNotFound) return e;
}

// Catches an allocation failure answered with a status or text other than the step's own, in parsing, staging, running or reporting. Accepted
// as the failure, because that is today's outcome: the empty read of `readHead` and `readAll` (Swallow), exactly, only where a scenario lists it.
test "every allocation that fails in a run is OutOfMemory, or the step's own refusal: the scenario's status with its exact text, the stage failure, or a read that came back empty" {
    const both = [_]Swallow{ .head, .show_empty };
    const cases = [_]Sweep{
        .{ .name = "success", .expect = 0, .swallows = &both },
        .{ .name = "success with env, lib dir and data env", .expect = 0, .swallows = &both, .extra = &.{ "--env", "A=1", "--lib-dir", "libs", "--data-env", "DATA" } },
        .{ .name = "success installed", .expect = 0, .swallows = &both, .extra = &.{"--installed"} },
        .{ .name = "installed with a missing data dir", .expect = 1, .extra = &.{ "--installed", "--data", "nowhere" } },
        .{ .name = "usage: raw version 12 unreadable by the pinned tool", .expect = 2, .staged = false, .extra = &.{ "--raw-version", "12" } },
        .{ .name = "usage: TMPDIR given", .expect = 2, .staged = false, .extra = &.{ "--env", "TMPDIR=1" } },
        .{ .name = "usage: LLVM_PROFILE_FILE given", .expect = 2, .staged = false, .extra = &.{ "--env", "LLVM_PROFILE_FILE=1" } },
        .{ .name = "usage: data env without a name", .expect = 2, .staged = false, .extra = &.{ "--data-env", "a=b" } },
        .{ .name = "usage: data without installed", .expect = 2, .staged = false, .extra = &.{ "--data", "d" } },
        .{ .name = "llvm-profdata missing", .expect = 2, .staged = false, .drop_profdata = true },
        .{ .name = "test exits 3", .expect = 3, .test_status = .{ .exited = 3 } },
        .{ .name = "no raw profile", .expect = 1, .raws = &.{} },
        .{ .name = "raw profile too short", .expect = 1, .swallows = &.{.head}, .raw_bytes = "xx" },
        .{ .name = "raw profile of version 10", .expect = 1, .swallows = &.{.head}, .raw_bytes = &raw(10, r.IR_BIT) },
        .{ .name = "raw profile without the IR bit", .expect = 1, .swallows = &.{.head}, .raw_bytes = &raw(11, 0) },
        .{ .name = "merge fails", .expect = 1, .swallows = &.{ .head, .merge_log }, .merge_status = .{ .exited = 1 } },
        .{ .name = "show fails", .expect = 1, .swallows = &.{ .head, .show_failed }, .show_status = .{ .exited = 1 } },
        .{ .name = "show without the IR level", .expect = 1, .swallows = &both, .show_text = "no ir\nhere\n" },
        .{ .name = "show with two totals", .expect = 1, .swallows = &both, .show_text = SHOW_OK ++ "Total functions: 3\n" },
        .{ .name = "test fails to start", .expect = 2, .fail_start = "test" },
        .{ .name = "merge fails to start", .expect = 2, .swallows = &.{.head}, .fail_start = "merge" },
        .{ .name = "show fails to start", .expect = 2, .swallows = &.{.head}, .fail_start = "show" },
    };
    for (cases, 0..) |sw, scenario| {
        var c = try Case.init();
        defer c.deinit();
        if (sw.drop_profdata) try c.tmp.dir.deleteFile("llvm/bin/llvm-profdata");
        var full = std.ArrayList([]const u8).empty;
        try full.appendSlice(c.a(), c.argv());
        try full.appendSlice(c.a(), sw.extra);
        const stage_text = try std.fmt.allocPrint(c.a(), "cov_branch run: cannot stage the run in {s}: OutOfMemory\n", .{c.where().k});
        var index: usize = 0;
        // index 0 is a run that never fails: the scenario's own status and text, which every later outcome is held against.
        var own: []const u8 = "";
        while (index < 5000) : (index += 1) {
            try removeIfThere(c.tmp.dir, "scratch", true);
            try removeIfThere(c.tmp.dir, "out/test_one.profdata", false);
            c.err = std.ArrayList(u8).empty;
            var fake = Fake.init();
            fake.fixed = c.a();
            fake.test_status = sw.test_status;
            fake.raws = sw.raws;
            fake.raw_bytes = sw.raw_bytes;
            fake.merge_status = sw.merge_status;
            fake.show_status = sw.show_status;
            fake.show_text = sw.show_text;
            fake.fail_start = sw.fail_start;
            var failing = testing.FailingAllocator.init(c.a(), .{ .fail_index = if (index == 0) std.math.maxInt(usize) else index - 1 });
            const got = r.cli(failing.allocator(), full.items, c.where(), fake.runner(), &c.err);
            if (index == 0) {
                testing.expect(!failing.has_induced_failure) catch unreachable;
                const status = got catch |e| {
                    std.debug.print("scenario '{s}' (#{d}): the run without a failure returned {s}\n", .{ sw.name, scenario, @errorName(e) });
                    return e;
                };
                if (status != sw.expect) {
                    std.debug.print("scenario '{s}' (#{d}): status {d}, expected {d}\n{s}\n", .{ sw.name, scenario, status, sw.expect, c.err.items });
                    return error.TestUnexpectedResult;
                }
                own = try c.a().dupe(u8, c.err.items);
                continue;
            }
            if (!failing.has_induced_failure) break;
            if (got) |status| {
                var ok = status == sw.expect and std.mem.eql(u8, c.err.items, own);
                if (status == 1 and sw.staged and std.mem.eql(u8, c.err.items, stage_text)) ok = true;
                if (status == 1) for (sw.swallows) |s| {
                    if (std.mem.eql(u8, c.err.items, try s.text(c.a()))) ok = true;
                };
                if (!ok) {
                    std.debug.print("scenario '{s}' (#{d}), allocation {d} failing: status {d} with\n{s}\n", .{ sw.name, scenario, index - 1, status, c.err.items });
                    return error.TestUnexpectedResult;
                }
            } else |e| if (e != error.OutOfMemory) {
                std.debug.print("scenario '{s}' (#{d}), allocation {d} failing: {s}\n", .{ sw.name, scenario, index - 1, @errorName(e) });
                return e;
            }
        }
        if (index >= 5000) {
            std.debug.print("scenario '{s}' (#{d}): allocations never ran out\n", .{ sw.name, scenario });
            return error.TestUnexpectedResult;
        }
        // The sweep reached allocations at all (a scenario that allocates nothing would prove nothing).
        if (index < 2) {
            std.debug.print("scenario '{s}' (#{d}): no allocation to fail\n", .{ sw.name, scenario });
            return error.TestUnexpectedResult;
        }
    }
}
