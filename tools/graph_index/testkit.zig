//! What the test files share: a case (a temporary directory the program under test uses as its working directory, and an arena), a way to run
//! the indexer and the driver on it and read back status, stdout and stderr, a runner that stands in for the process the driver starts, and
//! the sweep that fails the allocator at its 1st, 2nd, ... allocation in turn.

const std = @import("std");
const common = @import("common.zig");
const driver = @import("driver.zig");
const indexer = @import("indexer.zig");
const spawn = @import("spawn.zig");
const Alloc = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const Case = struct {
    tmp: std.testing.TmpDir,
    arena: std.heap.ArenaAllocator,

    pub fn init() Case {
        return .{ .tmp = std.testing.tmpDir(.{ .iterate = true }), .arena = std.heap.ArenaAllocator.init(std.testing.allocator) };
    }

    pub fn deinit(c: *Case) void {
        c.arena.deinit();
        c.tmp.cleanup();
    }

    pub fn a(c: *Case) Alloc {
        return c.arena.allocator();
    }

    /// The file `path` (its directories made) holds `bytes`.
    pub fn put(c: *Case, path: []const u8, bytes: []const u8) !void {
        if (std.fs.path.dirname(path)) |dir| try c.tmp.dir.makePath(dir);
        try c.tmp.dir.writeFile(.{ .sub_path = path, .data = bytes });
    }

    pub fn get(c: *Case, path: []const u8) ![]u8 {
        return c.tmp.dir.readFileAlloc(c.a(), path, 1 << 24);
    }

    pub fn exists(c: *Case, path: []const u8) bool {
        c.tmp.dir.access(path, .{}) catch return false;
        return true;
    }

    pub fn io(c: *Case, alloc: Alloc, out: *Writer, err: *Writer) common.Io {
        return .{ .a = alloc, .cwd = c.tmp.dir, .out = out, .err = err };
    }
};

pub const Result = struct {
    status: u8,
    out: []const u8,
    err: []const u8,
};

/// Runs the indexer with the allocator `alloc`.
pub fn runIndexerWith(c: *Case, alloc: Alloc, args: []const []const u8) Result {
    var out = Writer.Allocating.init(c.a());
    var err = Writer.Allocating.init(c.a());
    const status = indexer.run(c.io(alloc, &out.writer, &err.writer), args);
    return .{ .status = status, .out = out.written(), .err = err.written() };
}

pub fn runIndexer(c: *Case, args: []const []const u8) Result {
    return runIndexerWith(c, c.a(), args);
}

/// What the fake runner does besides running the indexer in process on the arguments it is given: `before` may change the files the indexer reads and `after` the files it
/// wrote, `extra_stdout` and `extra_stderr` are added to what the indexer printed, `status` (when not 0) is the exit status, and `not_started`
/// is a program that cannot be started.
pub const Fake = struct {
    c: *Case,
    before: ?*const fn (f: *Fake) anyerror!void = null,
    after: ?*const fn (f: *Fake) anyerror!void = null,
    extra_stdout: []const u8 = "",
    extra_stderr: []const u8 = "",
    status: u8 = 0,
    not_started: ?[]const u8 = null,
    /// The command line the driver gave, the program first.
    argv: []const []const u8 = &.{},
    calls: usize = 0,

    pub fn runner(f: *Fake) spawn.Runner {
        return .{ .context = f, .start = start };
    }

    fn start(context: ?*anyopaque, alloc: Alloc, argv: []const []const u8) Alloc.Error!spawn.Outcome {
        const f: *Fake = @ptrCast(@alignCast(context.?));
        f.calls += 1;
        f.argv = argv;
        if (f.not_started) |reason| return .{ .not_started = reason };
        if (f.before) |hook| hook(f) catch @panic("the hook of the fake runner failed");
        var out = Writer.Allocating.init(alloc);
        var err = Writer.Allocating.init(alloc);
        const status = indexer.run(f.c.io(alloc, &out.writer, &err.writer), argv[1..]);
        if (f.after) |hook| hook(f) catch @panic("the hook of the fake runner failed");
        return .{ .ended = .{
            .status = if (f.status != 0) f.status else status,
            .stdout = try std.mem.concat(alloc, u8, &.{ out.written(), f.extra_stdout }),
            .stderr = try std.mem.concat(alloc, u8, &.{ err.written(), f.extra_stderr }),
        } };
    }
};

/// A hook that writes `content` as the file `path`.
pub fn writes(comptime path: []const u8, comptime content: []const u8) *const fn (*Fake) anyerror!void {
    return &struct {
        fn hook(f: *Fake) anyerror!void {
            try f.c.put(path, content);
        }
    }.hook;
}

/// A hook that removes the file or directory tree `path`.
pub fn removes(comptime path: []const u8) *const fn (*Fake) anyerror!void {
    return &struct {
        fn hook(f: *Fake) anyerror!void {
            try f.c.tmp.dir.deleteTree(path);
        }
    }.hook;
}

/// Runs the driver with the allocator `alloc` and the runner.
pub fn runDriverWith(c: *Case, alloc: Alloc, runner: spawn.Runner, args: []const []const u8) Result {
    var out = Writer.Allocating.init(c.a());
    var err = Writer.Allocating.init(c.a());
    const status = driver.run(c.io(alloc, &out.writer, &err.writer), runner, args);
    return .{ .status = status, .out = out.written(), .err = err.written() };
}

pub fn runDriver(c: *Case, fake: *Fake, args: []const []const u8) Result {
    return runDriverWith(c, c.a(), fake.runner(), args);
}

/// Joins the parts of a command line: the strings of `a` then those of `b`.
pub fn line(c: *Case, parts: []const []const []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (parts) |p| try all.appendSlice(c.a(), p);
    return all.items;
}

/// The result of `step` with the allocator failing at its 1st allocation, then its 2nd, and so on until a run meets no failure. Every run in
/// which an allocation failed must have ended with status 1 and must not have said it succeeded; the run with no failure is the plain run, whose
/// status is returned together with the number of allocations that were failed in turn (never 0).
pub fn sweep(ctx: anytype, comptime step: fn (@TypeOf(ctx), Alloc) u8) !struct { status: u8, failed: usize } {
    var index: usize = 0;
    while (true) : (index += 1) {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = index, .resize_fail_index = 0 });
        const status = step(ctx, failing.allocator());
        if (!failing.has_induced_failure) {
            if (index == 0) return error.SweepFailedNothing;
            return .{ .status = status, .failed = index };
        }
        if (status != 1) {
            std.debug.print("with allocation {d} failing the run ended with status {d}, not 1\n", .{ index, status });
            return error.RunSucceededDespiteFailedAllocation;
        }
    }
}

const scan = @import("scan.zig");

/// The definitions as text, a line each: `NAME KIND pub|priv`, and ` LINE:COL` when `positions`.
pub fn showDefs(c: *Case, defs: []const scan.Def, positions: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (defs) |d| {
        const kind = switch (d.kind) {
            .function => "fn",
            .type => "type",
            .module => "mod",
            .term => "term",
            .macro => "macro",
        };
        try out.appendSlice(c.a(), try std.fmt.allocPrint(c.a(), "{s} {s} {s}", .{ d.name, kind, if (d.public) "pub" else "priv" }));
        if (positions) try out.appendSlice(c.a(), try std.fmt.allocPrint(c.a(), " {d}:{d}", .{ d.line, d.col }));
        try out.append(c.a(), '\n');
    }
    return out.items;
}

/// The tokens as text separated by spaces; a `#define` is `define:NAME`; with `positions`, each is followed by `@LINE:COL/DEPTH`.
pub fn showToks(c: *Case, toks: []const scan.Tok, positions: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (toks, 0..) |tok, i| {
        if (i > 0) try out.append(c.a(), ' ');
        if (tok.kind == .define) try out.appendSlice(c.a(), "define:");
        try out.appendSlice(c.a(), tok.text);
        if (positions) try out.appendSlice(c.a(), try std.fmt.allocPrint(c.a(), "@{d}:{d}/{d}", .{ tok.line, tok.col, tok.depth }));
    }
    return out.items;
}

/// The tokens of `text` as `style` reads them, as `showToks` shows them.
pub fn lexed(c: *Case, style: scan.Style, text: []const u8, positions: bool) ![]const u8 {
    return showToks(c, try scan.lex(c.a(), style, text), positions);
}

fn failDrain(_: *Writer, _: []const []const u8, _: usize) Writer.Error!usize {
    return error.WriteFailed;
}

/// A writer whose every drain fails: with no buffer every write fails, with a buffer the writes that fit succeed and the flush fails.
pub fn failingWriter(buffer: []u8) Writer {
    return .{ .vtable = &.{ .drain = failDrain }, .buffer = buffer };
}

/// The bytes of the hexadecimal text, known at compile time.
pub fn fromHex(comptime text: []const u8) [text.len / 2]u8 {
    var out: [text.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, text) catch unreachable;
    return out;
}

/// Runs the indexer on writers of the caller's.
pub fn runIndexerOn(c: *Case, out: *Writer, err: *Writer, args: []const []const u8) u8 {
    return indexer.run(c.io(c.a(), out, err), args);
}

/// The files the driver's cases start from: the indexer (the bytes `abc`, the fake runner does not start it), two sources, two dependencies'
/// public.syms and a doc JSON.
pub fn driverFixture(c: *Case) !void {
    try c.put("tool/indexer", "abc");
    try c.put("src/a.zig", "pub fn a() void {}\n");
    try c.put("src/b.zig", "pub const B = 1;\n");
    try c.put("dep1.syms", "public.syms 1\n");
    try c.put("dep2.syms", "public.syms 1\nbuildrules . d . m/f().\n");
    try c.put("doc.json", "{}");
}

/// The flags every driver case starts with (package `//pkg:lib`, the fixture's indexer, outputs under `out/`), then `tail`.
pub fn driverArgs(c: *Case, tail: []const []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    try all.appendSlice(c.a(), &.{ "--language", "zig", "--package", "//pkg:lib", "--indexer", "tool/indexer", "--files-out", "out/files", "--syms-out", "out/public.syms", "--key-out", "out/graph.key" });
    try all.appendSlice(c.a(), tail);
    return all.items;
}
