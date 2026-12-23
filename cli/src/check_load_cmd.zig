//! `buildrules check-load --cell CELL [--cell-dir DIR]` (the engine's `check_load` module, engine/check_load/command.zig): this file opens
//! the directory `--cell-dir` names (under the context's directory), which holds the tree of the external cell CELL, and hands it to the
//! command with the context's directory as the repository. Every other argument is the command's own.

const std = @import("std");
const check_load = @import("check_load");
const tree = check_load.tree;
const command = check_load.command;
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const usage_text = command.usage_text;

pub const Io = struct {
    gpa: Allocator,
    /// The repository: RULES.toml at its root; a relative `--cell-dir` is under it.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
};

/// Writes `parts` to `w` one after the other, and stops at the first that cannot be written.
fn writeParts(w: *std.Io.Writer, parts: []const []const u8) void {
    for (parts) |part| w.writeAll(part) catch return;
}

fn say(io: Io, parts: []const []const u8) void {
    writeParts(io.err, &.{"buildrules: check-load: "});
    writeParts(io.err, parts);
    writeParts(io.err, &.{"\n"});
}

pub fn run(io: Io, argv: []const []const u8) u8 {
    var rest: std.ArrayList([]const u8) = .empty;
    defer rest.deinit(io.gpa);
    var cell_dir: ?[]const u8 = null;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        if (!std.mem.eql(u8, argv[i], "--cell-dir")) {
            rest.append(io.gpa, argv[i]) catch {
                say(io, &.{"out of memory"});
                return command.exit_fail;
            };
            continue;
        }
        if (i + 1 == argv.len or cell_dir != null) {
            say(io, &.{if (cell_dir != null) "--cell-dir given twice" else "--cell-dir needs a value"});
            writeParts(io.err, &.{usage_text});
            return command.exit_usage;
        }
        i += 1;
        cell_dir = argv[i];
    }
    var repository = tree.DirTree.init(io.dir);
    const tio: command.Io = .{ .gpa = io.gpa, .out = io.out, .err = io.err, .tree = repository.tree(), .machine = this_machine };
    const path = cell_dir orelse return command.run(tio, rest.items);
    var dir = io.dir.openDir(path, .{ .iterate = true }) catch |e| {
        say(io, &.{ "cannot open the directory ", path, ": ", @errorName(e) });
        return command.exit_fail;
    };
    defer dir.close();
    var cell = tree.DirTree.init(dir);
    var with_cell = tio;
    with_cell.cell_tree = cell.tree();
    return command.run(with_cell, rest.items);
}

/// The machine this program was built for, as `host_info()` names it: an OS or architecture Buck2 does not name is `unknown`.
pub const this_machine: check_load.Machine = .{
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
