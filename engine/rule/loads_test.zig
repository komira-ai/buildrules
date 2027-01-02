//! `Package.loads`: the edges of the load graph of a package's evaluation: the build file's load of RULES.toml's `globals` file first, then
//! every `load` the session ran (package files, build file and `.bzl` files), in the order they ran, each pair once; and every
//! allocation of building it refused in turn.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

const with_globals = "globals = \"rules/globals.bzl\"\n" ++ kit.rules_src;

const files = [_][2][]const u8{
    .{ "rules/globals.bzl", "G = 1\n" },
    .{ "rules/b.bzl", "b = 1\n" },
    .{ "rules/a.bzl", "load(\":b.bzl\", \"b\")\na = b\n" },
    .{ "pkg/RULES.defaults", "load(\"//rules:b.bzl\", \"b\")\n" },
    .{ "pkg/RULES", "load(\"//rules:a.bzl\", \"a\")\nload(\"//rules:b.bzl\", \"b\")\nload(\"//rules:a.bzl\", a2 = \"a\")\n" },
    .{ "bare/RULES", "x = 1\n" },
};

/// The edges of `p`, a line each: `loader -> loaded`.
fn text(a: Allocator, p: *const rule.Package) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    for (p.loads) |l| out.writer.print("{s} -> {s}\n", .{ l.loader, l.loaded }) catch return error.OutOfMemory;
    return out.written();
}

/// The edges of the package `path` of a repository of `files` under `rules_text`, or the rendered refusal.
fn loadsOf(a: Allocator, gpa: Allocator, rules_text: []const u8, path: []const u8) ![]const u8 {
    var repo = try kit.Repo.init(a, &files, rules_text);
    var failure: rule.package.Failure = .{};
    var p = repo.eval(gpa, "root", path, &failure) catch |e| switch (e) {
        error.PackageFailed => return failure.rendered,
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer p.deinit();
    return text(a, &p);
}

test "loads: the build file's load of the globals file first, then each load the session ran, each pair once, a second loader of a module included" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(
        \\root//pkg/RULES -> root//rules/globals.bzl
        \\root//pkg/RULES.defaults -> root//rules/b.bzl
        \\root//pkg/RULES -> root//rules/a.bzl
        \\root//rules/a.bzl -> root//rules/b.bzl
        \\root//pkg/RULES -> root//rules/b.bzl
        \\
    , try loadsOf(arena.allocator(), t.allocator, with_globals, "pkg"));
}

test "loads: with no globals file there is no edge for it, and a build file that loads nothing has no edge" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(
        \\root//pkg/RULES.defaults -> root//rules/b.bzl
        \\root//pkg/RULES -> root//rules/a.bzl
        \\root//rules/a.bzl -> root//rules/b.bzl
        \\root//pkg/RULES -> root//rules/b.bzl
        \\
    , try loadsOf(arena.allocator(), t.allocator, kit.rules_src, "pkg"));
    try t.expectEqualStrings("", try loadsOf(arena.allocator(), t.allocator, kit.rules_src, "bare"));
    try t.expectEqualStrings("root//bare/RULES -> root//rules/globals.bzl\n", try loadsOf(arena.allocator(), t.allocator, with_globals, "bare"));
}

test "loads: a package evaluated for its package files alone has the loads of those files, and none for a globals file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var repo = try kit.Repo.init(arena.allocator(), &files, with_globals);
    var failure: rule.package.Failure = .{};
    var p = try rule.evalPackage(arena.allocator(), .{
        .gpa = t.allocator,
        .resolver = repo.resolver,
        .rules = repo.rules,
        .repository = repo.mem.tree(),
        .package = .{ .cell = "root", .path = "pkg" },
        .package_files_only = true,
    }, &failure);
    defer p.deinit();
    try t.expectEqualStrings("root//pkg/RULES.defaults -> root//rules/b.bzl\n", try text(arena.allocator(), &p));
}

test "loads: a package whose load fails is refused, and has no edges" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{
        .{ "rules/b.bzl", "b = 1\n" },
        .{ "pkg/RULES", "load(\"//rules:b.bzl\", \"b\")\nload(\"//rules:missing.bzl\", \"m\")\n" },
    };
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    try t.expectError(error.PackageFailed, repo.eval(t.allocator, "root", "pkg", &failure));
    try t.expectEqualStrings("cannot load //rules:missing.bzl: file root//rules/missing.bzl not found", failure.message);
}

test "loads: every allocation of the evaluation and of its edges, refused in turn, stops it cleanly" {
    var first = std.heap.ArenaAllocator.init(t.allocator);
    defer first.deinit();
    const want = try loadsOf(first.allocator(), t.allocator, with_globals, "pkg");
    try t.expect(std.mem.startsWith(u8, want, "root//pkg/RULES -> root//rules/globals.bzl\n"));
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        const a = failing.allocator();
        const got = loadsOf(a, a, with_globals, "pkg") catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        if (!failing.has_induced_failure) {
            try t.expectEqualStrings(want, got);
            break;
        }
        if (!std.mem.eql(u8, got, want)) try t.expectEqualStrings("error: out of memory\n", got);
    }
    // The interpreter's own allocations refused in turn (its budget), the package's results allocated without a limit.
    var k: usize = 0;
    while (true) : (k += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var repo = try kit.Repo.init(arena.allocator(), &files, with_globals);
        var failure: rule.package.Failure = .{};
        var p = repo.evalFailing(t.allocator, "root", "pkg", k, .{}, &failure) catch |e| switch (e) {
            error.PackageFailed => {
                try t.expectEqualStrings("error: out of memory\n", failure.rendered);
                continue;
            },
            error.OutOfMemory => continue,
        };
        defer p.deinit();
        try t.expectEqualStrings(want, try text(arena.allocator(), &p));
        break;
    }
}
