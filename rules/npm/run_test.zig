//! The cases of npm_run (run.zig). The commands start node_stub (NODE_STUB, built by the test target), which logs its arguments, its
//! working directory and its whole environment to the file its LOG names, and reads, writes or exits as its arguments say (node_stub.zig).
//!
//! Every scenario runs three ways (`all`): once with its assertions; once for every allocation it makes, that allocation failing
//! (`eachAllocationFailing`); and once for every call to the operating system, that call failing (`run.Io.fail_at`).
//! The last two show that each way out of `run` ends cleanly, with an error and nothing leaked.
const std = @import("std");
const run = @import("run.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// A project at `proj` (the working directory) with the package `web`, a tree at `tree` holding `node_modules` with the bin `tsc`, an
/// empty scratch directory at `scratch`, and the log at `log`.
const Fx = struct {
    arena: std.heap.ArenaAllocator,
    tmp: t.TmpDir,
    root: []const u8,
    stub: []const u8,

    fn init(tree: bool) !Fx {
        var fx: Fx = .{ .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator), .tmp = t.tmpDir(.{ .iterate = true }), .root = "", .stub = "" };
        const a = fx.arena.allocator();
        fx.stub = try std.process.getEnvVarOwned(a, "NODE_STUB");
        fx.root = try fx.tmp.dir.realpathAlloc(a, ".");
        const d = fx.tmp.dir;
        try d.makePath("proj/web/lib/sub");
        try d.makePath("scratch");
        try d.writeFile(.{ .sub_path = "proj/web/package.json", .data = "{\"name\":\"web\"}" });
        try d.writeFile(.{ .sub_path = "proj/package.json", .data = "{\"name\":\"top\"}" });
        try d.writeFile(.{ .sub_path = "proj/web/lib/a.js", .data = "a", .flags = .{ .mode = 0o444 } });
        try d.writeFile(.{ .sub_path = "proj/web/lib/sub/b.sh", .data = "b", .flags = .{ .mode = 0o700 } });
        try d.writeFile(.{ .sub_path = "proj/web/top.txt", .data = "top" });
        try d.writeFile(.{ .sub_path = "proj/web/left_out.txt", .data = "not a source" });
        if (tree) {
            try d.makePath("tree/node_modules/x");
            try d.makePath("tree/node_modules/.bin");
            try d.writeFile(.{ .sub_path = "tree/node_modules/x/index.js", .data = "x" });
            try d.writeFile(.{ .sub_path = "tree/node_modules/.bin/tsc", .data = "// tsc" });
        } else try d.makePath("tree");
        return fx;
    }

    fn deinit(fx: *Fx) void {
        fx.tmp.cleanup();
        fx.arena.deinit();
    }

    fn at(fx: *Fx, rel: []const u8) []const u8 {
        return std.fs.path.join(fx.arena.allocator(), &.{ fx.root, rel }) catch @panic("out of memory");
    }

    /// `LOG=<log>`, the assignment every command of a case carries.
    fn logEnv(fx: *Fx) []const u8 {
        return std.mem.concat(fx.arena.allocator(), u8, &.{ "LOG=", fx.at("log") }) catch @panic("out of memory");
    }

    /// A spec for the package `web`, with `commands`.
    fn spec(fx: *Fx, commands: []const run.Command) run.Spec {
        return .{
            .root = fx.at("proj"),
            .node = fx.stub,
            .tree = fx.at("tree"),
            .package_json = "web/package.json",
            .script = "test",
            .srcs = &.{ "web/lib", "web/top.txt" },
            .commands = commands,
        };
    }

    fn log(fx: *Fx) []const u8 {
        return fx.tmp.dir.readFileAlloc(fx.arena.allocator(), "log", 1 << 20) catch |e| switch (e) {
            error.FileNotFound => "",
            else => @panic("cannot read the log"),
        };
    }

    /// Whether the scratch directory is empty again.
    fn scratchEmpty(fx: *Fx) bool {
        var d = fx.tmp.dir.openDir("scratch", .{ .iterate = true }) catch return false;
        defer d.close();
        var it = d.iterate();
        return (it.next() catch return false) == null;
    }

    /// The line node_stub logs for `args`, run in `cwd` below the scratch's copy, with `own` (sorted, LOG among them) beside the fixed
    /// variables.
    fn line(fx: *Fx, args: []const u8, cwd: []const u8, own: []const []const u8) []const u8 {
        const a = fx.arena.allocator();
        const work = fx.at("scratch/work");
        var vars = std.ArrayList([]const u8).empty;
        for ([_][]const u8{
            std.mem.concat(a, u8, &.{ "HOME=", fx.at("scratch/home") }) catch @panic("oom"),
            std.mem.concat(a, u8, &.{ "LD_LIBRARY_PATH=", std.fs.path.dirname(std.fs.path.dirname(fx.stub).?).?, "/lib" }) catch @panic("oom"),
            std.mem.concat(a, u8, &.{ "PATH=", std.fs.path.dirname(fx.stub).?, ":", work, cwd, "/node_modules/.bin" }) catch @panic("oom"),
            std.mem.concat(a, u8, &.{ "TMPDIR=", fx.at("scratch/tmp") }) catch @panic("oom"),
            "TZ=UTC",
        }) |v| vars.append(a, v) catch @panic("oom");
        vars.appendSlice(a, own) catch @panic("oom");
        std.mem.sort([]const u8, vars.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        var out = std.ArrayList(u8).empty;
        out.appendSlice(a, args) catch @panic("oom");
        out.appendSlice(a, " cwd=") catch @panic("oom");
        out.appendSlice(a, work) catch @panic("oom");
        out.appendSlice(a, cwd) catch @panic("oom");
        for (vars.items) |v| {
            out.append(a, ' ') catch @panic("oom");
            out.appendSlice(a, v) catch @panic("oom");
        }
        return out.items;
    }
};

const Ran = struct { code: u8, message: []const u8 };

/// Runs `spec` in the fixture's scratch with `a` and `io`; the message is copied into the fixture's arena.
fn go(fx: *Fx, a: Allocator, io: *run.Io, spec: run.Spec) !Ran {
    var w = std.Io.Writer.Allocating.init(a);
    defer w.deinit();
    const code = run.run(a, spec, fx.at("scratch"), io, &w.writer) catch |e| return if (e == error.WriteFailed) error.OutOfMemory else e;
    return .{ .code = code, .message = try fx.arena.allocator().dupe(u8, w.written()) };
}

const Scenario = fn (a: Allocator, io: *run.Io, check: bool) anyerror!void;

/// Runs `f` once for each allocation it makes, that allocation failing: each run must end with error.OutOfMemory. The allocations are
/// made straight to the failing allocator (over an arena, as the program's are), so every allocation of the code is one that fails.
fn eachAllocationFailing(comptime f: fn (a: Allocator) anyerror!void) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        var failed = false;
        f(failing.allocator()) catch |e| {
            if (e != error.OutOfMemory) return e;
            failed = true;
        };
        if (!failing.has_induced_failure) return;
        if (!failed) return error.AllocationFailureSwallowed;
    }
}

/// Runs `s` with its assertions, then under each allocation failing, then under each call to the operating system failing.
fn all(comptime s: Scenario) !void {
    {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        var io: run.Io = .{};
        try s(arena.allocator(), &io, true);
    }
    try eachAllocationFailing(struct {
        fn f(a: Allocator) anyerror!void {
            var io: run.Io = .{};
            return s(a, &io, false);
        }
    }.f);
    var k: usize = 0;
    while (true) : (k += 1) {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        var failing: run.Io = .{ .fail_at = k };
        s(arena.allocator(), &failing, false) catch |e| if (e != error.Injected) return e;
        if (failing.calls <= k) break;
    }
}

fn expectRan(got: Ran, code: u8, message: []const u8) !void {
    try t.expectEqualStrings(message, got.message);
    try t.expectEqual(code, got.code);
}

fn cmd(script: []const u8, env: []const []const u8, argv: []const []const u8) run.Command {
    return .{ .script = script, .env = env, .argv = argv };
}

fn inOrder(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(true);
    defer fx.deinit();
    const log = fx.logEnv();
    const r = try go(&fx, a, io, fx.spec(&.{
        cmd("pretest", &.{ log, "A=1" }, &.{ "node", "--cat=package.json", "--cat=lib/a.js", "--mode=lib/a.js", "--mode=lib/sub/b.sh", "--cat=top.txt" }),
        cmd("test", &.{log}, &.{ "tsc", "--cat=node_modules/x/index.js" }),
        cmd("test", &.{log}, &.{ "node", "two words", "" }),
        cmd("posttest", &.{ log, "B=x=y", "C=" }, &.{"node"}),
    }));
    if (!check) return;
    try expectRan(r, 0, "");
    const bin = fx.at("scratch/work/web/node_modules/.bin/tsc");
    const want = try std.mem.concat(fx.arena.allocator(), u8, &.{
        fx.line("--cat=package.json --cat=lib/a.js --mode=lib/a.js --mode=lib/sub/b.sh --cat=top.txt", "/web", &.{ log, "A=1" }),
        " package.json:{\"name\":\"web\"} lib/a.js:a lib/a.js:644 lib/sub/b.sh:755 top.txt:top\n",
        fx.line(try std.mem.concat(fx.arena.allocator(), u8, &.{ bin, " --cat=node_modules/x/index.js" }), "/web", &.{log}),
        " node_modules/x/index.js:x\n",
        fx.line("two words ", "/web", &.{log}),
        "\n",
        fx.line("", "/web", &.{ log, "B=x=y", "C=" }),
        "\n",
    });
    try t.expectEqualStrings(want, fx.log());
    try t.expect(fx.scratchEmpty());
}

test "npm_run: pre, main and post commands run in order in package.json's directory, a bin as node and its path, with HOME, TMPDIR, TZ, PATH and LD_LIBRARY_PATH fixed and each command's own assignments for it alone" {
    try all(inOrder);
}

fn libraries(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(true);
    defer fx.deinit();
    const log = fx.logEnv();
    const r = try go(&fx, a, io, fx.spec(&.{
        cmd("test", &.{log}, &.{ "node", "fixed" }),
        cmd("test", &.{ log, "LD_LIBRARY_PATH=/own" }, &.{ "node", "own" }),
    }));
    if (!check) return;
    try expectRan(r, 0, "");
    const fa = fx.arena.allocator();
    // The toolchain's layout: node at <dir>/bin/node, the libraries it loads at <dir>/lib.
    const lib = try std.fs.path.join(fa, &.{ std.fs.path.dirname(std.fs.path.dirname(fx.stub).?).?, "lib" });
    const fixed = try std.mem.concat(fa, u8, &.{ "LD_LIBRARY_PATH=", lib, " " });
    const first = fx.line("fixed", "/web", &.{log});
    try t.expect(std.mem.indexOf(u8, first, fixed) != null);
    const own = try std.mem.replaceOwned(u8, fa, fx.line("own", "/web", &.{log}), fixed, "LD_LIBRARY_PATH=/own ");
    try t.expectEqualStrings(try std.mem.concat(fa, u8, &.{ first, "\n", own, "\n" }), fx.log());
    try t.expect(fx.scratchEmpty());
}

test "npm_run: node runs with LD_LIBRARY_PATH naming the lib directory beside node's bin directory, and a command's own LD_LIBRARY_PATH replaces it" {
    try all(libraries);
}

fn copiesOut(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(true);
    defer fx.deinit();
    var s = fx.spec(&.{cmd("build", &.{}, &.{ "node", "--write=dist/a.js", "--exec=dist/bin/run" })});
    s.script = "build";
    s.out = .{ .name = "dist", .dir = fx.at("out/dist") };
    const r = try go(&fx, a, io, s);
    if (!check) return;
    try expectRan(r, 0, "");
    for ([_]struct { []const u8, u32 }{ .{ "out/dist/a.js", 0o644 }, .{ "out/dist/bin/run", 0o755 } }) |f| {
        const st = try fx.tmp.dir.statFile(f[0]);
        try t.expectEqual(f[1], st.mode & 0o777);
        try t.expectEqualStrings("built\n", try fx.tmp.dir.readFileAlloc(fx.arena.allocator(), f[0], 64));
    }
    try t.expect(fx.scratchEmpty());
}

test "npm_run: with --out, the directory the script wrote beside package.json is copied to the output, its files 0644 or 0755 by their execute bit" {
    try all(copiesOut);
}

fn stopsAtFailure(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(true);
    defer fx.deinit();
    const log = fx.logEnv();
    const r = try go(&fx, a, io, fx.spec(&.{
        cmd("pretest", &.{log}, &.{ "node", "first" }),
        cmd("test", &.{log}, &.{ "node", "--exit=3" }),
        cmd("test", &.{log}, &.{ "node", "after" }),
        cmd("posttest", &.{log}, &.{ "node", "post" }),
    }));
    if (!check) return;
    try expectRan(r, 3, "npm_run: the script \"test\" failed: node exited 3\n");
    const want = try std.mem.concat(fx.arena.allocator(), u8, &.{ fx.line("first", "/web", &.{log}), "\n", fx.line("--exit=3", "/web", &.{log}), "\n" });
    try t.expectEqualStrings(want, fx.log());
    try t.expect(fx.scratchEmpty());
}

test "npm_run: the first command that does not exit 0 ends the run with its status, and no later command, post included, runs" {
    try all(stopsAtFailure);
}

fn killed(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(true);
    defer fx.deinit();
    const r = try go(&fx, a, io, fx.spec(&.{cmd("test", &.{}, &.{ "tsc", "--kill" })}));
    if (!check) return;
    try expectRan(r, 137, "npm_run: the script \"test\" failed: tsc was killed by signal 9\n");
    try t.expect(fx.scratchEmpty());
}

test "npm_run: a command a signal ends fails the run with 128 and the signal" {
    try all(killed);
}

fn unknownProgram(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    for ([_][]const u8{ "jest", "./tsc", ".bin/tsc", ".", "..", "npm" }) |name| {
        var fx = try Fx.init(true);
        defer fx.deinit();
        const log = fx.logEnv();
        const r = try go(&fx, a, io, fx.spec(&.{
            cmd("pretest", &.{log}, &.{ "node", "--write=pre.txt" }),
            cmd("test", &.{log}, &.{ name, "x" }),
        }));
        if (!check) continue;
        try expectRan(r, 1, try std.mem.concat(fx.arena.allocator(), u8, &.{ "npm_run: \"", name, "\" in the script \"test\" is not node or a bin of node_modules/.bin\n" }));
        try t.expectEqualStrings("", fx.log());
        try t.expect(fx.scratchEmpty());
    }
}

test "npm_run: a program that is not node or a bin of node_modules/.bin (a path, `.`, `..`, npm) is refused before any command runs" {
    try all(unknownProgram);
}

fn noTree(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(false);
    defer fx.deinit();
    const log = fx.logEnv();
    const ok = try go(&fx, a, io, fx.spec(&.{cmd("test", &.{log}, &.{ "node", "alone" })}));
    const bin = try go(&fx, a, io, fx.spec(&.{cmd("test", &.{log}, &.{"tsc"})}));
    if (!check) return;
    try expectRan(ok, 0, "");
    try expectRan(bin, 1, "npm_run: \"tsc\" in the script \"test\" is not node or a bin of node_modules/.bin\n");
    try t.expectEqualStrings(try std.mem.concat(fx.arena.allocator(), u8, &.{ fx.line("alone", "/web", &.{log}), "\n" }), fx.log());
}

test "npm_run: a tree without node_modules links nothing: node still runs and no name is a bin" {
    try all(noTree);
}

fn wroteNoOut(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    for ([_][]const []const u8{ &.{"node"}, &.{ "node", "--write=dist" } }) |argv| {
        var fx = try Fx.init(true);
        defer fx.deinit();
        var s = fx.spec(&.{cmd("build", &.{}, argv)});
        s.script = "build";
        s.out = .{ .name = "dist", .dir = fx.at("out/dist") };
        const r = try go(&fx, a, io, s);
        if (!check) continue;
        try expectRan(r, 1, "npm_run: the script \"build\" passed but wrote no dist/\n");
        try t.expectError(error.FileNotFound, fx.tmp.dir.access("out/dist", .{}));
        try t.expect(fx.scratchEmpty());
    }
}

test "npm_run: a script that passes but writes no out directory, or writes a file there, fails and copies nothing" {
    try all(wroteNoOut);
}

fn links(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    const Case = struct { src: []const u8, link: []const u8, argv: []const []const u8, shown: []const u8 };
    for ([_]Case{
        .{ .src = "web/link", .link = "proj/web/link", .argv = &.{"node"}, .shown = "web/link" },
        .{ .src = "web/lib", .link = "proj/web/lib/sub/ln", .argv = &.{"node"}, .shown = "web/lib/sub/ln" },
        .{ .src = "web/lib", .link = "", .argv = &.{ "node", "--link=dist/ln" }, .shown = "dist/ln" },
    }) |c| {
        var fx = try Fx.init(true);
        defer fx.deinit();
        if (c.link.len > 0) try fx.tmp.dir.symLink("lib/a.js", c.link, .{});
        var s = fx.spec(&.{cmd("build", &.{}, c.argv)});
        s.srcs = &.{c.src};
        s.out = .{ .name = "dist", .dir = fx.at("out/dist") };
        const r = try go(&fx, a, io, s);
        if (!check) continue;
        try expectRan(r, 1, try std.mem.concat(fx.arena.allocator(), u8, &.{ "npm_run: \"", c.shown, "\" is not a file or a directory; only those are copied\n" }));
        try t.expect(fx.scratchEmpty());
    }
}

test "npm_run: a symbolic link among the sources, below a source directory, or in the out directory is refused by its path" {
    try all(links);
}

fn atTheRoot(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(true);
    defer fx.deinit();
    const log = fx.logEnv();
    var s = fx.spec(&.{cmd("test", &.{log}, &.{ "node", "--cat=package.json" })});
    s.package_json = "package.json";
    s.srcs = &.{};
    const r = try go(&fx, a, io, s);
    if (!check) return;
    try expectRan(r, 0, "");
    try t.expectEqualStrings(try std.mem.concat(fx.arena.allocator(), u8, &.{ fx.line("--cat=package.json", "", &.{log}), " package.json:{\"name\":\"top\"}\n" }), fx.log());
}

test "npm_run: a package.json at the root runs its commands in the copy's root" {
    try all(atTheRoot);
}

fn nodeNotRunnable(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(true);
    defer fx.deinit();
    var s = fx.spec(&.{cmd("test", &.{}, &.{"node"})});
    s.node = "/";
    _ = go(&fx, a, io, s) catch |e| {
        if (e == error.OutOfMemory or e == error.Injected) return e;
        if (check) try t.expect(fx.scratchEmpty());
        return;
    };
    return error.TestExpectedError;
}

test "npm_run: a node that cannot be started is the error of starting it, and the copy is removed" {
    try all(nodeNotRunnable);
}

// ---- the command line ----------------------------------------------------------------------------------------------------------------

/// Runs `run.main` with `args`, TMPDIR `tmpdir` and the working directory `/w`; nothing is started, as every case is refused first.
fn usage(a: Allocator, args: []const []const u8, tmpdir: ?[]const u8) !Ran {
    var w = std.Io.Writer.Allocating.init(a);
    defer w.deinit();
    var io: run.Io = .{};
    const code = run.main(a, args, tmpdir, "/w", &io, &w.writer) catch |e| return if (e == error.WriteFailed) error.OutOfMemory else e;
    try t.expectEqual(@as(usize, 0), io.calls);
    return .{ .code = code, .message = try a.dupe(u8, w.written()) };
}

const base = [_][]const u8{ "--node", "n", "--tree", "t", "--package-json", "web/package.json", "--script", "test" };
const one_command = [_][]const u8{ "--command", "test", "0", "1", "node" };

const Bad = struct { args: []const []const u8, message: []const u8 };

const bad_lines = [_]Bad{
    .{ .args = &(base ++ one_command ++ [_][]const u8{"--wat"}), .message = "unknown flag \"--wat\"" },
    .{ .args = &(one_command ++ [_][]const u8{"--node"}), .message = "--node needs a value" },
    .{ .args = &(base ++ one_command ++ [_][]const u8{"--src"}), .message = "--src needs a value" },
    .{ .args = &(base ++ one_command ++ [_][]const u8{ "--node", "m" }), .message = "--node is given twice" },
    .{ .args = &(base ++ one_command ++ [_][]const u8{ "--out", "dist" }), .message = "--out needs a name and a directory" },
    .{ .args = &(base ++ one_command ++ [_][]const u8{ "--out", "dist", "o", "--out", "dist", "o" }), .message = "--out is given twice" },
    .{ .args = &([_][]const u8{ "--node", "n", "--tree", "t", "--package-json", "p" } ++ one_command), .message = "--script is missing" },
    .{ .args = &base, .message = "no --command" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "0" }), .message = "--command needs a script and two counts" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "x", "1", "node" }), .message = "--command: \"x\" is not a count" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "0", "-1", "node" }), .message = "--command: \"-1\" is not a count" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "1", "1", "A=1" }), .message = "--command: the counts run past the end of the command line" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "0", "2", "node" }), .message = "--command: the counts run past the end of the command line" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "5", "1", "node" }), .message = "--command: the counts run past the end of the command line" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "99999999999999999999", "1", "node" }), .message = "--command: \"99999999999999999999\" is not a count" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "1", "0", "A=1" }), .message = "--command: no program" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "1", "1", "A", "node" }), .message = "--command: \"A\" is not NAME=value" },
    .{ .args = &(base ++ [_][]const u8{ "--command", "test", "1", "1", "=1", "node" }), .message = "--command: \"=1\" is not NAME=value" },
    .{ .args = &([_][]const u8{ "--node", "n", "--tree", "t", "--package-json", "/abs/package.json", "--script", "test" } ++ one_command), .message = "--package-json \"/abs/package.json\" is not a path below the working directory" },
    .{ .args = &(base ++ one_command ++ [_][]const u8{ "--src", "web/../../x" }), .message = "--src \"web/../../x\" is not a path below the working directory" },
    .{ .args = &(base ++ one_command ++ [_][]const u8{ "--src", "" }), .message = "--src \"\" is not a path below the working directory" },
    .{ .args = &(base ++ one_command ++ [_][]const u8{ "--out", "../dist", "o" }), .message = "--out \"../dist\" is not a path below package.json's directory" },
    .{ .args = &(base ++ one_command), .message = "" },
};

fn badLines(a: Allocator) anyerror!void {
    for (bad_lines) |b| {
        const r = if (b.message.len == 0) try usage(a, b.args, null) else try usage(a, b.args, "/s");
        try expectRan(r, 2, try std.mem.concat(a, u8, &.{ "npm_run: ", if (b.message.len == 0) "TMPDIR is not set: it names the scratch directory" else b.message, "\n" }));
    }
}

test "npm_run: each malformed command line, and a missing TMPDIR, exits 2 with its message and starts nothing" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    try badLines(arena.allocator());
    try eachAllocationFailing(badLines);
}

fn parsed(a: Allocator) anyerror!void {
    const args = base ++ [_][]const u8{ "--src", "web/lib", "--out", "dist", "o/dist", "--src", "web/x.ts" } ++
        [_][]const u8{ "--command", "pretest", "2", "2", "A=1", "B=", "node", "pre.js", "--command", "test", "0", "3", "jest", "--ci", "" };
    const p = try run.parse(a, &args, "/w");
    const s = p.spec;
    try t.expectEqualStrings("/w", s.root);
    try t.expectEqualStrings("/w/n", s.node);
    try t.expectEqualStrings("/w/t", s.tree);
    try t.expectEqualStrings("web/package.json", s.package_json);
    try t.expectEqualStrings("test", s.script);
    try t.expectEqualStrings("dist", s.out.?.name);
    try t.expectEqualStrings("/w/o/dist", s.out.?.dir);
    try t.expectEqual(@as(usize, 2), s.srcs.len);
    try t.expectEqualStrings("web/lib", s.srcs[0]);
    try t.expectEqualStrings("web/x.ts", s.srcs[1]);
    try t.expectEqual(@as(usize, 2), s.commands.len);
    try t.expectEqualStrings("pretest", s.commands[0].script);
    try t.expectEqual(@as(usize, 2), s.commands[0].env.len);
    try t.expectEqualStrings("B=", s.commands[0].env[1]);
    try t.expectEqualStrings("pre.js", s.commands[0].argv[1]);
    try t.expectEqualStrings("test", s.commands[1].script);
    try t.expectEqual(@as(usize, 0), s.commands[1].env.len);
    try t.expectEqualStrings("", s.commands[1].argv[2]);
}

test "npm_run: a command line is read into the spec, its paths made absolute against the working directory and its commands in order" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    try parsed(arena.allocator());
    try eachAllocationFailing(parsed);
}

fn throughMain(a: Allocator, io: *run.Io, check: bool) anyerror!void {
    var fx = try Fx.init(true);
    defer fx.deinit();
    const log = fx.logEnv();
    const args = [_][]const u8{ "--node", fx.stub, "--tree", "../tree", "--package-json", "web/package.json", "--script", "test", "--src", "web/top.txt", "--command", "test", "1", "2", log, "node", "--cat=top.txt" };
    var w = std.Io.Writer.Allocating.init(a);
    defer w.deinit();
    const code = run.main(a, &args, "../scratch", fx.at("proj"), io, &w.writer) catch |e| return if (e == error.WriteFailed) error.OutOfMemory else e;
    if (!check) return;
    try expectRan(.{ .code = code, .message = w.written() }, 0, "");
    try t.expectEqualStrings(try std.mem.concat(fx.arena.allocator(), u8, &.{ fx.line("--cat=top.txt", "/web", &.{log}), " top.txt:top\n" }), fx.log());
    try t.expect(fx.scratchEmpty());
}

test "npm_run: main runs a command line in the scratch TMPDIR names, relative paths taken from the working directory" {
    try all(throughMain);
}
