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
//! Buck2 exiting with an error, or printing no `RULE` line, fails the program with everything Buck2 printed. The unpacking, the staging
//! and the runs are buck2_run.zig's, which prelude_actions.zig uses too.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const run_buck2 = @import("buck2_run.zig");

/// The arguments, each a path relative to the working directory or absolute. Every one is required.
pub const Args = struct {
    buck2: []const u8 = "",
    prelude: []const u8 = "",
    probe: []const u8 = "",
    roots: []const u8 = "",
    work: []const u8 = "",
    out: []const u8 = "",
};

/// The `.buckconfig` of the staged project (buck2_run.zig).
pub const buckconfig = run_buck2.buckconfig;

const Failure = run_buck2.Failure;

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
    const probe = cwd.readFileAlloc(a, args.probe, 1 << 30) catch |e| return f.refuse(a, "cannot read {s}: {s}", .{ args.probe, @errorName(e) });
    var s = try run_buck2.stage(a, f, .{ .buck2 = args.buck2, .prelude = args.prelude, .roots = args.roots, .work = args.work }, buckconfig, &.{.{ .sub_path = "BUCK", .data = probe }});
    const q = try s.runOk(a, f, &.{ "--no-buckd", "uquery", "//:" });

    var names: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ q.stdout, q.stderr }) |stream| {
        var lines = std.mem.splitScalar(u8, stream, '\n');
        while (lines.next()) |line| {
            const said = run_buck2.withoutTime(line);
            if (std.mem.startsWith(u8, said, "RULE ")) try names.append(a, said["RULE ".len..]);
        }
    }
    if (names.items.len == 0) return f.refuse(a, "Buck2 printed no `RULE` line; it printed:\n{s}{s}", .{ q.stdout, q.stderr });
    const text = try std.fmt.allocPrint(a,
        \\# The rules Buck2 gives a build file from its prelude at the pinned commit, as it printed them for engine/check_load/testdata/rules_probe.star
        \\# (written by tools/buck2_cases/prelude_rules.zig, not kept in the repository). {s}
        \\{s}
        \\
    , .{ s.version, try std.mem.join(a, "\n", names.items) });
    cwd.writeFile(.{ .sub_path = args.out, .data = text }) catch |e| return f.refuse(a, "cannot write {s}: {s}", .{ args.out, @errorName(e) });
}
