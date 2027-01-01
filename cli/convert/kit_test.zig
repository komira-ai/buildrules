//! What the tests of `buildrules convert` share: a tree of files written into a scratch directory, a picture of a directory (every
//! entry with its kind and its bytes or link target) to compare trees with, a file system that fails where a test says, and a harness
//! that runs the command on a fresh copy of a tree.
//!
//! Every command line `run` is given is run three more ways, each on a fresh copy of the tree: with output streams that fail on every
//! write (the exit code must not change, and the tree must end as the first run left it); with the allocator failing at its first
//! allocation, then its second, and so on until a run meets no failure, each run that meets one ending 1, `out of memory`, with the tree
//! as it was before the run (all or nothing; `Harness.oom_after` names the one other tree a test allows); and the last of those, which
//! must give what the first gave.
const std = @import("std");
const convert = @import("convert.zig");
const fs_ = @import("fs.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// An entry of a tree: a file with `data`, a symbolic link to `link`, or with `dir`, an empty directory.
pub const Entry = struct { path: []const u8, data: []const u8 = "", link: ?[]const u8 = null, dir: bool = false };

/// Writes `tree` into `dir`, making the directories above each entry.
pub fn plant(dir: std.fs.Dir, tree: []const Entry) !void {
    for (tree) |e| {
        if (std.fs.path.dirname(e.path)) |up| try dir.makePath(up);
        if (e.dir) {
            try dir.makePath(e.path);
        } else if (e.link) |target| {
            try dir.symLink(target, e.path, .{});
        } else {
            try dir.writeFile(.{ .sub_path = e.path, .data = e.data });
        }
    }
}

/// Every entry below `dir`, sorted, one per line: `PATH file BYTES`, `PATH link TARGET` or `PATH dir`.
pub fn picture(a: Allocator, dir: std.fs.Dir) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| {
        const line = switch (e.kind) {
            .directory => try std.fmt.allocPrint(a, "{s} dir", .{e.path}),
            .sym_link => blk: {
                var buf: [std.fs.max_path_bytes]u8 = undefined;
                break :blk try std.fmt.allocPrint(a, "{s} link {s}", .{ e.path, try dir.readLink(e.path, &buf) });
            },
            else => try std.fmt.allocPrint(a, "{s} file {s}", .{ e.path, try dir.readFileAlloc(a, e.path, 1 << 20) }),
        };
        try lines.append(a, line);
    }
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    return std.mem.join(a, "\n", lines.items);
}

/// A file system that answers as the real one, but fails the listing of `fail_list`, gives every entry of `unknown_in` as of a kind it
/// does not know, fails the read of `fail_read`, the `fail_write`-th write (from 0), and every removal when `fail_remove`; it keeps the
/// paths it was asked to remove.
pub const FakeFs = struct {
    fail_list: ?[]const u8 = null,
    unknown_in: ?[]const u8 = null,
    fail_read: ?[]const u8 = null,
    fail_write: ?usize = null,
    fail_remove: bool = false,
    writes: usize = 0,
    removed: std.ArrayList([]const u8) = .empty,
    keep: Allocator,

    pub fn fs(f: *FakeFs) convert.Fs {
        return .{ .ctx = f, .list = list, .read = read, .write = write, .remove = remove };
    }

    fn of(ctx: ?*anyopaque) *FakeFs {
        return @ptrCast(@alignCast(ctx));
    }

    fn list(ctx: ?*anyopaque, a: Allocator, dir: std.fs.Dir, path: []const u8) anyerror![]const fs_.Entry {
        const f = of(ctx);
        if (f.fail_list) |p| if (std.mem.eql(u8, p, path)) return error.AccessDenied;
        const entries = try convert.Fs.real.list(null, a, dir, path);
        const u = f.unknown_in orelse return entries;
        if (!std.mem.eql(u8, u, path)) return entries;
        const out = try a.alloc(fs_.Entry, entries.len);
        for (entries, out) |e, *o| o.* = .{ .name = e.name, .kind = .unknown };
        std.mem.sort(fs_.Entry, out, {}, struct {
            fn lt(_: void, x: fs_.Entry, y: fs_.Entry) bool {
                return std.mem.lessThan(u8, x.name, y.name);
            }
        }.lt);
        return out;
    }

    fn read(ctx: ?*anyopaque, a: Allocator, dir: std.fs.Dir, path: []const u8) anyerror![]const u8 {
        const f = of(ctx);
        if (f.fail_read) |p| if (std.mem.eql(u8, p, path)) return error.AccessDenied;
        return convert.Fs.real.read(null, a, dir, path);
    }

    fn write(ctx: ?*anyopaque, dir: std.fs.Dir, path: []const u8, bytes: []const u8) anyerror!void {
        const f = of(ctx);
        defer f.writes += 1;
        if (f.fail_write) |n| if (n == f.writes) return error.NoSpaceLeft;
        return convert.Fs.real.write(null, dir, path, bytes);
    }

    fn remove(ctx: ?*anyopaque, dir: std.fs.Dir, path: []const u8) anyerror!void {
        const f = of(ctx);
        try f.removed.append(f.keep, try f.keep.dupe(u8, path));
        if (f.fail_remove) return error.AccessDenied;
        return convert.Fs.real.remove(null, dir, path);
    }

    /// Back to no write and no removal seen, for the next run of a command line.
    pub fn reset(f: *FakeFs) void {
        f.writes = 0;
        f.removed = .empty;
    }
};

pub const Run = struct {
    code: u8,
    out: []const u8,
    err: []const u8,
    /// The tree after the run (`picture`).
    after: []const u8,
};

pub const Harness = struct {
    ar: std.heap.ArenaAllocator,
    tree: []const Entry,
    /// The file system the command is given, or null for the real one.
    fake: ?*FakeFs = null,
    /// A tree (`picture`) a run whose allocation failed may also leave, besides the tree as it was: that of a test whose file system
    /// refuses to remove a copy again, where the copy stays whatever else fails.
    oom_after: ?[]const u8 = null,

    pub fn init(tree: []const Entry) Harness {
        return .{ .ar = .init(t.allocator), .tree = tree };
    }

    pub fn deinit(h: *Harness) void {
        h.ar.deinit();
    }

    pub fn a(h: *Harness) Allocator {
        return h.ar.allocator();
    }

    /// Runs `argv` on a fresh copy of the tree with `arena` and the two streams; returns the exit code and the tree after.
    fn once(h: *Harness, arena: Allocator, out: *std.Io.Writer, err: *std.Io.Writer, argv: []const []const u8, before: *[]const u8) !struct { code: u8, after: []const u8 } {
        var tmp = t.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        try plant(tmp.dir, h.tree);
        before.* = try picture(h.a(), tmp.dir);
        if (h.fake) |f| f.reset();
        const fs: convert.Fs = if (h.fake) |f| f.fs() else .real;
        const code = convert.run(.{ .arena = arena, .dir = tmp.dir, .out = out, .err = err, .fs = fs }, argv);
        return .{ .code = code, .after = try picture(h.a(), tmp.dir) };
    }

    /// Runs `argv` and returns what it gave; then the runs of the file comment.
    pub fn run(h: *Harness, argv: []const []const u8) !Run {
        var before: []const u8 = "";
        var out = std.Io.Writer.Allocating.init(h.a());
        var err = std.Io.Writer.Allocating.init(h.a());
        const first = try h.once(h.a(), &out.writer, &err.writer, argv, &before);
        const r: Run = .{ .code = first.code, .out = out.written(), .err = err.written(), .after = first.after };
        betweenRuns();
        {
            var fo = std.Io.Writer.failing;
            var fe = std.Io.Writer.failing;
            const quiet = try h.once(h.a(), &fo, &fe, argv, &before);
            try t.expectEqual(r.code, quiet.code);
            try t.expectEqualStrings(r.after, quiet.after);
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
            const got = try h.once(failing.allocator(), &o.writer, &e.writer, argv, &before);
            if (!failing.has_induced_failure) {
                try t.expectEqual(r.code, got.code);
                try t.expectEqualStrings(r.out, o.written());
                try t.expectEqualStrings(r.err, e.written());
                try t.expectEqualStrings(r.after, got.after);
                break;
            }
            if (got.code != convert.exit_fail or !std.mem.endsWith(u8, e.written(), "out of memory\n")) {
                std.debug.print("allocation {d} failed: exit {d}, stderr:\n{s}\n", .{ index, got.code, e.written() });
                return error.TestUnexpectedResult;
            }
            if (std.mem.eql(u8, before, got.after)) continue;
            try t.expectEqualStrings(h.oom_after orelse before, got.after);
        }
        return r;
    }
};

/// The coverage runner's step between the runs of a test (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`), so a block one
/// test runs 256 times does not read as one it never ran; nothing under zig's own test runner.
pub fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
