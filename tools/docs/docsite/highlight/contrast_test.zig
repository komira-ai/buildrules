//! contrast.zig and the theme files: every colour of theme/light.css and theme/dark.css at a contrast ratio of at least 4.5:1 on its
//! background, computed here from the CSS; the check failing when one colour is lowered; WCAG's figures at their known points; and
//! every shape of theme file the reader refuses.

const std = @import("std");
const contrast = @import("contrast.zig");
const scan = @import("scan.zig");
const t = std.testing;

const themes = [_]struct { []const u8, []const u8 }{
    .{ "theme/light.css", @embedFile("theme/light.css") },
    .{ "theme/dark.css", @embedFile("theme/dark.css") },
};

test "contrast_ratio_at_least_4_5" {
    // Each colour of each theme file on that file's background: the plain text and every kind of span. A colour lowered below 4.5:1 in
    // either file fails here, by file and name.
    for (themes) |theme| {
        const read = try contrast.read(theme[1]);
        const low = contrast.lowest(read);
        if (low.ratio < 4.5) {
            std.debug.print("{s}: {s} is {d:.2}:1 on the background\n", .{ theme[0], low.name, low.ratio });
            return error.TestUnexpectedResult;
        }
        try t.expect(contrast.ratio(read.text, read.background) >= 4.5);
        for (std.enums.values(scan.Kind)) |k| try t.expect(contrast.ratio(read.kinds.get(k), read.background) >= 4.5);
    }
}

test "the check fails when any one colour of a theme is lowered to the background" {
    for (themes) |theme| {
        const read = try contrast.read(theme[1]);
        for (std.enums.values(scan.Kind)) |k| {
            var lowered = read;
            lowered.kinds.set(k, read.background);
            const low = contrast.lowest(lowered);
            try t.expectEqualStrings(@tagName(k), low.name);
            try t.expectEqual(1.0, low.ratio);
        }
        var lowered = read;
        lowered.text = read.background;
        try t.expectEqualStrings("text", contrast.lowest(lowered).name);
    }
}

/// A theme file of `background`, `text`, and `colour` for every kind but `kind`, which is `low`.
fn themeText(alloc: std.mem.Allocator, background: []const u8, text: []const u8, colour: []const u8, kind: scan.Kind, low: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    try out.print(alloc, "pre {{ background: {s}; color: {s}; }}\n", .{ background, text });
    for (std.enums.values(scan.Kind)) |k| {
        try out.print(alloc, ".hl-{s} {{ color: {s}; }}\n", .{ @tagName(k), if (k == kind) low else colour });
    }
    return out.items;
}

test "the line at 4.5:1: #767676 on white passes, #777777 does not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pass = contrast.lowest(try contrast.read(try themeText(a, "#ffffff", "#000000", "#000000", .meta, "#767676")));
    try t.expectEqualStrings("meta", pass.name);
    try t.expect(pass.ratio >= 4.5 and pass.ratio < 4.55);
    const fail = contrast.lowest(try contrast.read(try themeText(a, "#FFFFFF", "#000000", "#000000", .keyword, "#777777")));
    try t.expectEqualStrings("keyword", fail.name);
    try t.expect(fail.ratio < 4.5 and fail.ratio > 4.45);
}

test "WCAG's figures: luminance of black and white, and the ratio both ways" {
    const black = contrast.Rgb{ .r = 0, .g = 0, .b = 0 };
    const white = contrast.Rgb{ .r = 255, .g = 255, .b = 255 };
    try t.expectEqual(0.0, contrast.luminance(black));
    try t.expectApproxEqAbs(1.0, contrast.luminance(white), 1e-12);
    try t.expectApproxEqAbs(21.0, contrast.ratio(black, white), 1e-9);
    try t.expectApproxEqAbs(21.0, contrast.ratio(white, black), 1e-9);
    try t.expectEqual(1.0, contrast.ratio(white, white));
    // A channel at or below 0.04045 (10 of 255) is on the straight part of the curve.
    try t.expectApproxEqAbs(0.7152 * (10.0 / 255.0) / 12.92, contrast.luminance(.{ .r = 0, .g = 10, .b = 0 }), 1e-15);
}

test "hex: # and six hex digits in either case, and nothing else" {
    try t.expectEqual(contrast.Rgb{ .r = 0x12, .g = 0xab, .b = 0xEF }, contrast.hex("#12abEF").?);
    for ([_][]const u8{ "", "#", "#fff", "#12345", "#1234567", "123456", "x123456", "#12345g", "#12_456", "#+12345", "red" }) |text| {
        try t.expectEqual(null, contrast.hex(text));
    }
}

test "read: comments between rules and declarations, and blanks anywhere" {
    const css =
        \\/* a comment */ pre { /* c */ background : #000000 ;color:#ffffff;
        \\}
        \\.hl-keyword{color:#111111;}.hl-type{color:#111111;}.hl-string{color:#111111;}.hl-number{color:#111111;}
        \\.hl-comment{color:#111111;}.hl-literal{color:#111111;}.hl-key{color:#111111;}.hl-variable{color:#111111;}
        \\.hl-meta { color: #222222; } /* the end */
        \\
    ;
    const theme = try contrast.read(css);
    try t.expectEqual(contrast.Rgb{ .r = 0, .g = 0, .b = 0 }, theme.background);
    try t.expectEqual(contrast.Rgb{ .r = 255, .g = 255, .b = 255 }, theme.text);
    try t.expectEqual(contrast.Rgb{ .r = 0x22, .g = 0x22, .b = 0x22 }, theme.kinds.get(.meta));
}

const full_kinds =
    ".hl-keyword{color:#111111;}.hl-type{color:#111111;}.hl-string{color:#111111;}.hl-number{color:#111111;}" ++
    ".hl-comment{color:#111111;}.hl-literal{color:#111111;}.hl-key{color:#111111;}.hl-variable{color:#111111;}.hl-meta{color:#111111;}";
const full_pre = "pre{background:#000000;color:#ffffff;}";

test "read refuses each shape a theme file must not have" {
    const cases = [_]struct { contrast.Error, []const u8 }{
        // Syntax: a comment, rule, declaration or value not closed.
        .{ error.Syntax, "/* open" },
        .{ error.Syntax, "pre" },
        .{ error.Syntax, "pre { color #000000; }" },
        .{ error.Syntax, "pre { color: #000000 }" },
        .{ error.Syntax, "pre { color: #000000;" },
        .{ error.Syntax, "pre { /* open" },
        // Unknown: a selector or property that is not the shape.
        .{ error.Unknown, "body { color: #000000; }" },
        .{ error.Unknown, "pre { font: #000000; }" },
        .{ error.Unknown, ".hl-keyword { background: #000000; }" },
        .{ error.Unknown, ".hl-bogus { color: #000000; }" },
        .{ error.Unknown, ".hl- { color: #000000; }" },
        .{ error.Unknown, "pre, .hl-key { color: #000000; }" },
        // Colour: a value that is not # and six hex digits.
        .{ error.Colour, "pre { color: red; }" },
        .{ error.Colour, "pre { color: #000; }" },
        .{ error.Colour, "pre { color: #000000 !important; }" },
        // Twice: one colour given twice, in one rule or two.
        .{ error.Twice, "pre { color: #000000; color: #000000; }" },
        .{ error.Twice, full_pre ++ ".hl-key { color: #000000; } .hl-key { color: #000000; }" },
        // Missing: a colour left out.
        .{ error.Missing, "" },
        .{ error.Missing, "pre { color: #000000; }" ++ full_kinds },
        .{ error.Missing, "pre { background: #000000; }" ++ full_kinds },
        .{ error.Missing, full_pre ++ ".hl-keyword{color:#111111;}" },
        .{ error.Missing, "pre { }" },
    };
    for (cases) |c| {
        _ = contrast.read(c[1]) catch |e| {
            if (e != c[0]) std.debug.print("{s}: {s}, not {s}\n", .{ c[1], @errorName(e), @errorName(c[0]) });
            try t.expectEqual(c[0], e);
            continue;
        };
        std.debug.print("accepted: {s}\n", .{c[1]});
        return error.TestUnexpectedResult;
    }
    // And the same text with nothing missing is read.
    _ = try contrast.read(full_pre ++ full_kinds);
}
