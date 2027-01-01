//! `buildrules check-corpus --repo DIR --against FILE [--listed FILE] [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]... [--allow-empty]
//! [--summary FILE [--name NAME]]` (the engine's `check_corpus` module, engine/check_corpus/command.zig): this file opens the directories
//! and reads the files the arguments name (a relative path is under the context's directory) and hands them to the command, with the
//! machine this program was built for. The summary file is opened to append, created when it does not exist (`$GITHUB_STEP_SUMMARY` is
//! a file other steps write to as well); its repository is `--name`, else the `--repo` DIR as written.

const std = @import("std");
const check_corpus = @import("check_corpus");
const tree = check_corpus.tree;
const command = check_corpus.command;
const this_machine = @import("check_load_cmd.zig").this_machine;
const Allocator = std.mem.Allocator;

pub const usage_text = command.usage_text;

pub const Io = struct {
    gpa: Allocator,
    /// The working directory: a relative path of the arguments is under it.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    /// What the engine's command runs in, each package's evaluation among it, given back once the package's targets are printed: an
    /// allocator that frees. The context's `gpa` is the program's arena, which keeps all it is given, and a checkout whose every package
    /// loads Buck2's prelude does not fit in memory held at once.
    sessions: Allocator = std.heap.smp_allocator,
};

/// The largest file the command reads: Buck2's query output for a large checkout is tens of megabytes.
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
    const against = io.dir.readFileAlloc(a, args.against, max_file_bytes) catch |e| return command.fail(io.err, &.{ "cannot read ", args.against, ": ", @errorName(e) });
    var page: ?[]const u8 = null;
    if (args.listed) |path| page = io.dir.readFileAlloc(a, path, max_file_bytes) catch |e| return command.fail(io.err, &.{ "cannot read ", path, ": ", @errorName(e) });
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
        .repo = repo.tree(),
        .against = against,
        .listed = page,
        .listed_name = args.listed orelse "",
        .cells = cells,
        .config = args.config,
        .summary = summary,
        .machine = this_machine,
        .allow_empty = args.allow_empty,
    });
}

/// Closes each of `dirs`: a call, so that every way out of `runIn` closes the cells' directories through the one loop.
fn closeAll(dirs: []std.fs.Dir) void {
    for (dirs) |*d| d.close();
}
