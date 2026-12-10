// SPDX-License-Identifier: Apache-2.0
//! The tags of an HTML page as a browser's tokenizer reads them, for check-dist (check_dist.zig): every start tag with its attributes
//! and its line, the text of each element whose text is not markup, and every `<` the reader does not take for what a browser would.
//! It fails closed: what it cannot read the way a browser does is a problem (`html-scan`), so nothing a browser reads as markup can
//! hide from the checks that read the tags. Pure: no I/O.
//!
//! - A page may start with `<!DOCTYPE ...>` (any case); anywhere else `<!` that does not open a comment is a problem (a browser reads
//!   `<![CDATA[`, `<!x>` and `<?x>` as a comment, so they would hide what follows from a reader that does not).
//! - A comment runs from `<!--` to the first `-->` or `--!>`; `<!-->` and `<!--->` are empty comments, as a browser closes them. A
//!   comment not closed is a problem.
//! - A start tag is `<` and a letter; an end tag `</` and a letter. A name runs to white space, `/` or `>`. An attribute name runs to
//!   white space, `/`, `>` or `=` and may start with `=`; a `/` between attributes is skipped; a value is `"`- or `'`-quoted, running
//!   to its quote, or unquoted, running to white space or `>`. Names are read in lower case, values as written, duplicates kept.
//! - Any other `<` (`< `, `<3`, `</ `, `<?`) is a problem; so is a `<` inside a tag (`<a <b>`: a browser reads `<b` as an attribute
//!   name), and a tag the page ends before closing.
//! - The text of `script`, `style`, `title`, `textarea`, `xmp`, `iframe`, `noembed` and `noframes` runs to the first end tag of the
//!   same name (`</name` in any case, then white space, `/` or `>`), as a browser reads it: a `<` in it starts no tag. Such an element
//!   not closed is a problem; so is a script whose text holds `<!--`, which a browser may read past its first end tag.
//! - `noscript` (read as text or as markup by whether scripts run) and `plaintext` (the rest of the page is text) are problems.
//! - Inside `svg` or `math` a browser reads every tag as markup, so the elements above are problems there: their text is markup or
//!   not by what came before them.
//!
//! Attribute values are decoded as a browser decodes them (`decode`), and `isScriptUrl` and `isExternalUrl` read a URL as a browser's
//! URL parser does.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Attr = struct { name: []const u8, value: []const u8 };

/// A start tag: its name in lower case, its attributes, the line it starts on (from 1), and the text of an element whose text is not
/// markup (empty for any other).
pub const Tag = struct { name: []const u8, attrs: []const Attr, line: u32, text: []const u8 };

pub const Problem = struct { line: u32, message: []const u8 };

pub const Scan = struct { tags: []const Tag, problems: []const Problem };

/// The longest text a message quotes; longer text is cut at a UTF-8 boundary.
const max_quote = 60;

/// Text quoted in a message: in backticks, each byte below 0x20 shown as a space, cut to `max_quote` bytes at a UTF-8 boundary with
/// `...` after it when cut.
pub const Quote = struct {
    text: []const u8,

    pub fn format(q: Quote, w: *std.Io.Writer) std.Io.Writer.Error!void {
        var cut = @min(q.text.len, max_quote);
        while (cut < q.text.len and cut > 0 and (q.text[cut] & 0xC0) == 0x80) cut -= 1;
        try w.writeByte('`');
        for (q.text[0..cut]) |c| try w.writeByte(if (c < 0x20) ' ' else c);
        try w.writeAll(if (cut < q.text.len) "`..." else "`");
    }
};

pub fn quote(text: []const u8) Quote {
    return .{ .text = text };
}

/// The elements whose text is not markup.
const raw_text = [_][]const u8{ "script", "style", "title", "textarea", "xmp", "iframe", "noembed", "noframes" };

/// Every start tag of `html` and every problem, in the order of the page. Allocates from `alloc` and frees nothing: give it an arena.
pub fn scan(alloc: Allocator, html: []const u8) Allocator.Error!Scan {
    var s: Scanner = .{ .alloc = alloc, .html = html };
    var i = doctypeEnd(html);
    while (std.mem.indexOfScalarPos(u8, html, i, '<')) |lt| i = try s.markup(lt);
    return .{ .tags = s.tags.items, .problems = s.problems.items };
}

/// The index after a leading `<!DOCTYPE ...>`, or 0.
fn doctypeEnd(html: []const u8) usize {
    if (!std.ascii.startsWithIgnoreCase(html, "<!doctype")) return 0;
    return 1 + (std.mem.indexOfScalar(u8, html, '>') orelse return 0);
}

const Scanner = struct {
    alloc: Allocator,
    html: []const u8,
    tags: std.ArrayList(Tag) = .empty,
    problems: std.ArrayList(Problem) = .empty,
    /// How many `svg` and `math` elements are open.
    foreign: usize = 0,
    /// The line of `at`, counted from `at` 0 on: offsets are asked for in the order of the page.
    at: usize = 0,
    line: u32 = 1,

    fn lineOf(s: *Scanner, offset: usize) u32 {
        s.line += @intCast(std.mem.count(u8, s.html[s.at..offset], "\n"));
        s.at = offset;
        return s.line;
    }

    fn problem(s: *Scanner, offset: usize, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        return s.put(offset, std.fmt.allocPrint(s.alloc, fmt, args));
    }

    /// The one body of every `problem`, whatever its format.
    fn put(s: *Scanner, offset: usize, formatted: Allocator.Error![]u8) Allocator.Error!void {
        const line = s.lineOf(offset);
        try s.problems.append(s.alloc, .{ .line = line, .message = try formatted });
    }

    /// Reads what starts at the `<` at `lt`; returns where the scan goes on.
    fn markup(s: *Scanner, lt: usize) Allocator.Error!usize {
        const rest = s.html[lt..];
        if (std.mem.startsWith(u8, rest, "<!--")) return s.comment(lt);
        if (rest.len > 1 and std.ascii.isAlphabetic(rest[1])) return s.startTag(lt);
        if (rest.len > 2 and rest[1] == '/' and std.ascii.isAlphabetic(rest[2])) return s.endTag(lt);
        try s.problem(lt, "the `<` of {f} starts no tag, comment or doctype; a browser reads it as text or as a comment", .{quote(rest)});
        return lt + 1;
    }

    fn comment(s: *Scanner, lt: usize) Allocator.Error!usize {
        const body = lt + "<!--".len;
        for ([_][]const u8{ ">", "->" }) |abrupt| {
            if (std.mem.startsWith(u8, s.html[body..], abrupt)) return body + abrupt.len;
        }
        const dashes = std.mem.indexOfPos(u8, s.html, body, "-->");
        const bang = std.mem.indexOfPos(u8, s.html, body, "--!>");
        const close = @min(dashes orelse s.html.len, bang orelse s.html.len);
        if (close == s.html.len) {
            try s.problem(lt, "a comment the page does not close", .{});
            return close;
        }
        return close + @as(usize, if (close == bang) "--!>".len else "-->".len);
    }

    fn startTag(s: *Scanner, lt: usize) Allocator.Error!usize {
        const r = try s.readTag(lt) orelse return s.html.len;
        const name = r.name;
        const opens = !r.self_closing and isForeign(name);
        if (s.foreign > 0 and (isRawText(name) or isOneOf(name, &.{ "noscript", "plaintext" }))) {
            try s.problem(lt, "a <{s}> inside <svg> or <math>, whose text a browser reads as markup or not by what came before it", .{name});
            try s.push(lt, r, "");
            s.foreign += @intFromBool(opens);
            return r.end;
        }
        s.foreign += @intFromBool(opens);
        if (std.mem.eql(u8, name, "noscript")) {
            try s.problem(lt, "a <noscript>, whose text a browser reads as markup or as text by whether scripts run", .{});
        }
        if (std.mem.eql(u8, name, "plaintext")) {
            try s.problem(lt, "a <plaintext>: a browser reads the rest of the page as text", .{});
            try s.push(lt, r, s.html[r.end..]);
            return s.html.len;
        }
        if (!isRawText(name)) {
            try s.push(lt, r, "");
            return r.end;
        }
        const close = endTagOf(s.html, r.end, name) orelse {
            try s.problem(lt, "the <{s}> is not closed; a browser reads the rest of the page as its text", .{name});
            try s.push(lt, r, s.html[r.end..]);
            return s.html.len;
        };
        const text = s.html[r.end..close];
        if (std.mem.eql(u8, name, "script") and std.mem.indexOf(u8, text, "<!--") != null) {
            try s.problem(lt, "a <script> whose text holds `<!--`, which a browser may read past its first end tag", .{});
        }
        try s.push(lt, r, text);
        return close;
    }

    fn endTag(s: *Scanner, lt: usize) Allocator.Error!usize {
        const r = try s.readTag(lt) orelse return s.html.len;
        s.foreign -= @intFromBool(s.foreign > 0 and isForeign(r.name));
        return r.end;
    }

    fn push(s: *Scanner, lt: usize, r: Read, text: []const u8) Allocator.Error!void {
        const line = s.lineOf(lt);
        try s.tags.append(s.alloc, .{ .name = r.name, .attrs = r.attrs, .line = line, .text = text });
    }

    const Read = struct { name: []const u8, attrs: []const Attr, end: usize, self_closing: bool };

    /// The tag at `lt` (a start or an end tag), or null with a problem when the page ends before it does; a `<` inside it is a problem.
    fn readTag(s: *Scanner, lt: usize) Allocator.Error!?Read {
        const h = s.html;
        var j = lt + 1 + @intFromBool(h[lt + 1] == '/');
        const name_start = j;
        while (j < h.len and !isSpace(h[j]) and h[j] != '/' and h[j] != '>') j += 1;
        const name = try std.ascii.allocLowerString(s.alloc, h[name_start..j]);
        var attrs: std.ArrayList(Attr) = .empty;
        var slash = false;
        while (true) {
            while (j < h.len and (isSpace(h[j]) or h[j] == '/')) : (j += 1) slash = h[j] == '/';
            if (j >= h.len) break;
            if (h[j] == '>') {
                if (std.mem.indexOfScalar(u8, h[lt + 1 .. j], '<') != null) {
                    try s.problem(lt, "a `<` inside the tag {f}; a browser reads it as part of a name or a value", .{quote(h[lt .. j + 1])});
                }
                return .{ .name = name, .attrs = attrs.items, .end = j + 1, .self_closing = slash };
            }
            slash = false;
            const attr_start = j;
            j += 1;
            while (j < h.len and !isSpace(h[j]) and h[j] != '/' and h[j] != '>' and h[j] != '=') j += 1;
            const attr_name = try std.ascii.allocLowerString(s.alloc, h[attr_start..j]);
            while (j < h.len and isSpace(h[j])) j += 1;
            var value: []const u8 = "";
            if (j < h.len and h[j] == '=') {
                j += 1;
                while (j < h.len and isSpace(h[j])) j += 1;
                if (j < h.len and (h[j] == '"' or h[j] == '\'')) {
                    const close = std.mem.indexOfScalarPos(u8, h, j + 1, h[j]) orelse break;
                    value = h[j + 1 .. close];
                    j = close + 1;
                } else {
                    const start = j;
                    while (j < h.len and !isSpace(h[j]) and h[j] != '>') j += 1;
                    value = h[start..j];
                }
            }
            try attrs.append(s.alloc, .{ .name = attr_name, .value = value });
        }
        try s.problem(lt, "the tag {f} is not closed before the page ends", .{quote(h[lt..])});
        return null;
    }
};

/// HTML's white space: tab, line feed, form feed, carriage return and space.
fn isSpace(c: u8) bool {
    return c == '\t' or c == '\n' or c == 0x0c or c == '\r' or c == ' ';
}

fn isOneOf(name: []const u8, names: []const []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, name, n)) return true;
    return false;
}

fn isRawText(name: []const u8) bool {
    return isOneOf(name, &raw_text);
}

fn isForeign(name: []const u8) bool {
    return isOneOf(name, &.{ "svg", "math" });
}

/// The index of the end tag of `name` at or after `from` (`</name` in any case, then white space, `/` or `>`), or null.
fn endTagOf(html: []const u8, from: usize, name: []const u8) ?usize {
    var i = from;
    while (std.mem.indexOfPos(u8, html, i, "</")) |lt| : (i = lt + 1) {
        const after = lt + 2 + name.len;
        if (after < html.len and std.ascii.eqlIgnoreCase(html[lt + 2 .. after], name) and
            (isSpace(html[after]) or html[after] == '/' or html[after] == '>')) return lt;
    }
    return null;
}

// ---- attribute values ----------------------------------------------------------------------------------------------------------

/// The named character references decoded; any other name makes a value unknown. Compared in lower case.
const named = [_]struct { []const u8, []const u8 }{
    .{ "amp", "&" },
    .{ "lt", "<" },
    .{ "gt", ">" },
    .{ "quot", "\"" },
    .{ "apos", "'" },
    .{ "colon", ":" },
    .{ "tab", "\t" },
    .{ "newline", "\n" },
};

/// The value `raw` of an attribute as a browser reads it: each character reference (`&#106;`, `&#x6A;`, `&colon;`, the `;` optional)
/// decoded in one pass, a code point of 0, above U+10FFFF or a surrogate as U+FFFD. Null when a named reference is not one `named`
/// knows: the value cannot be read, and the checks take it for the worst.
pub fn decode(alloc: Allocator, raw: []const u8) Allocator.Error!?[]const u8 {
    if (std.mem.indexOfScalar(u8, raw, '&') == null) return raw;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        const ref = reference(raw[i..]);
        if (ref.len == 0) {
            try out.append(alloc, raw[i]);
            i += 1;
            continue;
        }
        i += ref.len;
        const body = std.mem.trimRight(u8, ref[1..], ";");
        if (body[0] != '#') {
            const c = lookup(body) orelse return null;
            try out.appendSlice(alloc, c);
            continue;
        }
        const hex = body[1] == 'x' or body[1] == 'X';
        const cp = std.fmt.parseInt(u21, body[1 + @as(usize, @intFromBool(hex)) ..], if (hex) 16 else 10) catch 0;
        const ok = cp != 0 and cp <= 0x10FFFF and (cp < 0xD800 or cp > 0xDFFF);
        try out.print(alloc, "{u}", .{if (ok) cp else 0xFFFD});
    }
    return out.items;
}

/// The character reference at the start of `s` (`&#x` and hex digits, `&#` and digits, or `&` and a letter then letters and digits,
/// each with its `;` when one follows), or "" when `s` does not start with one.
fn reference(s: []const u8) []const u8 {
    if (s.len < 2 or s[0] != '&') return "";
    var j: usize = 1;
    if (s[1] == '#') {
        const hex = s.len > 2 and (s[2] == 'x' or s[2] == 'X');
        j = 2 + @as(usize, @intFromBool(hex));
        const digits = j;
        while (j < s.len and (if (hex) std.ascii.isHex(s[j]) else std.ascii.isDigit(s[j]))) j += 1;
        if (j == digits) return "";
    } else {
        if (!std.ascii.isAlphabetic(s[1])) return "";
        while (j < s.len and std.ascii.isAlphanumeric(s[j])) j += 1;
    }
    return s[0 .. j + @intFromBool(j < s.len and s[j] == ';')];
}

fn lookup(name: []const u8) ?[]const u8 {
    for (named) |n| if (std.ascii.eqlIgnoreCase(name, n[0])) return n[1];
    return null;
}

/// The URL the attribute value `raw` holds, as a browser reads it: decoded (`decode`), then, as its URL parser does, tabs, line feeds and
/// carriage returns taken out, and leading control characters and spaces. Null when it cannot be decoded.
pub fn urlOf(alloc: Allocator, raw: []const u8) Allocator.Error!?[]const u8 {
    return try cleanUrl(alloc, try decode(alloc, raw) orelse return null);
}

fn cleanUrl(alloc: Allocator, decoded: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (decoded) |c| {
        if (c == '\t' or c == '\n' or c == '\r' or (out.items.len == 0 and c <= ' ')) continue;
        try out.append(alloc, c);
    }
    return out.items;
}

/// The scheme of `url` (`[a-zA-Z][a-zA-Z0-9+.-]*` before a `:`), or null.
fn schemeOf(url: []const u8) ?[]const u8 {
    if (url.len == 0 or !std.ascii.isAlphabetic(url[0])) return null;
    for (url[1..], 1..) |c, k| {
        if (c == ':') return url[0..k];
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '.' and c != '-') return null;
    }
    return null;
}

/// Whether the attribute value `raw` names a URL that runs script or holds a document (`javascript:`, `data:`, `vbscript:`), or cannot
/// be read (`decode`).
pub fn isScriptUrl(alloc: Allocator, raw: []const u8) Allocator.Error!bool {
    const url = try urlOf(alloc, raw) orelse return true;
    const scheme = schemeOf(url) orelse return false;
    return isOneOfIgnoreCase(scheme, &.{ "javascript", "data", "vbscript" });
}

/// Whether the attribute value `raw` names another origin: a URL with a scheme, or one that starts with two of `/` and `\` (a browser
/// reads `\` as `/` there), or cannot be read (`decode`).
pub fn isExternalUrl(alloc: Allocator, raw: []const u8) Allocator.Error!bool {
    return isExternal(try urlOf(alloc, raw) orelse return true);
}

/// Whether the URL `url`, as read, names another origin: it has a scheme, or starts with two of `/` and `\`.
pub fn isExternal(url: []const u8) bool {
    if (schemeOf(url) != null) return true;
    return url.len >= 2 and (url[0] == '/' or url[0] == '\\') and (url[1] == '/' or url[1] == '\\');
}

fn isOneOfIgnoreCase(name: []const u8, names: []const []const u8) bool {
    for (names) |n| if (std.ascii.eqlIgnoreCase(name, n)) return true;
    return false;
}

/// Whether an attribute takes a URL a browser may load or go to: every name ending in `href` (`href`, `xlink:href`), `src`, `action`,
/// `formaction` and `data`.
pub fn isUrlAttr(name: []const u8) bool {
    return std.mem.endsWith(u8, name, "href") or isOneOf(name, &.{ "src", "action", "formaction", "data" });
}

/// The value of the first attribute of `tag` named `name`, or null.
pub fn attr(tag: Tag, name: []const u8) ?[]const u8 {
    for (tag.attrs) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
    return null;
}
