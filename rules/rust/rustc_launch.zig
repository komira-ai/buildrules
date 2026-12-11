//! rustc_launch: runs the pinned rustc inside a build action, and doubles as its linker.
//!
//! usage: rustc_launch <sysroot> <zig_dir> <cc_target> -- <rustc arguments...>
//!
//! rustc runs from <sysroot>/bin/rustc with --sysroot <sysroot>, the working directory
//! remapped to `.`, `-C linker-features=-lld` (since 1.90 rustc links x86_64 linux with its
//! own rust-lld unless told not to; older compilers do not know the option, so it is passed only when
//! `<sysroot>/.rustc_version`, written by the sysroot action, names 1.90 or newer) and `-C linker=<scratch>/cc/cc`. The environment is
//! rebuilt from nothing (plus `CARGO_*`, `CARGO` made absolute, `OUT_DIR`, `CLIPPY_CONF_DIR` and `BR_PASSTHROUGH` names, see `passThrough`): an empty PATH, and HOME, TMPDIR and the zig caches private to the
//! action. Nothing is searched for on the worker.
//!
//! The linker is this same program under the name `cc` (a symlink in the action's scratch
//! directory): it reads `cc.cfg` beside itself (zig directory, target, cache directory, execution root, one
//! per line) and runs `zig cc -target <target> -Wl,--strip-debug <args>`. `--strip-debug`
//! because zig's C runtime objects record the directory they were built in. Under the names `c++`, `ar` and
//! `ranlib` it is the C++ driver, the archiver and the archive indexer of a build script's `cc` crate
//! (`zig c++`, `zig ar`, `zig ranlib`), so a build script sees one pinned toolchain and no host cc.
//! A static link (`-static`, `-static-pie`: what rustc passes for `-C target-feature=+crt-static`) for a glibc target is refused with
//! status 2, naming the flag, also when rustc passed it in a response file (`@<path>`): zig cannot link glibc statically and would give a
//! dynamically linked program (see `staticGlibcRefusal`).
//! A compile step also gets `-ffile-prefix-map=<execution root>=.` (no worker path in an object) and
//! `-fno-sanitize=undefined` (zig's default UBSan-trap instrumentation is not what a C library's authors tested).
//!
//! A build script's outputs reach rustc through `--br-run <dir>` as the first arguments after `--`: the
//! launcher reads `<dir>/rustc_args` (one argument per line) and `<dir>/rustc_env` (KEY=VALUE lines), expands
//! `{OUT_DIR}` (to the absolute `<dir>/OUT_DIR`) and `{MANIFEST_DIR}` (to CARGO_MANIFEST_DIR) in both, passes the
//! arguments to rustc and the variables, plus OUT_DIR, in its environment.
//!
//! `BR_DRIVER=<path>` in the environment runs that program (clippy-driver) instead of the sysroot's rustc.
//!
//! A shim runs its zig tool as a child and waits for it (an exec would leave nothing to speak for a tool that dies silently). A tool killed by
//! signal N gives 128 + N, after the shim prints which signal, the output the tool was making, and each input it was given read again in full
//! (`killedReport`): rustc shows the linker's standard error in its own error, where an exec'd zig cc that aborted left it an empty note.
//!
//! Exit status: rustc's (128 + N for signal N); a shim's, its tool's (128 + N for signal N); 2 for a refusal of the launcher itself.

const std = @import("std");

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("rustc_launch: " ++ fmt ++ "\n", args);
    std.process.exit(2);
}

fn absPath(a: std.mem.Allocator, cwd: []const u8, p: []const u8) []const u8 {
    if (std.fs.path.isAbsolute(p)) return p;
    return std.fs.path.join(a, &.{ cwd, p }) catch die("out of memory", .{});
}

fn privateEnv(a: std.mem.Allocator, dir: []const u8) !std.process.EnvMap {
    var env = std.process.EnvMap.init(a);
    try env.put("PATH", "");
    try env.put("HOME", dir);
    try env.put("TMPDIR", dir);
    try env.put("ZIG_GLOBAL_CACHE_DIR", try std.fs.path.join(a, &.{ dir, "zig-global" }));
    try env.put("ZIG_LOCAL_CACHE_DIR", try std.fs.path.join(a, &.{ dir, "zig-local" }));
    return env;
}

/// The environment a crate sees at compile time comes from the action, not the worker: `CARGO_*` (package
/// metadata for `env!`), `CARGO` (the pinned cargo, made absolute), `OUT_DIR` (build-script output), `CLIPPY_CONF_DIR`
/// and every name listed in `BR_PASSTHROUGH` (colon separated; a build script's `rustc-env` directives). Nothing else crosses.
fn passThrough(a: std.mem.Allocator, cwd: []const u8, env: *std.process.EnvMap) !void {
    var mine = try std.process.getEnvMap(a);
    try passFrom(a, &mine, cwd, env);
}

/// `passThrough` from the variables `mine`. `CARGO` (the pinned cargo, cargo_unit.bzl) crosses too, made absolute against `cwd`, the
/// execution root: cargo's own value is an absolute path, and a test that runs it does so from its package directory.
pub fn passFrom(a: std.mem.Allocator, mine: *const std.process.EnvMap, cwd: []const u8, env: *std.process.EnvMap) !void {
    const extra = mine.get("BR_PASSTHROUGH") orelse "";
    var it = mine.iterator();
    while (it.next()) |kv| {
        var keep = std.mem.startsWith(u8, kv.key_ptr.*, "CARGO_") or std.mem.eql(u8, kv.key_ptr.*, "OUT_DIR") or std.mem.eql(u8, kv.key_ptr.*, "CLIPPY_CONF_DIR");
        if (!keep) {
            var names = std.mem.splitScalar(u8, extra, ':');
            while (names.next()) |n| {
                if (n.len > 0 and std.mem.eql(u8, n, kv.key_ptr.*)) keep = true;
            }
        }
        if (keep) try env.put(kv.key_ptr.*, kv.value_ptr.*);
    }
    const cargo = mine.get("CARGO") orelse "";
    if (cargo.len > 0) try env.put("CARGO", if (std.fs.path.isAbsolute(cargo)) cargo else try std.fs.path.join(a, &.{ cwd, cargo }));
}

fn shim(a: std.mem.Allocator, args: []const []const u8, tool: []const u8) noreturn {
    const dir = std.fs.path.dirname(args[0]) orelse ".";
    const cfg_path = std.fs.path.join(a, &.{ dir, "cc.cfg" }) catch die("out of memory", .{});
    const cfg = std.fs.cwd().readFileAlloc(a, cfg_path, 1 << 16) catch |e| die("cannot read {s}: {s}", .{ cfg_path, @errorName(e) });
    var it = std.mem.splitScalar(u8, cfg, '\n');
    const zig_dir = it.next() orelse die("{s}: empty", .{cfg_path});
    const target = it.next() orelse die("{s}: no target", .{cfg_path});
    const cache = it.next() orelse die("{s}: no cache dir", .{cfg_path});
    const root = it.next() orelse "";
    var argv = std.ArrayList([]const u8).empty;
    argv.append(a, std.fs.path.join(a, &.{ zig_dir, "zig" }) catch die("oom", .{})) catch die("oom", .{});
    const given = withResponseFiles(a, std.fs.cwd(), args[1..]) catch die("oom", .{});
    if (std.mem.eql(u8, tool, "ar") or std.mem.eql(u8, tool, "ranlib")) {
        argv.append(a, tool) catch die("oom", .{});
    } else {
        // `cc` and `c++`: a compile (-c, -S, -E) gets the reproducibility flags, a link gets --strip-debug.
        const compile = isCompile(args[1..]);
        if (!compile) {
            if (staticGlibcRefusal(a, target, given) catch die("oom", .{})) |m| die("{s}", .{m});
        }
        argv.appendSlice(a, &.{ tool, "-target", target }) catch die("oom", .{});
        if (compile) {
            argv.append(a, "-fno-sanitize=undefined") catch die("oom", .{});
            if (root.len > 0) argv.append(a, std.fmt.allocPrint(a, "-ffile-prefix-map={s}=.", .{root}) catch die("oom", .{})) catch die("oom", .{});
        } else {
            argv.append(a, "-Wl,--strip-debug") catch die("oom", .{});
        }
    }
    passArgs(a, args[1..], !(std.mem.eql(u8, tool, "ar") or std.mem.eql(u8, tool, "ranlib")), &argv) catch die("oom", .{});
    var env = privateEnv(a, cache) catch die("oom", .{});
    // Run and wait rather than exec: a tool killed by a signal is then reported (runTool), where an exec'd one left rustc an empty note.
    const done = runTool(a, tool, argv.items, &env, std.fs.cwd(), given) catch |e| die("cannot run zig: {s}", .{@errorName(e)});
    if (done.report) |m| std.debug.print("{s}\n", .{m});
    std.process.exit(done.code);
}

/// What a shim's tool came to: the status to exit with and, when a signal killed it, what to say.
pub const Outcome = struct { code: u8, report: ?[]const u8 = null };

/// Runs a shim's tool (`argv`: zig and its arguments) with `env` and the shim's own standard streams, waits for it, and gives `outcome`.
/// An error is a tool that could not be started.
pub fn runTool(a: std.mem.Allocator, tool: []const u8, argv: []const []const u8, env: *const std.process.EnvMap, dir: std.fs.Dir, args: []const []const u8) !Outcome {
    var child = std.process.Child.init(argv, a);
    child.env_map = env;
    return outcome(a, tool, try child.spawnAndWait(), dir, args);
}

/// What a tool's end comes to. A tool that exits gives its status. A tool killed by signal N gives 128 + N and `killedReport` (`tool` is
/// its name, `args` the shim's arguments with their response files read, relative to `dir`).
pub fn outcome(a: std.mem.Allocator, tool: []const u8, term: std.process.Child.Term, dir: std.fs.Dir, args: []const []const u8) !Outcome {
    return switch (term) {
        .Exited => |c| .{ .code = c },
        // Stopped and Unknown need a wait with WUNTRACED, which spawnAndWait does not ask for; they are given like a signal.
        .Signal, .Stopped, .Unknown => |s| .{ .code = @truncate(128 +% s), .report = try killedReport(a, tool, s, dir, args) },
    };
}

/// The names of the signals a tool is killed by, after their numbers (Linux).
const signal_names = [_]struct { u32, []const u8 }{
    .{ 1, "SIGHUP" },   .{ 2, "SIGINT" },   .{ 3, "SIGQUIT" }, .{ 4, "SIGILL" },   .{ 5, "SIGTRAP" },  .{ 6, "SIGABRT" },
    .{ 7, "SIGBUS" },   .{ 8, "SIGFPE" },   .{ 9, "SIGKILL" }, .{ 11, "SIGSEGV" }, .{ 13, "SIGPIPE" }, .{ 15, "SIGTERM" },
    .{ 24, "SIGXCPU" }, .{ 25, "SIGXFSZ" }, .{ 31, "SIGSYS" },
};

/// zig 0.15.2 runs lld as a child (`zig ld.lld`, src/link/Lld.zig `spawnLld`); in `zig cc` a child that ends by any signal makes zig call
/// abort() and print nothing, and a release zig installs no crash handler in that child. So a SIGABRT of `zig cc` is often its linker
/// killed by another signal (SIGBUS from a mapped input that cannot be read, SIGKILL from the memory limit, SIGSEGV), which nothing records.
const abort_note = " zig cc aborts without a word when its linker child (zig ld.lld) is killed by any signal, so the signal that stopped the linker is not known.";

/// Options of a C driver, linker or archiver whose value is the next argument and is not an input.
const takes_value = [_][]const u8{ "-o", "-L", "-l", "-u", "-z", "-e", "-x", "-Xlinker", "-target", "--target", "-I", "-D", "-include", "-isystem", "-MF", "-MT", "-MQ" };

/// How one input reads now: opened, its size, the bytes read, and the error that stopped the read.
const ReadBack = struct { opened: bool = false, size: u64 = 0, got: u64 = 0, err: ?anyerror = null };

fn readBack(dir: std.fs.Dir, path: []const u8, buf: []u8) ReadBack {
    const f = dir.openFile(path, .{}) catch |e| return .{ .err = e };
    defer f.close();
    const size = (f.stat() catch |e| return .{ .err = e }).size;
    var got: u64 = 0;
    while (true) {
        const n = f.read(buf) catch |e| return .{ .opened = true, .size = size, .got = got, .err = e };
        if (n == 0) return .{ .opened = true, .size = size, .got = got };
        got += n;
    }
}

/// What the shim says when its tool was killed by signal `sig`: the signal, the output the tool was making (`-o`), and each input it was
/// given read again in full, from `dir`. An input is an argument that is not an option nor the value of one (`takes_value`), and the file of
/// an `@<path>`. A tool that dies by a signal often prints nothing (zig cc aborting in a link); what it was killed by, and whether an input
/// that is missing, shorter than it says or unreadable now, is then the only thing that says why.
pub fn killedReport(a: std.mem.Allocator, tool: []const u8, sig: u32, dir: std.fs.Dir, args: []const []const u8) ![]const u8 {
    var name: []const u8 = "";
    for (signal_names) |s| {
        if (s[0] == sig) name = s[1];
    }
    var output: []const u8 = "no -o";
    for (args, 0..) |x, i| {
        if (std.mem.eql(u8, x, "-o") and i + 1 < args.len) output = try std.fmt.allocPrint(a, "output {s}", .{args[i + 1]});
    }
    var out = std.ArrayList(u8).empty;
    try out.print(a, "rustc_launch: `zig {s}` ({s}) was killed by signal {d}{s}{s}{s}; anything it printed is above.{s} Its inputs, read again after it died:", .{
        tool, output, sig, if (name.len > 0) " (" else "", name, if (name.len > 0) ")" else "", if (sig == 6) abort_note else "",
    });
    var buf: [1 << 16]u8 = undefined;
    var named: usize = 0;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const x = args[i];
        if (isOneOf(x, &takes_value)) i += 1;
        if (isOneOf(x, &takes_value) or x.len == 0 or x[0] == '-' or std.mem.eql(u8, x, "@")) continue;
        const path = if (x[0] == '@') x[1..] else x;
        const r = readBack(dir, path, &buf);
        named += 1;
        if (!r.opened) try out.print(a, "\n  {s}: cannot be opened: {s}", .{ path, @errorName(r.err.?) });
        if (r.opened and r.err != null) try out.print(a, "\n  {s}: read failed after {d} bytes: {s}", .{ path, r.got, @errorName(r.err.?) });
        if (r.opened and r.err == null) try out.print(a, "\n  {s}: read {d} of {d} bytes", .{ path, r.got, r.size });
    }
    if (named == 0) try out.appendSlice(a, " none named");
    return out.items;
}

fn isOneOf(x: []const u8, set: []const []const u8) bool {
    for (set) |s| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

/// Whether a call of the C driver compiles (`-c`, `-S`, `-E`) rather than links.
pub fn isCompile(args: []const []const u8) bool {
    for (args) |x| {
        if (std.mem.eql(u8, x, "-c") or std.mem.eql(u8, x, "-S") or std.mem.eql(u8, x, "-E")) return true;
    }
    return false;
}

/// `args` with the arguments of each response file (`@<path>`, read from `dir`) after it, one per line: rustc hands the linker its arguments
/// in such a file when the command line is too long, and a static link in it is refused like one on the command line. The `@<path>` itself
/// stays; a file that cannot be read adds nothing (zig reports it when it runs).
pub fn withResponseFiles(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (args) |x| {
        try out.append(a, x);
        if (x.len < 2 or x[0] != '@') continue;
        const text = dir.readFileAlloc(a, x[1..], 1 << 26) catch |e| switch (e) {
            error.OutOfMemory => return e,
            else => continue,
        };
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |l| try out.append(a, l);
    }
    return out.items;
}

/// The refusal of a static link (`-static` or `-static-pie`, which rustc passes for `-C target-feature=+crt-static`) for a glibc target
/// (`target` is the zig spelling, `x86_64-linux-gnu.2.34`), or null for any other link. `zig cc` cannot link glibc statically: given
/// either flag it links a dynamically linked program and succeeds, so the link is refused, naming the flag, before zig runs. A target
/// with another C library (`-musl`) links statically and is not refused; a compile (`args` holding `-c`, `-S` or `-E`) is the caller's to leave out.
pub fn staticGlibcRefusal(a: std.mem.Allocator, target: []const u8, args: []const []const u8) !?[]const u8 {
    if (std.mem.indexOf(u8, target, "-gnu") == null) return null;
    for (args) |x| {
        if (std.mem.eql(u8, x, "-static") or std.mem.eql(u8, x, "-static-pie")) {
            return try std.fmt.allocPrint(a, "a static link ({s}, which rustc passes for -C target-feature=+crt-static) for the glibc target {s} is refused: " ++
                "zig cc cannot link glibc statically, and the link would succeed with a dynamically linked program. Build without +crt-static.", .{ x, target });
        }
    }
    return null;
}

/// The arguments a shim was called with, as zig takes them, appended to `out`. The target is the one in cc.cfg (the zig spelling of the cargo
/// triple, with the glibc floor): the `cc` crate names the cargo triple (`--target=x86_64-unknown-linux-gnu`, `-target <triple>`) and zig cannot
/// parse that spelling, so it is dropped. For the C driver (`driver`: `cc` and `c++`), gcc's `-u <symbol>` (rustc links a binary built with
/// `-C instrument-coverage` with `-u __llvm_profile_runtime`) becomes `-Wl,-u,<symbol>`: `zig cc` does not know `-u` and would take the symbol
/// for an input file.
pub fn passArgs(a: std.mem.Allocator, args: []const []const u8, driver: bool, out: *std.ArrayList([]const u8)) !void {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const x = args[i];
        if (std.mem.startsWith(u8, x, "--target=")) continue;
        if (std.mem.eql(u8, x, "-target") or std.mem.eql(u8, x, "--target")) {
            i += 1;
            continue;
        }
        if (driver and std.mem.eql(u8, x, "-u") and i + 1 < args.len) {
            try out.append(a, try std.fmt.allocPrint(a, "-Wl,-u,{s}", .{args[i + 1]}));
            i += 1;
            continue;
        }
        try out.append(a, x);
    }
}

/// The same program under the name `rustc` (a symlink beside `rustc.cfg`: sysroot, zig directory, cc target, one per
/// line) is the `RUSTC` a build script runs to probe the compiler; it needs no shebang and no PATH.
fn rustcShim(a: std.mem.Allocator, args: []const []const u8) !u8 {
    const dir = std.fs.path.dirname(args[0]) orelse ".";
    const cfg_path = try std.fs.path.join(a, &.{ dir, "rustc.cfg" });
    const cfg = std.fs.cwd().readFileAlloc(a, cfg_path, 1 << 16) catch |e| die("cannot read {s}: {s}", .{ cfg_path, @errorName(e) });
    var it = std.mem.splitScalar(u8, cfg, '\n');
    const sysroot = it.next() orelse die("{s}: empty", .{cfg_path});
    const zig_dir = it.next() orelse die("{s}: no zig", .{cfg_path});
    const target = it.next() orelse die("{s}: no target", .{cfg_path});
    return launchWith(a, sysroot, zig_dir, target, args[1..]);
}

fn launch(a: std.mem.Allocator, args: []const []const u8) !u8 {
    if (args.len < 5 or !std.mem.eql(u8, args[4], "--")) die("usage: rustc_launch <sysroot> <zig_dir> <cc_target> -- <rustc args>", .{});
    return launchWith(a, args[1], args[2], args[3], args[5..]);
}

/// Replaces `{OUT_DIR}` and `{MANIFEST_DIR}` in one line a build-script run recorded.
fn expandTokens(a: std.mem.Allocator, line: []const u8, out_dir: []const u8, manifest: []const u8) ![]const u8 {
    const x = try std.mem.replaceOwned(u8, a, line, "{OUT_DIR}", out_dir);
    return try std.mem.replaceOwned(u8, a, x, "{MANIFEST_DIR}", manifest);
}

/// `--br-run <dir>`: the arguments and the environment a build script asked for (see the header).
fn applyBuildScript(a: std.mem.Allocator, cwd: []const u8, dir_arg: []const u8, argv: *std.ArrayList([]const u8), env: *std.process.EnvMap) !void {
    const dir = absPath(a, cwd, dir_arg);
    const out_dir = try std.fs.path.join(a, &.{ dir, "OUT_DIR" });
    const manifest = std.process.getEnvVarOwned(a, "CARGO_MANIFEST_DIR") catch "";
    try env.put("OUT_DIR", out_dir);
    const args_text = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ dir, "rustc_args" }), 1 << 24);
    var it = std.mem.splitScalar(u8, args_text, '\n');
    while (it.next()) |l| {
        if (l.len == 0) continue;
        try argv.append(a, try expandTokens(a, l, out_dir, manifest));
    }
    const env_text = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ dir, "rustc_env" }), 1 << 24);
    var et = std.mem.splitScalar(u8, env_text, '\n');
    while (et.next()) |l| {
        if (l.len == 0) continue;
        const i = std.mem.indexOfScalar(u8, l, '=') orelse die("{s}/rustc_env: no '=' in a line", .{dir});
        try env.put(l[0..i], try expandTokens(a, l[i + 1 ..], out_dir, manifest));
    }
}

/// `-C linker-features` exists, and rust-lld is the default linker, from Rust 1.90 on. `text` is "MAJOR.MINOR.PATCH" (a newline may follow).
fn needsLinkerFeatures(text: []const u8) bool {
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, text, " \t\r\n"), '.');
    const major = std.fmt.parseInt(u32, it.next() orelse return false, 10) catch return false;
    const minor = std.fmt.parseInt(u32, it.next() orelse return false, 10) catch return false;
    return major > 1 or (major == 1 and minor >= 90);
}

test "linker-features is passed from Rust 1.90 on" {
    try std.testing.expect(needsLinkerFeatures("1.95.0\n"));
    try std.testing.expect(needsLinkerFeatures("1.90.0"));
    try std.testing.expect(needsLinkerFeatures("2.0.0"));
    try std.testing.expect(!needsLinkerFeatures("1.89.2"));
    try std.testing.expect(!needsLinkerFeatures("1.85.0\n"));
    try std.testing.expect(!needsLinkerFeatures("1.9.0"));
    try std.testing.expect(!needsLinkerFeatures("nonsense"));
    try std.testing.expect(!needsLinkerFeatures(""));
}

fn launchWith(a: std.mem.Allocator, sysroot_arg: []const u8, zig_arg: []const u8, target: []const u8, rest: []const []const u8) !u8 {
    const cwd = try std.process.getCwdAlloc(a);
    const sysroot = absPath(a, cwd, sysroot_arg);
    const zig_dir = absPath(a, cwd, zig_arg);
    const self_exe = try std.fs.selfExePathAlloc(a);

    const scratch_env = std.process.getEnvVarOwned(a, "BUCK_SCRATCH_PATH") catch "";
    const scratch_base = if (scratch_env.len == 0) ".br_scratch" else scratch_env;
    const scratch = try std.fs.path.join(a, &.{ absPath(a, cwd, scratch_base), "br" });
    const cc_dir = try std.fs.path.join(a, &.{ scratch, "cc" });
    const priv = try std.fs.path.join(a, &.{ scratch, "home" });
    try std.fs.cwd().makePath(cc_dir);
    try std.fs.cwd().makePath(priv);

    const cc = try std.fs.path.join(a, &.{ cc_dir, "cc" });
    std.fs.cwd().deleteFile(cc) catch {};
    try std.fs.cwd().symLink(self_exe, cc, .{});
    const cfg = try std.fmt.allocPrint(a, "{s}\n{s}\n{s}\n", .{ zig_dir, target, priv });
    try std.fs.cwd().writeFile(.{ .sub_path = try std.fs.path.join(a, &.{ cc_dir, "cc.cfg" }), .data = cfg });

    // BR_DRIVER names another compiler driver (clippy-driver) to run instead of the sysroot's rustc; it is
    // linked against the sysroot's libraries, which it finds through LD_LIBRARY_PATH below.
    const driver = std.process.getEnvVarOwned(a, "BR_DRIVER") catch "";
    const rustc = if (driver.len > 0) absPath(a, cwd, driver) else try std.fs.path.join(a, &.{ sysroot, "bin", "rustc" });
    var argv = std.ArrayList([]const u8).empty;
    try argv.append(a, rustc);
    try argv.appendSlice(a, &.{ "--sysroot", sysroot, "-C" });
    try argv.append(a, try std.fmt.allocPrint(a, "linker={s}", .{cc}));
    const ver_text = std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ sysroot, ".rustc_version" }), 64) catch die("{s}/.rustc_version is missing: the sysroot was not made by rust_sysroot", .{sysroot});
    if (needsLinkerFeatures(ver_text)) try argv.appendSlice(a, &.{ "-C", "linker-features=-lld" });
    try argv.append(a, try std.fmt.allocPrint(a, "--remap-path-prefix={s}=.", .{cwd}));

    var env = try privateEnv(a, priv);
    if (driver.len > 0) try env.put("LD_LIBRARY_PATH", try std.fs.path.join(a, &.{ sysroot, "lib" }));
    try passThrough(a, cwd, &env);
    var args_rest = rest;
    if (rest.len >= 2 and std.mem.eql(u8, rest[0], "--br-run")) {
        try applyBuildScript(a, cwd, rest[1], &argv, &env);
        args_rest = rest[2..];
    }
    try argv.appendSlice(a, args_rest);
    var child = std.process.Child.init(argv.items, a);
    child.env_map = &env;
    const term = try child.spawnAndWait();
    return switch (term) {
        .Exited => |c| c,
        .Signal => |s| @truncate(128 +% s),
        else => 1,
    };
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const args = try std.process.argsAlloc(a);
    const base = std.fs.path.basename(args[0]);
    for ([_][]const u8{ "cc", "ar", "ranlib" }) |t| {
        if (std.mem.eql(u8, base, t)) shim(a, args, t);
    }
    if (std.mem.eql(u8, base, "c++")) shim(a, args, "c++");
    if (std.mem.eql(u8, std.fs.path.basename(args[0]), "rustc")) std.process.exit(try rustcShim(a, args));
    const code = try launch(a, args);
    std.process.exit(code);
}

test "a shim drops the cargo triple and gives zig cc gcc's -u as a linker option" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const x = arena.allocator();
    var cc = std.ArrayList([]const u8).empty;
    try passArgs(x, &.{ "--target=x86_64-unknown-linux-gnu", "-o", "out", "-target", "x86_64-unknown-linux-gnu", "-u", "__llvm_profile_runtime", "a.o", "--target", "t", "-u" }, true, &cc);
    try std.testing.expectEqual(@as(usize, 5), cc.items.len);
    const want = [_][]const u8{ "-o", "out", "-Wl,-u,__llvm_profile_runtime", "a.o", "-u" };
    for (want, cc.items) |w, g| try std.testing.expectEqualStrings(w, g);
    // `ar` and `ranlib` are not the C driver: `-u` is theirs to read.
    var ar = std.ArrayList([]const u8).empty;
    try passArgs(x, &.{ "-u", "lib.a", "--target=t" }, false, &ar);
    try std.testing.expectEqual(@as(usize, 2), ar.items.len);
    try std.testing.expectEqualStrings("-u", ar.items[0]);
    try std.testing.expectEqualStrings("lib.a", ar.items[1]);
    // Every allocation that fails is an error, not a half-made command line.
    var buf: [0]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    var none = std.ArrayList([]const u8).empty;
    try std.testing.expectError(error.OutOfMemory, passArgs(fba.allocator(), &.{"a.o"}, true, &none));
    try std.testing.expectError(error.OutOfMemory, passArgs(fba.allocator(), &.{ "-u", "s" }, true, &none));
}

test "the variables a compile sees: CARGO_*, OUT_DIR, CLIPPY_CONF_DIR, the BR_PASSTHROUGH names, and CARGO made absolute" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const Case = struct { given: []const [2][]const u8, want: []const [2][]const u8 };
    const cases = [_]Case{
        // CARGO relative to the execution root is made absolute; HOME and BR_PASSTHROUGH itself do not cross (an empty name in the list matches nothing).
        .{
            .given = &.{ .{ "CARGO", "buck-out/cargo/bin/cargo" }, .{ "CARGO_PKG_NAME", "hook" }, .{ "OUT_DIR", "o" }, .{ "CLIPPY_CONF_DIR", "c" }, .{ "RUSTC_BOOTSTRAP", "1" }, .{ "BR_PASSTHROUGH", "::RUSTC_BOOTSTRAP" }, .{ "HOME", "elsewhere" } },
            .want = &.{ .{ "CARGO", "/root/buck-out/cargo/bin/cargo" }, .{ "CARGO_PKG_NAME", "hook" }, .{ "OUT_DIR", "o" }, .{ "CLIPPY_CONF_DIR", "c" }, .{ "RUSTC_BOOTSTRAP", "1" } },
        },
        // An absolute CARGO is kept as it is; an empty or absent one is not set.
        .{ .given = &.{.{ "CARGO", "/opt/cargo/bin/cargo" }}, .want = &.{.{ "CARGO", "/opt/cargo/bin/cargo" }} },
        .{ .given = &.{.{ "CARGO", "" }}, .want = &.{} },
        .{ .given = &.{}, .want = &.{} },
    };
    for (cases) |c| {
        var mine = std.process.EnvMap.init(x);
        for (c.given) |kv| try mine.put(kv[0], kv[1]);
        var env = std.process.EnvMap.init(x);
        try passFrom(x, &mine, "/root", &env);
        try std.testing.expectEqual(c.want.len, env.count());
        for (c.want) |kv| try std.testing.expectEqualStrings(kv[1], env.get(kv[0]) orelse "(not set)");
    }

    // Every allocation that fails is an error, not a half-made environment: a kept variable, an absolute CARGO, and the join that makes one absolute.
    var buf: [0]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    for ([_][]const u8{ "OUT_DIR", "CARGO" }) |name| {
        for ([_][]const u8{ "/abs", "rel" }) |value| {
            var mine = std.process.EnvMap.init(x);
            try mine.put(name, value);
            var env = std.process.EnvMap.init(fba.allocator());
            try std.testing.expectError(error.OutOfMemory, passFrom(fba.allocator(), &mine, "/root", &env));
        }
    }
}
