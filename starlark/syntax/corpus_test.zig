//! starlark-rust's corpus of real-world Starlark (starlark_syntax/testcases/parse, vendored at `parse/` of the work directory; the files
//! not copied are listed in starlark/conformance/excluded_syntax.tsv): every file parses in the `bzl` dialect, and a file with one token
//! changed does not: its first opening bracket or `=` made a `)`, which has no place where no bracket is open.

const std = @import("std");
const syntax = @import("starlark_syntax");

const Corpus = struct { dir: std.fs.Dir, names: []const []const u8 };

/// The `.star` files of the corpus, sorted by name.
fn corpus(a: std.mem.Allocator) !Corpus {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const dir = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "parse" }), .{ .iterate = true });
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |e| {
        if (std.mem.endsWith(u8, e.name, ".star")) try names.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    return .{ .dir = dir, .names = names.items };
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

test "every corpus file parses in the bzl dialect" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try corpus(a);
    try std.testing.expect(c.names.len > 0);
    var failed: usize = 0;
    for (c.names) |name| {
        const src = try c.dir.readFileAlloc(a, name, 1 << 24);
        switch (try syntax.parser.parse(a, src, syntax.dialect.Dialect.bzl)) {
            .module => {},
            .failure => |f| {
                failed += 1;
                std.debug.print("{s}:{d}: {s}\n", .{ name, f.begin, f.message });
            },
        }
    }
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "every corpus file with its first (, [, { or = changed to ) fails at that token" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try corpus(a);
    for (c.names) |name| {
        const src = try c.dir.readFileAlloc(a, name, 1 << 24);
        const at = try firstOpening(a, src) orelse {
            std.debug.print("{s}: no (, [, {{ or = token to change\n", .{name});
            return error.TestUnexpectedResult;
        };
        const changed = try a.dupe(u8, src);
        changed[at] = ')';
        // No bracket is open before the first opening one, so a `)` there has no place in the grammar: the parse stops at it.
        switch (try syntax.parser.parse(a, changed, syntax.dialect.Dialect.bzl)) {
            .module => {
                std.debug.print("{s}: parses with byte {d} changed to )\n", .{ name, at });
                return error.TestUnexpectedResult;
            },
            .failure => |f| {
                try std.testing.expectEqual(at, f.begin);
                try std.testing.expect(std.mem.startsWith(u8, f.message, "Parse error: unexpected symbol ')', expected "));
            },
        }
    }
}

/// The offset of the first `(`, `[`, `{` or `=` token of `src` (not one in a string or a comment).
fn firstOpening(a: std.mem.Allocator, src: []const u8) !?usize {
    const tokens = switch (try syntax.listing.lexAll(a, src)) {
        .tokens => |t| t,
        .failure => return null,
    };
    for (tokens) |t| {
        if (t.token != .symbol) continue;
        switch (t.token.symbol) {
            .opening_round, .opening_square, .opening_curly, .equal => return t.begin,
            else => {},
        }
    }
    return null;
}
