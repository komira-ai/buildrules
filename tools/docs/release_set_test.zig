// SPDX-License-Identifier: Apache-2.0
//! //tools/docs:release_set_lists_every_docs_tool: every docs tool that is a program ships in the release, for every release target.
//!
//! A docs tool ships when it is a program: the first table of tools/docs/README.md names it in a row whose last cell is its directory,
//! `tools/docs/<tool>/` (a planned tool's row says "(not added yet)" after it, a tool that is a library so far "(no program yet)", and a
//! program that is not built for every release target yet "(not in a release yet)"). Three lists
//! must then name the same tools: those rows, the release tool's set (`docs.tools`,
//! tools/release/docs.zig, what `release package-docs` packages and the release checks), and the tools //cli:release_binaries holds beside
//! `buildrules` in the directory of each release target (tools/docs/release.bzl, `DOCS_TOOLS`). Each file there must also have the file header
//! of its target (binhdr). The browser modules (tools/docs/browser, whose row says "(browser modules)" after its directory) ship too, the same for
//! every target: `release_binaries/browser/` (tools/docs/release.bzl, `DOCS_BROWSER`) must hold exactly the files of the release tool's
//! `docs.browser`, none empty. The test gets the README and that directory in its writable directory BUILDRULES_TEST_WORK (`data` in the BUCK
//! file).
const std = @import("std");
const docs = @import("docs");
const binhdr = @import("binhdr");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The marks after a directory that say the tool is not a program that ships for each target: nothing is there, a library alone, a program not
/// built for every release target yet, or browser modules (checked against `docs.browser`, not as programs).
const not_programs = [_][]const u8{ "(not added yet)", "(no program yet)", "(not in a release yet)", "(browser modules)" };
const prefix = "`tools/docs/";

/// Why a README row cannot be read, or which tools its table says exist, in the order of the table.
pub const Readme = union(enum) { tools: []const []const u8, bad: []const u8 };

/// The tools the first table of tools/docs/README.md says are programs, in its order. A row of the table is a line that starts with `| `; its
/// first cell is the tool, its last the directory. The table is the first run of lines that start with `|`: the first such line, the header,
/// is skipped, the separator row (`|---|`) does not start with `| `, and the first line after the run ends it (the README's later tables are of
/// codes, not tools). A last cell that is neither `` `tools/docs/<tool>/` `` nor that followed by a space and one of `not_programs`, or a
/// directory that is not the tool's own, is `bad`: the table is the list this test holds the release to, so a row it cannot read is not
/// passed over.
pub fn readmeTools(a: Allocator, text: []const u8) Allocator.Error!Readme {
    var out = std.ArrayList([]const u8).empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var header_seen = false;
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "|")) {
            if (header_seen) break;
            continue;
        }
        if (!std.mem.startsWith(u8, line, "| ")) continue;
        if (!header_seen) {
            header_seen = true;
            continue;
        }
        var cells = std.ArrayList([]const u8).empty;
        var it = std.mem.splitScalar(u8, std.mem.trim(u8, line, " "), '|');
        while (it.next()) |c| try cells.append(a, std.mem.trim(u8, c, " "));
        // `| a | b | c |` splits into "", "a", "b", "c", "".
        if (cells.items.len < 4) return .{ .bad = try std.fmt.allocPrint(a, "a row of fewer than two cells: {s}", .{line}) };
        const tool = cells.items[1];
        var dir = cells.items[cells.items.len - 2];
        var is_program = true;
        for (not_programs) |mark| {
            if (dir.len > mark.len and std.mem.endsWith(u8, dir, mark) and dir[dir.len - mark.len - 1] == ' ') {
                dir = dir[0 .. dir.len - mark.len - 1];
                is_program = false;
            }
        }
        const want = try std.fmt.allocPrint(a, prefix ++ "{s}/`", .{tool});
        if (!std.mem.eql(u8, dir, want)) return .{ .bad = try std.fmt.allocPrint(a, "the row of {s} names the directory {s}, not {s}", .{ tool, dir, want }) };
        if (is_program) try out.append(a, tool);
    }
    if (!header_seen) return .{ .bad = "no table" };
    return .{ .tools = out.items };
}

fn contains(list: []const []const u8, x: []const u8) bool {
    for (list) |y| {
        if (std.mem.eql(u8, x, y)) return true;
    }
    return false;
}

/// The first difference between the tools the README says exist, the release tool's set and the tools of one target's directory, as a sentence;
/// null when the three name the same tools.
pub fn difference(a: Allocator, readme: []const []const u8, set: []const []const u8, dir: []const []const u8, target: []const u8) Allocator.Error!?[]const u8 {
    for (readme) |tool| {
        if (!contains(set, tool)) return try std.fmt.allocPrint(a, "{s} is a program (tools/docs/README.md) but is not in the release set (tools/release/docs.zig `tools`)", .{tool});
        if (!contains(dir, tool)) return try std.fmt.allocPrint(a, "{s} is a program (tools/docs/README.md) but release_binaries/{s} has no {s} (tools/docs/release.bzl `DOCS_TOOLS`)", .{ tool, target, tool });
    }
    for (set) |tool| {
        if (!contains(readme, tool)) return try std.fmt.allocPrint(a, "{s} is in the release set but tools/docs/README.md does not list it as a program", .{tool});
    }
    for (dir) |tool| {
        if (!contains(readme, tool)) return try std.fmt.allocPrint(a, "release_binaries/{s}/{s} is not a docs tool tools/docs/README.md lists as a program", .{ target, tool });
    }
    return null;
}

/// A file of `release_binaries/browser/`: its name and size.
pub const Held = struct { name: []const u8, size: usize };

/// The first difference between the browser modules of the release set and the files of `release_binaries/browser/`, as a sentence; null when
/// the directory holds each module of the set, none empty, and nothing else.
pub fn browserDifference(a: Allocator, set: []const []const u8, held: []const Held) Allocator.Error!?[]const u8 {
    for (set) |file| {
        const h = for (held) |x| {
            if (std.mem.eql(u8, x.name, file)) break x;
        } else return try std.fmt.allocPrint(a, "{s} is a browser module of the release set (tools/release/docs.zig `browser`) but release_binaries/browser has no {s} (tools/docs/release.bzl `DOCS_BROWSER`)", .{ file, file });
        if (h.size == 0) return try std.fmt.allocPrint(a, "release_binaries/browser/{s} is empty", .{file});
    }
    for (held) |x| {
        if (!contains(set, x.name)) return try std.fmt.allocPrint(a, "release_binaries/browser/{s} is not a browser module of the release set (tools/release/docs.zig `browser`)", .{x.name});
    }
    return null;
}

fn work(a: Allocator, parts: []const []const u8) ![]u8 {
    const root = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const all = try std.mem.concat(a, []const u8, &.{ &.{root}, parts });
    return std.fs.path.join(a, all);
}

test "release_set_lists_every_docs_tool" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.fs.cwd().readFileAlloc(a, try work(a, &.{"README.md"}), 1 << 20);
    const readme = switch (try readmeTools(a, text)) {
        .tools => |x| x,
        .bad => |why| {
            std.debug.print("tools/docs/README.md: {s}\n", .{why});
            return error.BadReadme;
        },
    };
    try t.expect(readme.len > 0);
    for (binhdr.targets) |target| {
        var dir = try std.fs.cwd().openDir(try work(a, &.{ "release_binaries", target }), .{ .iterate = true });
        defer dir.close();
        var held = std.ArrayList([]const u8).empty;
        var it = dir.iterate();
        while (try it.next()) |e| {
            if (std.mem.eql(u8, e.name, "buildrules")) continue;
            try held.append(a, try a.dupe(u8, e.name));
            const bytes = try dir.readFileAlloc(a, e.name, 1 << 28);
            if (binhdr.problem(bytes, target)) |why| {
                std.debug.print("release_binaries/{s}/{s}: {s}\n", .{ target, e.name, why });
                return error.WrongHeader;
            }
        }
        if (try difference(a, readme, &docs.tools, held.items, target)) |why| {
            std.debug.print("{s}\n", .{why});
            return error.ReleaseSetIncomplete;
        }
    }
    var dir = try std.fs.cwd().openDir(try work(a, &.{ "release_binaries", "browser" }), .{ .iterate = true });
    defer dir.close();
    var held = std.ArrayList(Held).empty;
    var it = dir.iterate();
    while (try it.next()) |e| try held.append(a, .{ .name = try a.dupe(u8, e.name), .size = @intCast((try dir.statFile(e.name)).size) });
    if (try browserDifference(a, &docs.browser, held.items)) |why| {
        std.debug.print("{s}\n", .{why});
        return error.ReleaseSetIncomplete;
    }
}

const table =
    \\# tools
    \\
    \\| tool | what it does | where it lives |
    \\|---|---|---|
    \\| docblocks | checks | `tools/docs/docblocks/` |
    \\| docsite | Now: a program. | `tools/docs/docsite/` (not in a release yet) |
    \\| protodoc | Now: a library. | `tools/docs/protodoc/` (no program yet) |
    \\| protomcp | Planned: the MCP server. | `tools/docs/protomcp/` (not added yet) |
    \\| browser | Now: the scripts a page runs. | `tools/docs/browser/` (browser modules) |
    \\
    \\| code | refused |
    \\|---|---|
    \\| `toml-dup` | a key defined twice |
    \\
;

test "readmeTools: a program's row is a tool; a planned row, a library's row, a program not in a release yet, browser modules and a later table are not; the header and separator are skipped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try readmeTools(arena.allocator(), table);
    try t.expectEqual(@as(usize, 1), got.tools.len);
    try t.expectEqualStrings("docblocks", got.tools[0]);
}

test "readmeTools: a row whose directory is not the tool's, a mark not after a space or with no directory, a row of one cell, or no table is bad" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wrong = try readmeTools(a, "| tool | x | where |\n|---|---|---|\n| docsite | x | `tools/docs/docblocks/` |\n");
    try t.expectEqualStrings("the row of docsite names the directory `tools/docs/docblocks/`, not `tools/docs/docsite/`", wrong.bad);
    const unmarked = try readmeTools(a, "| tool | x | where |\n|---|---|---|\n| docsite | x | `tools/docs/docsite/` (planned) |\n");
    try t.expectEqualStrings("the row of docsite names the directory `tools/docs/docsite/` (planned), not `tools/docs/docsite/`", unmarked.bad);
    const glued = try readmeTools(a, "| tool | x | where |\n|---|---|---|\n| protodoc | x | `tools/docs/protodoc/`(no program yet) |\n");
    try t.expectEqualStrings("the row of protodoc names the directory `tools/docs/protodoc/`(no program yet), not `tools/docs/protodoc/`", glued.bad);
    const mark_alone = try readmeTools(a, "| tool | x | where |\n|---|---|---|\n| protodoc | x | (no program yet) |\n");
    try t.expectEqualStrings("the row of protodoc names the directory (no program yet), not `tools/docs/protodoc/`", mark_alone.bad);
    const short = try readmeTools(a, "| tool | x |\n| a |\n");
    try t.expectEqualStrings("a row of fewer than two cells: | a |", short.bad);
    try t.expectEqualStrings("no table", (try readmeTools(a, "no table here\n")).bad);
}

test "difference: a tool missing from the set, from a target's directory, or extra in either is named; the same three lists are none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one: []const []const u8 = &.{"docblocks"};
    const two: []const []const u8 = &.{ "docblocks", "docsite" };
    const none: []const []const u8 = &.{};
    try t.expectEqual(@as(?[]const u8, null), try difference(a, one, one, one, "linux-x86_64"));
    try t.expectEqualStrings(
        "docsite is a program (tools/docs/README.md) but is not in the release set (tools/release/docs.zig `tools`)",
        (try difference(a, two, one, two, "linux-x86_64")).?,
    );
    try t.expectEqualStrings(
        "docsite is a program (tools/docs/README.md) but release_binaries/macos-arm64 has no docsite (tools/docs/release.bzl `DOCS_TOOLS`)",
        (try difference(a, two, two, one, "macos-arm64")).?,
    );
    try t.expectEqualStrings(
        "docsite is in the release set but tools/docs/README.md does not list it as a program",
        (try difference(a, one, two, one, "linux-x86_64")).?,
    );
    try t.expectEqualStrings(
        "release_binaries/linux-aarch64/docsite is not a docs tool tools/docs/README.md lists as a program",
        (try difference(a, one, one, two, "linux-aarch64")).?,
    );
    try t.expectEqualStrings(
        "docblocks is a program (tools/docs/README.md) but is not in the release set (tools/release/docs.zig `tools`)",
        (try difference(a, one, none, one, "linux-x86_64")).?,
    );
}

test "the release set of the release tool is the set the README's table names today" {
    // The real lists, without the build's directory: the release tool's set against the table, so a tool added to one alone is red here too.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.fs.cwd().readFileAlloc(a, try work(a, &.{"README.md"}), 1 << 20);
    const readme = (try readmeTools(a, text)).tools;
    try t.expectEqual(@as(?[]const u8, null), try difference(a, readme, &docs.tools, readme, "any"));
}

test "browserDifference: a module missing from the directory, an empty one, or a file the set does not name is named; the same files are none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set: []const []const u8 = &.{ "copy.js", "docs-menu.js" };
    try t.expectEqual(@as(?[]const u8, null), try browserDifference(a, set, &.{ .{ .name = "docs-menu.js", .size = 9 }, .{ .name = "copy.js", .size = 1 } }));
    try t.expectEqualStrings(
        "docs-menu.js is a browser module of the release set (tools/release/docs.zig `browser`) but release_binaries/browser has no docs-menu.js (tools/docs/release.bzl `DOCS_BROWSER`)",
        (try browserDifference(a, set, &.{.{ .name = "copy.js", .size = 1 }})).?,
    );
    try t.expectEqualStrings(
        "release_binaries/browser/copy.js is empty",
        (try browserDifference(a, set, &.{ .{ .name = "copy.js", .size = 0 }, .{ .name = "docs-menu.js", .size = 9 } })).?,
    );
    try t.expectEqualStrings(
        "release_binaries/browser/tabs.js is not a browser module of the release set (tools/release/docs.zig `browser`)",
        (try browserDifference(a, set, &.{ .{ .name = "copy.js", .size = 1 }, .{ .name = "docs-menu.js", .size = 9 }, .{ .name = "tabs.js", .size = 3 } })).?,
    );
    try t.expectEqualStrings(
        "copy.js is a browser module of the release set (tools/release/docs.zig `browser`) but release_binaries/browser has no copy.js (tools/docs/release.bzl `DOCS_BROWSER`)",
        (try browserDifference(a, set, &.{})).?,
    );
}
