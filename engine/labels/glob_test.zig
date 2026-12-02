//! The `ignore` entries (glob.zig): paths and globs of each form matched and not matched, and each entry refused, with its message.
//!
//! The first cases are Buck2's `file_ignores` test (app/buck2_common/src/file_ops/delegate.rs, facebook/buck2
//! 6507dd157a6f81a810c48583edf1758dd0c337c5) and the `project.ignore` of its package listing test (tests/core/errors): the spec
//! `**/*.java , some/dir/**, one/*, recursive, trailing_slash` and `package_listing/*red/**`.

const std = @import("std");
const labels = @import("labels.zig");
const glob = labels.glob;
const t = std.testing;

fn compiled(a: std.mem.Allocator, entries: []const []const u8) !glob.Ignore {
    var f: labels.Failure = .{};
    return glob.compile(a, entries, &f) catch |e| {
        std.debug.print("{s}\n", .{f.message});
        return e;
    };
}

const Want = struct { []const u8, ?[]const u8 };

fn expectMatches(entries: []const []const u8, wants: []const Want) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ignore = try compiled(arena.allocator(), entries);
    for (wants) |w| {
        errdefer std.debug.print("path: {s}\n", .{w[0]});
        const got = ignore.match(w[0]);
        if (w[1]) |e| try t.expectEqualStrings(e, got orelse return error.TestExpectedMatch) else try t.expect(got == null);
    }
}

test "glob: Buck2's ignore spec ignores the paths its test ignores and keeps the ones it keeps" {
    try expectMatches(&.{ "**/*.java", "some/dir/**", "one/*", "recursive", "trailing_slash" }, &.{
        .{ "some/long/path/Class.java", "**/*.java" },
        .{ "Class.java", "**/*.java" },
        .{ "recursive/two/three", "recursive" },
        .{ "recursive", "recursive" },
        .{ "trailing_slash/BUCK", "trailing_slash" },
        .{ "one/two", "one/*" },
        // A directory above it is ignored, so the walk never reaches it.
        .{ "one/two/three", "one/*" },
        .{ "some/dir/x", "some/dir/**" },
        .{ "some/dir", null },
        .{ "some", null },
        .{ "one", null },
        .{ "recursive2/x", null },
        .{ "", null },
        .{ "src/Main.kt", null },
    });
    try expectMatches(&.{"package_listing/*red/**"}, &.{
        .{ "package_listing/ignored/foo", "package_listing/*red/**" },
        .{ "package_listing/ignored/foo/x/y", "package_listing/*red/**" },
        .{ "package_listing/ignored", null },
        .{ "package_listing/cell/foo", null },
    });
}

test "glob: `*` and `?` stay within one part, `[...]` classes, `{a,b}` groups, and `**` as a whole part" {
    try expectMatches(&.{ "a/*.txt", "b?c", "[xy]z", "[!q-s]n/k", "[^m]m/k", "{out,gen}/x", "pre/{a,b}{1,2}", "m/**/z", "**/deep" }, &.{
        .{ "a/f.txt", "a/*.txt" },
        .{ "a/.txt", "a/*.txt" },
        .{ "a/b/f.txt", null },
        .{ "a/f.txt.x", null },
        .{ "bxc", "b?c" },
        .{ "b/c", null },
        .{ "bc", null },
        .{ "xz", "[xy]z" },
        .{ "qz", null },
        .{ "an/k", "[!q-s]n/k" },
        .{ "rn/k", null },
        .{ "/n/k", null },
        .{ "am/k", "[^m]m/k" },
        .{ "mm/k", null },
        .{ "out/x", "{out,gen}/x" },
        .{ "gen/x/y", "{out,gen}/x" },
        .{ "src/x", null },
        .{ "pre/b2", "pre/{a,b}{1,2}" },
        .{ "pre/c1", null },
        .{ "m/z", "m/**/z" },
        .{ "m/q/r/z", "m/**/z" },
        .{ "m/q/rz", null },
        .{ "mz", null },
        .{ "deep", "**/deep" },
        .{ "x/y/deep/z", "**/deep" },
        .{ "x/ydeep", null },
    });
    try expectMatches(&.{"**"}, &.{.{ "anything/at/all", "**" }});
    try expectMatches(&.{"a[bc]"}, &.{ .{ "a", null }, .{ "ab", "a[bc]" }, .{ "a/b", null } });
    try expectMatches(&.{"x/**"}, &.{ .{ "x/y", "x/**" }, .{ "x", null }, .{ "xy", null }, .{ "x/", null } });
    try expectMatches(&.{"*"}, &.{ .{ "top", "*" }, .{ "top/below", "*" } });
    try expectMatches(&.{ "[a-c]", "[\xfe-\xff]" }, &.{ .{ "b", "[a-c]" }, .{ "d", null }, .{ "\xff", "[\xfe-\xff]" } });
}

test "glob: a `]` first in a class and a `-` first or last are members" {
    try expectMatches(&.{"x[]a]"}, &.{ .{ "x]", "x[]a]" }, .{ "xa", "x[]a]" }, .{ "xb", null } });
    try expectMatches(&.{"x[!]a]"}, &.{ .{ "xb", "x[!]a]" }, .{ "x]", null }, .{ "xa", null } });
    try expectMatches(&.{"x[a-]"}, &.{ .{ "x-", "x[a-]" }, .{ "xa", "x[a-]" }, .{ "xb", null } });
    try expectMatches(&.{"x[-a]"}, &.{ .{ "x-", "x[-a]" }, .{ "xa", "x[-a]" }, .{ "xb", null } });
}

test "glob: a backslash makes the byte after it plain, outside a class and in it" {
    try expectMatches(&.{ "s\\*", "b\\{c,d\\}", "q\\?" }, &.{
        .{ "s*", "s\\*" },
        .{ "sx", null },
        .{ "b{c,d}", "b\\{c,d\\}" },
        .{ "bc", null },
        .{ "q?", "q\\?" },
        .{ "qx", null },
    });
    try expectMatches(&.{ "c[\\]x]", "r[\\a-\\c]", "m[a\\-c]" }, &.{
        .{ "c]", "c[\\]x]" },
        .{ "cx", "c[\\]x]" },
        .{ "c\\", null },
        .{ "rb", "r[\\a-\\c]" },
        .{ "rd", null },
        .{ "m-", "m[a\\-c]" },
        .{ "mb", null },
    });
    // A `,` or `}` a backslash makes plain does not split or end a group.
    try expectMatches(&.{"{a\\,b,c\\}}"}, &.{ .{ "a,b", "{a\\,b,c\\}}" }, .{ "c}", "{a\\,b,c\\}}" }, .{ "a", null }, .{ "b", null } });
    // In an entry with no glob byte, a backslash is a plain byte of the path.
    try expectMatches(&.{"p\\q"}, &.{ .{ "p\\q/r", "p\\q" }, .{ "pq", null } });
}

test "glob: parts of `**` may follow one another" {
    try expectMatches(&.{ "x/**/**/y", "**/**/k", "z/**/**" }, &.{
        .{ "x/y", "x/**/**/y" },
        .{ "x/a/b/y", "x/**/**/y" },
        .{ "xy", null },
        .{ "k", "**/**/k" },
        .{ "a/b/k", "**/**/k" },
        .{ "z/a", "z/**/**" },
        .{ "z", null },
    });
}

test "glob: an entry that is not a glob glob.zig reads is refused with the entry and why" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "a/{b", "ignore entry `a/{b`: a `{` with no `}`" },
        .{ "a/{b,{c}}", "ignore entry `a/{b,{c}}`: a `{` inside a `{...}` group" },
        .{ "a/[bc", "ignore entry `a/[bc`: a `[` with no `]`" },
        .{ "a[", "ignore entry `a[`: a `[` with no `]`" },
        .{ "a/[]", "ignore entry `a/[]`: a `[` with no `]`" },
        .{ "a/[!]", "ignore entry `a/[!]`: a `[` with no `]`" },
        .{ "a/[\\]", "ignore entry `a/[\\]`: a `[` with no `]`" },
        .{ "a/*\\", "ignore entry `a/*\\`: a `\\` at the end, with no byte to make plain" },
        .{ "a/[z-a]", "ignore entry `a/[z-a]`: an empty `[]` class" },
        .{ "a/b**", "ignore entry `a/b**`: `**` is a whole part of the path (`**/x`, `x/**/y`, `x/**`)" },
        .{ "**x", "ignore entry `**x`: `**` is a whole part of the path (`**/x`, `x/**/y`, `x/**`)" },
        .{ "{a,b**}", "ignore entry `{a,b**}`: `**` is a whole part of the path (`**/x`, `x/**/y`, `x/**`)" },
        .{ "a/***", "ignore entry `a/***`: `**` is a whole part of the path (`**/x`, `x/**/y`, `x/**`)" },
    };
    for (cases) |c| {
        var f: labels.Failure = .{};
        try t.expectError(error.InvalidLabel, glob.compile(a, &.{ "fine", c[0] }, &f));
        try t.expectEqualStrings(c[1], f.message);
        try t.expectEqualStrings(c[0], f.input);
        try t.expectEqual(labels.Class.bad_ignore, f.class);
    }
}

test "glob: each allocation failing in turn gives error.OutOfMemory, and then the same entries as with no failure" {
    const sets = [_][]const []const u8{
        &.{ "plain", "a/*.txt", "{out,gen}/x", "[a-c]d", "**/deep", "m/**/z", "x/**", "**" },
        &.{ "ok", "a/{b" },
        &.{"a/[]"},
        &.{ "x[]a]", "s\\*", "{a\\,b,c}", "x/**/**/y" },
    };
    for (sets) |entries| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
            var f: labels.Failure = .{};
            const got = glob.compile(failing.allocator(), entries, &f) catch |e| {
                if (e == error.OutOfMemory) continue;
                try t.expectEqual(error.InvalidLabel, e);
                break;
            };
            try t.expectEqual(entries.len, got.entries.len);
            break;
        }
    }
}
