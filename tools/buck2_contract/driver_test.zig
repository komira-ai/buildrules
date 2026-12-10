//! driver.zig: the text of the project, the work directory, the zstd file (frames built by hand here), the process runner with real processes (the toolbox,
//! rules/toolbox: it only echoes, reads, sleeps or has a status), the checks, and the whole run (`runWith`) with a program that stands for buck2: a client
//! of HTTP/2 that makes the calls buck2 makes of the proxy's port, read from the project's own `.buckconfig`, for each scenario and for each way a run is red.
//! The bound is given as 1 ns where a process must be killed, so that no case waits for or measures a time.

const std = @import("std");
const driver = @import("driver.zig");
const reapi = @import("reapi.zig");
const pb = @import("pb.zig");
const kit = @import("testkit.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// The path of the program a test target passes as `name` (`env_tools`), made absolute.
pub fn tool(a: Allocator, name: []const u8) ![]const u8 {
    const v = std.process.getEnvVarOwned(a, name) catch {
        std.debug.print("the test target does not pass {s} (env_tools), so that program cannot be run\n", .{name});
        return error.TestToolMissing;
    };
    return std.fs.cwd().realpathAlloc(a, v);
}

pub fn expectHas(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("expected to find\n  {s}\nin\n{s}\n", .{ needle, haystack });
        return error.TestExpectedText;
    }
}

pub fn expectLacks(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) != null) {
        std.debug.print("expected not to find\n  {s}\nin\n{s}\n", .{ needle, haystack });
        return error.TestUnexpectedText;
    }
}

// ---- the project -------------------------------------------------------------------------------------------------------------------------------

test "the .buckconfig has the project's cell alone (no prelude: the rules are its own), the platform, SHA-256, and the proxy's port for every remote-execution address, with no instance name" {
    const config = try driver.buckconfig(t.allocator, 4321);
    defer t.allocator.free(config);
    try t.expectEqualStrings(
        "[cells]\n" ++
            "root = .\n" ++
            "\n" ++
            "[buildfile]\n" ++
            "name = BUCK\n" ++
            "\n" ++
            "[build]\n" ++
            "execution_platforms = root//:platforms\n" ++
            "\n" ++
            "[buck2]\n" ++
            "digest_algorithms = SHA256\n" ++
            "\n" ++
            "[buck2_re_client]\n" ++
            "engine_address = grpc://127.0.0.1:4321\n" ++
            "cas_address = grpc://127.0.0.1:4321\n" ++
            "action_cache_address = grpc://127.0.0.1:4321\n" ++
            "tls = false\n",
        config,
    );
    try expectLacks(config, "instance_name");
}

test "the rules make a remote-only execution platform and an action that runs a shell; the targets are the platform and four actions" {
    try expectHas(driver.defs_bzl, "ExecutionPlatformRegistrationInfo(platforms = [platform])");
    try expectHas(driver.defs_bzl, "local_enabled = False");
    try expectHas(driver.defs_bzl, "remote_enabled = True");
    try expectHas(driver.defs_bzl, "remote_cache_enabled = False");
    try expectHas(driver.defs_bzl, "remote_execution_use_case = \"buck2-default\"");
    try expectHas(driver.defs_bzl, "remote_execution_properties = {\"stand-in\": \"true\"}");
    try expectHas(driver.defs_bzl, "cmd_args(\"contract-action\", ctx.label.name, out.as_output())");
    try expectHas(driver.build_file, "contract_platforms(name = \"platforms\")");
    for (driver.targets) |name| {
        var buf: [64]u8 = undefined;
        try expectHas(driver.build_file, try std.fmt.bufPrint(&buf, "contract_action(name = \"{s}\")", .{name}));
    }
}

test "writeProject writes the three files of the project and the trust store into the directory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try driver.writeProject(t.allocator, tmp.dir, 777);
    const config = try tmp.dir.readFileAlloc(t.allocator, ".buckconfig", 1 << 16);
    defer t.allocator.free(config);
    try expectHas(config, "engine_address = grpc://127.0.0.1:777\n");
    const defs = try tmp.dir.readFileAlloc(t.allocator, "defs.bzl", 1 << 16);
    defer t.allocator.free(defs);
    try t.expectEqualStrings(driver.defs_bzl, defs);
    const build = try tmp.dir.readFileAlloc(t.allocator, "BUCK", 1 << 16);
    defer t.allocator.free(build);
    try t.expectEqualStrings(driver.build_file, build);
    const roots = try tmp.dir.readFileAlloc(t.allocator, "roots.pem", 1 << 16);
    defer t.allocator.free(roots);
    try t.expectEqualStrings(driver.roots_pem, roots);
    try t.expect(std.mem.startsWith(u8, roots, "-----BEGIN CERTIFICATE-----\n"));
}

// ---- the work directory ------------------------------------------------------------------------------------------------------------------------

test "makeLayout makes the run's directory with its home, tmp and project, and refuses one that is there" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(a, ".");
    // The root has no var/lib/buck2-contract directory yet: it is made.
    const layout = try driver.makeLayout(t.allocator, root, "run-a");
    defer layout.deinit(t.allocator);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ root, driver.work_parent, "run-a" }), layout.work);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ root, driver.work_parent, "run-a", "buck2" }), layout.buck2);
    for ([_][]const u8{ "home", "tmp", "project" }) |sub| {
        var d = try tmp.dir.openDir(try std.fs.path.join(a, &.{ driver.work_parent, "run-a", sub }), .{});
        d.close();
    }
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ layout.work, "project" }), layout.project);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ layout.work, "home" }), layout.home);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ layout.work, "tmp" }), layout.tmp);
    // The same name is refused; another is made beside it.
    try t.expectError(error.WorkDirExists, driver.makeLayout(t.allocator, root, "run-a"));
    const other = try driver.makeLayout(t.allocator, root, "run-b");
    other.deinit(t.allocator);
    // A root that is not there is refused.
    try t.expectError(error.FileNotFound, driver.makeLayout(t.allocator, try std.fs.path.join(a, &.{ root, "absent" }), "run-c"));
}

test "uniqueName is the prefix and sixteen hexadecimal digits" {
    var buf: [driver.name_len]u8 = undefined;
    const name = driver.uniqueName(&buf);
    try t.expectEqual(@as(usize, driver.name_len), name.len);
    try t.expect(std.mem.startsWith(u8, name, "buck2-contract-"));
    for (name["buck2-contract-".len..]) |c| try t.expect(std.ascii.isDigit(c) or (c >= 'a' and c <= 'f'));
}

test "the environment of buck2 is the run's home and tmp, the system PATH and the project's trust store, and nothing else" {
    const layout: driver.Layout = .{
        .work = try t.allocator.dupe(u8, "/work/run"),
        .buck2 = try t.allocator.dupe(u8, "/work/run/buck2"),
        .home = try t.allocator.dupe(u8, "/work/run/home"),
        .tmp = try t.allocator.dupe(u8, "/work/run/tmp"),
        .project = try t.allocator.dupe(u8, "/work/run/project"),
    };
    defer layout.deinit(t.allocator);
    var env = try driver.buildEnv(t.allocator, layout);
    defer env.deinit();
    try t.expectEqual(@as(u32, 4), env.count());
    try t.expectEqualStrings("/work/run/project/roots.pem", env.get("SSL_CERT_FILE").?);
    try t.expectEqualStrings("/work/run/home", env.get("HOME").?);
    try t.expectEqualStrings("/usr/bin:/bin", env.get("PATH").?);
    try t.expectEqualStrings("/work/run/tmp", env.get("TMPDIR").?);
}

// ---- the zstd file -----------------------------------------------------------------------------------------------------------------------------

const frame_magic = [4]u8{ 0x28, 0xb5, 0x2f, 0xfd };

pub fn blockHeader(last: bool, kind: u2, size: usize) [3]u8 {
    const v: u24 = @as(u24, @intFromBool(last)) | (@as(u24, kind) << 1) | (@as(u24, @intCast(size)) << 3);
    var b: [3]u8 = undefined;
    std.mem.writeInt(u24, &b, v, .little);
    return b;
}

pub fn rawBlock(a: Allocator, last: bool, bytes: []const u8) ![]u8 {
    return std.mem.concat(a, u8, &.{ &blockHeader(last, 0, bytes.len), bytes });
}

pub fn rleBlock(a: Allocator, last: bool, byte: u8, len: usize) ![]u8 {
    return std.mem.concat(a, u8, &.{ &blockHeader(last, 1, len), &[_]u8{byte} });
}

/// A frame with no checksum or content size and a window of 1 MiB (descriptor 0x50), or of the exponent given, holding the blocks.
pub fn frameOf(a: Allocator, window_descriptor: u8, blocks: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, &frame_magic);
    try out.append(a, 0x00);
    try out.append(a, window_descriptor);
    for (blocks) |b| try out.appendSlice(a, b);
    return out.items;
}

/// The frame of an executable of Linux with `rest` after its magic: a raw block, then a run of 1000 `x` as an RLE block.
pub fn elfFrame(a: Allocator) ![]u8 {
    return frameOf(a, 0x50, &.{ try rawBlock(a, false, "\x7fELF payload"), try rleBlock(a, true, 'x', 1000) });
}

test "decompress gives the bytes of a raw block and of an RLE block, and the size" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = std.Io.Writer.Allocating.init(a);
    const n = try driver.decompress(t.allocator, try elfFrame(a), &out.writer, 1 << 20, 8);
    try t.expectEqual(@as(u64, 12 + 1000), n);
    try t.expectEqualStrings("\x7fELF payload" ++ "x" ** 1000, out.written());
}

test "decompress refuses a file that gives too little, and one that is not an executable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = std.Io.Writer.Allocating.init(a);
    try t.expectError(error.TooShort, driver.decompress(t.allocator, try elfFrame(a), &out.writer, 1 << 20, 2000));
    const text = try frameOf(a, 0x50, &.{try rawBlock(a, true, "plain text, and more bytes")});
    try t.expectError(error.NotAnExecutable, driver.decompress(t.allocator, text, &out.writer, 1 << 20, 8));
    // An empty file is a short one.
    try t.expectError(error.TooShort, driver.decompress(t.allocator, "", &out.writer, 1 << 20, 8));
}

test "decompress names why a file that is not whole or not zstd is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = std.Io.Writer.Allocating.init(a);
    // Not zstd: the magic is wrong, and a few octets are no magic.
    try t.expectError(error.BadMagic, driver.decompress(t.allocator, "this is not a zstd file", &out.writer, 1 << 20, 8));
    try t.expectError(error.BadMagic, driver.decompress(t.allocator, "ab", &out.writer, 1 << 20, 8));
    // Cut short inside a block, and after a block that was not the last.
    const whole = try elfFrame(a);
    try t.expectError(error.EndOfStream, driver.decompress(t.allocator, whole[0..10], &out.writer, 1 << 20, 8));
    const without_last = try frameOf(a, 0x50, &.{try rawBlock(a, false, "\x7fELF payload")});
    try t.expectError(error.EndOfStream, driver.decompress(t.allocator, without_last, &out.writer, 1 << 20, 8));
    // A window that is larger than the one given (the descriptor 0x60 is 4 MiB).
    const wide = try frameOf(a, 0x60, &.{try rawBlock(a, true, "\x7fELF payload")});
    try t.expectError(error.WindowOversize, driver.decompress(t.allocator, wide, &out.writer, 1 << 20, 8));
}

test "extractBuck2 writes an executable from the package's file, and names a file that is not there" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("root/usr/lib/buck2-contract");
    try tmp.dir.makePath("work");
    var root = try tmp.dir.openDir("root", .{});
    defer root.close();
    var work = try tmp.dir.openDir("work", .{});
    defer work.close();
    const dest = try std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "work"), "buck2" });
    try t.expectError(error.FileNotFound, driver.extractBuck2(t.allocator, root, dest, 1 << 20, 8));
    try root.writeFile(.{ .sub_path = driver.zst_path, .data = try elfFrame(a) });
    try driver.extractBuck2(t.allocator, root, dest, 1 << 20, 8);
    const got = try work.readFileAlloc(a, "buck2", 1 << 16);
    try t.expectEqualStrings("\x7fELF payload" ++ "x" ** 1000, got);
    var made = try work.openFile("buck2", .{});
    defer made.close();
    const stat = try made.stat();
    try t.expect((stat.mode & 0o111) == 0o111);
    // A file that gives too little is refused by name.
    try t.expectError(error.TooShort, driver.extractBuck2(t.allocator, root, dest, 1 << 20, 1 << 20));
}

// ---- reading what buck2 printed ----------------------------------------------------------------------------------------------------------------

test "printedPaths takes the path after the last space of each line, when it is absolute" {
    const stdout = "root//:a /work/project/buck-out/a/out.txt\nBuild ID: 123\r\nroot//:b /work/project/buck-out/b/out.txt\r\n\nno-space\nroot//:c relative/path\n";
    const paths = try driver.printedPaths(t.allocator, stdout);
    defer t.allocator.free(paths);
    try t.expectEqual(@as(usize, 2), paths.len);
    try t.expectEqualStrings("/work/project/buck-out/a/out.txt", paths[0]);
    try t.expectEqualStrings("/work/project/buck-out/b/out.txt", paths[1]);
}

test "pathIs matches a printed path to the asked-for path by its __target__ directory and file name" {
    const rel = "buck-out/v2/art/root/__a__/output_artifacts/out.txt";
    try t.expect(driver.pathIs("/p/buck-out/v2/art/root/1ef78538d8598cb2/__a__/out.txt", rel));
    try t.expect(!driver.pathIs("/p/buck-out/v2/art/root/1ef78538d8598cb2/__b__/out.txt", rel));
    try t.expect(!driver.pathIs("/p/buck-out/v2/art/root/1ef78538d8598cb2/__a__/other.txt", rel));
    try t.expect(!driver.pathIs("/p/buck-out/v2/art/root/1ef78538d8598cb2/x__a__/out.txt", rel));
    // An asked-for path with no target directory, or one that ends at it, matches nothing.
    try t.expect(!driver.pathIs("/p/a/out.txt", "a/out.txt"));
    try t.expect(!driver.pathIs("/p/____/out.txt", "____/out.txt"));
    try t.expect(!driver.pathIs("/p/root/__a__", "root/__a__"));
}

test "termText says how a process ended, and an outcome is a pass only for an exit of 0 that was not killed" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("exit status 3", try std.fmt.bufPrint(&buf, "{f}", .{driver.termText(.{ .Exited = 3 })}));
    try t.expectEqualStrings("killed by signal 9", try std.fmt.bufPrint(&buf, "{f}", .{driver.termText(.{ .Signal = 9 })}));
    try t.expectEqualStrings("stopped by signal 19", try std.fmt.bufPrint(&buf, "{f}", .{driver.termText(.{ .Stopped = 19 })}));
    try t.expectEqualStrings("unknown status 7", try std.fmt.bufPrint(&buf, "{f}", .{driver.termText(.{ .Unknown = 7 })}));
    const base: driver.Outcome = .{ .term = .{ .Exited = 0 }, .timed_out = false, .stdout = &.{}, .stderr = &.{} };
    try t.expect(base.exitedZero());
    var one = base;
    one.term = .{ .Exited = 1 };
    try t.expect(!one.exitedZero());
    var killed = base;
    killed.term = .{ .Signal = 9 };
    try t.expect(!killed.exitedZero());
    var late = base;
    late.timed_out = true;
    try t.expect(!late.exitedZero());
}

// ---- processes ---------------------------------------------------------------------------------------------------------------------------------

/// What `runProcess` is given for `argv` in `cwd` with exactly `pairs` as its environment; the service is a placeholder.
pub const Proc = struct {
    arena: std.heap.ArenaAllocator,
    svc: reapi.Service,
    env: std.process.EnvMap,
    echo: std.Io.Writer.Allocating,

    pub fn init(pairs: []const [2][]const u8) !*Proc {
        const self = try t.allocator.create(Proc);
        self.arena = std.heap.ArenaAllocator.init(t.allocator);
        self.svc = reapi.Service.init(t.allocator, .healthy, 4);
        self.env = std.process.EnvMap.init(self.arena.allocator());
        for (pairs) |kv| try self.env.put(kv[0], kv[1]);
        self.echo = std.Io.Writer.Allocating.init(self.arena.allocator());
        return self;
    }

    pub fn deinit(self: *Proc) void {
        self.svc.deinit();
        self.arena.deinit();
        t.allocator.destroy(self);
    }

    pub fn run(self: *Proc, argv: []const []const u8, cwd: []const u8, bound_ns: u64) !driver.Outcome {
        const spec: driver.BuildSpec = .{ .argv = argv, .cwd = cwd, .env = &self.env, .bound_ns = bound_ns, .service = &self.svc, .port = 0 };
        return driver.runProcess(t.allocator, &spec, &self.echo.writer);
    }
};

pub const long_bound: u64 = 3600 * std.time.ns_per_s;

test "a process's output is collected and echoed, and its status is told" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try tool(a, "TOOLBOX");
    const p = try Proc.init(&.{});
    defer p.deinit();
    const out = try p.run(&.{ toolbox, "echo", "hello", "world" }, "/", long_bound);
    defer out.deinit(t.allocator);
    try t.expect(out.exitedZero());
    try t.expect(!out.timed_out);
    try t.expectEqualStrings("hello world\n", out.stdout);
    try t.expectEqualStrings("", out.stderr);
    try t.expectEqualStrings("hello world\n", p.echo.written());
}

test "what a process writes to stderr is collected apart from stdout, and a failing status is told" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try tool(a, "TOOLBOX");
    const p = try Proc.init(&.{});
    defer p.deinit();
    const out = try p.run(&.{ toolbox, "cat", "/no/such/file/here" }, "/", long_bound);
    defer out.deinit(t.allocator);
    try t.expect(!out.exitedZero());
    try t.expectEqual(@as(u8, 1), out.term.Exited);
    try t.expectEqualStrings("", out.stdout);
    try t.expect(out.stderr.len > 0);
    // Both streams are in the echo.
    try t.expectEqualStrings(out.stderr, p.echo.written());
}

test "a process runs in the directory it is given and sees exactly the environment it is given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try tool(a, "TOOLBOX");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "note.txt", .data = "from the directory" });
    const cwd = try tmp.dir.realpathAlloc(a, ".");
    const p = try Proc.init(&.{ .{ "HOME", "/the/home" }, .{ "TMPDIR", "/the/tmp" } });
    defer p.deinit();
    const named = try p.run(&.{ toolbox, "printenv", "HOME", "TMPDIR" }, cwd, long_bound);
    defer named.deinit(t.allocator);
    try t.expectEqualStrings("/the/home\n/the/tmp\n", named.stdout);
    const read = try p.run(&.{ toolbox, "cat", "note.txt" }, cwd, long_bound);
    defer read.deinit(t.allocator);
    try t.expectEqualStrings("from the directory", read.stdout);
    // A variable that was not given is not there: the environment is not inherited.
    const missing = try p.run(&.{ toolbox, "printenv", "PATH" }, cwd, long_bound);
    defer missing.deinit(t.allocator);
    try t.expectEqual(@as(u8, 1), missing.term.Exited);
    try t.expectEqualStrings("", missing.stdout);
}

test "a megabyte on stdout is collected whole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try tool(a, "TOOLBOX");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const big = try a.alloc(u8, 1 << 20);
    for (big, 0..) |*b, i| b.* = @truncate(i *% 13);
    try tmp.dir.writeFile(.{ .sub_path = "big", .data = big });
    const p = try Proc.init(&.{});
    defer p.deinit();
    const out = try p.run(&.{ toolbox, "cat", "big" }, try tmp.dir.realpathAlloc(a, "."), long_bound);
    defer out.deinit(t.allocator);
    try t.expect(out.exitedZero());
    try t.expectEqualSlices(u8, big, out.stdout);
    try t.expectEqualSlices(u8, big, p.echo.written());
}

test "a process that has not ended when the bound is reached is killed, and that is told" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try tool(a, "TOOLBOX");
    const p = try Proc.init(&.{});
    defer p.deinit();
    // The process would sleep for an hour; a bound of 1 ns is reached at once.
    const out = try p.run(&.{ toolbox, "sleep", "3600" }, "/", 1);
    defer out.deinit(t.allocator);
    try t.expect(out.timed_out);
    try t.expect(!out.exitedZero());
    try t.expectEqual(@as(u32, std.posix.SIG.KILL), out.term.Signal);
}

test "a program that is not there is an error before anything runs" {
    const p = try Proc.init(&.{});
    defer p.deinit();
    try t.expectError(error.FileNotFound, p.run(&.{"/no/such/program"}, "/", long_bound));
}

// ---- the scenarios, with a program that stands for buck2 ----------------------------------------------------------------------------------------

pub const Variant = enum {
    /// Does what buck2 does.
    ok,
    exit_one,
    channel_error,
    timed_out,
    wrong_bytes,
    unprinted,
    missing_file,
    /// Never asks to be re-attached to an operation, though the connections were cut.
    no_reattach,
    /// Does what buck2 does, and logs a warning that it retries each call whose connection was lost, naming `RE channel error`.
    retried,
};

pub fn operation(bytes: []const u8) !struct { name: []const u8, done: bool } {
    var name: []const u8 = "";
    var done = false;
    var r = pb.Reader.init(bytes);
    while (try r.next()) |f| switch (f.number) {
        1 => name = try f.bytes(),
        3 => done = (try f.uint()) == 1,
        else => {},
    };
    return .{ .name = name, .done = done };
}

const Digested = struct { hash: []const u8, size: u64 };

fn digestOf(a: Allocator, data: []const u8) !Digested {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &d, .{});
    return .{ .hash = try a.dupe(u8, &std.fmt.bytesToHex(d, .lower)), .size = data.len };
}

fn digestMessage(a: Allocator, d: Digested) ![]const u8 {
    var w = pb.Writer.init(a);
    try w.bytes(1, d.hash);
    try w.varint(2, d.size);
    return w.slice();
}

/// The program that stands for buck2: what it asks the proxy's port is what buck2 asks of a remote-execution service for four actions.
pub const Script = struct {
    mode: driver.Mode,
    variant: Variant,
    builds: u32 = 0,
    kills: u32 = 0,

    pub fn run(ctx: ?*anyopaque, gpa: Allocator, spec: *const driver.BuildSpec, echo: *std.Io.Writer) anyerror!driver.Outcome {
        const self: *Script = @ptrCast(@alignCast(ctx.?));
        try echo.writeAll("stand-in for buck2\n");
        if (std.mem.eql(u8, spec.argv[1], "kill")) {
            self.kills += 1;
            return outcome(gpa, .{ .Exited = 0 }, false, "", "");
        }
        self.builds += 1;
        switch (self.variant) {
            .exit_one => return outcome(gpa, .{ .Exited = 1 }, false, "", "Build failed\n"),
            .channel_error => return outcome(gpa, .{ .Exited = 1 }, false, "", "RE channel error: broken pipe\n"),
            .timed_out => return outcome(gpa, .{ .Signal = 9 }, true, "", ""),
            else => return self.scripted(gpa, spec),
        }
    }

    pub fn outcome(gpa: Allocator, term: std.process.Child.Term, timed_out: bool, stdout: []const u8, stderr: []const u8) !driver.Outcome {
        const out = try gpa.dupe(u8, stdout);
        errdefer gpa.free(out);
        return .{ .term = term, .timed_out = timed_out, .stdout = out, .stderr = try gpa.dupe(u8, stderr) };
    }

    /// The port in the project's own `.buckconfig`, the way buck2 learns it.
    pub fn configuredPort(a: Allocator, cwd: []const u8) !u16 {
        var dir = try std.fs.cwd().openDir(cwd, .{});
        defer dir.close();
        const config = try dir.readFileAlloc(a, ".buckconfig", 1 << 16);
        const key = "engine_address = grpc://127.0.0.1:";
        const at = std.mem.indexOf(u8, config, key) orelse return error.TestNoEngineAddress;
        const rest = config[at + key.len ..];
        const end = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
        return std.fmt.parseUnsigned(u16, rest[0..end], 10);
    }

    pub const One = struct {
        rel: []const u8,
        action: Digested,
        upload: []const u8,
        execute: []const u8,
        client: kit.Client = undefined,
        stream: kit.Stream = undefined,
        name: []const u8 = "",
    };

    pub fn prepare(a: Allocator, x: u8) !One {
        const rel = try std.fmt.allocPrint(a, "buck-out/v2/art/root/__{c}__/output_artifacts/out.txt", .{x});
        var cmd = pb.Writer.init(a);
        try cmd.bytes(1, "contract-action");
        try cmd.bytes(7, rel);
        const cmd_digest = try digestOf(a, cmd.slice());
        var action = pb.Writer.init(a);
        try action.bytes(1, try digestMessage(a, cmd_digest));
        try action.bytes(2, try digestMessage(a, try digestOf(a, "")));
        const action_digest = try digestOf(a, action.slice());
        var upload = pb.Writer.init(a);
        for ([_]struct { Digested, []const u8 }{ .{ cmd_digest, cmd.slice() }, .{ action_digest, action.slice() } }) |blob| {
            var one = pb.Writer.init(a);
            try one.bytes(1, try digestMessage(a, blob[0]));
            try one.bytes(2, blob[1]);
            try upload.bytes(2, one.slice());
        }
        var execute = pb.Writer.init(a);
        try execute.bytes(6, try digestMessage(a, action_digest));
        return .{ .rel = rel, .action = action_digest, .upload = upload.slice(), .execute = execute.slice() };
    }

    pub fn waitFor(a: Allocator, name: []const u8) ![]const u8 {
        var w = pb.Writer.init(a);
        try w.bytes(1, name);
        return w.slice();
    }

    pub fn scripted(self: *Script, gpa: Allocator, spec: *const driver.BuildSpec) !driver.Outcome {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const port = try configuredPort(a, spec.cwd);
        try t.expectEqual(spec.port, port);

        var ones: [4]One = undefined;
        for (&ones, "abcd") |*one, x| {
            one.* = try prepare(a, x);
            one.client = try kit.Client.connect(port);
        }
        defer for (&ones) |*one| one.client.close();
        for (&ones) |*one| {
            const stored = try one.client.call(a, 1, reapi.path_batch_update, one.upload);
            try stored.expectStatus(0);
            one.stream = try one.client.open(a, 3, reapi.path_execute, one.execute);
            const first = (try one.stream.next(a)) orelse return error.TestNoOperation;
            const op = try operation(first);
            one.name = op.name;
            try t.expectEqual(self.mode == .healthy, op.done);
        }
        if (self.mode == .healthy) {
            for (&ones) |*one| try t.expect((try one.stream.next(a)) == null);
        } else {
            // The fault was made when the fourth operation was sent.
            spec.service.waitFor(.fault, 1);
            if (self.mode == .reset) {
                for (&ones) |*one| {
                    while (true) {
                        const more = one.stream.next(a) catch break;
                        if (more == null) return error.TestStreamEndedInsteadOfReset;
                    }
                }
            }
            if (self.variant != .no_reattach) {
                // A new connection, after the fault: each operation is asked for by name, and answered done.
                var again = try kit.Client.connect(port);
                defer again.close();
                for (&ones, 0..) |*one, i| {
                    const reply = try again.call(a, @intCast(2 * i + 1), reapi.path_wait_execution, try waitFor(a, one.name));
                    try reply.expectStatus(0);
                    try t.expectEqual(@as(usize, 1), reply.messages.len);
                    try t.expect((try operation(reply.messages[0])).done);
                }
            }
        }

        // The outputs, where buck2 would have materialized them, and what `--show-full-output` prints.
        var project = try std.fs.cwd().openDir(spec.cwd, .{});
        defer project.close();
        var printed: std.ArrayList(u8) = .empty;
        for (&ones, "abcd") |*one, x| {
            // buck2 materializes the output under the configuration's hash, not at the path the Command names.
            const placed = try std.fmt.allocPrint(a, "buck-out/v2/art/root/1ef78538d8598cb2/__{c}__/out.txt", .{x});
            if (std.fs.path.dirname(placed)) |d| try project.makePath(d);
            const right = try reapi.outputContent(a, one.rel);
            const content: []const u8 = if (self.variant == .wrong_bytes and x == 'b') "something else\n" else right;
            if (!(self.variant == .missing_file and x == 'c')) try project.writeFile(.{ .sub_path = placed, .data = content });
            if (self.variant == .unprinted and x == 'd') continue;
            try printed.print(a, "root//:{c} {s}/{s}\n", .{ x, spec.cwd, placed });
        }
        return outcome(gpa, .{ .Exited = 0 }, false, printed.items, if (self.variant == .retried) retry_warning else "");
    }
};

/// A line buck2 logs when it retries a call whose connection was reset, as buck2 2026-11-15 prints it on the farm.
pub const retry_warning = " WARN remote_execution::client: Remote execution failed (retry 1/5), retrying in 102ms: RE channel error: code: 'Unknown error', " ++
    "message: \"h2 protocol error: error reading a body from connection\", source: hyper::Error(Body, Error { kind: Io(Kind(ConnectionReset)) })\n";

/// A root with the package's zstd file and what a run of `mode` with `variant` gave.
pub const Case = struct {
    ok: bool,
    log: []const u8,
    script: Script,
    root: []const u8,
};

pub fn runCase(a: Allocator, tmp: *t.TmpDir, mode: driver.Mode, variant: Variant) !Case {
    try tmp.dir.makePath("usr/lib/buck2-contract");
    try tmp.dir.writeFile(.{ .sub_path = driver.zst_path, .data = try elfFrame(a) });
    const root = try tmp.dir.realpathAlloc(a, ".");
    var script: Script = .{ .mode = mode, .variant = variant };
    var log = std.Io.Writer.Allocating.init(a);
    const ok = try driver.runWith(t.allocator, root, "run-1", mode, .{
        .window_len = 1 << 20,
        .min_size = 8,
        .bound_ns = 480 * std.time.ns_per_s,
        .build = .{ .ctx = &script, .run = Script.run },
    }, &log.writer);
    return .{ .ok = ok, .log = log.written(), .script = script, .root = root };
}

test "healthy: four operations answered at once, outputs with the stand-in's bytes, no fault and no WaitExecution: every check passes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const c = try runCase(a, &tmp, .healthy, .ok);
    try t.expect(c.ok);
    try t.expectEqual(@as(u32, 1), c.script.builds);
    try t.expectEqual(@as(u32, 1), c.script.kills);
    try expectHas(c.log, "stand-in: executes=4 wait_executions=0 batch_reads=0 unimplemented=0 faults=0 fault_generation=0 reattached=0\n");
    try expectHas(c.log, "driver: PASS buck2 exited with status 0 (exit status 0)\n");
    try expectHas(c.log, "driver: PASS buck2's stderr does not say `RE channel error` other than in a warning that it retries\n");
    try expectHas(c.log, "driver: PASS the stand-in was asked to Execute 4 times (expected 4)\n");
    for ("abcd") |x| {
        var buf: [128]u8 = undefined;
        try expectHas(c.log, try std.fmt.bufPrint(&buf, "driver: PASS output buck-out/v2/art/root/__{c}__/output_artifacts/out.txt holds exactly the stand-in's bytes\n", .{x}));
    }
    try expectHas(c.log, "driver: PASS no fault was made and no WaitExecution was needed (0 faults, 0 waits)\n");
    try expectLacks(c.log, "FAIL");
    // The run's directory has the executable that was extracted, and the project.
    var buck2 = try std.fs.cwd().openFile(try std.fs.path.join(a, &.{ c.root, driver.work_parent, "run-1", "buck2" }), .{});
    buck2.close();
    var project = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ c.root, driver.work_parent, "run-1", "project" }), .{});
    defer project.close();
    try project.access("BUCK", .{});
}

pub fn expectReattached(log: []const u8) !void {
    try expectHas(log, "driver: PASS buck2 exited with status 0 (exit status 0)\n");
    try expectHas(log, "driver: PASS the stand-in was asked to Execute 4 times (expected 4)\n");
    try expectHas(log, "driver: PASS the stand-in made the fault once (1 faults)\n");
    for (1..5) |n| {
        var buf: [128]u8 = undefined;
        try expectHas(log, try std.fmt.bufPrint(&buf, "driver: PASS operations/{d}: a WaitExecution came on a connection made after the fault and was answered done\n", .{n}));
    }
    try expectLacks(log, "FAIL");
}

test "reset: the connections are cut with four operations in flight, each is asked for by name on a new connection and answered: every check passes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const c = try runCase(a, &tmp, .reset, .ok);
    try t.expect(c.ok);
    try t.expectEqual(@as(u32, 1), c.script.kills);
    try expectHas(c.log, "stand-in: executes=4 wait_executions=4 batch_reads=0 unimplemented=0 faults=1 fault_generation=1 reattached=4\n");
    try expectReattached(c.log);
}

test "blackhole: the connections go silent with four operations in flight, each is asked for by name on a new connection and answered: every check passes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const c = try runCase(a, &tmp, .blackhole, .ok);
    try t.expect(c.ok);
    try expectHas(c.log, "stand-in: executes=4 wait_executions=4 batch_reads=0 unimplemented=0 faults=1 fault_generation=1 reattached=4\n");
    try expectReattached(c.log);
}

test "a fault with no re-attach is red for each operation, though the build exited 0 with the right outputs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ driver.Mode.reset, driver.Mode.blackhole }) |mode| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const c = try runCase(a, &tmp, mode, .no_reattach);
        try t.expect(!c.ok);
        try expectHas(c.log, "driver: PASS buck2 exited with status 0 (exit status 0)\n");
        try expectHas(c.log, "driver: PASS the stand-in made the fault once (1 faults)\n");
        for (1..5) |n| {
            var buf: [128]u8 = undefined;
            try expectHas(c.log, try std.fmt.bufPrint(&buf, "driver: FAIL operations/{d}: a WaitExecution came on a connection made after the fault and was answered done\n", .{n}));
        }
    }
}

test "a build that fails is red, and a build with no operation made is red for each thing it did not do" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const c = try runCase(a, &tmp, .healthy, .exit_one);
    try t.expect(!c.ok);
    try expectHas(c.log, "driver: FAIL buck2 exited with status 0 (exit status 1)\n");
    try expectHas(c.log, "driver: PASS buck2's stderr does not say `RE channel error` other than in a warning that it retries\n");
    try expectHas(c.log, "driver: FAIL the stand-in was asked to Execute 0 times (expected 4)\n");
    try expectHas(c.log, "driver: FAIL the stand-in was asked for no output file\n");
    try expectHas(c.log, "driver: PASS no fault was made and no WaitExecution was needed (0 faults, 0 waits)\n");
    // buck2 was still killed after it.
    try t.expectEqual(@as(u32, 1), c.script.kills);
}

test "a build that says `RE channel error` is red" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const c = try runCase(a, &tmp, .reset, .channel_error);
    try t.expect(!c.ok);
    try expectHas(c.log, "driver: FAIL buck2's stderr does not say `RE channel error` other than in a warning that it retries\n");
    try expectHas(c.log, "driver: FAIL the stand-in made the fault once (0 faults)\n");
    for (1..5) |n| {
        var buf: [128]u8 = undefined;
        try expectHas(c.log, try std.fmt.bufPrint(&buf, "driver: FAIL operations/{d}:", .{n}));
    }
}

test "a build that warns it retries a call after `RE channel error` and finishes passes; one that also fails with it is red" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ driver.Mode.reset, driver.Mode.blackhole }) |mode| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const c = try runCase(a, &tmp, mode, .retried);
        try t.expect(c.ok);
        try expectHas(c.log, "driver: PASS buck2's stderr does not say `RE channel error` other than in a warning that it retries\n");
        try expectReattached(c.log);
    }
    try t.expect(!driver.failedWithChannelError(""));
    try t.expect(!driver.failedWithChannelError(retry_warning ++ retry_warning));
    try t.expect(!driver.failedWithChannelError("Build failed\n"));
    try t.expect(driver.failedWithChannelError("RE channel error: broken pipe\n"));
    // A failure after the retries, with no newline at the end.
    try t.expect(driver.failedWithChannelError(retry_warning ++ "Action failed: RE channel error: broken pipe"));
    // `retrying in` after the error on its line is not a retry of it.
    try t.expect(driver.failedWithChannelError("RE channel error: broken pipe (retry 1/5), retrying in 1ms\n"));
}

test "a build that was killed at the bound is red, and says it waited out the bound after the fault" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const c = try runCase(a, &tmp, .blackhole, .timed_out);
        try t.expect(!c.ok);
        try expectHas(c.log, "driver: FAIL buck2 exited with status 0: it had not exited 480 s after it started, and the driver killed it; it waited out the bound after the fault\n");
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const c = try runCase(a, &tmp, .healthy, .timed_out);
        try t.expect(!c.ok);
        try expectHas(c.log, "waited out the bound\n");
        try expectLacks(c.log, "after the fault");
    }
}

test "an output file with other bytes, one that was not printed, and one that cannot be read are each red, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const c = try runCase(a, &tmp, .healthy, .wrong_bytes);
        try t.expect(!c.ok);
        try expectHas(c.log, "driver: FAIL output buck-out/v2/art/root/__b__/output_artifacts/out.txt holds exactly the stand-in's bytes: the file holds other bytes\n");
        try expectHas(c.log, "driver: PASS output buck-out/v2/art/root/__a__/output_artifacts/out.txt holds exactly the stand-in's bytes\n");
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const c = try runCase(a, &tmp, .healthy, .unprinted);
        try t.expect(!c.ok);
        try expectHas(c.log, "driver: FAIL output buck-out/v2/art/root/__d__/output_artifacts/out.txt holds exactly the stand-in's bytes: --show-full-output names no file for it\n");
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const c = try runCase(a, &tmp, .healthy, .missing_file);
        try t.expect(!c.ok);
        try expectHas(c.log, "driver: FAIL output buck-out/v2/art/root/__c__/output_artifacts/out.txt holds exactly the stand-in's bytes: the file it names cannot be read\n");
    }
}

test "a package with no buck2, a short one and a corrupt one are refused by name, and no service is started for them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(a, ".");
    var script: Script = .{ .mode = .healthy, .variant = .ok };
    const opts: driver.Options = .{ .window_len = 1 << 20, .min_size = 2000, .build = .{ .ctx = &script, .run = Script.run } };
    {
        var log = std.Io.Writer.Allocating.init(a);
        try t.expect(!try driver.runWith(t.allocator, root, "none", .healthy, opts, &log.writer));
        try t.expectEqualStrings("driver: FAIL usr/lib/buck2-contract/buck2.zst is not a usable buck2: FileNotFound\n", log.written());
    }
    try tmp.dir.makePath("usr/lib/buck2-contract");
    {
        // A whole frame of an executable, shorter than the size buck2 must be.
        try tmp.dir.writeFile(.{ .sub_path = driver.zst_path, .data = try frameOf(a, 0x50, &.{try rawBlock(a, true, "\x7fELF short")}) });
        var log = std.Io.Writer.Allocating.init(a);
        try t.expect(!try driver.runWith(t.allocator, root, "short", .healthy, opts, &log.writer));
        try t.expectEqualStrings("driver: FAIL usr/lib/buck2-contract/buck2.zst is not a usable buck2: TooShort\n", log.written());
    }
    {
        try tmp.dir.writeFile(.{ .sub_path = driver.zst_path, .data = "not zstd at all" });
        var log = std.Io.Writer.Allocating.init(a);
        try t.expect(!try driver.runWith(t.allocator, root, "corrupt", .healthy, opts, &log.writer));
        try t.expectEqualStrings("driver: FAIL usr/lib/buck2-contract/buck2.zst is not a usable buck2: BadMagic\n", log.written());
    }
    try t.expectEqual(@as(u32, 0), script.builds);
    // A name that is in use is an error, not a run.
    var log = std.Io.Writer.Allocating.init(a);
    try t.expectError(error.WorkDirExists, driver.runWith(t.allocator, root, "short", .healthy, opts, &log.writer));
}

// ---- the exit status ---------------------------------------------------------------------------------------------------------------------------

test "finish is 0 for a run whose checks all passed, 1 for one that did not, and 1 naming the error for one that could not be made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var log = std.Io.Writer.Allocating.init(a);
    try t.expectEqual(@as(u8, 0), driver.finish(true, &log.writer));
    try t.expectEqual(@as(u8, 1), driver.finish(false, &log.writer));
    try t.expectEqualStrings("", log.written());
    try t.expectEqual(@as(u8, 1), driver.finish(error.WorkDirExists, &log.writer));
    try t.expectEqualStrings("driver: FAIL the run could not be made: WorkDirExists\n", log.written());
}

test "a driver executable takes exactly one argument, the root" {
    try t.expectEqual(@as(u8, 2), driver.start(.healthy, null, null));
    try t.expectEqual(@as(u8, 2), driver.start(.healthy, "/root", "extra"));
}

// The cases of driver_more_test.zig: what goes wrong with the system's calls, and the sweeps over a failing allocator or a writer that fills.
test {
    _ = @import("driver_more_test.zig");
}
