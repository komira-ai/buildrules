//! fake_aws.zig: each call the publish script makes, what it does to the files of the fake's directory and what it prints, the upload
//! that fails when the test asks, and every other call refused.

const std = @import("std");
const fake = @import("fake_aws.zig");
const t = std.testing;

fn call(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8) !fake.Ran {
    return fake.run(a, dir, dir, args);
}

test "an upload writes the object, a read prints it, a deletion removes it, each call logged first" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "page.html", .data = "<p>x</p>\n" });
    const up = try call(a, tmp.dir, &.{ "s3", "cp", "page.html", "s3://b/docs/index.html", "--only-show-errors", "--content-type", "text/html; charset=utf-8" });
    try t.expectEqual(@as(u8, 0), up.code);
    try t.expectEqualStrings("<p>x</p>\n", try tmp.dir.readFileAlloc(a, "s3/b/docs/index.html", 64));
    try t.expectEqualStrings("1\n", try tmp.dir.readFileAlloc(a, "uploads", 64));
    const down = try call(a, tmp.dir, &.{ "s3", "cp", "s3://b/docs/index.html", "-" });
    try t.expectEqual(@as(u8, 0), down.code);
    try t.expectEqualStrings("<p>x</p>\n", down.stdout);
    const rm = try call(a, tmp.dir, &.{ "s3", "rm", "s3://b/docs/index.html", "--only-show-errors" });
    try t.expectEqual(@as(u8, 0), rm.code);
    try t.expectError(error.FileNotFound, tmp.dir.access("s3/b/docs/index.html", .{}));
    // Deleting what is not there is not a failure, as with S3.
    try t.expectEqual(@as(u8, 0), (try call(a, tmp.dir, &.{ "s3", "rm", "s3://b/none" })).code);
    const inv = try call(a, tmp.dir, &.{ "cloudfront", "create-invalidation", "--distribution-id", "D1", "--paths", "/a" });
    try t.expectEqual(@as(u8, 0), inv.code);
    try t.expectEqualStrings("I1\n", inv.stdout);
    try t.expectEqualStrings(
        \\s3 cp page.html s3://b/docs/index.html --only-show-errors --content-type text/html; charset=utf-8
        \\s3 cp s3://b/docs/index.html -
        \\s3 rm s3://b/docs/index.html --only-show-errors
        \\s3 rm s3://b/none
        \\cloudfront create-invalidation --distribution-id D1 --paths /a
        \\
    , try tmp.dir.readFileAlloc(a, "log", 1 << 16));
}

test "a read of an object that is not there is exit 1, named" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try call(arena.allocator(), tmp.dir, &.{ "s3", "cp", "s3://b/_publish/manifest.tsv", "-" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings("fake aws: s3://b/_publish/manifest.tsv: no such object\n", got.stderr);
}

test "the upload fail-upload names fails and writes nothing; the ones before and after it succeed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "f", .data = "x" });
    try tmp.dir.writeFile(.{ .sub_path = "fail-upload", .data = "2\n" });
    try t.expectEqual(@as(u8, 0), (try call(a, tmp.dir, &.{ "s3", "cp", "f", "s3://b/one" })).code);
    const second = try call(a, tmp.dir, &.{ "s3", "cp", "f", "s3://b/two" });
    try t.expectEqual(@as(u8, 1), second.code);
    try t.expectEqualStrings("fake aws: upload 2 fails, as the test asked\n", second.stderr);
    try t.expectError(error.FileNotFound, tmp.dir.access("s3/b/two", .{}));
    try t.expectEqual(@as(u8, 0), (try call(a, tmp.dir, &.{ "s3", "cp", "f", "s3://b/three" })).code);
    try tmp.dir.access("s3/b/three", .{});
}

test "every other call, and an S3 address with no bucket or no key, is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const []const u8{
        &.{},
        &.{ "s3", "ls", "s3://b/" },
        &.{ "s3", "cp", "s3://b/k" },
        &.{ "s3", "cp", "f", "b/k" },
        &.{ "s3", "cp", "s3:///k", "-" },
        &.{ "s3", "cp", "s3://b/", "-" },
        &.{ "s3", "cp", "s3://b", "-" },
        &.{ "s3", "rm", "s3://b" },
        &.{ "s3", "rm" },
        &.{"cloudfront"},
        &.{ "cloudfront", "get-invalidation" },
        &.{ "s3", "sync", "a", "s3://b/" },
    }) |args| {
        const got = try call(a, tmp.dir, args);
        try t.expectEqual(@as(u8, 2), got.code);
        try t.expectEqualStrings("fake aws: not a call this fake answers\n", got.stderr);
    }
}
