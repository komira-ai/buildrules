//! h64_collision_fails_the_write: two different labels, or two different paths, that a test hook hashes to one h64 stop the producer with
//! `error.HashCollision`, naming both and the h64, before anything is written. One label met many times (a target that several others depend
//! on) is not a collision. Red if the producer writes a key that names two things.
const std = @import("std");
const keys = @import("keys.zig");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

fn collideLabels(bytes: []const u8) gt.H64 {
    if (std.mem.eql(u8, bytes, "buildrules//cli:main.zig") or std.mem.eql(u8, bytes, "buildrules//site:test")) return @splat(0x42);
    return keys.h64(bytes);
}

fn collidePaths(bytes: []const u8) gt.H64 {
    if (std.mem.eql(u8, bytes, "VERSION") or std.mem.eql(u8, bytes, "site/README.md")) return @splat(0x42);
    return keys.h64(bytes);
}

test "h64_collision_fails_the_write: two labels with one h64" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var p = fb.Problem{};
    try t.expectError(error.HashCollision, fb.build(t.allocator, B.subset, x.repo, .{ .cell = B.cell, .hash = collideLabels }, &p));
    try t.expectEqualStrings("the labels buildrules//cli:main.zig and buildrules//site:test have one h64, 4242424242424242", p.text());
}

test "h64_collision_fails_the_write: two paths with one h64" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var p = fb.Problem{};
    try t.expectError(error.HashCollision, fb.build(t.allocator, B.subset, x.repo, .{ .cell = B.cell, .hash = collidePaths }, &p));
    try t.expectEqualStrings("the paths VERSION and site/README.md have one h64, 4242424242424242", p.text());
}

test "h64_collision_fails_the_write: one label met many times is not a collision" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    // A label is met as a target and again as a dependency of others; each is the same name under the same h64.
    var g = try fb.build(t.allocator, B.subset, x.repo, .{ .cell = B.cell, .hash = keys.h64 }, null);
    defer g.deinit();
    try t.expectEqual(@as(usize, 13), g.of(.targets).len);
    try t.expectEqual(@as(usize, 17), g.of(.edges).len);
    try t.expectEqual(@as(usize, 17), g.of(.edges_rev).len);
    try t.expectEqual(@as(usize, 18), g.of(.files).len);
}
