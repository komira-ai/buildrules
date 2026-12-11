// SPDX-License-Identifier: Apache-2.0
//! The Content-Security-Policy the site is served under, and the directive that governs what each tag of a page loads, for check-dist
//! (check_dist.zig, code `csp`). check-dist refuses the markup the policy blocks outright (an inline script, an inline style, an event
//! attribute) by codes of their own; this is the other direction: a kind of resource the policy has no source for (a frame, a form, a
//! video) would be blocked in a reader's browser, silently, and is found here instead. Pure: no I/O.

const std = @import("std");
const html = @import("check_html.zig");

/// The policy of the docs design: nothing by default, scripts, style sheets and images from the site itself, no `<base>`, no form, no
/// frame of the site in another page, no plug-in. A page is held to it whatever its own `<meta>` says: a meta policy can only narrow
/// the one the site is served under.
pub const default_policy = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; base-uri 'none'; " ++
    "form-action 'none'; frame-ancestors 'none'; object-src 'none'";

pub const Directive = struct { name: []const u8, sources: []const u8 };

/// The directives of `default_policy`, each name with its sources as written.
pub const directives = parse(default_policy);

fn parse(comptime policy: []const u8) [std.mem.count(u8, policy, ";") + 1]Directive {
    var out: [std.mem.count(u8, policy, ";") + 1]Directive = undefined;
    var it = std.mem.splitScalar(u8, policy, ';');
    var k = 0;
    while (it.next()) |d| : (k += 1) {
        const text = std.mem.trim(u8, d, " ");
        const space = std.mem.indexOfScalar(u8, text, ' ').?;
        out[k] = .{ .name = text[0..space], .sources = text[space + 1 ..] };
    }
    return out;
}

/// The sources of the directive `name`, or null when the policy has none.
pub fn sourcesOf(name: []const u8) ?[]const u8 {
    for (directives) |d| if (std.mem.eql(u8, d.name, name)) return d.sources;
    return null;
}

/// What the policy says of a tag that loads something: the directive that governs it and its sources.
pub const Governed = struct { directive: []const u8, sources: []const u8 };

/// The directive that governs what `tag` loads and the sources it allows, or null when the tag loads nothing the policy governs. A
/// fetch directive the policy lacks falls back to `default-src`. `base-uri` and `form-action` do not fall back (absent, they allow
/// anything), which is why the policy names both.
pub fn governs(tag: html.Tag) ?Governed {
    const directive = directiveOf(tag) orelse return null;
    return .{ .directive = directive, .sources = sourcesOf(directive) orelse fallback };
}

const fallback = sourcesOf("default-src").?;

/// Whether `sources` allows the site itself: it names `'self'`.
pub fn allowsSelf(sources: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, sources, ' ');
    while (it.next()) |s| if (std.mem.eql(u8, s, "'self'")) return true;
    return false;
}

fn directiveOf(tag: html.Tag) ?[]const u8 {
    const n = tag.name;
    if (eqlAny(n, &.{"script"})) return "script-src";
    if (eqlAny(n, &.{ "img", "image" })) return "img-src";
    if (eqlAny(n, &.{ "iframe", "frame" })) return "frame-src";
    if (eqlAny(n, &.{ "object", "embed" })) return "object-src";
    // A <source> with srcset is one of a <picture>, an image; one with src is one of <audio> or <video>.
    if (eqlAny(n, &.{"source"}) and html.attr(tag, "srcset") != null) return "img-src";
    if (eqlAny(n, &.{ "audio", "video", "source", "track" })) return "media-src";
    if (eqlAny(n, &.{"form"})) return "form-action";
    if (eqlAny(n, &.{"base"})) return "base-uri";
    if (!eqlAny(n, &.{"link"})) return null;
    const rel = html.attr(tag, "rel") orelse "";
    if (hasWord(rel, "stylesheet")) return "style-src";
    if (hasWord(rel, "modulepreload")) return "script-src";
    if (hasWord(rel, "icon") or hasWord(rel, "apple-touch-icon")) return "img-src";
    if (hasWord(rel, "alternate") or hasWord(rel, "canonical")) return null;
    return "default-src";
}

fn eqlAny(name: []const u8, names: []const []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, name, n)) return true;
    return false;
}

/// Whether the space-separated `list` holds `word`, case ignored, as a browser reads `rel`.
pub fn hasWord(list: []const u8, word: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, list, " \t\n\r\x0c");
    while (it.next()) |w| if (std.ascii.eqlIgnoreCase(w, word)) return true;
    return false;
}
