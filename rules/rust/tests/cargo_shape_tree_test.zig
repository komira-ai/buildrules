//! The shape of each example workspace (crates//:cargo_shape, gitcrates//:cargo_shape, rules/rust/shape.bzl) held against its full tree:
//! the root's files and every member's `:sources`, as the test's data (`<cell>/shape`, `<cell>/tree`). Every file of the shape is a file of
//! the tree, the tree's bytes for the files cargo reads and empty for the rest, and every file cargo reads or finds by name is in the shape
//! (rules/rust/cargo_shape_check.zig). Whether cargo prints the same unit graph for the shape as for the tree is the graphs' test.

const std = @import("std");
const check = @import("cargo_shape_check");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn holds(a: Allocator, cell: []const u8, members: []const []const u8) !std.fs.Dir {
    const work = std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK") catch |e| {
        std.debug.print("BUILDRULES_TEST_WORK is not in the environment (the zig_test's data)\n", .{});
        return e;
    };
    var tree = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, cell, "tree" }), .{ .iterate = true });
    defer tree.close();
    var shape = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, cell, "shape" }), .{ .iterate = true });
    errdefer shape.close();
    var problems = std.ArrayList(u8).empty;
    try check.check(a, tree, shape, members, &problems);
    try t.expectEqualStrings("", problems.items);
    return shape;
}

test "examples/crates: the shape is what cargo reads of the tree, the [[bin]] that hook names by its path under tests/ among it" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var shape = try holds(a, "crates", &.{
        "crates/covdemo",
        "crates/hook",
        "crates/linked",
        "crates/linkuser",
        "crates/macros",
        "crates/pgdemo",
        "crates/protos",
        "crates/selfdev",
        "crates/stamped",
        "crates/zdemo",
    });
    defer shape.close();
    try t.expectEqualStrings("", try shape.readFileAlloc(a, "crates/hook/tests/bin/example_hook.rs", 16));
    try t.expectError(error.FileNotFound, shape.access("crates/hook/tests/fixtures/usage.txt", .{}));
    try t.expectError(error.FileNotFound, shape.access("crates/protos/src/names.rs", .{}));
}

test "examples/gitcrates: the shape is what cargo reads of the tree" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var shape = try holds(a, "gitcrates", &.{"crates/gdemo"});
    defer shape.close();
    try t.expectEqualStrings("", try shape.readFileAlloc(a, "crates/gdemo/src/lib.rs", 16));
}
