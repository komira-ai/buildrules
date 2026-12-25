//! The rules a build file gets from Buck2's prelude, as Buck2 itself prints them: the program prelude_rules_main.zig runs this in a build
//! action (engine/check_load's `:buck2_rules`), and engine/check_load/upstream_test.zig compares the engine's rules with its output.
//!
//! It unpacks the pinned Buck2 release (`--buck2`, the zstd file of the release, already checked against its sha256 by the download),
//! stages a project in `--work` whose cells are those of engine/check_load/testdata/RULES.toml (a root cell holding the build file
//! `--probe`, the prelude `--prelude` linked in as the cell `prelude`, the empty cells `none` and `toolchains`), and runs
//! `buck2 --no-buckd uquery //:` there with HOME inside `--work` and the trust store `--roots` in SSL_CERT_FILE (one public root
//! certificate, tools/buck2_contract's: Buck2 does not start without one, and fetches nothing here). Loading the build file
//! prints one `RULE <name>` line for each rule (after the time in brackets, as Buck2 prints them); the names go to `--out` in the
//! order printed, after two comment lines naming where they come from (the second holds `buck2 --version`).
//! Buck2 exiting with an error, or printing no `RULE` line, fails the program with everything Buck2 printed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// The arguments, each a path relative to the working directory or absolute. Every one is required.
pub const Args = struct {
    buck2: []const u8 = "",
    prelude: []const u8 = "",
    probe: []const u8 = "",
    roots: []const u8 = "",
    work: []const u8 = "",
    out: []const u8 = "",
};

/// The `.buckconfig` of the staged project: the cells and aliases of engine/check_load/testdata/RULES.toml, written in Buck2's syntax.
pub const buckconfig =
    \\[cells]
    \\  root = .
    \\  prelude = prelude
    \\  toolchains = toolchains
    \\  none = none
    \\[cell_aliases]
    \\  buck = none
    \\  config = prelude
    \\  fbcode = none
    \\  fbcode_macros = none
    \\  fbsource = none
    \\  ovr_config = prelude
    \\[buildfile]
    \\  name = BUCK
    \\
;

/// The most bytes of output kept of each stream of a Buck2 run.
const max_output = 16 << 20;
/// The largest window a frame of the release may ask for (zstd's own limit for `--long` and `--ultra` levels).
const window_len = 1 << 27;

const Failure = struct {
    message: []const u8 = "",

    fn refuse(f: *Failure, a: Allocator, comptime fmt: []const u8, args: anytype) error{ Refused, OutOfMemory } {
        f.message = try std.fmt.allocPrint(a, fmt, args);
        return error.Refused;
    }
};

/// Runs the program on `argv` (the arguments after the program's name). Returns the exit status: 0 when `--out` holds the rules, 1 when
/// the program failed, after one line on `err` saying why.
/// `a` is an arena: nothing is freed before the program ends.
pub fn entry(a: Allocator, argv: []const []const u8, err: *Writer) u8 {
    var f: Failure = .{};
    run(a, argv, &f) catch |e| {
        const message = switch (e) {
            error.Refused => f.message,
            error.OutOfMemory => "out of memory",
        };
        err.print("prelude_rules: {s}\n", .{message}) catch {};
        return 1;
    };
    return 0;
}

fn parse(a: Allocator, argv: []const []const u8, f: *Failure) error{ Refused, OutOfMemory }!Args {
    var args: Args = .{};
    var i: usize = 0;
    next: while (i < argv.len) : (i += 2) {
        inline for (std.meta.fields(Args)) |field| {
            if (std.mem.eql(u8, argv[i], "--" ++ field.name)) {
                if (i + 1 == argv.len) return f.refuse(a, "`{s}` needs a value", .{argv[i]});
                @field(args, field.name) = argv[i + 1];
                continue :next;
            }
        }
        return f.refuse(a, "unknown argument `{s}`", .{argv[i]});
    }
    inline for (std.meta.fields(Args)) |field| {
        if (@field(args, field.name).len == 0) return f.refuse(a, "`--" ++ field.name ++ "` is required", .{});
    }
    return args;
}

fn run(a: Allocator, argv: []const []const u8, f: *Failure) error{ Refused, OutOfMemory }!void {
    const args = try parse(a, argv, f);
    const cwd = std.fs.cwd();

    // The inputs read whole: the release, the build file and the trust store.
    var read: [3][]const u8 = undefined;
    for ([_][]const u8{ args.buck2, args.probe, args.roots }, &read) |path, *bytes| {
        bytes.* = cwd.readFileAlloc(a, path, 1 << 30) catch |e| return f.refuse(a, "cannot read {s}: {s}", .{ path, @errorName(e) });
    }
    var in: std.Io.Reader = .fixed(read[0]);
    var zstd = std.compress.zstd.Decompress.init(&in, &.{}, .{ .window_len = window_len });
    var binary: Writer.Allocating = .init(a);
    _ = zstd.reader.streamRemaining(&binary.writer) catch
        return f.refuse(a, "cannot decompress {s}: {s}", .{ args.buck2, if (zstd.err) |e| @errorName(e) else "out of memory" });

    for ([_][]const u8{ "home", "project/none", "project/toolchains" }) |sub| {
        const dir = try std.fs.path.join(a, &.{ args.work, sub });
        cwd.makePath(dir) catch |e| return f.refuse(a, "cannot make the directory {s}: {s}", .{ dir, @errorName(e) });
    }
    // Every path below is absolute: Buck2 runs in the project, by its absolute path, with a home and a trust store of its own as its
    // only environment.
    const work = cwd.realpathAlloc(a, args.work) catch |e| return f.refuse(a, "cannot find {s}: {s}", .{ args.work, @errorName(e) });
    const project = try std.fs.path.join(a, &.{ work, "project" });
    const buck2 = try std.fs.path.join(a, &.{ work, "buck2" });
    const files = [_]struct { []const u8, []const u8, std.fs.File.Mode }{
        .{ buck2, binary.written(), 0o755 },
        .{ try std.fs.path.join(a, &.{ project, ".buckconfig" }), buckconfig, 0o644 },
        .{ try std.fs.path.join(a, &.{ project, ".buckroot" }), "", 0o644 },
        .{ try std.fs.path.join(a, &.{ project, "BUCK" }), read[1], 0o644 },
        .{ try std.fs.path.join(a, &.{ work, "roots.pem" }), read[2], 0o644 },
    };
    for (files) |file| {
        cwd.writeFile(.{ .sub_path = file[0], .data = file[1], .flags = .{ .mode = file[2] } }) catch |e|
            return f.refuse(a, "cannot write {s}: {s}", .{ file[0], @errorName(e) });
    }
    // The link names the prelude by its absolute path, which holds wherever Buck2 resolves it from.
    const prelude = cwd.realpathAlloc(a, args.prelude) catch |e| return f.refuse(a, "cannot find the prelude {s}: {s}", .{ args.prelude, @errorName(e) });
    const link = try std.fs.path.join(a, &.{ project, "prelude" });
    cwd.symLink(prelude, link, .{ .is_directory = true }) catch |e| return f.refuse(a, "cannot link {s}: {s}", .{ link, @errorName(e) });

    var env = std.process.EnvMap.init(a);
    try env.put("HOME", try std.fs.path.join(a, &.{ work, "home" }));
    try env.put("SSL_CERT_FILE", try std.fs.path.join(a, &.{ work, "roots.pem" }));
    const runs = [_][]const []const u8{ &.{ buck2, "--version" }, &.{ buck2, "--no-buckd", "uquery", "//:" } };
    var results: [runs.len]std.process.Child.RunResult = undefined;
    for (runs, &results) |cmd, *r| {
        r.* = std.process.Child.run(.{ .allocator = a, .argv = cmd, .cwd = project, .env_map = &env, .max_output_bytes = max_output }) catch |e|
            return f.refuse(a, "cannot run `{s}`: {s}", .{ try std.mem.join(a, " ", cmd), @errorName(e) });
        if (!std.meta.eql(r.term, std.process.Child.Term{ .Exited = 0 })) return f.refuse(a, "`{s}` failed ({any}); it printed:\n{s}{s}", .{ try std.mem.join(a, " ", cmd), r.term, r.stdout, r.stderr });
    }

    const q = results[1];
    var names: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ q.stdout, q.stderr }) |stream| {
        var lines = std.mem.splitScalar(u8, stream, '\n');
        while (lines.next()) |line| {
            // Buck2 puts the time before each line a file prints: `[2026-12-22T21:27:29.991+00:00] RULE ...`.
            const said = if (std.mem.startsWith(u8, line, "[")) if (std.mem.indexOf(u8, line, "] ")) |i| line[i + 2 ..] else line else line;
            if (std.mem.startsWith(u8, said, "RULE ")) try names.append(a, said["RULE ".len..]);
        }
    }
    if (names.items.len == 0) return f.refuse(a, "Buck2 printed no `RULE` line; it printed:\n{s}{s}", .{ q.stdout, q.stderr });
    const text = try std.fmt.allocPrint(a,
        \\# The rules Buck2 gives a build file from its prelude at the pinned commit, as it printed them for engine/check_load/testdata/rules_probe.star
        \\# (written by tools/buck2_cases/prelude_rules.zig, not kept in the repository). {s}
        \\{s}
        \\
    , .{ std.mem.trim(u8, results[0].stdout, " \n"), try std.mem.join(a, "\n", names.items) });
    cwd.writeFile(.{ .sub_path = args.out, .data = text }) catch |e| return f.refuse(a, "cannot write {s}: {s}", .{ args.out, @errorName(e) });
}
