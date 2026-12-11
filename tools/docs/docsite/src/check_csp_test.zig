//! check_csp.zig: csp_default_self_only (the policy of the docs design, directive by directive, allows the site itself and nothing
//! else), and the directive each kind of tag is governed by.

const std = @import("std");
const csp = @import("check_csp.zig");
const html = @import("check_html.zig");
const t = std.testing;

test "csp_default_self_only" {
    // Written by hand from the docs design: every directive, and every source of each, which is 'self' or 'none' and nothing else.
    const want = [_][2][]const u8{
        .{ "default-src", "'none'" },
        .{ "script-src", "'self'" },
        .{ "style-src", "'self'" },
        .{ "img-src", "'self'" },
        .{ "base-uri", "'none'" },
        .{ "form-action", "'none'" },
        .{ "frame-ancestors", "'none'" },
        .{ "object-src", "'none'" },
    };
    try t.expectEqual(want.len, csp.directives.len);
    for (want, csp.directives) |w, d| {
        try t.expectEqualStrings(w[0], d.name);
        try t.expectEqualStrings(w[1], d.sources);
    }
    // No directive lets a script fetch, and none allows an inline or evaluated script or style.
    try t.expectEqual(null, csp.sourcesOf("connect-src"));
    try t.expect(std.mem.indexOf(u8, csp.default_policy, "unsafe-") == null);
    try t.expect(std.mem.indexOf(u8, csp.default_policy, "*") == null);
    try t.expect(csp.allowsSelf("'self'"));
    try t.expect(csp.allowsSelf("'none' 'self'"));
    try t.expect(!csp.allowsSelf("'none'"));
    try t.expect(!csp.allowsSelf("self https://e.example"));
    try t.expect(!csp.allowsSelf(""));
}

fn tag(name: []const u8, attrs: []const html.Attr) html.Tag {
    return .{ .name = name, .attrs = attrs, .line = 1, .text = "" };
}

/// The directive and sources `governs` gives the tag, as `directive sources`, or "" for none.
fn governed(buf: []u8, x: html.Tag) ![]const u8 {
    const g = csp.governs(x) orelse return "";
    return std.fmt.bufPrint(buf, "{s} {s}", .{ g.directive, g.sources });
}

test "the directive each tag that loads something is governed by, and default-src for a fetch the policy names no directive for" {
    var buf: [100]u8 = undefined;
    const rows = [_]struct { html.Tag, []const u8 }{
        .{ tag("script", &.{}), "script-src 'self'" },
        .{ tag("img", &.{}), "img-src 'self'" },
        .{ tag("image", &.{}), "img-src 'self'" },
        .{ tag("iframe", &.{}), "frame-src 'none'" },
        .{ tag("frame", &.{}), "frame-src 'none'" },
        .{ tag("object", &.{}), "object-src 'none'" },
        .{ tag("embed", &.{}), "object-src 'none'" },
        .{ tag("audio", &.{}), "media-src 'none'" },
        .{ tag("video", &.{}), "media-src 'none'" },
        .{ tag("source", &.{}), "media-src 'none'" },
        .{ tag("source", &.{.{ .name = "srcset", .value = "/a.png" }}), "img-src 'self'" },
        .{ tag("track", &.{}), "media-src 'none'" },
        .{ tag("form", &.{}), "form-action 'none'" },
        .{ tag("base", &.{}), "base-uri 'none'" },
        .{ tag("link", &.{.{ .name = "rel", .value = "Stylesheet" }}), "style-src 'self'" },
        .{ tag("link", &.{.{ .name = "rel", .value = "alternate stylesheet" }}), "style-src 'self'" },
        .{ tag("link", &.{.{ .name = "rel", .value = "modulepreload" }}), "script-src 'self'" },
        .{ tag("link", &.{.{ .name = "rel", .value = "icon" }}), "img-src 'self'" },
        .{ tag("link", &.{.{ .name = "rel", .value = "apple-touch-icon" }}), "img-src 'self'" },
        .{ tag("link", &.{.{ .name = "rel", .value = "\talternate\n" }}), "" },
        .{ tag("link", &.{.{ .name = "rel", .value = "canonical" }}), "" },
        .{ tag("link", &.{.{ .name = "rel", .value = "preload" }}), "default-src 'none'" },
        .{ tag("link", &.{}), "default-src 'none'" },
        .{ tag("a", &.{.{ .name = "href", .value = "/x" }}), "" },
        .{ tag("p", &.{}), "" },
    };
    for (rows) |row| try t.expectEqualStrings(row[1], try governed(&buf, row[0]));
}
