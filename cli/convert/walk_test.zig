//! The walk: the four names of a build file below the DIRs, with their kinds and pairs, sorted and each once; `.git`, `.hg`, `.jj` and
//! `buck-out` not entered, a link to a directory not followed, and a DIR that cannot be opened named.
const std = @import("std");
const walk = @import("walk.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const tree = [_]kit.Entry{
    .{ .path = "BUCK", .data = "top" },
    .{ .path = "a/BUCK", .data = "a" },
    .{ .path = "a/PACKAGE", .data = "p" },
    .{ .path = "a/RULES", .data = "a" },
    .{ .path = "a/RULES.defaults", .data = "p" },
    .{ .path = "a/b/BUCK.v2", .data = "not a build file name" },
    .{ .path = "a/b/c/BUCK", .data = "c" },
    .{ .path = ".git/BUCK", .data = "not walked" },
    .{ .path = "x/.hg/BUCK", .data = "not walked" },
    .{ .path = ".jj/BUCK", .data = "not walked" },
    .{ .path = "buck-out/v2/BUCK", .data = "not walked" },
    .{ .path = "link", .link = "a" },
    .{ .path = "d/BUCK", .link = "../a/BUCK" },
};

fn line(a: std.mem.Allocator, f: walk.Found) ![]const u8 {
    return std.fmt.allocPrint(a, "{s} {s} {s} {s}", .{ f.path, @tagName(f.kind), if (f.buck2) "buck2" else "copy", f.other });
}

fn found(a: std.mem.Allocator, dir: std.fs.Dir, roots: []const []const u8) ![]const u8 {
    const w = try walk.find(a, .real, dir, roots);
    var lines: std.ArrayList([]const u8) = .empty;
    for (w.found) |f| try lines.append(a, try line(a, f));
    for (w.failures) |f| try lines.append(a, try std.fmt.allocPrint(a, "failed {s}: {s}", .{ f.path, f.message }));
    return std.mem.join(a, "\n", lines.items);
}

test "walk: every BUCK, PACKAGE, RULES and RULES.defaults below the working directory, sorted, each with the path of its pair; pruned directories and links to directories not entered (defect: buck-out's BUCK files converted)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &tree);
    try t.expectEqualStrings(
        \\BUCK file buck2 RULES
        \\a/BUCK file buck2 a/RULES
        \\a/PACKAGE file buck2 a/RULES.defaults
        \\a/RULES file copy a/BUCK
        \\a/RULES.defaults file copy a/PACKAGE
        \\a/b/c/BUCK file buck2 a/b/c/RULES
        \\d/BUCK sym_link buck2 d/RULES
    , try found(ar.allocator(), tmp.dir, &.{"."}));
}

test "walk: DIRs that overlap find each entry once, and a DIR below the top gives paths from the working directory" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &tree);
    try t.expectEqualStrings(
        \\a/b/c/BUCK file buck2 a/b/c/RULES
    , try found(ar.allocator(), tmp.dir, &.{ "a/b", "a/b/c", "a/b" }));
}

test "walk: a DIR that is missing, or a file, is a failure that names it, and the other DIRs are still walked" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &tree);
    try t.expectEqualStrings(
        \\a/b/c/BUCK file buck2 a/b/c/RULES
        \\failed missing: cannot list the directory: FileNotFound
        \\failed BUCK: cannot list the directory: NotDir
    , try found(ar.allocator(), tmp.dir, &.{ "missing", "BUCK", "a/b/c" }));
}

test "walk: a directory named BUCK, or RULES, is found as what it is, and walked into" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &.{ .{ .path = "RULES/BUCK", .data = "x" }, .{ .path = "e/BUCK", .dir = true } });
    try t.expectEqualStrings(
        \\RULES directory copy BUCK
        \\RULES/BUCK file buck2 RULES/RULES
        \\e/BUCK directory buck2 e/RULES
    , try found(ar.allocator(), tmp.dir, &.{"."}));
}

test "walk: kindOf is the kind of a path found, null for one not found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &tree);
    const w = try walk.find(ar.allocator(), .real, tmp.dir, &.{"."});
    try t.expectEqual(std.fs.File.Kind.file, w.kindOf("a/RULES").?);
    try t.expectEqual(std.fs.File.Kind.sym_link, w.kindOf("d/BUCK").?);
    try t.expectEqual(@as(?std.fs.File.Kind, null), w.kindOf("a/b/c/RULES"));
    try t.expectEqual(@as(?std.fs.File.Kind, null), w.kindOf("zzz"));
}

/// Runs the walk with the allocator failing at its first allocation, then its second, and so on until a run meets no failure: each run
/// that meets one must end in OutOfMemory. The failing allocator sits above the arena, so that every allocation of the walk is one it counts.
fn sweepOom(fake: *kit.FakeFs, dir: std.fs.Dir, roots: []const []const u8) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.betweenRuns();
        var ar = std.heap.ArenaAllocator.init(t.allocator);
        defer ar.deinit();
        var failing = t.FailingAllocator.init(ar.allocator(), .{ .fail_index = index });
        const got = walk.find(failing.allocator(), fake.fs(), dir, roots);
        if (!failing.has_induced_failure) {
            _ = try got;
            return;
        }
        try t.expectError(error.OutOfMemory, got);
    }
}

test "walk: an allocation that fails ends the walk with OutOfMemory, at every allocation, for each failure the walk names too" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &tree);
    var plain: kit.FakeFs = .{ .keep = ar.allocator() };
    try sweepOom(&plain, tmp.dir, &.{ ".", "missing" });
    var failing_list: kit.FakeFs = .{ .keep = ar.allocator(), .fail_list = "a/b" };
    try sweepOom(&failing_list, tmp.dir, &.{"."});
    var unknown: kit.FakeFs = .{ .keep = ar.allocator(), .unknown_in = "a" };
    try sweepOom(&unknown, tmp.dir, &.{"."});
    // Enough directories side by side that the walk's list of directories to enter grows while it walks.
    var wide = t.tmpDir(.{ .iterate = true });
    defer wide.cleanup();
    for (0..40) |i| {
        var buf: [16]u8 = undefined;
        try wide.dir.makePath(try std.fmt.bufPrint(&buf, "d{d}", .{i}));
    }
    try sweepOom(&plain, wide.dir, &.{"."});
}

test "walk: a DIR that is a symbolic link to a directory is refused, not followed (defect: BUCK files outside the working directory converted)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &tree);
    try t.expectEqualStrings(
        \\failed link: cannot list the directory: NotDir
    , try found(ar.allocator(), tmp.dir, &.{"link"}));
}

fn foundWith(a: std.mem.Allocator, fake: *kit.FakeFs, dir: std.fs.Dir, roots: []const []const u8) ![]const u8 {
    const w = try walk.find(a, fake.fs(), dir, roots);
    var lines: std.ArrayList([]const u8) = .empty;
    for (w.found) |f| try lines.append(a, try line(a, f));
    for (w.failures) |f| try lines.append(a, try std.fmt.allocPrint(a, "failed {s}: {s}", .{ f.path, f.message }));
    return std.mem.join(a, "\n", lines.items);
}

test "walk: a directory whose listing fails is named, and its siblings are still walked" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &tree);
    var fake: kit.FakeFs = .{ .keep = ar.allocator(), .fail_list = "a/b" };
    try t.expectEqualStrings(
        \\BUCK file buck2 RULES
        \\a/BUCK file buck2 a/RULES
        \\a/PACKAGE file buck2 a/RULES.defaults
        \\a/RULES file copy a/BUCK
        \\a/RULES.defaults file copy a/PACKAGE
        \\d/BUCK sym_link buck2 d/RULES
        \\failed a/b: cannot list the directory: AccessDenied
    , try foundWith(ar.allocator(), &fake, tmp.dir, &.{"."}));
}

test "walk: an entry whose kind the listing does not give is a failure that names it, never a directory passed over in silence (defect: a partial conversion that exits 0)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &.{ .{ .path = "a/b/BUCK", .data = "x" }, .{ .path = "a/BUCK", .data = "y" } });
    var fake: kit.FakeFs = .{ .keep = ar.allocator(), .unknown_in = "a" };
    try t.expectEqualStrings(
        \\failed a: the listing does not say what BUCK is
        \\failed a: the listing does not say what b is
    , try foundWith(ar.allocator(), &fake, tmp.dir, &.{"."}));
}
