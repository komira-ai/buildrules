// SPDX-License-Identifier: Apache-2.0
//! The colours of a theme file (theme/light.css, theme/dark.css) and their contrast, by WCAG 2's definitions of relative luminance and
//! contrast ratio. A theme file is hand-written CSS of this shape only, comments allowed between rules and between declarations:
//!
//!     pre { background: #rrggbb; color: #rrggbb; }
//!     .hl-keyword { color: #rrggbb; }
//!
//! one `pre` rule (the background of a code block and the colour of its plain text) and one `.hl-KIND` rule for each kind of scan.zig;
//! every colour six hex digits. Anything else (another selector or property, a colour given twice or left out, another colour form) is
//! refused, so a colour the check does not read cannot reach the site.

const std = @import("std");
const scan = @import("scan.zig");
const Kind = scan.Kind;

pub const Rgb = struct { r: u8, g: u8, b: u8 };

pub const Theme = struct {
    background: Rgb,
    text: Rgb,
    kinds: std.EnumArray(Kind, Rgb),
};

pub const Error = error{
    /// Not rules of declarations: a `{`, `:`, `;` or `*/` missing.
    Syntax,
    /// A selector or property the shape above does not have.
    Unknown,
    /// A colour given twice.
    Twice,
    /// A colour left out.
    Missing,
    /// A value that is not `#` and six hex digits.
    Colour,
};

/// The colour `#rrggbb`, or null for any other text.
pub fn hex(text: []const u8) ?Rgb {
    if (text.len != 7 or text[0] != '#') return null;
    var v: u24 = 0;
    for (text[1..]) |c| v = v * 16 + (std.fmt.charToDigit(c, 16) catch return null);
    return .{ .r = @truncate(v >> 16), .g = @truncate(v >> 8), .b = @truncate(v) };
}

/// The relative luminance of `c`.
pub fn luminance(c: Rgb) f64 {
    return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b);
}

fn linear(channel: u8) f64 {
    const v = @as(f64, @floatFromInt(channel)) / 255.0;
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}

/// The contrast ratio of `a` and `b`, from 1 to 21.
pub fn ratio(a: Rgb, b: Rgb) f64 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

/// The colour of a theme with the lowest contrast on its background: `text`, or the name of a kind.
pub const Lowest = struct { name: []const u8, ratio: f64 };

pub fn lowest(t: Theme) Lowest {
    var low = Lowest{ .name = "text", .ratio = ratio(t.text, t.background) };
    for (std.enums.values(Kind)) |k| {
        const r = ratio(t.kinds.get(k), t.background);
        if (r < low.ratio) low = .{ .name = @tagName(k), .ratio = r };
    }
    return low;
}

/// The theme `css` gives.
pub fn read(css: []const u8) Error!Theme {
    var r = Reader{ .css = css };
    var background: ?Rgb = null;
    var text: ?Rgb = null;
    var kinds = std.EnumArray(Kind, ?Rgb).initFill(null);
    while (try r.more()) {
        const selector = try r.upTo('{');
        while (true) {
            if (!try r.more()) return error.Syntax;
            if (r.css[r.pos] == '}') break;
            const property = try r.upTo(':');
            const colour = hex(try r.upTo(';')) orelse return error.Colour;
            const slot = try place(selector, property, &background, &text, &kinds);
            if (slot.* != null) return error.Twice;
            slot.* = colour;
        }
        r.pos += 1;
    }
    var theme = Theme{
        .background = background orelse return error.Missing,
        .text = text orelse return error.Missing,
        .kinds = undefined,
    };
    for (std.enums.values(Kind)) |k| theme.kinds.set(k, kinds.get(k) orelse return error.Missing);
    return theme;
}

/// Where the colour of `property` in the rule of `selector` goes.
fn place(selector: []const u8, property: []const u8, background: *?Rgb, text: *?Rgb, kinds: *std.EnumArray(Kind, ?Rgb)) Error!*?Rgb {
    const color = std.mem.eql(u8, property, "color");
    if (std.mem.eql(u8, selector, "pre")) {
        if (std.mem.eql(u8, property, "background")) return background;
        if (color) return text;
    } else if (std.mem.startsWith(u8, selector, ".hl-") and color) {
        if (std.meta.stringToEnum(Kind, selector[4..])) |k| return kinds.getPtr(k);
    }
    return error.Unknown;
}

const Reader = struct {
    css: []const u8,
    pos: usize = 0,

    /// Moves past blanks and comments; false at the end.
    fn more(r: *Reader) Error!bool {
        while (r.pos < r.css.len) {
            if (std.ascii.isWhitespace(r.css[r.pos])) {
                r.pos += 1;
            } else if (std.mem.startsWith(u8, r.css[r.pos..], "/*")) {
                const end = std.mem.indexOfPos(u8, r.css, r.pos + 2, "*/") orelse return error.Syntax;
                r.pos = end + 2;
            } else {
                return true;
            }
        }
        return false;
    }

    /// The text up to `c`, blanks trimmed, and moves past `c`.
    fn upTo(r: *Reader, c: u8) Error![]const u8 {
        const end = std.mem.indexOfScalarPos(u8, r.css, r.pos, c) orelse return error.Syntax;
        const text = std.mem.trim(u8, r.css[r.pos..end], " \t\r\n");
        r.pos = end + 1;
        return text;
    }
};
