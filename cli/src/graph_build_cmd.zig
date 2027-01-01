//! `buildrules graph build --tree DIR --trunk N --out DIR [--space SPACE] [--base DIGEST --edited FILE] [--configure] [--target-platform LABEL]
//! [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]...` (the engine's `graph_use` module, engine/graph_use/command.zig): this file opens the
//! directories and reads the file the arguments name (a relative path is under the context's directory), opens the directory store the graph is
//! written to (created when it does not exist), and hands them to the command, with the machine this program was built for and this program's version.

const std = @import("std");
const graph_use = @import("graph_use");
const bg = @import("buck2_graph");
const tree = graph_use.tree;
const command = graph_use.command;
const this_machine = @import("check_load_cmd.zig").this_machine;
const Allocator = std.mem.Allocator;

pub const usage_text = command.usage_text;

/// The version of the engine that makes the graph: this program's, which table `configured` records in each predicted key.
const engine_version = @import("buildrules_version").release;

pub const Io = struct {
    gpa: Allocator,
    /// The working directory: a relative path of the arguments is under it.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    /// What the engine's command runs in, each package's evaluation among it, given back once the package's rows are kept: an allocator that
    /// frees. The context's `gpa` is the program's arena, which keeps all it is given, and a checkout whose every package loads Buck2's prelude does
    /// not fit in memory held at once.
    sessions: Allocator = std.heap.smp_allocator,
};

/// The largest file the command reads: a list of edited paths.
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
    var repo_dir = io.dir.openDir(args.tree, .{ .iterate = true }) catch |e| return command.fail(io.err, &.{ "cannot open the directory ", args.tree, ": ", @errorName(e) });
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
    var base: ?command.Base = null;
    if (args.base) |b| {
        const text = io.dir.readFileAlloc(a, b.edited, max_file_bytes) catch |e| return command.fail(io.err, &.{ "cannot read ", b.edited, ": ", @errorName(e) });
        base = .{ .digest = b.digest, .edited = text };
    }
    var out_dir = io.dir.makeOpenPath(args.out, .{}) catch |e| return command.fail(io.err, &.{ "cannot open the directory ", args.out, ": ", @errorName(e) });
    defer out_dir.close();
    var store = bg.graph.DirStore.init(io.sessions, out_dir);
    return command.run(.{
        .gpa = io.sessions,
        .out = io.out,
        .err = io.err,
        .repo = repo.tree(),
        .cells = cells,
        .store = store.store(),
        .space = args.space,
        .trunk = args.trunk,
        .base = base,
        .configure = if (args.configure) .{ .platform = args.target_platform, .engine = engine_version } else null,
        .config = args.config,
        .machine = this_machine,
    });
}

/// Closes each of `dirs`: a call, so that every way out of `runIn` closes the cells' directories through the one loop.
fn closeAll(dirs: []std.fs.Dir) void {
    for (dirs) |*d| d.close();
}
