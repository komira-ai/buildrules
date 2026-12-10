//! check_js.zig: each word no script may use, found whole and with its line, and what only looks like one; the modules a script
//! imports and where each resolves; and every allocation failing.

const std = @import("std");
const js = @import("check_js.zig");
const t = std.testing;

/// The uses in `text`, as `what@line` apart by spaces.
fn usesOf(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var w = std.Io.Writer.Allocating.init(a);
    for (try js.uses(a, text)) |u| try w.writer.print("{s}@{d} ", .{ u.what, u.line });
    return std.mem.trimRight(u8, w.written(), " ");
}

test "each word no script may use is found, whole, with its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (js.forbidden) |w| {
        const text = try std.mem.concat(a, u8, &.{ "x;\n", w, "(1);" });
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ w, "@2" }), try usesOf(a, text));
    }
    try t.expectEqualStrings("eval@1 innerHTML@2 import(@3 import(@4", try usesOf(a, "eval(s)\nel.innerHTML = s\nimport('./a.js')\nimport \t(x)"));
    // A comment or a string is read as code is.
    try t.expectEqualStrings("fetch@1", try usesOf(a, "// fetch the page"));
    // At the very end of the text.
    try t.expectEqualStrings("eval@1", try usesOf(a, "eval"));
}

test "what only looks like a word no script may use is not one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "prefetch()",
        "evaluate()",
        "fetcher",
        "$eval",
        "_fetch",
        "myFunction",
        "Functions",
        "document.writeln(x)",
        "import x from './a.js'",
        "importer(x)",
        "x.import",
        "import",
        "",
    }) |text| try t.expectEqualStrings("", try usesOf(a, text));
}

test "the modules a script imports, from its directory, `.` and `..` taken out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\import { a } from './a.js';
        \\import b from "../b.js";
        \\import './c/./d.js';
        \\const e = await import ( './e.js' );
        \\export * from './f.js';
        \\import g from 'g';
        \\import h from '/assets/h.js';
        \\from 'x
        \\import(i)
        \\reimport './no.js'
        \\from 'unclosed
        \\from
    ;
    const got = try js.imports(a, "assets/abc/menu.js", text);
    const want = [_][]const u8{ "assets/abc/a.js", "assets/b.js", "assets/abc/c/d.js", "assets/abc/e.js", "assets/abc/f.js" };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
    // A script at the root, and a path that climbs above it.
    const top = try js.imports(a, "menu.js", "import './a.js'; import '../../b.js';");
    try t.expectEqualStrings("a.js", top[0]);
    try t.expectEqualStrings("../../b.js", top[1]);
}

test "join" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("a/c", try js.join(a, "a/b", "../c"));
    try t.expectEqualStrings("c", try js.join(a, "", "./c"));
    try t.expectEqualStrings("../c", try js.join(a, "", "../c"));
    try t.expectEqualStrings("../../c", try js.join(a, "a", "../../../c"));
    try t.expectEqualStrings("", try js.join(a, "a", ".."));
    try t.expectEqualStrings("a/b", try js.join(a, "a", "b//"));
}

test "every allocation failing is OutOfMemory" {
    for ([_][]const u8{ "import './a.js'; import '../b.js'; fetch(x); import('./c.js')", "import('./c.js')" }) |text| try everyAllocationFails(text);
}

fn everyAllocationFails(text: []const u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        betweenRuns();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        const a = failing.allocator();
        if (js.uses(a, text)) |_| {
            if (js.imports(a, "assets/x/m.js", text)) |_| {
                try t.expect(!failing.has_induced_failure);
                return;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

/// The coverage runner's step between runs (rules/coverage/README.md, `saturateCounters`): a block that runs once in each of the many
/// runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
