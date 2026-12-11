// SPDX-License-Identifier: Apache-2.0
//! The style sheets of a dist, for check-dist (check_dist.zig). Pure: no I/O.
//!
//! - `css-import`: an `@import` (it loads a sheet no page names, outside every page's budget).
//! - `origin`: a `url(...)` that names another origin (a scheme, or two of `/` and `\` first), or holds a `\` escape, which a browser
//!   decodes before it reads the URL; the policy allows images and fonts from the site alone.
//! - `contrast`: text below 4.5:1 on its background (WCAG 2's level AA for text), in the light scheme and in the dark one.
//!
//! The contrast is read from the rules of every sheet, in the order of their paths: a rule at the top or in an `@media` block (any
//! other at-rule is not read), its declarations `name: value` (`!important` dropped). The custom properties are those of the `:root`
//! rules. A block whose condition names `prefers-color-scheme` and `dark` holds for the dark scheme alone, one that names it and
//! `light` for the light one alone, one that names `print` for neither (the screen is what is judged), and any other for both; so the
//! dark scheme is the light one with the dark `:root` rules over it. A colour is `#rgb` or `#rrggbb`, or `var(--name)` (with an
//! optional fallback) naming one; a `var()` of a property no `:root` declares is refused, `contrast`, since its colour cannot be known.
//! Each rule that gives `color` is checked: on the `background` or `background-color` of the same rule when it gives one, else on the
//! background of the last `body` rule. A value that is no colour read here (`inherit`, a name, `rgb()`, a gradient, `none`) is not
//! judged. A `{` or `}` inside a string is not read as such.

const std = @import("std");
const html = @import("check_html.zig");
const out = @import("check_out.zig");
const Allocator = std.mem.Allocator;
const quote = html.quote;

pub const Sheet = struct { path: []const u8, text: []const u8 };

/// The lowest contrast of text on its background.
pub const min_ratio = 4.5;

/// Adds the refusals of `sheets` (in the order of their paths) to `o`.
pub fn check(o: *out.Out, sheets: []const Sheet) Allocator.Error!void {
    var rules: std.ArrayList(Rule) = .empty;
    for (sheets) |s| {
        const clean = try uncomment(o.alloc, s.text);
        try imports(o, s.path, clean);
        try urls(o, s.path, clean);
        const shape = try unstring(o.alloc, clean);
        var i: usize = 0;
        while (i < clean.len) i = try block(o.alloc, &rules, .{ .path = s.path, .text = clean, .shape = shape }, i, "");
    }
    for ([_]Scheme{ .light, .dark }, [_][]const u8{ "light", "dark" }) |scheme, name| {
        const c = Colours{ .rules = rules.items, .scheme = scheme, .name = name };
        for (rules.items) |r| {
            if (!r.holds(scheme) or std.mem.eql(u8, r.selector, ":root")) continue;
            try c.judge(o, r);
        }
    }
}

/// `text` with every comment made spaces, its line feeds kept, so an offset of the result is one of `text`. A comment not closed runs
/// to the end. A string is kept as it is, so a `/*` in it opens nothing.
fn uncomment(alloc: Allocator, text: []const u8) Allocator.Error![]const u8 {
    const clean = try alloc.dupe(u8, text);
    var i: usize = 0;
    while (i < clean.len) {
        const c = clean[i];
        if (c == '"' or c == '\'') {
            i = stringEnd(clean, i);
        } else if (std.mem.startsWith(u8, clean[i..], "/*")) {
            const end = if (std.mem.indexOfPos(u8, clean, i + 2, "*/")) |e| e + 2 else clean.len;
            for (clean[i..end]) |*b| b.* = if (b.* == '\n') '\n' else ' ';
            i = end;
        } else {
            i += 1;
        }
    }
    return clean;
}

/// `clean` with the bytes inside each string made `_`, so a `{`, `;` or `}` in a string is not read as one; an offset of the result is
/// one of `clean`.
fn unstring(alloc: Allocator, clean: []const u8) Allocator.Error![]const u8 {
    const shape = try alloc.dupe(u8, clean);
    var i: usize = 0;
    while (i < shape.len) {
        if (shape[i] != '"' and shape[i] != '\'') {
            i += 1;
            continue;
        }
        const end = stringEnd(shape, i);
        for (shape[i + 1 .. end]) |*b| b.* = '_';
        i = end;
    }
    return shape;
}

/// A style sheet as `block` reads it: its text without comments, and the same with its strings blanked (`unstring`), which the
/// structure is read from.
const Text = struct { path: []const u8, text: []const u8, shape: []const u8 };

/// The index after the string whose quote is at `i` (a `\` escapes the byte after it), or the end of `s`.
fn stringEnd(s: []const u8, i: usize) usize {
    var j = i + 1;
    while (j < s.len and s[j] != s[i]) j += 1 + @as(usize, @intFromBool(s[j] == '\\'));
    return @min(j + 1, s.len);
}

fn lineOf(text: []const u8, offset: usize) usize {
    return 1 + std.mem.count(u8, text[0..offset], "\n");
}

fn imports(o: *out.Out, path: []const u8, clean: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (indexOfIgnoreCase(clean, i, "@import")) |at| : (i = at + 1) {
        try o.add(.@"css-import", path, lineOf(clean, at), std.fmt.allocPrint(o.alloc, "an `@import`, which loads a style sheet no page names and no budget counts", .{}));
    }
}

fn urls(o: *out.Out, path: []const u8, clean: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (indexOfIgnoreCase(clean, i, "url(")) |at| : (i = at + 1) {
        if (at > 0 and (std.ascii.isAlphanumeric(clean[at - 1]) or clean[at - 1] == '-' or clean[at - 1] == '_')) continue;
        const arg = urlArgument(clean[at + "url(".len ..]);
        if (std.mem.indexOfScalar(u8, arg, '\\') != null) {
            try o.add(.origin, path, lineOf(clean, at), std.fmt.allocPrint(o.alloc, "the url({s}) holds a `\\` escape, which a browser decodes before it reads the URL", .{arg}));
        } else if (html.isExternal(arg)) {
            try o.add(.origin, path, lineOf(clean, at), std.fmt.allocPrint(o.alloc, "the url({s}) names another origin; the policy allows images and fonts from the site alone", .{arg}));
        }
    }
}

/// The URL of a `url(` whose text follows: quoted, to its quote; else to the `)`; white space around it taken off.
fn urlArgument(s: []const u8) []const u8 {
    const t = std.mem.trimLeft(u8, s, " \t\r\n\x0c");
    if (t.len > 0 and (t[0] == '"' or t[0] == '\'')) {
        const end = stringEnd(t, 0);
        return t[1 .. end - @intFromBool(end > 1 and t[end - 1] == t[0])];
    }
    return std.mem.trim(u8, t[0 .. std.mem.indexOfScalar(u8, t, ')') orelse t.len], " \t\r\n\x0c");
}

fn indexOfIgnoreCase(s: []const u8, from: usize, needle: []const u8) ?usize {
    var i = from;
    while (i + needle.len <= s.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(s[i .. i + needle.len], needle)) return i;
    }
    return null;
}

// ---- rules -------------------------------------------------------------------------------------------------------------------

const Scheme = enum { light, dark };

const Decl = struct { name: []const u8, value: []const u8 };

const Rule = struct {
    path: []const u8,
    line: usize,
    selector: []const u8,
    /// The condition of the `@media` block the rule is in, or "".
    media: []const u8,
    decls: []const Decl,

    /// Whether the rule holds on a screen in `scheme`: not in a block for print.
    fn holds(r: Rule, scheme: Scheme) bool {
        if (indexOfIgnoreCase(r.media, 0, "print") != null) return false;
        if (indexOfIgnoreCase(r.media, 0, "prefers-color-scheme") == null) return true;
        const dark = indexOfIgnoreCase(r.media, 0, "dark") != null;
        const light = indexOfIgnoreCase(r.media, 0, "light") != null;
        return (scheme == .dark and !light) or (scheme == .light and !dark);
    }

    /// The value of the last declaration of `name` in the rule, or null.
    fn get(r: Rule, name: []const u8) ?[]const u8 {
        var found: ?[]const u8 = null;
        for (r.decls) |d| {
            if (std.mem.eql(u8, d.name, name)) found = d.value;
        }
        return found;
    }

    /// The rule's background: `background-color` if it gives one, else `background`.
    fn background(r: Rule) ?[]const u8 {
        return r.get("background-color") orelse r.get("background");
    }
};

/// Reads the rules of `t` from `from` into `rules`, `media` being the condition of the block they are in, until the `}` that closes
/// that block or the end; returns the index after it.
fn block(alloc: Allocator, rules: *std.ArrayList(Rule), t: Text, from: usize, media: []const u8) Allocator.Error!usize {
    const clean = t.text;
    var i = from;
    while (std.mem.indexOfAnyPos(u8, t.shape, i, "{;}")) |j| {
        if (clean[j] == '}') return j + 1;
        const prelude = std.mem.trim(u8, clean[i..j], " \t\r\n\x0c");
        if (clean[j] == ';') {
            i = j + 1;
            continue;
        }
        const close = closeOf(t.shape, j);
        const start = j - std.mem.trimLeft(u8, clean[i..j], " \t\r\n\x0c").len;
        if (media.len == 0 and std.ascii.startsWithIgnoreCase(prelude, "@media")) {
            i = try block(alloc, rules, t, j + 1, std.mem.trim(u8, prelude["@media".len..], " \t\r\n\x0c"));
            continue;
        }
        i = @min(close + 1, clean.len);
        if (prelude.len == 0 or prelude[0] == '@') continue;
        try rules.append(alloc, .{
            .path = t.path,
            .line = lineOf(clean, start),
            .selector = prelude,
            .media = media,
            .decls = try declarations(alloc, clean[j + 1 .. close], t.shape[j + 1 .. close]),
        });
    }
    return clean.len;
}

/// The index of the `}` that closes the `{` at `open`, or the end of `clean`.
fn closeOf(clean: []const u8, open: usize) usize {
    var depth: usize = 0;
    for (clean[open..], open..) |c, k| {
        depth = if (c == '{') depth + 1 else if (c == '}') depth - 1 else depth;
        if (depth == 0) return k;
    }
    return clean.len;
}

/// The declarations of the rule body `body`, split at each `;` of `shape`, the same body with its strings blanked.
fn declarations(alloc: Allocator, body: []const u8, shape: []const u8) Allocator.Error![]const Decl {
    var decls: std.ArrayList(Decl) = .empty;
    var from: usize = 0;
    while (from <= body.len) {
        const end = std.mem.indexOfScalarPos(u8, shape, from, ';') orelse body.len;
        const d = body[from..end];
        from = end + 1;
        const colon = std.mem.indexOfScalar(u8, d, ':') orelse continue;
        var value = std.mem.trim(u8, d[colon + 1 ..], " \t\r\n\x0c");
        if (std.ascii.endsWithIgnoreCase(value, "!important")) value = std.mem.trimRight(u8, value[0 .. value.len - "!important".len], " \t\r\n\x0c");
        // A custom property's name is case-sensitive; any other is not.
        const raw = std.mem.trim(u8, d[0..colon], " \t\r\n\x0c");
        const name = if (std.mem.startsWith(u8, raw, "--")) raw else try std.ascii.allocLowerString(alloc, raw);
        try decls.append(alloc, .{ .name = name, .value = value });
    }
    return decls.items;
}

// ---- colours -----------------------------------------------------------------------------------------------------------------

pub const Rgb = struct { r: u8, g: u8, b: u8 };

/// The colour `#rgb` or `#rrggbb` (either case), or null for any other text.
pub fn hex(text: []const u8) ?Rgb {
    if (text.len == 0 or text[0] != '#') return null;
    var v: [6]u8 = undefined;
    const digits = text[1..];
    if (digits.len != 3 and digits.len != 6) return null;
    for (&v, 0..) |*d, k| {
        const c = digits[if (digits.len == 3) k / 2 else k];
        d.* = std.fmt.charToDigit(c, 16) catch return null;
    }
    return .{ .r = v[0] * 16 + v[1], .g = v[2] * 16 + v[3], .b = v[4] * 16 + v[5] };
}

/// The relative luminance of `c`, by WCAG 2.
fn luminance(c: Rgb) f64 {
    return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b);
}

fn linear(channel: u8) f64 {
    const v = @as(f64, @floatFromInt(channel)) / 255.0;
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}

/// The contrast ratio of `a` and `b`, from 1 to 21, by WCAG 2.
pub fn ratio(a: Rgb, b: Rgb) f64 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

/// What a value is: a colour, no colour read here, or a `var()` of a property no `:root` declares (its name).
const Value = union(enum) { colour: Rgb, unknown, undeclared: []const u8 };

const Colours = struct {
    rules: []const Rule,
    scheme: Scheme,
    /// The name of `scheme`, as a message writes it.
    name: []const u8,

    /// The value of the custom property `name` in the scheme: the last `:root` declaration of it, or null.
    fn property(c: Colours, name: []const u8) ?[]const u8 {
        var found: ?[]const u8 = null;
        for (c.rules) |r| {
            if (!r.holds(c.scheme) or !std.mem.eql(u8, r.selector, ":root")) continue;
            found = r.get(name) orelse found;
        }
        return found;
    }

    /// What `value` is in the scheme, a `var()` followed through at most 8 properties.
    fn resolve(c: Colours, value: []const u8, depth: usize) Value {
        if (hex(value)) |rgb| return .{ .colour = rgb };
        if (depth == 8 or !std.mem.startsWith(u8, value, "var(") or !std.mem.endsWith(u8, value, ")")) return .unknown;
        const inner = value["var(".len .. value.len - 1];
        const comma = std.mem.indexOfScalar(u8, inner, ',');
        const name = std.mem.trim(u8, inner[0 .. comma orelse inner.len], " \t\r\n\x0c");
        if (c.property(name)) |v| return c.resolve(v, depth + 1);
        const fallback = std.mem.trim(u8, inner[(comma orelse return .{ .undeclared = name }) + 1 ..], " \t\r\n\x0c");
        return c.resolve(fallback, depth + 1);
    }

    /// The background of the page: the last `body` rule's, in the scheme.
    fn page(c: Colours) ?[]const u8 {
        var found: ?[]const u8 = null;
        for (c.rules) |r| {
            if (!r.holds(c.scheme) or !std.mem.eql(u8, r.selector, "body")) continue;
            found = r.background() orelse found;
        }
        return found;
    }

    fn judge(c: Colours, o: *out.Out, r: Rule) Allocator.Error!void {
        const fg_text = r.get("color") orelse return;
        const bg_text = r.background() orelse c.page() orelse return;
        const fg = try c.known(o, r, fg_text) orelse return;
        const bg = try c.known(o, r, bg_text) orelse return;
        return c.low(o, r, fg_text, fg, bg_text, bg);
    }

    /// Refuses the text `fg` on `bg` of the rule `r` when their contrast is below `min_ratio`.
    fn low(c: Colours, o: *out.Out, r: Rule, fg_text: []const u8, fg: Rgb, bg_text: []const u8, bg: Rgb) Allocator.Error!void {
        const k = ratio(fg, bg);
        const fg_hex = hexText(fg);
        const bg_hex = hexText(bg);
        if (k < min_ratio) try o.add(.contrast, r.path, r.line, std.fmt.allocPrint(o.alloc, "in the {s} scheme the text of {f}, {s} ({s}), on {s} ({s}) is {d:.2}:1; text needs at least 4.5:1", .{
            c.name, quote(r.selector), fg_text, &fg_hex, bg_text, &bg_hex, k,
        }));
    }

    /// The colour `text` gives, or null when it gives none read here; a `var()` of no property is refused.
    fn known(c: Colours, o: *out.Out, r: Rule, text: []const u8) Allocator.Error!?Rgb {
        switch (c.resolve(text, 0)) {
            .colour => |rgb| return rgb,
            .unknown => return null,
            .undeclared => |name| {
                try o.add(.contrast, r.path, r.line, std.fmt.allocPrint(o.alloc, "the colour {s} of {f} names {s}, which no :root declares, so its contrast cannot be known", .{
                    text, quote(r.selector), name,
                }));
                return null;
            },
        }
    }
};

/// `c` as `#rrggbb`, in lower case.
fn hexText(c: Rgb) [7]u8 {
    const digits = "0123456789abcdef";
    return .{ '#', digits[c.r >> 4], digits[c.r & 15], digits[c.g >> 4], digits[c.g & 15], digits[c.b >> 4], digits[c.b & 15] };
}
