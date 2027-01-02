//! `buildrules job-analyze --tree DIR --out FILE [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]... PACKAGE` (the engine's `graph_use`
//! module, engine/graph_use/job.zig): this file opens the directories the arguments name (a relative path is under the context's
//! directory) and the file the analysis is written to (made anew, replacing what was there), and hands them to the command with the machine
//! this program was built for. When the run fails, the file is removed.

const std = @import("std");
const graph_use = @import("graph_use");
const tree = graph_use.tree;
const job = graph_use.job;
const this_machine = @import("check_load_cmd.zig").this_machine;
const Allocator = std.mem.Allocator;

pub const usage_text = job.usage_text;

pub const Io = struct {
    gpa: Allocator,
    /// The working directory: a relative path of the arguments is under it.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    /// What the package's evaluation runs in: an allocator that frees (the context's `gpa` is the program's arena).
    sessions: Allocator = std.heap.smp_allocator,
};

pub fn run(io: Io, argv: []const []const u8) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io, argv) catch {
        job.say(io.err, &.{"out of memory"});
        return job.exit_fail;
    };
}

fn runIn(a: Allocator, io: Io, argv: []const []const u8) Allocator.Error!u8 {
    const args = switch (try job.parse(a, argv)) {
        .usage => |why| return job.usage(io.err, why),
        .args => |x| x,
    };
    var repo_dir = io.dir.openDir(args.tree, .{ .iterate = true }) catch |e| return fail(io.err, &.{ "cannot open the directory ", args.tree, ": ", @errorName(e) });
    defer repo_dir.close();
    const repo = try a.create(tree.DirTree);
    repo.* = tree.DirTree.init(repo_dir);
    const cells = try a.alloc(graph_use.checkout.CellTree, args.cell_dirs.len);
    const cell_dirs = try a.alloc(std.fs.Dir, args.cell_dirs.len);
    const cell_trees = try a.alloc(tree.DirTree, args.cell_dirs.len);
    var opened: usize = 0;
    defer for (cell_dirs[0..opened]) |*d| d.close();
    for (args.cell_dirs, cells, cell_dirs, cell_trees) |c, *out, *d, *cell| {
        d.* = io.dir.openDir(c.dir, .{ .iterate = true }) catch |e| return fail(io.err, &.{ "cannot open the directory ", c.dir, ": ", @errorName(e) });
        opened += 1;
        cell.* = tree.DirTree.init(d.*);
        out.* = .{ .cell = c.cell, .tree = cell.tree() };
    }
    var file = io.dir.createFile(args.out, .{}) catch |e| return fail(io.err, &.{ "cannot write ", args.out, ": ", @errorName(e) });
    var buf: [64 * 1024]u8 = undefined;
    var writer = file.writer(&buf);
    const code = job.run(.{
        .gpa = io.sessions,
        .out = io.out,
        .err = io.err,
        .result = &writer.interface,
        .repo = repo.tree(),
        .cells = cells,
        .config = args.config,
        .machine = this_machine,
        .package = args.package,
    });
    file.close();
    if (code != job.exit_ok) io.dir.deleteFile(args.out) catch {};
    return code;
}

fn fail(err: *std.Io.Writer, parts: []const []const u8) u8 {
    job.say(err, parts);
    return job.exit_fail;
}
