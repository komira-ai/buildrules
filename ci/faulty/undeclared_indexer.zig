//! An indexer that reads a file its action never declared (`graph_reads_undeclared`, ci/faulty/BUCK). It is run as the graph driver runs an indexer
//! (`--language L --package P --files-out DIR --syms-out FILE [--dep-syms F]... [--doc-json F] -- NAME=PATH...`) and writes valid outputs: an empty
//! `public.syms` and, for each source, a file that starts with the `KGFI` magic and version byte. Its one fault is the line it prints on standard output,
//! `read ci/faulty/undeclared_input.txt`, which names a file that is no input of the action. It does not open that file, so the file need not exist.

const std = @import("std");

const magic = "KGFI\x01";
const reads = "read ci/faulty/undeclared_input.txt\n";

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const args = try std.process.argsAlloc(a);
    var files_out: ?[]const u8 = null;
    var syms_out: ?[]const u8 = null;
    var names: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--")) {
            for (args[i + 1 ..]) |source| {
                const eq = std.mem.indexOfScalar(u8, source, '=') orelse return error.SourceWithoutName;
                try names.append(a, source[0..eq]);
            }
            break;
        }
        if (i + 1 >= args.len) return error.FlagWithoutValue;
        if (std.mem.eql(u8, args[i], "--files-out")) files_out = args[i + 1];
        if (std.mem.eql(u8, args[i], "--syms-out")) syms_out = args[i + 1];
        i += 1;
    }

    const dir = std.fs.cwd();
    try dir.writeFile(.{ .sub_path = syms_out orelse return error.NoSymsOut, .data = "public.syms 1\n" });
    for (names.items) |name| {
        const path = try std.fmt.allocPrint(a, "{s}/{s}.kgfi", .{ files_out orelse return error.NoFilesOut, name });
        if (std.fs.path.dirname(path)) |parent| try dir.makePath(parent);
        try dir.writeFile(.{ .sub_path = path, .data = magic });
    }
    try std.fs.File.stdout().writeAll(reads);
}
