//! The program `audit-actions` (main/audit_actions_main.zig only gathers the process's arguments and streams and calls `run`): this file
//! opens the directories and reads the files the arguments name (a relative path is under the working directory) and hands them to the
//! command (command.zig), with the machine this program was built for. The summary file is opened to append, created when it does not exist
//! (`$GITHUB_STEP_SUMMARY` is a file other steps write to as well); its repository is `--name`, else the `--repo` DIR as written.

const std = @import("std");
const builtin = @import("builtin");
const tree = @import("tree");
const command = @import("command.zig");
const Machine = @import("rule").load_natives.Machine;
const Allocator = std.mem.Allocator;

/// The code `main` exits with when it cannot gather its arguments.
pub const exit_fail = command.exit_fail;

pub const Io = struct {
    /// What the run's arena is made from; everything it opens and reads is kept there until `run` returns.
    gpa: Allocator,
    /// The working directory: a relative path of the arguments is under it.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    /// What the packages' sessions are made from, each given back when its package is done: an allocator that frees, where the run's
    /// arena keeps all it is given.
    sessions: Allocator = std.heap.smp_allocator,
};

/// The machine this program was built for, as `host_info()` names it: an OS or architecture Buck2 does not name is `unknown`.
pub const this_machine: Machine = .{
    .system = switch (builtin.os.tag) {
        .linux => .linux,
        .macos => .macos,
        .windows => .windows,
        .freebsd => .freebsd,
        else => .unknown,
    },
    .arch = switch (builtin.cpu.arch) {
        .x86_64 => .x86_64,
        .aarch64 => .aarch64,
        .arm => .arm,
        .riscv64 => .riscv64,
        .x86 => .i386,
        .mips => .mips,
        .mips64 => .mips64,
        .powerpc => .powerpc,
        .powerpc64 => .ppc64,
        else => .unknown,
    },
};

/// The largest file the command reads: Buck2's listing of every target of a large checkout is tens of megabytes.
const max_file_bytes = 1 << 30;

pub fn run(io: Io, argv: []const []const u8) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io, argv) catch {
        command.say(io.err, &.{"out of memory"});
        return command.exit_fail;
    };
}

fn runIn(a: Allocator, io: Io, argv: []const []const u8) Allocator.Error!u8 {
    const args = switch (try command.parse(a, argv)) {
        .usage => |why| return command.usage(io.err, why),
        .args => |x| x,
    };
    var repo_dir = io.dir.openDir(args.repo, .{ .iterate = true }) catch |e| return command.fail(io.err, &.{ "cannot open the directory ", args.repo, ": ", @errorName(e) });
    defer repo_dir.close();
    const repo = try a.create(tree.DirTree);
    repo.* = tree.DirTree.init(repo_dir);
    const cells = try a.alloc(command.CellTree, args.cell_dirs.len);
    const cell_dirs = try a.alloc(std.fs.Dir, args.cell_dirs.len);
    const cell_trees = try a.alloc(tree.DirTree, args.cell_dirs.len);
    // The directories opened so far, each closed on the way out whichever way it is taken.
    var opened: usize = 0;
    defer closeAll(cell_dirs[0..opened]);
    for (args.cell_dirs, cells, cell_dirs, cell_trees) |c, *out, *d, *cell| {
        d.* = io.dir.openDir(c.dir, .{ .iterate = true }) catch |e| return command.fail(io.err, &.{ "cannot open the directory ", c.dir, ": ", @errorName(e) });
        opened += 1;
        cell.* = tree.DirTree.init(d.*);
        out.* = .{ .cell = c.cell, .tree = cell.tree() };
    }
    // A file that cannot be read, for want of memory too, is refused with the reason.
    var files: [4]?command.File = .{ null, null, null, null };
    for ([_]?[]const u8{ args.against, args.listed, args.sample, args.kinds }, &files) |name, *f| {
        const path = name orelse continue;
        const text = io.dir.readFileAlloc(a, path, max_file_bytes) catch |e| return command.fail(io.err, &.{ "cannot read ", path, ": ", @errorName(e) });
        f.* = .{ .name = path, .text = text };
    }
    // The summary's file, opened to append: each write lands at its end, after what the steps before this one wrote there.
    var to: ?std.fs.File = null;
    defer if (to) |f| f.close();
    var buffer: [4096]u8 = undefined;
    var to_writer: std.fs.File.Writer = undefined;
    var summary: ?command.Summary = null;
    if (args.summary) |path| {
        const fd = std.posix.openat(io.dir.fd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o644) catch |e| return command.fail(io.err, &.{ "cannot open ", path, ": ", @errorName(e) });
        to = .{ .handle = fd };
        to_writer = to.?.writerStreaming(&buffer);
        summary = .{ .writer = &to_writer.interface, .name = args.name orelse args.repo };
    }
    return command.run(.{
        .gpa = io.sessions,
        .out = io.out,
        .err = io.err,
        .args = args,
        .repo = repo.tree(),
        .cells = cells,
        .against = files[0],
        .listed = files[1],
        .sample = files[2],
        .kinds = files[3],
        .summary = summary,
        .machine = this_machine,
    });
}

/// Closes each of `dirs`: a call, so that every way out of `runIn` closes the cells' directories through the one loop.
fn closeAll(dirs: []std.fs.Dir) void {
    for (dirs) |*d| d.close();
}
