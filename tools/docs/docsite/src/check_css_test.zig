//! check_css.zig: an @import and a url() that leaves the site, comments and strings, the rules and the custom properties of both colour
//! schemes, the contrast of each rule that gives text a colour at and around 4.5:1, the colours read and those not judged, the messages,
//! and every allocation failing.

const std = @import("std");
const css = @import("check_css.zig");
const out = @import("check_out.zig");
const t = std.testing;

/// The refusals of `sheets`, each as `code file:line: message`, in the order found.
fn refusals(a: std.mem.Allocator, sheets: []const css.Sheet) ![]const []const u8 {
    var o: out.Out = .{ .alloc = a };
    try css.check(&o, sheets);
    var lines: std.ArrayList([]const u8) = .empty;
    for (o.list.items) |r| try lines.append(a, try std.fmt.allocPrint(a, "{s} {s}:{d}: {s}", .{ @tagName(r.code), r.file, r.line, r.message }));
    return lines.items;
}

fn expect(sheets: []const css.Sheet, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try refusals(arena.allocator(), sheets);
    for (want, 0..) |w, k| {
        if (k >= got.len) break;
        try t.expectEqualStrings(w, got[k]);
    }
    try t.expectEqual(want.len, got.len);
    try everyAllocationFails(sheets);
}

fn everyAllocationFails(sheets: []const css.Sheet) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        betweenRuns();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        var o: out.Out = .{ .alloc = failing.allocator() };
        if (css.check(&o, sheets)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

fn one(text: []const u8) [1]css.Sheet {
    return .{.{ .path = "a.css", .text = text }};
}

test "an @import, in any case, is refused with its line; one in a comment is not" {
    try expect(&one("/* @import 'x.css'; */\n@import 'x.css';\n@IMPORT url(y.css);\n"), &.{
        "css-import a.css:2: an `@import`, which loads a style sheet no page names and no budget counts",
        "css-import a.css:3: an `@import`, which loads a style sheet no page names and no budget counts",
    });
}

test "a url() that leaves the site or holds an escape is refused; one on the site, or only like url(, is not" {
    try expect(&one(
        \\a { background: url(https://e.example/x.png); }
        \\b { background: URL( "//e.example/x.png" ); }
        \\c { background: url('\2f\2f e.example'); }
        \\d { background: url( '/assets/x.png' ) url(x.png) url("") myurl(https://e.example/) data-url(//e) x_url(//e); }
        \\e { background: url(
    ), &.{
        "origin a.css:1: the url(https://e.example/x.png) names another origin; the policy allows images and fonts from the site alone",
        "origin a.css:2: the url(//e.example/x.png) names another origin; the policy allows images and fonts from the site alone",
        "origin a.css:3: the url(\\2f\\2f e.example) holds a `\\` escape, which a browser decodes before it reads the URL",
    });
    // A quoted URL the sheet ends inside, and an empty quote at the end.
    try expect(&one("a { background: url(\"//e"), &.{
        "origin a.css:1: the url(//e) names another origin; the policy allows images and fonts from the site alone",
    });
    try expect(&one("a { background: url(\""), &.{});
    // A url( at the very start of the sheet.
    try expect(&one("url(//e)"), &.{
        "origin a.css:1: the url(//e) names another origin; the policy allows images and fonts from the site alone",
    });
}

test "a comment hides what is in it, to its end or to the end of the sheet; a string keeps a `/*`" {
    try expect(&one("a { color: #fff; } /* b { color: #fff; } */ body { background: #fff; } /* c { color: #fefefe; }"), &.{
        "contrast a.css:1: in the light scheme the text of `a`, #fff (#ffffff), on #fff (#ffffff) is 1.00:1; text needs at least 4.5:1",
        "contrast a.css:1: in the dark scheme the text of `a`, #fff (#ffffff), on #fff (#ffffff) is 1.00:1; text needs at least 4.5:1",
    });
    try expect(&one("body { background: #fff; }\na { content: \"/*\"; color: #fefefe; }\nb { content: '\\'/*'; color: #000; }"), &.{
        "contrast a.css:2: in the light scheme the text of `a`, #fefefe (#fefefe), on #fff (#ffffff) is 1.01:1; text needs at least 4.5:1",
        "contrast a.css:2: in the dark scheme the text of `a`, #fefefe (#fefefe), on #fff (#ffffff) is 1.01:1; text needs at least 4.5:1",
    });
}

const theme =
    \\:root {
    \\  --bg: #ffffff;
    \\  --text: #1b1f24;
    \\  --faint: #bbbbbb;
    \\  --loop: var(--loop);
    \\}
    \\@media (prefers-color-scheme: dark) {
    \\  :root { --bg: #000; --text: #eeeeee; }
    \\}
    \\
;

const site =
    \\body { background: var(--bg); color: var(--text); }
    \\.faint { color: var(--faint); }
    \\.note { color: var(--text); background-color: #ffffcc !important; }
    \\.gone { color: var(--nope); }
    \\.fallback { color: var(--nope, #777777); }
    \\.edge { color: #767676; }
    \\.loop { color: var(--loop); }
    \\.named { color: red; }
    \\.none { color: #000; background: none; }
    \\.bgonly { background: #000000; }
    \\@media print { body { color: #000; background: #fff; } .print { color: #fff; } }
    \\@font-face { src: url(/assets/f.woff2); }
    \\@supports (display: grid) { .x { color: #fff; } }
    \\@media (prefers-color-scheme: light) { .lightonly { color: #fefefe; } }
    \\@media (max-width: 10rem) { @media (min-width: 1px) { .nested { color: #fff; } } .narrow { color: #000; } }
    \\@charset "utf-8";
    \\}
    \\.after { color: #ffffff; }
    \\.decl { color; color: #000000 }
    \\.open { color: #fff
;

test "the contrast of each rule that gives text a colour, in both schemes, from the custom properties of each" {
    try expect(&.{ .{ .path = "assets/h/site.css", .text = site }, .{ .path = "assets/h/theme.css", .text = theme } }, &.{
        "contrast assets/h/site.css:2: in the light scheme the text of `.faint`, var(--faint) (#bbbbbb), on var(--bg) (#ffffff) is 1.92:1; text needs at least 4.5:1",
        "contrast assets/h/site.css:4: the colour var(--nope) of `.gone` names --nope, which no :root declares, so its contrast cannot be known",
        "contrast assets/h/site.css:5: in the light scheme the text of `.fallback`, var(--nope, #777777) (#777777), on var(--bg) (#ffffff) is 4.48:1; text needs at least 4.5:1",
        "contrast assets/h/site.css:14: in the light scheme the text of `.lightonly`, #fefefe (#fefefe), on var(--bg) (#ffffff) is 1.01:1; text needs at least 4.5:1",
        "contrast assets/h/site.css:18: in the light scheme the text of `.after`, #ffffff (#ffffff), on var(--bg) (#ffffff) is 1.00:1; text needs at least 4.5:1",
        "contrast assets/h/site.css:20: in the light scheme the text of `.open`, #fff (#ffffff), on var(--bg) (#ffffff) is 1.00:1; text needs at least 4.5:1",
        "contrast assets/h/site.css:3: in the dark scheme the text of `.note`, var(--text) (#eeeeee), on #ffffcc (#ffffcc) is 1.13:1; text needs at least 4.5:1",
        "contrast assets/h/site.css:4: the colour var(--nope) of `.gone` names --nope, which no :root declares, so its contrast cannot be known",
        "contrast assets/h/site.css:15: in the dark scheme the text of `.narrow`, #000 (#000000), on var(--bg) (#000000) is 1.00:1; text needs at least 4.5:1",
        "contrast assets/h/site.css:19: in the dark scheme the text of `.decl`, #000000 (#000000), on var(--bg) (#000000) is 1.00:1; text needs at least 4.5:1",
    });
}

test "a `}`, `{` or `;` in a string ends nothing, a custom property's name keeps its case, and a block with no selector is not read" {
    // Were `--Ink` lower-cased, the `--ink` after it would take its place and `var(--Ink)` would name nothing; were the `}` in the
    // string read, `a::before` would end before its colour.
    try expect(&one(
        \\:root { --Ink: #bbbbbb; --ink: #000000; }
        \\body { background: #ffffff; }
        \\a::before { content: "}"; color: var(--Ink); }
        \\b::after { content: ';{'; color: var(--ink); }
        \\{ color: #fff; }
    ), &.{
        "contrast a.css:3: in the light scheme the text of `a::before`, var(--Ink) (#bbbbbb), on #ffffff (#ffffff) is 1.92:1; text needs at least 4.5:1",
        "contrast a.css:3: in the dark scheme the text of `a::before`, var(--Ink) (#bbbbbb), on #ffffff (#ffffff) is 1.92:1; text needs at least 4.5:1",
    });
}

test "a known text colour on a background that names an undeclared property is refused for the background, in each scheme" {
    try expect(&one(
        \\body { background: #ffffff; }
        \\.ghost { color: #000000; background: var(--nope); }
        \\.both { color: var(--gone); background: var(--nope); }
    ), &.{
        "contrast a.css:2: the colour var(--nope) of `.ghost` names --nope, which no :root declares, so its contrast cannot be known",
        "contrast a.css:3: the colour var(--gone) of `.both` names --gone, which no :root declares, so its contrast cannot be known",
        "contrast a.css:2: the colour var(--nope) of `.ghost` names --nope, which no :root declares, so its contrast cannot be known",
        "contrast a.css:3: the colour var(--gone) of `.both` names --gone, which no :root declares, so its contrast cannot be known",
    });
}

test "with no body background, a rule that gives only a colour is not judged" {
    try expect(&one("a { color: #fff; }\nbody { color: #000; }"), &.{});
}

test "hex: #rgb and #rrggbb in either case, and nothing else" {
    const rows = [_]struct { []const u8, ?css.Rgb }{
        .{ "#abc", .{ .r = 0xaa, .g = 0xbb, .b = 0xcc } },
        .{ "#AaBbCc", .{ .r = 0xaa, .g = 0xbb, .b = 0xcc } },
        .{ "#000000", .{ .r = 0, .g = 0, .b = 0 } },
        .{ "#abcd", null },
        .{ "#abcdef0", null },
        .{ "#ggg", null },
        .{ "abc", null },
        .{ "#", null },
        .{ "", null },
    };
    for (rows) |row| try t.expectEqual(row[1], css.hex(row[0]));
}

test "ratio: 21 for black on white, 1 for a colour on itself, the same either way round" {
    const black = css.Rgb{ .r = 0, .g = 0, .b = 0 };
    const white = css.Rgb{ .r = 255, .g = 255, .b = 255 };
    try t.expectApproxEqAbs(@as(f64, 21), css.ratio(black, white), 1e-9);
    try t.expectApproxEqAbs(@as(f64, 21), css.ratio(white, black), 1e-9);
    try t.expectApproxEqAbs(@as(f64, 1), css.ratio(white, white), 1e-9);
}

/// The coverage runner's step between runs (rules/coverage/README.md, `saturateCounters`): a block that runs once in each of the many
/// runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
