//! The command line of `guards` (docs/design/bxl-replacements.md): each command answers the question of one CI BXL script from a graph the
//! query `buck2 uquery ... --output-all-attributes --json` printed, and with `--old` compares its answer with the script's.
//!
//!   guards completeness --graph FILE [--root CELL] [--data LABEL] [--old FILE --exclusions FILE] [--want FILE]
//!
//! Without `--old` it prints the problem lines, one a line, and exits 1 when there is one, else prints one `ok:` line and exits 0. With
//! `--old` (the output of `buck2 bxl //ci:completeness.bxl:problems`) it prints each difference between the two sets of lines that
//! `--exclusions` does not accept, and exits 1 when there is one; the problems themselves do not fail it (the script's own step does).
//! `--want FILE` (with `--old`) also requires the lines to be those FILE lists, one a line: the run on a fixture whose defects are known.
//! Exit codes: 0 ok, 1 failed or different, 2 usage.

const std = @import("std");
const query = @import("query");
const completeness = @import("completeness.zig");
const compare = @import("compare.zig");
const Allocator = std.mem.Allocator;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: guards completeness --graph FILE [--root CELL] [--data LABEL] [--old FILE --exclusions FILE] [--want FILE]
    \\
    \\completeness  the question of ci/completeness.bxl's coverage check: every target of the tree is built by
    \\              //ci:all or //ci:mojo, of a configuration kind, or excluded with a reason, and every package
    \\              is read by the scrub and the no-shell lint. FILE is the output of
    \\              `buck2 uquery 'deps(PACKAGE_TREE)' --output-all-attributes --json`; CELL (default buildrules) is the
    \\              cell `//` names; LABEL (default //ci:completeness_data) the target whose `values` hold the lists.
    \\--old FILE    the problem lines of `buck2 bxl //ci:completeness.bxl:problems` for the same tree: print each
    \\              difference from this command's lines, less those --exclusions FILE accepts, and fail on one.
    \\--want FILE   with --old: also fail unless this command's lines are those FILE lists, one a line.
    \\
    \\Exit codes: 0 ok, 1 failed or different, 2 usage.
    \\
;

/// Reads a whole file; the program's reads the file system, a test's a table.
pub const Files = struct {
    ptr: *anyopaque,
    read_fn: *const fn (ptr: *anyopaque, a: Allocator, path: []const u8) anyerror![]const u8,

    pub fn read(self: Files, a: Allocator, path: []const u8) anyerror![]const u8 {
        return self.read_fn(self.ptr, a, path);
    }
};

/// The files of the working directory.
pub const cwd_files: Files = .{ .ptr = &cwd_tag, .read_fn = readCwd };

var cwd_tag: u8 = 0;

fn readCwd(_: *anyopaque, a: Allocator, path: []const u8) anyerror![]const u8 {
    return std.fs.cwd().readFileAlloc(a, path, std.math.maxInt(usize));
}

pub const Io = struct {
    /// An arena: the run frees nothing it allocates.
    arena: Allocator,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    files: Files,
};

const Flags = struct {
    graph: ?[]const u8 = null,
    root: ?[]const u8 = null,
    data: ?[]const u8 = null,
    old: ?[]const u8 = null,
    exclusions: ?[]const u8 = null,
    want: ?[]const u8 = null,
};

/// Writes `parts` to the error stream; a stream that cannot be written to is left so (the exit code says the run failed).
fn say(io: Io, parts: []const []const u8) void {
    for (parts) |p| io.err.writeAll(p) catch return;
}

/// `guards: ` and `parts` on a line, then the usage text.
fn usage(io: Io, parts: []const []const u8) u8 {
    say(io, &.{"guards: "});
    say(io, parts);
    say(io, &.{ "\n", usage_text });
    return exit_usage;
}

/// `guards: ` and `parts` on a line.
fn failed(io: Io, parts: []const []const u8) u8 {
    say(io, &.{"guards: "});
    say(io, parts);
    say(io, &.{"\n"});
    return exit_fail;
}

/// Runs the command line `argv` (the arguments after the program's name).
pub fn run(io: Io, argv: []const []const u8) u8 {
    return runIn(io, io.arena, argv) catch |err| switch (err) {
        error.OutOfMemory => failed(io, &.{"out of memory"}),
        error.WriteFailed => exit_fail,
    };
}

fn runIn(io: Io, a: Allocator, argv: []const []const u8) (Allocator.Error || std.Io.Writer.Error)!u8 {
    if (argv.len == 0) return usage(io, &.{"no command"});
    if (std.mem.eql(u8, argv[0], "--help")) {
        try io.out.writeAll(usage_text);
        return exit_ok;
    }
    if (!std.mem.eql(u8, argv[0], "completeness")) return usage(io, &.{ "unknown command ", argv[0] });
    var f: Flags = .{};
    var i: usize = 1;
    while (i < argv.len) : (i += 2) {
        const slot: *?[]const u8 = inline for (@typeInfo(Flags).@"struct".fields) |field| {
            if (std.mem.eql(u8, argv[i], "--" ++ field.name)) break &@field(f, field.name);
        } else return usage(io, &.{ "unknown argument ", argv[i] });
        if (i + 1 == argv.len) return usage(io, &.{ argv[i], " needs a value" });
        if (slot.* != null) return usage(io, &.{ argv[i], " is given twice" });
        slot.* = argv[i + 1];
    }
    const graph_path = f.graph orelse return usage(io, &.{"--graph is required"});
    if ((f.old == null) != (f.exclusions == null)) return usage(io, &.{"--old and --exclusions go together"});
    if (f.want != null and f.old == null) return usage(io, &.{"--want needs --old"});

    const json = try readFile(io, a, graph_path) orelse return exit_fail;
    var qf: query.Failure = .{};
    const g = query.json_graph.load(a, json, f.root orelse "buildrules", &qf) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return failed(io, &.{ graph_path, ": ", qf.chain[0] }),
    };
    var why: completeness.Why = .{};
    const lines = answer(a, &g, f.data orelse "//ci:completeness_data", &why) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Fatal => return failed(io, &.{why.text}),
    };

    const old_path = f.old orelse {
        for (lines.problems) |l| try io.out.print("{s}\n", .{l});
        if (lines.problems.len > 0) return exit_fail;
        try io.out.print("ok: every target of the tree is built by {s} or {s}, or excluded with a reason ({d} exclusions); every package is read by the lists of {s}\n", .{
            lines.data.aggregate,
            lines.data.mirror_only,
            lines.data.excluded.len,
            try std.mem.join(a, " and ", lines.data.package_lists),
        });
        return exit_ok;
    };
    const old_text = try readFile(io, a, old_path) orelse return exit_fail;
    const exclusions_path = f.exclusions.?;
    const exclusions_text = try readFile(io, a, exclusions_path) orelse return exit_fail;
    var bad: compare.BadRow = .{};
    const exclusions = compare.parseExclusions(a, exclusions_text, &bad) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadExclusions => return failed(io, &.{ exclusions_path, ": row ", try std.fmt.allocPrint(a, "{d}", .{bad.row}), ": ", bad.what }),
    };
    var diffs: std.ArrayList([]const u8) = .empty;
    try diffs.appendSlice(a, try compare.differences(a, "completeness", try compare.linesOf(a, old_text), lines.problems, exclusions));
    if (f.want) |want_path| {
        const want_text = try readFile(io, a, want_path) orelse return exit_fail;
        try diffs.appendSlice(a, try compare.against(a, want_path, try compare.linesOf(a, want_text), lines.problems));
    }
    for (diffs.items) |d| try io.out.print("{s}\n", .{d});
    if (diffs.items.len > 0) {
        try io.out.print("completeness: {d} difference(s)\n", .{diffs.items.len});
        return exit_fail;
    }
    try io.out.print("same: the BXL script and the query give the same {d} problem line(s) for completeness\n", .{lines.problems.len});
    return exit_ok;
}

/// The bytes of `path`, or null when it cannot be read (said on the error stream).
fn readFile(io: Io, a: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
    return io.files.read(a, path) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        _ = failed(io, &.{ "cannot read ", path, ": ", @errorName(err) });
        return null;
    };
}

const Answer = struct { data: completeness.Data, problems: []const []const u8 };

fn answer(a: Allocator, g: *const query.json_graph.Loaded, label: []const u8, why: *completeness.Why) completeness.Error!Answer {
    const d = try completeness.readData(a, g, label, why);
    try completeness.checkHolds(a, g, d, why);
    return .{ .data = d, .problems = try completeness.problems(a, g, d, why) };
}
