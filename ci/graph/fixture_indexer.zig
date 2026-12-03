//! The indexer of the T21 fixtures (ci/graph/t21): it lists a source's public functions and nothing else, under one fixed package name, so two libraries
//! that export the same functions have byte-equal `public.syms` whatever their bodies, packages and paths are. It is run as the graph driver runs an indexer
//! (`--language L --package P --files-out DIR --syms-out FILE [--dep-syms F]... [--doc-json F] -- NAME=PATH...`): it reads each source (and prints `read PATH`),
//! writes `DIR/NAME.kgfi` (the `KGFI` magic and version byte, then the source's size) and writes the sorted, unique public symbols to `FILE`.

const std = @import("std");

const magic = "KGFI\x01";
const prefix = "buildrules . fixture . ";
const marker = "pub fn ";

/// The name of the function a line declares when it starts `pub fn NAME(`, else null.
fn publicFn(line: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, marker)) return null;
    const rest = line[marker.len..];
    const end = std.mem.indexOfScalar(u8, rest, '(') orelse return null;
    return rest[0..end];
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const args = try std.process.argsAlloc(a);
    var files_out: ?[]const u8 = null;
    var syms_out: ?[]const u8 = null;
    var sources: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--")) {
            for (args[i + 1 ..]) |source| try sources.append(a, source);
            break;
        }
        if (i + 1 >= args.len) return error.FlagWithoutValue;
        if (std.mem.eql(u8, args[i], "--files-out")) files_out = args[i + 1];
        if (std.mem.eql(u8, args[i], "--syms-out")) syms_out = args[i + 1];
        i += 1;
    }

    const dir = std.fs.cwd();
    var symbols: std.ArrayList([]const u8) = .empty;
    const out = std.fs.File.stdout();
    for (sources.items) |source| {
        const eq = std.mem.indexOfScalar(u8, source, '=') orelse return error.SourceWithoutName;
        const name = source[0..eq];
        const path = source[eq + 1 ..];
        const text = try dir.readFileAlloc(a, path, 1 << 20);
        try out.writeAll(try std.fmt.allocPrint(a, "read {s}\n", .{path}));
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (publicFn(line)) |fn_name| {
                try symbols.append(a, try std.fmt.allocPrint(a, "{s}{s}().", .{ prefix, fn_name }));
            }
        }
        const object = try std.fmt.allocPrint(a, "{s}/{s}.kgfi", .{ files_out orelse return error.NoFilesOut, name });
        if (std.fs.path.dirname(object)) |parent| try dir.makePath(parent);
        try dir.writeFile(.{ .sub_path = object, .data = magic });
    }

    std.mem.sort([]const u8, symbols.items, {}, lessThan);
    var body: std.ArrayList(u8) = .empty;
    try body.appendSlice(a, "public.syms 1\n");
    var previous: ?[]const u8 = null;
    for (symbols.items) |symbol| {
        if (previous) |p| if (std.mem.eql(u8, p, symbol)) continue;
        try body.appendSlice(a, symbol);
        try body.append(a, '\n');
        previous = symbol;
    }
    try dir.writeFile(.{ .sub_path = syms_out orelse return error.NoSymsOut, .data = body.items });
}
