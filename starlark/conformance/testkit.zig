//! What the runner's tests share: a scratch directory of their own (`Case`), a data directory written into it (`fixture`), an interpreter
//! scripted in-process (`Scripted`), the runner run in-process with its streams as buffers (`run`), and the paths the test target gives: the
//! vendored data (zig_test `data`, under BUILDRULES_TEST_WORK) and the two fixture interpreters (zig_test `exec_tools`, STUB_INTERP and
//! FAKE_INTERP).

const std = @import("std");
const runner = @import("runner.zig");
const real_sys = @import("sys.zig");

pub const Alloc = std.mem.Allocator;

pub const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,

    pub fn init() Case {
        return .{ .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator), .tmp = std.testing.tmpDir(.{ .iterate = true }) };
    }

    pub fn deinit(c: *Case) void {
        c.tmp.cleanup();
        c.arena.deinit();
    }

    pub fn alloc(c: *Case) Alloc {
        return c.arena.allocator();
    }

    pub fn put(c: *Case, name: []const u8, bytes: []const u8) !void {
        if (std.fs.path.dirname(name)) |d| try c.tmp.dir.makePath(d);
        try c.tmp.dir.writeFile(.{ .sub_path = name, .data = bytes });
    }

    pub fn read(c: *Case, name: []const u8) ![]u8 {
        return c.tmp.dir.readFileAlloc(c.alloc(), name, 1 << 24);
    }

    pub fn exists(c: *Case, name: []const u8) bool {
        c.tmp.dir.access(name, .{}) catch return false;
        return true;
    }

    /// The absolute path of `name` in the directory (it need not be there).
    pub fn at(c: *Case, name: []const u8) ![]const u8 {
        const root = try c.tmp.dir.realpathAlloc(c.alloc(), ".");
        return std.fmt.allocPrint(c.alloc(), "{s}/{s}", .{ root, name });
    }
};

/// The environment variable `name` the test target sets, or a failure saying so.
pub fn env(a: Alloc, name: []const u8) ![]const u8 {
    return std.process.getEnvVarOwned(a, name) catch {
        std.debug.print("the test target does not set {s}\n", .{name});
        return error.TestEnvMissing;
    };
}

/// A path of the package's own files, as the test target stages them (`data`): `starlark/conformance/<name>` under BUILDRULES_TEST_WORK.
pub fn staged(a: Alloc, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}/starlark/conformance/{s}", .{ try env(a, "BUILDRULES_TEST_WORK"), name });
}

pub const Script = struct { name: []const u8, text: []const u8 };

/// The paths of a data directory `fixture` wrote, and a work directory beside it.
pub const Paths = struct {
    data: []const u8,
    asserts: []const u8,
    expected: []const u8,
    work: []const u8,
    out: []const u8,

    /// The runner's arguments for `interp`, with `extra` after them.
    pub fn args(p: Paths, a: Alloc, interp: []const u8, extra: []const []const u8) ![]const []const u8 {
        var l: std.ArrayList([]const u8) = .empty;
        try l.appendSlice(a, &.{ "--interp", interp, "--data", p.data, "--asserts", p.asserts, "--expected-pass", p.expected, "--work", p.work });
        try l.appendSlice(a, extra);
        return l.items;
    }
};

pub const no_rules = "# script\tsubstring\treason\n";

/// Writes `data/eval_go/<name>` for each script, `data/PINS.tsv` pinning each at its own sha256 and size, `data/exclusions.tsv` and
/// `data/tolerated.tsv` as given, `asserts.star` and `expected_pass.txt`.
pub fn fixture(c: *Case, scripts: []const Script, exclusions: []const u8, tolerated: []const u8, expected: []const u8) !Paths {
    const a = c.alloc();
    var pins: std.ArrayList(u8) = .empty;
    try pins.appendSlice(a, "# file\tupstream\tcommit\tsha256\tsize\n");
    for (scripts) |s| {
        const file = try std.fmt.allocPrint(a, "eval_go/{s}", .{s.name});
        try c.put(try std.fmt.allocPrint(a, "data/{s}", .{file}), s.text);
        try pins.appendSlice(a, try pinRow(a, file, s.text));
    }
    try c.put("data/PINS.tsv", pins.items);
    try c.put("data/exclusions.tsv", exclusions);
    try c.put("data/tolerated.tsv", tolerated);
    try c.put("asserts.star", "asserts = None\n");
    try c.put("expected_pass.txt", expected);
    return .{
        .data = try c.at("data"),
        .asserts = try c.at("asserts.star"),
        .expected = try c.at("expected_pass.txt"),
        .work = try c.at("work"),
        .out = try c.at("report.txt"),
    };
}

/// A row of PINS.tsv for `file` with the bytes `bytes`.
pub fn pinRow(a: Alloc, file: []const u8, bytes: []const u8) ![]const u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.allocPrint(a, "{s}\ttest/fixture:{s}\t{s}\t{s}\t{d}\n", .{ file, file, "0" ** 40, &std.fmt.bytesToHex(digest, .lower), bytes.len });
}

pub const Result = struct { status: u8, out: []const u8, err: []const u8 };

/// Runs the runner as main does, with `s` as its world, allocating from `command`; its streams are buffers of `a`.
pub fn runWith(a: Alloc, command: Alloc, s: runner.Sys, args: []const []const u8) Result {
    var out = std.Io.Writer.Allocating.init(a);
    var err = std.Io.Writer.Allocating.init(a);
    const status = runner.entry(command, .{ .out = &out.writer, .err = &err.writer }, s, args);
    return .{ .status = status, .out = out.written(), .err = err.written() };
}

pub fn run(a: Alloc, s: runner.Sys, args: []const []const u8) Result {
    return runWith(a, a, s, args);
}

/// An interpreter in-process: the real filesystem, and a run of a chunk ends as `rows` says (a chunk not named exits 0), or fails to start
/// when `refuse` is set. Each run's argv is kept.
pub const Scripted = struct {
    rows: []const Row = &.{},
    refuse: ?anyerror = null,
    runs: std.ArrayList([]const []const u8) = .empty,

    /// `id` is `<script>/<n>`.
    pub const Row = struct { id: []const u8, outcome: runner.Outcome };

    pub fn sys(s: *Scripted) runner.Sys {
        return .{ .ctx = s, .readFile = real_sys.readFile, .writeFile = real_sys.writeFile, .runInterp = runInterp };
    }

    fn runInterp(ctx: *anyopaque, a: Alloc, argv: []const []const u8) anyerror!runner.Outcome {
        const s: *Scripted = @ptrCast(@alignCast(ctx));
        if (s.refuse) |e| return e;
        try s.runs.append(std.heap.page_allocator, try std.heap.page_allocator.dupe([]const u8, argv));
        const file = argv[argv.len - 1];
        const id = try std.fmt.allocPrint(a, "{s}/{s}", .{ std.fs.path.basename(std.fs.path.dirname(file).?), std.fs.path.stem(file) });
        for (s.rows) |r| {
            if (std.mem.eql(u8, r.id, id)) return r.outcome;
        }
        return .{ .exited = 0, .stderr = "" };
    }
};

/// The lines of `report` that start with `prefix`.
pub fn linesOf(a: Alloc, report: []const u8, prefix: []const u8) ![]const []const u8 {
    var l: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, report, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, prefix)) try l.append(a, line);
    }
    return l.items;
}

pub fn expectLines(got: []const []const u8, want: []const []const u8) !void {
    try std.testing.expectEqual(want.len, got.len);
    for (got, want) |g, w| try std.testing.expectEqualStrings(w, g);
}
