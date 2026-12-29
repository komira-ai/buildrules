//! What the tests of `build`, `test` and `run` share: a fake runner that keeps what it was handed and answers what a test gave it; a
//! fake that runs a program; and a harness that runs a command in a scratch directory with streams in memory, then runs it again with
//! output streams that fail on every write (the exit code must not change), and with the allocator failing at its first allocation, then
//! its second, and so on until a run meets no failure: each run that meets one must end 1, out of memory, and the last must give what the
//! first gave.
const std = @import("std");
const runner = @import("runner");
const labels = @import("labels");
const build_cmd = @import("build_cmd.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// RULES.toml of the tests: the root cell, a second cell, and a config key of each type.
pub const rules_toml =
    \\[cells]
    \\root = "."
    \\other = "other"
    \\
    \\[config.features]
    \\type = "list"
    \\default = []
    \\doc = "The features each target gets."
    \\
    \\[config.jobs]
    \\type = "int"
    \\default = 4
    \\doc = "How many jobs run at once."
    \\
    \\[config.opt_level]
    \\type = "string"
    \\default = "2"
    \\doc = "The optimization level."
    \\
    \\[config.strip]
    \\type = "bool"
    \\default = true
    \\doc = "Whether release binaries lose their symbols."
    \\
;

/// A pattern the runner was handed: its text, and for a target its label without sub-targets and its sub-targets.
pub const Handed = struct { text: []const u8, label: ?[]const u8 = null, sub: []const []const u8 = &.{} };

/// The request the runner was opened with; each config key as `KEY=TYPE:VALUE` (a list's items between `|`).
pub const Begun = struct {
    verb: runner.Verb,
    /// The text of each pattern the request names.
    patterns: []const []const u8,
    platform: ?[]const u8,
    config: []const []const u8,
    tree: ?[32]u8,
    keep_going: bool,
    jobs: u32,
    store: ?[]const u8,
};

/// What the fake answers for the pattern whose text is `pattern`.
pub const Answer = struct { pattern: []const u8, batch: runner.Batch, tests: []const runner.TestResult = &.{} };

/// A runner that keeps what it was handed (in `keep`, while `recording`) and answers from `answers`; a pattern with no answer gives its
/// one target, built. `fail_*` fail every call of that kind with the error.
pub const Fake = struct {
    keep: Allocator,
    recording: bool = true,
    begun: ?Begun = null,
    handed: std.ArrayList(Handed) = .empty,
    reports: usize = 0,
    ends: usize = 0,
    /// The runner's calls in the order made: `begin`, `build`, `testPattern`, `end`, `report`.
    calls: std.ArrayList([]const u8) = .empty,
    answers: []const Answer = &.{},
    id: []const u8 = "req-1",
    report_text: []const u8 = "{\n  \"success\": true\n}\n",
    fail_begin: ?anyerror = null,
    fail_build: ?anyerror = null,
    fail_end: ?anyerror = null,
    fail_report: ?anyerror = null,

    pub fn runnerOf(f: *Fake) runner.Runner {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = runner.Runner.VTable{ .begin = begin, .build = build, .testPattern = testPattern, .end = end, .report = report };

    /// The request the runner was opened with; when it was not opened, says so and what was called, and fails the test.
    pub fn expectBegun(f: *const Fake) !Begun {
        return f.begun orelse {
            std.debug.print("the runner was never opened; its calls: {d}\n", .{f.calls.items.len});
            for (f.calls.items) |c| std.debug.print("  {s}\n", .{c});
            return error.TestUnexpectedResult;
        };
    }

    /// The patterns the runner was handed, when there are `n` of them; otherwise prints each and fails the test.
    pub fn expectHanded(f: *const Fake, n: usize) ![]const Handed {
        if (f.handed.items.len != n) {
            std.debug.print("the runner was handed {d} patterns, expected {d}:\n", .{ f.handed.items.len, n });
            for (f.handed.items) |x| std.debug.print("  {s}\n", .{x.text});
            return error.TestUnexpectedResult;
        }
        return f.handed.items;
    }

    fn of(ctx: *anyopaque) *Fake {
        return @ptrCast(@alignCast(ctx));
    }

    fn begin(ctx: *anyopaque, a: Allocator, request: *const runner.Request) anyerror![]const u8 {
        const f = of(ctx);
        if (f.fail_begin) |e| return e;
        if (f.recording) {
            f.begun = try record(f.keep, request);
            try f.calls.append(f.keep, "begin");
        }
        return a.dupe(u8, f.id);
    }

    fn answer(f: *Fake, a: Allocator, pattern: runner.Pattern) anyerror!Answer {
        if (f.fail_build) |e| return e;
        const text = try pattern.text(a);
        if (f.recording) try f.handed.append(f.keep, try handedOf(f.keep, pattern));
        for (f.answers) |x| if (std.mem.eql(u8, x.pattern, text)) return x;
        const targets = try a.alloc(runner.Built, 1);
        targets[0] = .{ .label = text, .status = .ran };
        return .{ .pattern = text, .batch = .{ .targets = targets, .jobs = .{ .jobs = 1, .ran = 1 } } };
    }

    fn build(ctx: *anyopaque, a: Allocator, pattern: runner.Pattern) anyerror!runner.Batch {
        if (of(ctx).recording) try of(ctx).calls.append(of(ctx).keep, "build");
        return (try of(ctx).answer(a, pattern)).batch;
    }

    fn testPattern(ctx: *anyopaque, a: Allocator, pattern: runner.Pattern) anyerror!runner.Tested {
        if (of(ctx).recording) try of(ctx).calls.append(of(ctx).keep, "testPattern");
        const x = try of(ctx).answer(a, pattern);
        return .{ .batch = x.batch, .tests = x.tests };
    }

    fn end(ctx: *anyopaque, _: Allocator) anyerror!void {
        const f = of(ctx);
        if (f.fail_end) |e| return e;
        if (f.recording) {
            f.ends += 1;
            try f.calls.append(f.keep, "end");
        }
    }

    fn report(ctx: *anyopaque, a: Allocator) anyerror![]const u8 {
        const f = of(ctx);
        if (f.fail_report) |e| return e;
        if (f.recording) {
            f.reports += 1;
            try f.calls.append(f.keep, "report");
        }
        return a.dupe(u8, f.report_text);
    }
};

fn record(keep: Allocator, r: *const runner.Request) !Begun {
    const config = try keep.alloc([]const u8, r.config.len);
    for (r.config, config) |s, *c| c.* = switch (s.value) {
        .string => |v| try std.fmt.allocPrint(keep, "{s}=string:{s}", .{ s.key, v }),
        .int => |v| try std.fmt.allocPrint(keep, "{s}=int:{d}", .{ s.key, v }),
        .bool => |v| try std.fmt.allocPrint(keep, "{s}=bool:{s}", .{ s.key, if (v) "true" else "false" }),
        .list => |v| try std.fmt.allocPrint(keep, "{s}=list:{s}", .{ s.key, try std.mem.join(keep, "|", v) }),
    };
    const platform: ?[]const u8 = if (r.platform) |p| try p.text(keep) else null;
    const patterns = try keep.alloc([]const u8, r.patterns.len);
    for (r.patterns, patterns) |p, *x| x.* = try p.text(keep);
    return .{
        .verb = r.verb,
        .patterns = patterns,
        .platform = platform,
        .config = config,
        .tree = r.tree,
        .keep_going = r.keep_going,
        .jobs = r.jobs,
        .store = if (r.store) |d| try keep.dupe(u8, d) else null,
    };
}

fn handedOf(keep: Allocator, p: runner.Pattern) !Handed {
    const text = try p.text(keep);
    return switch (p) {
        .target => |l| .{
            .text = text,
            .label = try std.fmt.allocPrint(keep, "{s}//{s}:{s}", .{ l.cell, l.package, l.name }),
            .sub = try dupeAll(keep, l.sub),
        },
        else => .{ .text = text },
    };
}

fn dupeAll(keep: Allocator, items: []const []const u8) ![]const []const u8 {
    const out = try keep.alloc([]const u8, items.len);
    for (items, out) |s, *o| o.* = try keep.dupe(u8, s);
    return out;
}

/// What runs a program: keeps the command line (while `recording`) and exits `code`, or fails with `fail`.
pub const Spawner = struct {
    keep: Allocator,
    recording: bool = true,
    argv: ?[]const []const u8 = null,
    code: u8 = 0,
    fail: ?anyerror = null,

    /// The command line that was run; when none was, says so and fails the test.
    pub fn expectArgv(s: *const Spawner) ![]const []const u8 {
        return s.argv orelse {
            std.debug.print("no program was run (exit code it would give: {d})\n", .{s.code});
            return error.TestUnexpectedResult;
        };
    }

    pub fn spawnOf(s: *Spawner) build_cmd.Spawn {
        return .{ .ctx = s, .call = call };
    }

    fn call(ctx: *anyopaque, argv: []const []const u8) anyerror!u8 {
        const s: *Spawner = @ptrCast(@alignCast(ctx));
        if (s.fail) |e| return e;
        if (s.recording) s.argv = try dupeAll(s.keep, argv);
        return s.code;
    }
};

pub const Run = struct { code: u8, out: []const u8, err: []const u8 };

pub const Harness = struct {
    ar: std.heap.ArenaAllocator,
    tmp: t.TmpDir,
    fake: Fake,
    spawner: Spawner,
    /// Whether `run` also runs the command with output streams that fail. A command whose standard output is the data it was asked for
    /// (`--out -`) ends 1 when it cannot write it, so its tests turn this off.
    writers: bool = true,

    /// A harness whose scratch directory holds `rules_toml` as RULES.toml.
    pub fn create() !*Harness {
        const h = try t.allocator.create(Harness);
        h.* = .{ .ar = .init(t.allocator), .tmp = t.tmpDir(.{ .iterate = true }), .fake = undefined, .spawner = undefined };
        h.fake = .{ .keep = h.ar.allocator() };
        h.spawner = .{ .keep = h.ar.allocator() };
        try h.put("RULES.toml", rules_toml);
        return h;
    }

    pub fn destroy(h: *Harness) void {
        h.tmp.cleanup();
        h.ar.deinit();
        t.allocator.destroy(h);
    }

    pub fn a(h: *Harness) Allocator {
        return h.ar.allocator();
    }

    /// Writes `data` to `path` in the scratch directory, making the directories above it.
    pub fn put(h: *Harness, path: []const u8, data: []const u8) !void {
        if (std.fs.path.dirname(path)) |up| try h.tmp.dir.makePath(up);
        try h.tmp.dir.writeFile(.{ .sub_path = path, .data = data });
    }

    pub fn read(h: *Harness, path: []const u8) ![]const u8 {
        return h.tmp.dir.readFileAlloc(h.a(), path, 1 << 20);
    }

    pub fn has(h: *Harness, path: []const u8) bool {
        h.tmp.dir.access(path, .{}) catch return false;
        return true;
    }

    fn once(h: *Harness, arena: Allocator, out: *std.Io.Writer, err: *std.Io.Writer, verb: build_cmd.Verb, argv: []const []const u8) u8 {
        return build_cmd.run(.{ .arena = arena, .dir = h.tmp.dir, .out = out, .err = err, .runner = h.fake.runnerOf(), .spawn = h.spawner.spawnOf() }, verb, argv);
    }

    /// Runs `verb` with `argv` and returns what it gave; then the runs of the file comment, which the fakes do not record.
    pub fn run(h: *Harness, verb: build_cmd.Verb, argv: []const []const u8) !Run {
        var out = std.Io.Writer.Allocating.init(h.a());
        var err = std.Io.Writer.Allocating.init(h.a());
        const code = h.once(h.a(), &out.writer, &err.writer, verb, argv);
        const first: Run = .{ .code = code, .out = out.written(), .err = err.written() };
        betweenRuns();
        h.fake.recording = false;
        h.spawner.recording = false;
        defer h.fake.recording = true;
        defer h.spawner.recording = true;
        if (h.writers) {
            var fo = std.Io.Writer.failing;
            var fe = std.Io.Writer.failing;
            try t.expectEqual(code, h.once(h.a(), &fo, &fe, verb, argv));
            betweenRuns();
        }
        var index: usize = 0;
        while (true) : (index += 1) {
            defer betweenRuns();
            var scratch = std.heap.ArenaAllocator.init(t.allocator);
            defer scratch.deinit();
            var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
            var o = std.Io.Writer.Allocating.init(scratch.allocator());
            var e = std.Io.Writer.Allocating.init(scratch.allocator());
            const c = h.once(failing.allocator(), &o.writer, &e.writer, verb, argv);
            if (!failing.has_induced_failure) {
                try t.expectEqual(code, c);
                try t.expectEqualStrings(first.out, o.written());
                try t.expectEqualStrings(first.err, e.written());
                break;
            }
            if (c != build_cmd.exit_fail or !std.mem.endsWith(u8, e.written(), "out of memory\n")) {
                std.debug.print("allocation {d} failed: exit {d}, stderr:\n{s}\n", .{ index, c, e.written() });
                return error.TestUnexpectedResult;
            }
        }
        return first;
    }
};

/// The coverage runner's step between the runs of a test (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`), so a block one
/// test runs 256 times does not read as one it never ran; nothing under zig's own test runner.
pub fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// The value of an optional `what`; when it is null, says so and fails the test (never panics).
pub fn present(what: []const u8, value: anytype) !@typeInfo(@TypeOf(value)).optional.child {
    return value orelse {
        std.debug.print("expected {s} to be set, and it is null\n", .{what});
        return error.TestUnexpectedResult;
    };
}

/// Whether `hay` holds `needle`; on a miss, prints both.
pub fn contains(hay: []const u8, needle: []const u8) bool {
    if (std.mem.indexOf(u8, hay, needle) != null) return true;
    std.debug.print("expected to find\n{s}\nin\n{s}\n", .{ needle, hay });
    return false;
}
