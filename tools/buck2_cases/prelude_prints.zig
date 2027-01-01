//! What the build files of a fixture project print as Buck2 loads them, as Buck2 itself prints it: the program prelude_prints_main.zig runs
//! this in a build action (engine/check_load's `:buck2_call_stack`), and engine/check_load/call_stack_test.zig compares what the engine
//! prints for the same files with its output.
//!
//! It stages the project of buck2_run.zig in `--work` (the pinned Buck2 release `--buck2`, the prelude `--prelude`, the trust store
//! `--roots`) with the files of the directory `--project` copied into it (a file `X.fixture` as `X`, so that the build files `BUCK.fixture`
//! of the directory do not make packages of the repository), runs `buck2 --no-buckd uquery <--pattern>` there, and writes each line Buck2
//! printed that starts with `PRINT ` (after the time in brackets, as Buck2 prints them), without it, in the order printed (its output,
//! then its error stream), to `--out`, after two comment lines naming where they come from (the second holds `buck2 --version`). Buck2
//! exiting with an error, or printing no `PRINT` line, fails the program with everything Buck2 printed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const run_buck2 = @import("buck2_run.zig");

/// The arguments, each a path relative to the working directory or absolute but `--pattern`, a target pattern of the project. Every one
/// is required.
pub const Args = struct {
    buck2: []const u8 = "",
    prelude: []const u8 = "",
    project: []const u8 = "",
    roots: []const u8 = "",
    work: []const u8 = "",
    pattern: []const u8 = "",
    out: []const u8 = "",
};

/// What starts a line of the build files that the program keeps.
pub const marker = "PRINT ";

const Failure = run_buck2.Failure;

/// Runs the program on `argv` (the arguments after the program's name). Returns the exit status: 0 when `--out` holds the lines, 1 when
/// the program failed, after one line on `err` saying why.
/// `a` is an arena: nothing is freed before the program ends.
pub fn entry(a: Allocator, argv: []const []const u8, err: *Writer) u8 {
    var f: Failure = .{};
    run(a, argv, &f) catch |e| {
        const message = switch (e) {
            error.Refused => f.message,
            error.OutOfMemory => "out of memory",
        };
        err.print("prelude_prints: {s}\n", .{message}) catch {};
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
    try run_buck2.copyProject(a, f, args.project, args.work);
    var s = try run_buck2.stage(a, f, .{ .buck2 = args.buck2, .prelude = args.prelude, .roots = args.roots, .work = args.work }, run_buck2.buckconfig, &.{});
    const q = try s.runOk(a, f, &.{ "--no-buckd", "uquery", args.pattern });

    var lines: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ q.stdout, q.stderr }) |stream| {
        var it = std.mem.splitScalar(u8, stream, '\n');
        while (it.next()) |line| {
            const said = run_buck2.withoutTime(line);
            if (std.mem.startsWith(u8, said, marker)) try lines.append(a, said[marker.len..]);
        }
    }
    if (lines.items.len == 0) return f.refuse(a, "Buck2 printed no `PRINT` line; it printed:\n{s}{s}", .{ q.stdout, q.stderr });
    const text = try std.fmt.allocPrint(a,
        \\# What the build files of a fixture project print as the Buck2 release at the pinned commit loads them (`uquery {s}`)
        \\# (written by tools/buck2_cases/prelude_prints.zig, not kept in the repository). {s}
        \\{s}
        \\
    , .{ args.pattern, s.version, try std.mem.join(a, "\n", lines.items) });
    std.fs.cwd().writeFile(.{ .sub_path = args.out, .data = text }) catch |e| return f.refuse(a, "cannot write {s}: {s}", .{ args.out, @errorName(e) });
}
