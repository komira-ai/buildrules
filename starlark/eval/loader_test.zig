//! loader.zig: the module string of a `load` resolved against the loading file as Buck2's `parse_import` resolves it (each form, each
//! refusal with Buck2's message), a path written as Buck2 writes a cell path, and the table of file types.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const loader = kit.eval.loader;

/// The file the loads are in: `pkg/sub/defs.bzl` of the cell `root`.
const from: loader.Path = .{ .cell = "root", .path = "pkg/sub/defs.bzl" };

fn expectPath(spec: []const u8, at: loader.Path, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try loader.resolveSpec(arena.allocator(), spec, at);
    if (r != .path) {
        std.debug.print("{s}: refused: {s}\n", .{ spec, r.refused });
        return error.TestUnexpectedResult;
    }
    try t.expectEqualStrings(want, try std.fmt.allocPrint(arena.allocator(), "{f}", .{r.path}));
}

fn expectRefused(spec: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try loader.resolveSpec(arena.allocator(), spec, from);
    if (r != .refused) {
        std.debug.print("{s}: resolved to {f}\n", .{ spec, r.path });
        return error.TestUnexpectedResult;
    }
    try t.expectEqualStrings(want, r.refused);
}

test "a cell, the loading file's cell, the package and a path relative to the loading file's directory" {
    try expectPath("@cell1//package/path:import.bzl", from, "cell1//package/path/import.bzl");
    try expectPath("//package/path:import.bzl", from, "root//package/path/import.bzl");
    try expectPath("@//package:import.bzl", from, "root//package/import.bzl");
    try expectPath("//:import.bzl", from, "root//import.bzl");
    try expectPath("//package/path/import.bzl", from, "root//package/path/import.bzl");
    try expectPath("@cell1//package/import.bzl", from, "cell1//package/import.bzl");
    try expectPath(":import.bzl", from, "root//pkg/sub/import.bzl");
    try expectPath("import.bzl", from, "root//pkg/sub/import.bzl");
    try expectPath("deeper/import.bzl", from, "root//pkg/sub/deeper/import.bzl");
    try expectPath("//p:b:c.bzl", from, "root//p/b:c.bzl");
    try expectPath("", from, "root//pkg/sub");
}

test "a file at the top of its tree, in no cell: its loads are at the top too" {
    const top: loader.Path = .{ .path = "main.star" };
    try expectPath("asserts.star", top, "asserts.star");
    try expectPath(":asserts.star", top, "asserts.star");
    try expectPath("//:asserts.star", top, "asserts.star");
    try expectPath("//lib/x.bzl", top, "lib/x.bzl");
    try expectPath("", top, "");
    try expectPath("@other//x.bzl", top, "other//x.bzl");
}

test "each module string Buck2 refuses, with its message" {
    try expectRefused("//package/path:", "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`, but got an empty filename. Got `//package/path:`");
    try expectRefused(":", "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`, but got an empty filename. Got `:`");
    for ([_][]const u8{ "//p:..", "//p:.", "//p:a/b.bzl", "//p:a\\b.bzl" }) |spec| {
        var buf: [256]u8 = undefined;
        try expectRefused(spec, try std.fmt.bufPrint(&buf, "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`, but got a path. Got `{s}`", .{spec}));
    }
    for ([_][]const u8{ "cell//package:import.bzl", "package:import.bzl", "x@//p:a.bzl", "a:b:c.bzl" }) |spec| {
        var buf: [256]u8 = undefined;
        try expectRefused(spec, try std.fmt.bufPrint(&buf, "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`. Got `{s}`", .{spec}));
    }
    for ([_][]const u8{ "../import.bzl", "./import.bzl", "a/../b.bzl", "/abs/import.bzl", "a//b.bzl", "a/", "a\\b.bzl", "cell//x.bzl" }) |spec| {
        var buf: [256]u8 = undefined;
        try expectRefused(spec, try std.fmt.bufPrint(&buf, "Invalid path `{s}` for file relative import path. Should be a forward relative path.", .{spec}));
    }
}

test "a cell path that is not a forward relative path is refused with Buck2's reason" {
    try expectRefused("//../x:a.bzl", "expected a normalized path but got an un-normalized path instead: `../x`");
    try expectRefused("@c//./x.bzl", "expected a normalized path but got an un-normalized path instead: `./x.bzl`");
    try expectRefused("///x:a.bzl", "expected a relative path but got an absolute path instead: `/x`");
    try expectRefused("//a//b:c.bzl", "Relative path contains an empty path component: `a//b`");
    try expectRefused("//a/:c.bzl", "Relative path contains an empty path component: `a/`");
    try expectRefused("//a\\b:c.bzl", "Relative path contains a backslash: `a\\b`");
}

test "each allocation resolving a module string makes fails with out of memory" {
    for ([_][]const u8{ "//package:x.bzl", ":x.bzl", "x.bzl", "//p:", "//p:a/b", "a:b", "../x", "//..:x" }) |spec| {
        var k: usize = 0;
        while (true) : (k += 1) {
            var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = k });
            var arena = std.heap.ArenaAllocator.init(failing.allocator());
            defer arena.deinit();
            const r = loader.resolveSpec(arena.allocator(), spec, from);
            if (!failing.has_induced_failure) {
                _ = try r;
                break;
            }
            try t.expectError(error.OutOfMemory, r);
        }
    }
}

test "a path's directory, and its form: cell//path, or the path alone in no cell" {
    try t.expectEqualStrings("pkg/sub", from.dir());
    try t.expectEqualStrings("", (loader.Path{ .path = "top.bzl" }).dir());
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("root//pkg/sub/defs.bzl", try std.fmt.bufPrint(&buf, "{f}", .{from}));
    try t.expectEqualStrings("top.bzl", try std.fmt.bufPrint(&buf, "{f}", .{loader.Path{ .path = "top.bzl" }}));
}

test "the table of file types: each type's own kind, and one kind for all" {
    const p = kit.eval.builtins.universe;
    const k: loader.Kinds = .{
        .bzl = .{ .dialect = kit.Dialect.bzl, .predeclared = p },
        .buck = .{ .dialect = kit.Dialect.buck, .predeclared = p },
        .package = .{ .dialect = kit.Dialect.standard, .predeclared = p },
    };
    try t.expect(k.of(.bzl).dialect.enable_def);
    try t.expect(!k.of(.buck).dialect.enable_def);
    try t.expect(k.of(.package).dialect.enable_load_reexport);
    const all: loader.Kinds = .all(.{ .dialect = kit.Dialect.buck, .predeclared = p });
    try t.expect(!all.of(.bzl).dialect.enable_def and !all.of(.package).dialect.enable_def);
}
