//! owner_of_file_in_source_directory: the owners of a `files` row are Buck2's `owner()` answer for the path. A target whose source is a
//! directory owns every file below it (`export_file(src = "data")` owns `data/x.star`), and a directory itself has no owner, even for the
//! target that names it, as `buck2 uquery 'owner(dir)'` answers `[]`. A path that only starts with a directory's name (`p/dx.txt` beside
//! `p/d`) is not below it; a file below two named directories is owned through both. A path absent from the checkout keeps the owners
//! that name it and no more: a directory stands for the files in it, so Buck2 answers `[]` for a missing file below one. Red when a file's
//! row lacks the target of a directory above it, or a directory's row, or a missing path's, names one through a directory.
const std = @import("std");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const t = std.testing;

const uquery =
    \\{
    \\"c//p:dir": {"buck.type": "export_file", "buck.deps": [], "src": "c//p/d"},
    \\"c//p:sub": {"buck.type": "filegroup", "buck.deps": [], "srcs": ["c//p/d/sub"]},
    \\"c//p:files": {"buck.type": "filegroup", "buck.deps": [], "srcs": ["c//p/d/a.txt", "c//p/d/sub/b.txt", "c//p/dx.txt", "c//p/d/gone.txt"]},
    \\"other//q:far": {"buck.type": "export_file", "buck.deps": [], "src": "other//q/d"}
    \\}
;

/// The `files` rows of `g` as path -> (owners, state), in the arena.
fn rows(a: std.mem.Allocator, g: *const fb.Graph) !std.StringArrayHashMapUnmanaged(gt.File) {
    var out: std.StringArrayHashMapUnmanaged(gt.File) = .empty;
    for (g.of(.files)) |e| {
        const f = try gt.decodeFile(a, e.value);
        try out.put(a, f.path, f);
    }
    return out;
}

fn expectRow(m: std.StringArrayHashMapUnmanaged(gt.File), path: []const u8, state: gt.FileState, owners: []const []const u8) !void {
    const f = m.get(path) orelse {
        std.debug.print("no files row for {s}\n", .{path});
        return error.TestExpectedRow;
    };
    try t.expectEqual(state, f.state);
    try t.expectEqual(owners.len, f.owners.len);
    for (owners, f.owners) |w, g| try t.expectEqualStrings(w, g);
}

test "owner_of_file_in_source_directory: a file below a source directory is owned by its target; a directory has no owner" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("p/d/sub");
    try tmp.dir.writeFile(.{ .sub_path = "p/d/a.txt", .data = "a" });
    try tmp.dir.writeFile(.{ .sub_path = "p/d/sub/b.txt", .data = "b" });
    try tmp.dir.writeFile(.{ .sub_path = "p/dx.txt", .data = "x" });

    var g = try fb.build(t.allocator, uquery, tmp.dir, .{ .cell = "c" }, null);
    defer g.deinit();
    const m = try rows(a, &g);
    try t.expectEqual(@as(usize, 6), m.count());
    // The directories: no owner, as `owner()` answers for a directory.
    try expectRow(m, "p/d", .directory, &.{});
    try expectRow(m, "p/d/sub", .directory, &.{});
    // A file below one directory, and one below two.
    try expectRow(m, "p/d/a.txt", .file, &.{ "c//p:dir", "c//p:files" });
    try expectRow(m, "p/d/sub/b.txt", .file, &.{ "c//p:dir", "c//p:files", "c//p:sub" });
    // A name that only starts with the directory's is not below it.
    try expectRow(m, "p/dx.txt", .file, &.{"c//p:files"});
    // A path the checkout lacks keeps the owners that name it; the directory above it does not own it.
    try expectRow(m, "p/d/gone.txt", .absent, &.{"c//p:files"});
    // The target of another cell is not in the graph, and owns nothing in it.
    try t.expect(m.get("q/d") == null);
}

test "owner_of_file_in_source_directory: a named path that is a file keeps its owners when no directory is above it" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("p");
    try tmp.dir.writeFile(.{ .sub_path = "p/f.txt", .data = "f" });
    const json =
        \\{"c//p:one": {"buck.type": "export_file", "buck.deps": [], "src": "c//p/f.txt"},
        \\ "c//p:two": {"buck.type": "filegroup", "buck.deps": [], "srcs": ["c//p/f.txt"]}}
    ;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var g = try fb.build(t.allocator, json, tmp.dir, .{ .cell = "c" }, null);
    defer g.deinit();
    const m = try rows(arena.allocator(), &g);
    try t.expectEqual(@as(usize, 1), m.count());
    try expectRow(m, "p/f.txt", .file, &.{ "c//p:one", "c//p:two" });
}
