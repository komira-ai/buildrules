//! A fixture interpreter for the runner's own tests (fake_test.zig): it ends each chunk as its table says, so every way a chunk can pass or fail
//! is run through a real process. It is given what the runner gives an interpreter, `run --dialect D --module-dir DIR FILE`, and it checks that
//! shape (exit 3), that DIR holds asserts.star (exit 4) and that FILE can be read (exit 5). The chunk's id is `<script>/<n>`, from the runner's
//! file name `<work>/<script>/<n>.star`; a chunk the table does not name exits 0.

const std = @import("std");

const Row = struct {
    id: []const u8,
    /// The exit status, or null: abort (a signal ends the process).
    exit: ?u8,
    stderr: []const u8,
};

const table = [_]Row{
    .{ .id = "fake.star/2", .exit = 1, .stderr = "fake.star:7: error: boom, said here\n" },
    .{ .id = "fake.star/3", .exit = 0, .stderr = "" },
    .{ .id = "fake.star/4", .exit = 1, .stderr = "\n  not good\nsecond line\n" },
    .{ .id = "fake.star/5", .exit = 1, .stderr = "another message\n" },
    .{ .id = "fake.star/6", .exit = null, .stderr = "about to abort\n" },
    .{ .id = "fake.star/7", .exit = 2, .stderr = "" },
};

fn say(msg: []const u8) void {
    std.fs.File.stderr().writeAll(msg) catch {};
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 6;
    if (argv.len != 7 or !std.mem.eql(u8, argv[1], "run") or !std.mem.eql(u8, argv[2], "--dialect") or !std.mem.eql(u8, argv[4], "--module-dir")) {
        say("fake_interp: want run --dialect D --module-dir DIR FILE\n");
        return 3;
    }
    const asserts = std.fs.path.join(a, &.{ argv[5], "asserts.star" }) catch return 6;
    std.fs.cwd().access(asserts, .{}) catch {
        say("fake_interp: no asserts.star in the module directory\n");
        return 4;
    };
    const file = argv[6];
    _ = std.fs.cwd().readFileAlloc(a, file, 1 << 20) catch {
        say("fake_interp: cannot read the chunk\n");
        return 5;
    };
    const stem = std.fs.path.stem(file);
    const script = std.fs.path.basename(std.fs.path.dirname(file) orelse "");
    const id = std.fmt.allocPrint(a, "{s}/{s}", .{ script, stem }) catch return 6;
    for (table) |row| {
        if (!std.mem.eql(u8, row.id, id)) continue;
        say(row.stderr);
        return row.exit orelse std.posix.abort();
    }
    return 0;
}
