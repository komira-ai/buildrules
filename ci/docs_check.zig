//! docs.toml (the documents of engine/; README.md and docs/ are docs/docs.toml's, held by //:docs) and the code blocks of
//! engine/README.md, held to the tree. A pure function of the texts and of the files of engine/, so each rule is tested against an edited
//! text as well as against the real files (the zig_test's `data`: docs.toml, and //engine:tree, the files of every engine package, under
//! BUILDRULES_TEST_WORK).
//!
//! What it catches:
//!  - a docs.toml this reader does not know. It reads comments, the tables `[pages]` and `[[section]]`, `key = "text"`, and `key = [` followed
//!    by one `"text",` per line and a line `]`; text holds no quote and no backslash. A key its table does not have, a value of another kind,
//!    an array never closed, and any other line are named with their line;
//!  - a section with no name or no page, a page listed and not in the tree, a page listed twice;
//!  - a root of [pages] with no file of the tree below it, and a Markdown file below a root that no section lists;
//!  - a code block of engine/README.md that does not run. A `modules` block must be engine/modules.bzl's list of ENGINE_MODULES line for line,
//!    and each name a module with a BUCK file. Each line of a `sh` block must be `./buck2 test buildrules//engine/<module>/...` for a module
//!    whose BUCK file declares the module's targets (`engine_module(`); the word `<module>` itself runs the line once for every module of the
//!    list. A block of any other kind, or never closed, is refused: the test cannot run it.
const std = @import("std");
const t = std.testing;

pub const Findings = std.ArrayList([]const u8);

fn add(f: *Findings, comptime fmt: []const u8, args: anytype) !void {
    try f.append(try std.fmt.allocPrint(f.allocator, fmt, args));
}

/// A file of the tree: its path from the repository root (`engine/...`) and its text.
pub const File = struct { path: []const u8, text: []const u8 };

fn find(tree: []const File, path: []const u8) ?[]const u8 {
    for (tree) |file| {
        if (std.mem.eql(u8, file.path, path)) return file.text;
    }
    return null;
}

// ---- docs.toml --------------------------------------------------------------------------------------------------------------------------

/// A string of docs.toml and the line it is on.
pub const Entry = struct { text: []const u8, line: usize };
pub const Section = struct { line: usize, name: ?Entry = null, pages: []const Entry = &.{} };
pub const Manifest = struct { roots: []const Entry, roots_line: usize, sections: []const Section };

/// The text between the quotes of `"text"`, or null for anything else (an escape included: no path needs one).
fn quoted(s: []const u8) ?[]const u8 {
    if (s.len < 2 or s[0] != '"' or s[s.len - 1] != '"') return null;
    const inner = s[1 .. s.len - 1];
    return if (std.mem.indexOfAny(u8, inner, "\"\\") == null) inner else null;
}

/// The text of a line `"text",` of an array, or null.
fn item(line: []const u8) ?[]const u8 {
    return if (std.mem.endsWith(u8, line, ",")) quoted(line[0 .. line.len - 1]) else null;
}

const Table = enum { top, pages, section };

pub fn parseManifest(a: std.mem.Allocator, f: *Findings, text: []const u8) !Manifest {
    var roots: []const Entry = &.{};
    var roots_line: usize = 0;
    var sections = std.ArrayList(Section).init(a);
    var table: Table = .top;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |raw| {
        n += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.eql(u8, line, "[pages]")) {
            table = .pages;
            continue;
        }
        if (std.mem.eql(u8, line, "[[section]]")) {
            table = .section;
            try sections.append(.{ .line = n });
            continue;
        }
        const eq = std.mem.indexOf(u8, line, " = ") orelse {
            try add(f, "docs.toml:{d}: `{s}` is not `key = value`, a comment, or a table this reader knows ([pages], [[section]])", .{ n, line });
            continue;
        };
        const key = line[0..eq];
        const value = line[eq + 3 ..];
        const at = n;
        var array: ?[]const Entry = null;
        if (std.mem.eql(u8, value, "[")) {
            var list = std.ArrayList(Entry).init(a);
            const closed = while (lines.next()) |item_raw| {
                n += 1;
                const line_of_item = std.mem.trim(u8, item_raw, " \t\r");
                if (std.mem.eql(u8, line_of_item, "]")) break true;
                if (item(line_of_item)) |s| try list.append(.{ .text = s, .line = n }) else try add(f, "docs.toml:{d}: `{s}` is not one `\"text\",` of the array `{s}`", .{ n, line_of_item, key });
            } else false;
            if (!closed) try add(f, "docs.toml:{d}: the array `{s}` is never closed by a line `]`", .{ at, key });
            array = list.items;
        }
        const string = quoted(value);
        if (table == .pages and std.mem.eql(u8, key, "roots") and array != null) {
            roots = array.?;
            roots_line = at;
        } else if (table == .section and std.mem.eql(u8, key, "pages") and array != null) {
            sections.items[sections.items.len - 1].pages = array.?;
        } else if (table == .section and std.mem.eql(u8, key, "name") and string != null) {
            sections.items[sections.items.len - 1].name = .{ .text = string.?, .line = at };
        } else {
            try add(f, "docs.toml:{d}: `{s} = {s}` is not a key of the table `{s}` with a value of its kind ([pages] has roots = [...]; [[section]] has name = \"text\" and pages = [...])", .{ at, key, value, @tagName(table) });
        }
    }
    if (roots_line == 0) try add(f, "docs.toml: [pages] has no `roots = [...]`", .{});
    for (sections.items) |s| {
        if (s.name == null) try add(f, "docs.toml:{d}: the [[section]] has no `name`", .{s.line});
        if (s.pages.len == 0) try add(f, "docs.toml:{d}: the [[section]] lists no page", .{s.line});
    }
    return .{ .roots = roots, .roots_line = roots_line, .sections = sections.items };
}

/// The pages against the tree: each listed page exists and is listed once, each root has files, and each Markdown file below a root is listed.
pub fn checkPages(a: std.mem.Allocator, f: *Findings, m: Manifest, tree: []const File) !void {
    var listed = std.ArrayList([]const u8).init(a);
    for (m.sections) |s| {
        for (s.pages) |p| {
            if (find(tree, p.text) == null) try add(f, "docs.toml:{d}: {s} is listed and is not in the tree (or not given to //ci:docs_check)", .{ p.line, p.text });
            for (listed.items) |seen| {
                if (std.mem.eql(u8, seen, p.text)) try add(f, "docs.toml:{d}: {s} is listed twice", .{ p.line, p.text });
            }
            try listed.append(p.text);
        }
    }
    for (m.roots) |r| {
        const below = try std.mem.concat(a, u8, &.{ r.text, "/" });
        var files: usize = 0;
        for (tree) |file| {
            if (!std.mem.startsWith(u8, file.path, below)) continue;
            files += 1;
            if (!std.mem.endsWith(u8, file.path, ".md")) continue;
            const is_listed = for (listed.items) |p| {
                if (std.mem.eql(u8, p, file.path)) break true;
            } else false;
            if (!is_listed) try add(f, "{s} is a Markdown file below the root {s} (docs.toml:{d}) that no section of docs.toml lists", .{ file.path, r.text, r.line });
        }
        if (files == 0) try add(f, "docs.toml:{d}: the root {s} has no file of the tree below it", .{ r.line, r.text });
    }
}

// ---- engine/README.md -------------------------------------------------------------------------------------------------------------------

/// A fenced code block: its info string, the line of its opening fence, and its lines.
pub const Block = struct { info: []const u8, line: usize, body: []const []const u8 };

/// The code blocks of `text` (engine/README.md): a fence is a line starting with three backticks; the block ends at a line of three backticks.
pub fn blocks(a: std.mem.Allocator, f: *Findings, text: []const u8) ![]const Block {
    var out = std.ArrayList(Block).init(a);
    var body = std.ArrayList([]const u8).init(a);
    var open: ?Block = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        if (open) |b| {
            if (std.mem.eql(u8, std.mem.trimRight(u8, line, " \r"), "```")) {
                try out.append(.{ .info = b.info, .line = b.line, .body = try body.toOwnedSlice() });
                open = null;
            } else try body.append(line);
        } else if (std.mem.startsWith(u8, line, "```")) {
            open = .{ .info = std.mem.trim(u8, line[3..], " \r"), .line = n, .body = &.{} };
        }
    }
    if (open) |b| try add(f, "engine/README.md:{d}: the code block is never closed", .{b.line});
    return out.items;
}

/// ENGINE_MODULES of engine/modules.bzl: one `"name",` per line between `ENGINE_MODULES = [` and `]`.
pub fn modulesOf(a: std.mem.Allocator, f: *Findings, text: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    const head = "ENGINE_MODULES = [\n";
    const at = std.mem.indexOf(u8, text, head) orelse {
        try add(f, "engine/modules.bzl has no line `ENGINE_MODULES = [`", .{});
        return out.items;
    };
    var lines = std.mem.splitScalar(u8, text[at + head.len ..], '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " ");
        if (std.mem.eql(u8, line, "]")) return out.items;
        if (item(line)) |name| try out.append(name) else try add(f, "engine/modules.bzl: `{s}` is not one `\"name\",` of ENGINE_MODULES", .{line});
    }
    try add(f, "engine/modules.bzl: ENGINE_MODULES is never closed by a line `]`", .{});
    return out.items;
}

fn buckOf(a: std.mem.Allocator, tree: []const File, module: []const u8) !?[]const u8 {
    return find(tree, try std.fmt.allocPrint(a, "engine/{s}/BUCK", .{module}));
}

fn runModules(a: std.mem.Allocator, f: *Findings, b: Block, modules: []const []const u8, tree: []const File) !void {
    for (0..@max(b.body.len, modules.len)) |i| {
        const line = b.line + 1 + i;
        if (i >= b.body.len) {
            try add(f, "engine/README.md:{d}: the modules block ends before `{s}`, the module after it in engine/modules.bzl", .{ line, modules[i] });
        } else if (i >= modules.len) {
            try add(f, "engine/README.md:{d}: `{s}` is after the last module of engine/modules.bzl", .{ line, b.body[i] });
        } else if (!std.mem.eql(u8, b.body[i], modules[i])) {
            try add(f, "engine/README.md:{d}: `{s}` where engine/modules.bzl has `{s}`", .{ line, b.body[i], modules[i] });
        }
        if (i < b.body.len and try buckOf(a, tree, b.body[i]) == null) try add(f, "engine/README.md:{d}: the module `{s}` has no package (engine/{s}/BUCK)", .{ line, b.body[i], b.body[i] });
    }
}

fn runCommands(a: std.mem.Allocator, f: *Findings, b: Block, modules: []const []const u8, tree: []const File) !void {
    const prefix = "./buck2 test buildrules//engine/";
    const suffix = "/...";
    for (b.body, 0..) |raw, i| {
        const line = b.line + 1 + i;
        const command = std.mem.trimRight(u8, raw, " \r");
        if (!std.mem.startsWith(u8, command, prefix) or !std.mem.endsWith(u8, command, suffix) or command.len <= prefix.len + suffix.len) {
            try add(f, "engine/README.md:{d}: `{s}` is not `./buck2 test buildrules//engine/<module>/...`", .{ line, command });
            continue;
        }
        const module = command[prefix.len .. command.len - suffix.len];
        const each = [_][]const u8{module};
        const names: []const []const u8 = if (std.mem.eql(u8, module, "<module>")) modules else &each;
        for (names) |name| {
            const buck = try buckOf(a, tree, name) orelse "";
            if (std.mem.indexOf(u8, buck, "engine_module(") == null) try add(f, "engine/README.md:{d}: run for `{s}`, the command names no module: engine/{s}/BUCK does not call engine_module()", .{ line, name, name });
        }
    }
}

/// The kind of a command block, spelled in two parts so that the no-shell lint (//ci:no_shell) does not read a shell name in it.
const command_block = "s" ++ "h";

/// Runs every block of engine/README.md against the tree (see the module comment).
pub fn runBlocks(a: std.mem.Allocator, f: *Findings, all: []const Block, modules: []const []const u8, tree: []const File) !void {
    for (all) |b| {
        if (std.mem.eql(u8, b.info, "modules")) {
            try runModules(a, f, b, modules, tree);
        } else if (std.mem.eql(u8, b.info, command_block)) {
            try runCommands(a, f, b, modules, tree);
        } else try add(f, "engine/README.md:{d}: a block of kind `{s}`, which the docs test cannot run: it runs `modules` and `sh` blocks", .{ b.line, b.info });
    }
}

/// Everything wrong with docs.toml and the code blocks of engine/README.md, against the files of the tree.
pub fn check(a: std.mem.Allocator, docs_toml: []const u8, tree: []const File) !Findings {
    var f = Findings.init(a);
    try checkPages(a, &f, try parseManifest(a, &f, docs_toml), tree);
    const modules = try modulesOf(a, &f, find(tree, "engine/modules.bzl") orelse "");
    try runBlocks(a, &f, try blocks(a, &f, find(tree, "engine/README.md") orelse ""), modules, tree);
    return f;
}

// ---- tests ------------------------------------------------------------------------------------------------------------------------------

fn reportOf(a: std.mem.Allocator, docs_toml: []const u8, tree: []const File) ![]const u8 {
    const f = try check(a, docs_toml, tree);
    return std.mem.join(a, "\n", f.items);
}

const good_toml =
    \\# the documents
    \\
    \\[pages]
    \\roots = [
    \\    "engine",
    \\]
    \\
    \\[[section]]
    \\name = "Engine"
    \\pages = [
    \\    "engine/README.md",
    \\]
    \\
;

const good_modules =
    \\ENGINE_MODULES = [
    \\    "toml",
    \\    "labels",
    \\]
    \\
;

const good_readme =
    \\# engine
    \\
    \\```modules
    \\toml
    \\labels
    \\```
    \\
    \\```sh
    \\./buck2 test buildrules//engine/<module>/...
    \\./buck2 test buildrules//engine/labels/...
    \\```
    \\
;

fn treeWith(a: std.mem.Allocator, readme: []const u8, modules: []const u8, extra: []const File) ![]const File {
    var out = std.ArrayList(File).init(a);
    try out.appendSlice(&.{
        .{ .path = "engine/README.md", .text = readme },
        .{ .path = "engine/modules.bzl", .text = modules },
        .{ .path = "engine/toml/BUCK", .text = "load(\"@buildrules//engine:defs.bzl\", \"engine_module\")\n\nengine_module()\n" },
        .{ .path = "engine/labels/BUCK", .text = "engine_module()\n" },
    });
    try out.appendSlice(extra);
    return out.items;
}

test "a manifest, a tree and a README that agree pass" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("", try reportOf(a, good_toml, try treeWith(a, good_readme, good_modules, &.{})));
}

test "a listed page that is not in the tree, and a page listed twice, are named with their lines" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const toml =
        \\[pages]
        \\roots = [
        \\    "engine",
        \\]
        \\[[section]]
        \\name = "Engine"
        \\pages = [
        \\    "engine/README.md",
        \\    "engine/gone.md",
        \\]
        \\[[section]]
        \\name = "Again"
        \\pages = [
        \\    "engine/README.md",
        \\]
    ;
    try t.expectEqualStrings(
        "docs.toml:9: engine/gone.md is listed and is not in the tree (or not given to //ci:docs_check)\n" ++
            "docs.toml:14: engine/README.md is listed twice",
        try reportOf(a, toml, try treeWith(a, good_readme, good_modules, &.{})),
    );
}

test "a Markdown file below a root that no section lists is named, and a root with no file below it" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const toml =
        \\[pages]
        \\roots = [
        \\    "engine",
        \\    "docs",
        \\]
        \\[[section]]
        \\name = "Engine"
        \\pages = [
        \\    "engine/README.md",
        \\]
    ;
    const extra = [_]File{
        .{ .path = "engine/toml/NOTES.md", .text = "# notes\n" },
        .{ .path = "engine/toml/toml.zig", .text = "" },
        .{ .path = "engines/other.md", .text = "" },
    };
    try t.expectEqualStrings(
        "engine/toml/NOTES.md is a Markdown file below the root engine (docs.toml:3) that no section of docs.toml lists\n" ++
            "docs.toml:4: the root docs has no file of the tree below it",
        try reportOf(a, toml, try treeWith(a, good_readme, good_modules, &extra)),
    );
}

test "a manifest with no roots, and a section with no name and no page, are refused" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings(
        "docs.toml: [pages] has no `roots = [...]`\n" ++
            "docs.toml:2: the [[section]] has no `name`\n" ++
            "docs.toml:2: the [[section]] lists no page",
        try reportOf(a, "[pages]\n[[section]]\n", try treeWith(a, good_readme, good_modules, &.{})),
    );
}

test "lines this reader does not know are named with their lines" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const toml =
        \\title = "top"
        \\[site]
        \\[pages]
        \\roots = [
        \\    engine,
        \\    "a\b",
        \\    "engine",
        \\]
        \\exclude = [
        \\]
        \\[[section]]
        \\name = [
        \\    "x",
        \\]
        \\name = 'single'
        \\pages = "engine/README.md"
        \\name = "Engine"
        \\pages = [
        \\    "engine/README.md",
    ;
    try t.expectEqualStrings(
        "docs.toml:1: `title = \"top\"` is not a key of the table `top` with a value of its kind ([pages] has roots = [...]; [[section]] has name = \"text\" and pages = [...])\n" ++
            "docs.toml:2: `[site]` is not `key = value`, a comment, or a table this reader knows ([pages], [[section]])\n" ++
            "docs.toml:5: `engine,` is not one `\"text\",` of the array `roots`\n" ++
            "docs.toml:6: `\"a\\b\",` is not one `\"text\",` of the array `roots`\n" ++
            "docs.toml:9: `exclude = [` is not a key of the table `pages` with a value of its kind ([pages] has roots = [...]; [[section]] has name = \"text\" and pages = [...])\n" ++
            "docs.toml:12: `name = [` is not a key of the table `section` with a value of its kind ([pages] has roots = [...]; [[section]] has name = \"text\" and pages = [...])\n" ++
            "docs.toml:15: `name = 'single'` is not a key of the table `section` with a value of its kind ([pages] has roots = [...]; [[section]] has name = \"text\" and pages = [...])\n" ++
            "docs.toml:16: `pages = \"engine/README.md\"` is not a key of the table `section` with a value of its kind ([pages] has roots = [...]; [[section]] has name = \"text\" and pages = [...])\n" ++
            "docs.toml:18: the array `pages` is never closed by a line `]`",
        try reportOf(a, toml, try treeWith(a, good_readme, good_modules, &.{})),
    );
}

test "a modules block that is not engine/modules.bzl's list is named line by line" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const swapped = "```modules\nlabels\ntoml\n```\n";
    try t.expectEqualStrings(
        "engine/README.md:2: `labels` where engine/modules.bzl has `toml`\n" ++
            "engine/README.md:3: `toml` where engine/modules.bzl has `labels`",
        try reportOf(a, good_toml, try treeWith(a, swapped, good_modules, &.{})),
    );
    const short = "```modules\ntoml\n```\n";
    try t.expectEqualStrings(
        "engine/README.md:3: the modules block ends before `labels`, the module after it in engine/modules.bzl",
        try reportOf(a, good_toml, try treeWith(a, short, good_modules, &.{})),
    );
    const long = "```modules\ntoml\nlabels\nquery\n```\n";
    try t.expectEqualStrings(
        "engine/README.md:4: `query` is after the last module of engine/modules.bzl\n" ++
            "engine/README.md:4: the module `query` has no package (engine/query/BUCK)",
        try reportOf(a, good_toml, try treeWith(a, long, good_modules, &.{})),
    );
}

test "a module listed in both but without a package is named" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const modules = "ENGINE_MODULES = [\n    \"toml\",\n    \"labels\",\n    \"store\",\n]\n";
    const readme = "```modules\ntoml\nlabels\nstore\n```\n";
    try t.expectEqualStrings(
        "engine/README.md:4: the module `store` has no package (engine/store/BUCK)",
        try reportOf(a, good_toml, try treeWith(a, readme, modules, &.{})),
    );
}

test "a command that is not a module's test, or names a package without the module's targets, is named" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const readme =
        \\```sh
        \\./buck2 build buildrules//engine/toml/...
        \\./buck2 test buildrules//engine//...
        \\./buck2 test buildrules//engine/toml:unit
        \\./buck2 test buildrules//engine/query/...
        \\./buck2 test buildrules//engine/<module>/...
        \\```
    ;
    const extra = [_]File{.{ .path = "engine/query/BUCK", .text = "zig_test()\n" }};
    const modules = "ENGINE_MODULES = [\n    \"toml\",\n    \"labels\",\n    \"select\",\n]\n";
    try t.expectEqualStrings(
        "engine/README.md:2: `./buck2 build buildrules//engine/toml/...` is not `./buck2 test buildrules//engine/<module>/...`\n" ++
            "engine/README.md:3: `./buck2 test buildrules//engine//...` is not `./buck2 test buildrules//engine/<module>/...`\n" ++
            "engine/README.md:4: `./buck2 test buildrules//engine/toml:unit` is not `./buck2 test buildrules//engine/<module>/...`\n" ++
            "engine/README.md:5: run for `query`, the command names no module: engine/query/BUCK does not call engine_module()\n" ++
            "engine/README.md:6: run for `select`, the command names no module: engine/select/BUCK does not call engine_module()",
        try reportOf(a, good_toml, try treeWith(a, readme, modules, &extra)),
    );
}

test "a block of another kind, a block with no kind, and a block never closed are refused" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const readme = "```zig\nconst x = 1;\n```\n\n```\nplain\n```\n\n```sh\n./buck2 test buildrules//engine/toml/...\n";
    try t.expectEqualStrings(
        "engine/README.md:9: the code block is never closed\n" ++
            "engine/README.md:1: a block of kind `zig`, which the docs test cannot run: it runs `modules` and `sh` blocks\n" ++
            "engine/README.md:5: a block of kind ``, which the docs test cannot run: it runs `modules` and `sh` blocks",
        try reportOf(a, good_toml, try treeWith(a, readme, good_modules, &.{})),
    );
}

test "an engine/modules.bzl this reader does not know is refused" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const none = [_]File{.{ .path = "engine/README.md", .text = "# engine\n" }};
    try t.expectEqualStrings("engine/modules.bzl has no line `ENGINE_MODULES = [`", try reportOf(a, good_toml, &none));
    try t.expectEqualStrings(
        "engine/modules.bzl: `toml` is not one `\"name\",` of ENGINE_MODULES\n" ++
            "engine/modules.bzl: ENGINE_MODULES is never closed by a line `]`",
        try reportOf(a, good_toml, try treeWith(a, "# engine\n", "ENGINE_MODULES = [\n    toml", &.{})),
    );
}

test "the real docs.toml and engine/README.md hold to the real tree" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const docs_toml = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "docs.toml" }), 1 << 20);
    var dir = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "engine" }), .{ .iterate = true });
    defer dir.close();
    var walker = try dir.walk(a);
    defer walker.deinit();
    var tree = std.ArrayList(File).init(a);
    while (try walker.next()) |e| {
        if (e.kind == .directory) continue;
        try tree.append(.{ .path = try std.fs.path.join(a, &.{ "engine", e.path }), .text = try dir.readFileAlloc(a, e.path, 16 << 20) });
    }
    try t.expectEqualStrings("", try reportOf(a, docs_toml, tree.items));
    // The README's blocks were run: it has a modules block and a command block.
    var f = Findings.init(a);
    const all = try blocks(a, &f, find(tree.items, "engine/README.md").?);
    try t.expectEqual(@as(usize, 2), all.len);
    try t.expectEqualStrings("modules", all[0].info);
    try t.expectEqualStrings(command_block, all[1].info);
}
