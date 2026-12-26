//! The toolbox (toolbox.zig) over a file system in memory (sandboxes.zig's `MemFs`): the launcher's links, directories and refusals, each
//! program, and each failure of the file system.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const toolbox = @import("toolbox.zig");
const sandboxes = @import("sandboxes.zig");
const MemFs = sandboxes.MemFs;
const kit = @import("kit_test.zig");

/// A file system that answers as `inner` but fails the call `fail` with `error.AccessDenied`, or `error.OutOfMemory` with `oom`.
const Failing = struct {
    inner: toolbox.Fs,
    fail: enum { none, read, write, makePath, symlink, unlink } = .none,
    oom: bool = false,

    fn fs(f: *Failing) toolbox.Fs {
        return .{ .ctx = f, .vtable = &.{ .read = read, .write = write, .makePath = makePath, .symlink = symlink, .unlink = unlink } };
    }

    fn of(ctx: *anyopaque) *Failing {
        return @ptrCast(@alignCast(ctx));
    }

    fn err(f: *Failing) anyerror {
        return if (f.oom) error.OutOfMemory else error.AccessDenied;
    }

    fn read(ctx: *anyopaque, a: Allocator, p: []const u8) anyerror!toolbox.File {
        const f = of(ctx);
        if (f.fail == .read) return f.err();
        return f.inner.vtable.read(f.inner.ctx, a, p);
    }

    fn write(ctx: *anyopaque, p: []const u8, x: toolbox.File) anyerror!void {
        const f = of(ctx);
        if (f.fail == .write) return f.err();
        return f.inner.vtable.write(f.inner.ctx, p, x);
    }

    fn makePath(ctx: *anyopaque, p: []const u8) anyerror!void {
        const f = of(ctx);
        if (f.fail == .makePath) return f.err();
        return f.inner.vtable.makePath(f.inner.ctx, p);
    }

    fn symlink(ctx: *anyopaque, p: []const u8, text: []const u8) anyerror!void {
        const f = of(ctx);
        if (f.fail == .symlink) return f.err();
        return f.inner.vtable.symlink(f.inner.ctx, p, text);
    }

    fn unlink(ctx: *anyopaque, p: []const u8) anyerror!void {
        const f = of(ctx);
        if (f.fail == .unlink) return f.err();
        return f.inner.vtable.unlink(f.inner.ctx, p);
    }
};

/// A file system with the working directory `/project` and the inputs `/i/src/a.txt` (644) and `/i/tool` (755).
fn fixture(a: Allocator) !*MemFs {
    const m = try a.create(MemFs);
    m.* = .{ .a = a };
    try m.makePath("/project");
    try m.makePath("/i/src");
    try m.put("/i/src/a.txt", .{ .file = .{ .bytes = "hello\n", .mode = 0o644 } });
    try m.put("/i/tool", .{ .file = .{ .bytes = "#!\n", .mode = 0o755 } });
    return m;
}

test "toolbox: cp copies a declared input through its link, keeping its mode, into the output's directory; the links are removed after" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try fixture(a);
    const r = try toolbox.entry(a, m.files(), &.{ "--input", "src/a.txt", "--input", "tool", "--dir", "buck-out/p", "--", "cp", "src/a.txt", "buck-out/p/b.txt" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("", r.stderr);
    const b = (try m.get(a, "/project/buck-out/p/b.txt")).?;
    try t.expectEqualStrings("hello\n", b.file.bytes);
    try t.expectEqual(@as(u12, 0o644), b.file.mode);
    const tool = try toolbox.entry(a, m.files(), &.{ "--input", "tool", "--", "cp", "tool", "/project/tool2" });
    try t.expectEqual(@as(u8, 0), tool.code);
    try t.expectEqual(@as(u12, 0o755), (try m.get(a, "/project/tool2")).?.file.mode);
    // The links are gone; the directory made for them stays.
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/project/src/a.txt"));
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/project/tool"));
    try t.expect((try m.get(a, "/project/src")).? == .directory);
}

test "toolbox: a file no flag names is not there, as an undeclared input is not (defect: the whole of /i visible)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try fixture(a);
    const r = try toolbox.entry(a, m.files(), &.{ "--input", "tool", "--", "cp", "src/a.txt", "b.txt" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("cp: cannot stat 'src/a.txt': No such file or directory\n", r.stderr);
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/project/b.txt"));
}

test "toolbox: --link makes a link with its text, a copy through it reads what it leads to" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try fixture(a);
    try m.makePath("/project/real");
    try m.put("/project/real/x", .{ .file = .{ .bytes = "x", .mode = 0o644 } });
    const r = try toolbox.entry(a, m.files(), &.{ "--link", "d/l", "../real/x", "--", "cp", "d/l", "y" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("x", (try m.get(a, "/project/y")).?.file.bytes);
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/project/d/l"));
}

test "toolbox: true exits 0 and false 1; any other program is not the sandbox's, exit 127" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try fixture(a);
    const yes = try toolbox.entry(a, m.files(), &.{ "--", "true", "ignored" });
    try t.expectEqual(@as(u8, 0), yes.code);
    try t.expectEqualStrings("", yes.stderr);
    try t.expectEqual(@as(u8, 1), (try toolbox.entry(a, m.files(), &.{ "--", "false" })).code);
    const r = try toolbox.entry(a, m.files(), &.{ "--", "fbpython", "-c", "print(1)" });
    try t.expectEqual(toolbox.exit_unknown, r.code);
    try t.expectEqualStrings("fbpython: not a program of the sandbox (it has cp, false and true)\n", r.stderr);
    try t.expectEqualStrings("", r.stdout);
}

test "toolbox: cp refuses an option and another number of operands than two" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try fixture(a);
    const opt = try toolbox.entry(a, m.files(), &.{ "--", "cp", "-r", "a", "b" });
    try t.expectEqual(@as(u8, 1), opt.code);
    try t.expectEqualStrings("cp: the option `-r` is not taken: cp here copies one file, `cp SRC DST`\n", opt.stderr);
    for ([_][]const []const u8{ &.{"cp"}, &.{ "cp", "a" }, &.{ "cp", "a", "b", "c" } }) |argv| {
        const r = try toolbox.entry(a, m.files(), try std.mem.concat(a, []const u8, &.{ &.{"--"}, argv }));
        try t.expectEqual(@as(u8, 1), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "cp: {d} operands, not 2: cp here copies one file, `cp SRC DST`\n", .{argv.len - 1}), r.stderr);
    }
}

test "toolbox: the launcher refuses no `--`, no program, an unknown flag and a flag without its value: exit 125 with its usage" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try fixture(a);
    const usage = "\nusage: toolbox [--input PATH]... [--link PATH TEXT]... [--dir PATH]... -- PROGRAM ARGS...\n";
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{ "--input", "a" }, .why = "no `--` before the program" },
        .{ .argv = &.{}, .why = "no `--` before the program" },
        .{ .argv = &.{"--"}, .why = "no program after `--`" },
        .{ .argv = &.{ "--env", "x", "--", "true" }, .why = "unknown flag `--env`" },
        .{ .argv = &.{"--input"}, .why = "no value for `--input`" },
        .{ .argv = &.{"--dir"}, .why = "no value for `--dir`" },
        .{ .argv = &.{ "--link", "a" }, .why = "no value for `--link`" },
    };
    for (cases) |c| {
        const r = try toolbox.entry(a, m.files(), c.argv);
        try t.expectEqual(toolbox.exit_usage, r.code);
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "toolbox: ", c.why, usage }), r.stderr);
    }
}

test "toolbox: a failure of the file system at each step is its name and exit 126, the links made so far removed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv: []const []const u8 = &.{ "--input", "src/a.txt", "--input", "tool", "--dir", "o", "--", "cp", "src/a.txt", "o/b" };
    inline for (.{ .read, .write, .makePath, .symlink, .unlink }) |which| {
        const m = try fixture(a);
        var f: Failing = .{ .inner = m.files(), .fail = which };
        const r = try toolbox.entry(a, f.fs(), argv);
        try t.expectEqual(toolbox.exit_fs, r.code);
        try t.expectEqualStrings("toolbox: AccessDenied\n", r.stderr);
        // Whatever failed, no link is left in the working directory but those the failing unlink could not remove.
        if (which != .unlink) {
            try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/project/src/a.txt"));
            try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/project/tool"));
        }
    }
    // A link that fails after the first was made: the first is removed.
    const m = try fixture(a);
    try m.makePath("/project/tool");
    const r = try toolbox.entry(a, m.files(), argv);
    try t.expectEqual(toolbox.exit_fs, r.code);
    try t.expectEqualStrings("toolbox: PathAlreadyExists\n", r.stderr);
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/project/src/a.txt"));
}

test "toolbox: out of memory in the file system is the caller's error, not a status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ .read, .makePath }) |which| {
        const m = try fixture(a);
        var f: Failing = .{ .inner = m.files(), .fail = which, .oom = true };
        try t.expectError(error.OutOfMemory, toolbox.entry(a, f.fs(), &.{ "--dir", "o", "--", "cp", "x", "o/y" }));
    }
}

test "toolbox: under each allocation's failure in turn a run is out of memory, and the first run with memory enough answers as one that had all it needs: each program, refusal and failure of the file system (defect: a failure taken for another answer)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const runs = [_]struct { argv: []const []const u8, fail: @FieldType(Failing, "fail") = .none }{
        .{ .argv = &.{ "--link", "l", "x", "--input", "src/a.txt", "--dir", "o", "--", "cp", "src/a.txt", "o/b" } },
        .{ .argv = &.{"--nope"} },
        .{ .argv = &.{"--input"} },
        .{ .argv = &.{ "--input", "x" } },
        .{ .argv = &.{"--"} },
        .{ .argv = &.{ "--", "make" } },
        .{ .argv = &.{ "--", "cp", "-r", "a", "b" } },
        .{ .argv = &.{ "--", "cp", "a" } },
        .{ .argv = &.{ "--", "cp", "nope", "x" } },
        .{ .argv = &.{ "--input", "src/a.txt", "--", "true" }, .fail = .makePath },
        .{ .argv = &.{ "--input", "src/a.txt", "--", "true" }, .fail = .symlink },
        .{ .argv = &.{ "--input", "src/a.txt", "--", "false" }, .fail = .unlink },
        .{ .argv = &.{ "--dir", "o", "--", "true" }, .fail = .makePath },
        .{ .argv = &.{ "--input", "src/a.txt", "--", "cp", "src/a.txt", "b" }, .fail = .read },
        .{ .argv = &.{ "--input", "src/a.txt", "--", "cp", "src/a.txt", "b" }, .fail = .write },
    };
    for (runs) |r| {
        _ = arena.reset(.free_all);
        var whole: Failing = .{ .inner = (try fixture(arena.allocator())).files(), .fail = r.fail };
        const want = try toolbox.entry(arena.allocator(), whole.fs(), r.argv);
        var fa = kit.Failing.init();
        defer fa.deinit();
        while (fa.i < 100_000) {
            var f: Failing = .{ .inner = (try fixture(arena.allocator())).files(), .fail = r.fail };
            const got = toolbox.entry(fa.allocator(), f.fs(), r.argv) catch |e| {
                try t.expectEqual(error.OutOfMemory, e);
                continue;
            };
            try t.expectEqual(want.code, got.code);
            try t.expectEqualStrings(want.stdout, got.stdout);
            try t.expectEqualStrings(want.stderr, got.stderr);
            break;
        } else return error.TestNeverHadMemoryEnough;
    }
}

test "toolbox: dirOf is the part of a relative path before its last `/`, and null for a path with none (defect: a link's or an output's directory not made)" {
    try t.expectEqualStrings("a/b", toolbox.dirOf("a/b/c").?);
    try t.expectEqualStrings("a", toolbox.dirOf("a/b").?);
    try t.expectEqual(@as(?[]const u8, null), toolbox.dirOf("a"));
}
