//! docs/rules-toml.md, the schema of RULES.toml, held to the loader. The test reads the page from its data directory,
//! BUILDRULES_TEST_WORK (engine/rules_toml/BUCK), and `faultsOf` finds, one line each:
//!
//!  - a `toml` block that does not load, with the line of the block and the loader's message;
//!  - a code block of another kind, or a block never closed: the test cannot run it;
//!  - a top-level key of the schema that no block shows;
//!  - a section of .buckconfig that the loader refuses as gone or moved, with no row in the page's tables.
//!
//! `faultsOf` is a function of the text, so each rule is tested against an edited text as well as against the real page.

const std = @import("std");
const rt = @import("rules_toml.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The top-level keys of the schema.
const section_names = [_][]const u8{
    "build_file_name",
    "globals",
    "ignore",
    "execution_platforms",
    "cells",
    "external_cells",
    "cell_aliases",
    "platforms",
    "toolchains",
    "config",
    "npm",
    "platform_detectors",
};

/// The sections of .buckconfig the loader refuses by name (load.zig, `gone` and `moved`).
const buckconfig_sections = [_][]const u8{ "buck2", "http", "buck2_re_client", "repositories", "repository_aliases", "buildfile", "project" };

/// Whether `line` of a block shows the top-level key `name`: `name = ...`, `name.x = ...`, `[name]`, `[name.x]` or `[[name]]`.
fn shows(line: []const u8, comptime name: []const u8) bool {
    const forms = [_][]const u8{ name ++ " =", name ++ ".", "[" ++ name ++ "]", "[" ++ name ++ ".", "[[" ++ name ++ "]]" };
    for (forms) |f| {
        if (std.mem.startsWith(u8, line, f)) return true;
    }
    return false;
}

fn add(a: Allocator, out: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) !void {
    try out.appendSlice(a, try std.fmt.allocPrint(a, fmt, args));
    try out.append(a, '\n');
}

/// The faults of the page `text` (named `page`), one line each, in the order of the page; empty when there is none.
fn faultsOf(a: Allocator, page: []const u8, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var seen = [_]bool{false} ** section_names.len;
    var blocks: usize = 0;
    // The line a `toml` block opened on, while it is open; whether a block of another kind is open.
    var open: ?usize = null;
    var other = false;
    var body: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        if (other) {
            if (std.mem.eql(u8, line, "```")) other = false;
        } else if (open) |start| {
            if (!std.mem.eql(u8, line, "```")) {
                try body.appendSlice(a, line);
                try body.append(a, '\n');
                continue;
            }
            open = null;
            blocks += 1;
            var block_lines = std.mem.splitScalar(u8, body.items, '\n');
            while (block_lines.next()) |l| {
                inline for (section_names, 0..) |name, i| {
                    if (shows(l, name)) seen[i] = true;
                }
            }
            var refusal: rt.Refusal = .{};
            _ = rt.load(a, "RULES.toml", body.items, &refusal) catch |e| switch (e) {
                error.OutOfMemory => return e,
                error.InvalidRules => try add(a, &out, "{s}:{d}: the block does not load: {s}", .{ page, start, refusal.message }),
            };
            body.clearRetainingCapacity();
        } else if (std.mem.eql(u8, line, "```toml")) {
            open = n;
        } else if (std.mem.startsWith(u8, line, "```")) {
            try add(a, &out, "{s}:{d}: a code block of another kind than `toml`: the test cannot run it", .{ page, n });
            other = true;
        }
    }
    if (open) |start| try add(a, &out, "{s}:{d}: the block is not closed", .{ page, start });
    if (blocks == 0) try add(a, &out, "{s}: the page has no `toml` block", .{page});
    for (section_names, seen) |name, s| {
        if (!s) try add(a, &out, "{s}: no block shows `{s}`", .{ page, name });
    }
    for (buckconfig_sections) |name| {
        const row = try std.fmt.allocPrint(a, "| `[{s}]` |", .{name});
        if (std.mem.indexOf(u8, text, row) == null) try add(a, &out, "{s}: the tables of .buckconfig sections have no row for [{s}]", .{ page, name });
    }
    return out.items;
}

test "docs/rules-toml.md: every toml block loads, every top-level key has an example, every refused buckconfig section has a row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const text = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "rules-toml.md" }), 1024 * 1024);
    try t.expectEqualStrings("", try faultsOf(a, "docs/rules-toml.md", text));
}

test "docs/rules-toml.md: the sections the page names as gone or moved are the ones the loader refuses as gone or moved" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (buckconfig_sections, 0..) |name, i| {
        var refusal: rt.Refusal = .{};
        const src = try std.fmt.allocPrint(a, "[{s}]\nx = 1\n", .{name});
        try t.expectError(error.InvalidRules, rt.load(a, "RULES.toml", src, &refusal));
        try t.expectEqual(if (i < 3) rt.Class.gone_section else rt.Class.moved_section, refusal.class);
    }
}

/// A page that passes: every section shown, every buckconfig row there.
const good_page =
    \\# A page
    \\
    \\```toml
    \\build_file_name = "RULES"
    \\globals = "g.bzl"
    \\ignore = []
    \\execution_platforms = []
    \\[cells]
    \\[external_cells]
    \\[cell_aliases]
    \\[platforms]
    \\p = "root//p:p"
    \\[toolchains]
    \\[config]
    \\[npm]
    \\[[platform_detectors]]
    \\path = "."
    \\platform = "p"
    \\```
    \\
    \\| `[buck2]` | | `[http]` | | `[buck2_re_client]` | | `[repositories]` | | `[repository_aliases]` | | `[buildfile]` | | `[project]` |
    \\
;

test "faultsOf: a page with a block that does not load is named with the line of the block and the loader's message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("", try faultsOf(a, "page.md", good_page));
    // The same page with the platform's target an integer: the loader refuses the block.
    const broken = comptime blk: {
        @setEvalBranchQuota(100_000);
        const at = std.mem.indexOf(u8, good_page, "p = \"root//p:p\"").?;
        break :blk good_page[0..at] ++ "p = 1" ++ good_page[at + "p = \"root//p:p\"".len ..];
    };
    try t.expectEqualStrings(
        "page.md:3: the block does not load: RULES.toml:9: platforms.p: the value is an integer; it must be a string\n",
        try faultsOf(a, "page.md", broken),
    );
}

test "faultsOf: a block of another kind, a block never closed, a page with no block, a key with no example and a missing row are each named" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "page.md:1: a code block of another kind than `toml`: the test cannot run it\n" ++
            "page.md:3: the block is not closed\n" ++
            "page.md: the page has no `toml` block\n" ++
            "page.md: no block shows `build_file_name`\n" ++
            "page.md: no block shows `globals`\n" ++
            "page.md: no block shows `ignore`\n" ++
            "page.md: no block shows `execution_platforms`\n" ++
            "page.md: no block shows `cells`\n" ++
            "page.md: no block shows `external_cells`\n" ++
            "page.md: no block shows `cell_aliases`\n" ++
            "page.md: no block shows `platforms`\n" ++
            "page.md: no block shows `toolchains`\n" ++
            "page.md: no block shows `config`\n" ++
            "page.md: no block shows `npm`\n" ++
            "page.md: no block shows `platform_detectors`\n" ++
            "page.md: the tables of .buckconfig sections have no row for [buck2]\n" ++
            "page.md: the tables of .buckconfig sections have no row for [http]\n" ++
            "page.md: the tables of .buckconfig sections have no row for [buck2_re_client]\n" ++
            "page.md: the tables of .buckconfig sections have no row for [repositories]\n" ++
            "page.md: the tables of .buckconfig sections have no row for [repository_aliases]\n" ++
            "page.md: the tables of .buckconfig sections have no row for [buildfile]\n" ++
            "page.md: the tables of .buckconfig sections have no row for [project]\n",
        try faultsOf(a, "page.md", "```sh\n```\n```toml\n[cells]\n"),
    );
}
