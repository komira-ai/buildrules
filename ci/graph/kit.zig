//! What the two tests of ci/graph share: reading a file the test was given as `data` (the `[graph]` outputs of libraries, staged under
//! BUILDRULES_TEST_WORK), and checking the shape of the three things a library's graph holds, `graph.key`, `public.syms` and the `KGFI` file of each source.

const std = @import("std");
const t = std.testing;

/// The text of the file staged at `name` under BUILDRULES_TEST_WORK.
pub fn read(a: std.mem.Allocator, name: []const u8) ![]u8 {
    const work = std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK") catch |e| {
        std.debug.print("BUILDRULES_TEST_WORK is not in the environment (the zig_test's data)\n", .{});
        return e;
    };
    const path = try std.fs.path.join(a, &.{ work, name });
    return std.fs.cwd().readFileAlloc(a, path, 1 << 20);
}

/// The lowercase hex of the SHA-256 of `bytes`.
pub fn sha256Hex(a: std.mem.Allocator, bytes: []const u8) ![]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return a.dupe(u8, &std.fmt.bytesToHex(digest, .lower));
}

/// The lines of a text that ends with a line feed, without it.
pub fn lines(a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    try t.expect(text.len > 0 and text[text.len - 1] == '\n');
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text[0 .. text.len - 1], '\n');
    while (it.next()) |line| try list.append(a, line);
    return list.items;
}

/// A `graph.key` read and checked: the header, the indexer line, at least one `src` line, the `doc` line and the `key` line, which is the SHA-256 of every byte above it.
pub fn parseKey(a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    const all = try lines(a, text);
    try t.expect(all.len >= 5);
    try t.expectEqualStrings("graph.key 1", all[0]);
    try t.expect(std.mem.startsWith(u8, all[1], "indexer "));
    try t.expect(std.mem.startsWith(u8, all[2], "src "));
    try t.expect(std.mem.startsWith(u8, all[all.len - 2], "doc "));
    const last = all[all.len - 1];
    const above = text[0 .. text.len - last.len - 1];
    const want = try std.fmt.allocPrint(a, "key {s}", .{try sha256Hex(a, above)});
    try t.expectEqualStrings(want, last);
    return all;
}

/// The names of the `src <sha256> <name>` lines of a parsed key.
pub fn sourceNames(a: std.mem.Allocator, key: []const []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    for (key) |line| {
        if (!std.mem.startsWith(u8, line, "src ")) continue;
        const rest = line["src ".len..];
        const space = std.mem.indexOfScalar(u8, rest, ' ') orelse return error.SrcLineWithoutName;
        try list.append(a, rest[space + 1 ..]);
    }
    return list.items;
}

/// `public.syms` text checked: the header line, then symbols that start `buildrules . ` in strictly increasing bytewise order. Returns the symbols.
pub fn parseSyms(a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    const all = try lines(a, text);
    try t.expectEqualStrings("public.syms 1", all[0]);
    for (all[1..], 0..) |symbol, i| {
        try t.expect(std.mem.startsWith(u8, symbol, "buildrules . "));
        if (i > 0) try t.expect(std.mem.order(u8, all[i], symbol) == .lt);
    }
    return all[1..];
}

/// Some symbol of `symbols` ends with `suffix`.
pub fn expectSymbolEnding(symbols: []const []const u8, suffix: []const u8) !void {
    for (symbols) |symbol| {
        if (std.mem.endsWith(u8, symbol, suffix)) return;
    }
    std.debug.print("no public symbol ends with {s}; the symbols are:\n", .{suffix});
    for (symbols) |symbol| std.debug.print("  {s}\n", .{symbol});
    return error.TestExpectedEqual;
}

/// No symbol of `symbols` holds `text`.
pub fn expectNoSymbolHolding(symbols: []const []const u8, text: []const u8) !void {
    for (symbols) |symbol| {
        if (std.mem.indexOf(u8, symbol, text) != null) {
            std.debug.print("the public symbol {s} holds {s}\n", .{ symbol, text });
            return error.TestUnexpectedResult;
        }
    }
}

/// What a library's `[graph]` is, staged at `<dir>/files` (its default output), `<dir>/public.syms` and `<dir>/graph.key`: the key is well formed, each source it names has
/// its `KGFI` file under `files/`, and `public.syms` is well formed. Returns the public symbols.
pub fn expectGraph(a: std.mem.Allocator, dir: []const u8) ![]const []const u8 {
    const key = try parseKey(a, try read(a, try std.fs.path.join(a, &.{ dir, "graph.key" })));
    const names = try sourceNames(a, key);
    try t.expect(names.len > 0);
    for (names) |name| {
        const object = try std.fmt.allocPrint(a, "{s}/files/{s}.kgfi", .{ dir, name });
        const bytes = read(a, object) catch |e| {
            std.debug.print("{s} is not in the graph's files: {s}\n", .{ object, @errorName(e) });
            return e;
        };
        try t.expect(std.mem.startsWith(u8, bytes, "KGFI\x01"));
    }
    return parseSyms(a, try read(a, try std.fs.path.join(a, &.{ dir, "public.syms" })));
}
