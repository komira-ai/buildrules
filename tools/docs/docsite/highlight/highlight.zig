// SPDX-License-Identifier: Apache-2.0
//! The highlighted HTML of a code block: its text, HTML-escaped, with each span a tokenizer finds in a `<span class="hl-KIND">`
//! (scan.zig names the kinds; theme/light.css and theme/dark.css colour them). The languages and the names an info string gives them:
//!
//! | name | tokenizer |
//! |---|---|
//! | `sh`, `bash`, `shell` | sh.zig |
//! | `toml` | toml.zig |
//! | `json` | json.zig |
//! | `python` | python.zig |
//! | `rust` | rust.zig |
//! | `zig` | zig.zig |
//! | `mojo` | mojo.zig |
//! | `sql` | sql.zig |
//! | `proto` | proto.zig |
//! | `typescript` | typescript.zig |
//!
//! The language is the first word of the info string (up to a space or a tab), compared exactly; a block of any other language, or
//! with no info string, is its escaped text with no span. With the tags taken out and `&amp;`, `&lt;`, `&gt;` and `&quot;` read back,
//! the HTML is the block byte for byte: a span is never empty, never inside another, and holds the bytes it covers and nothing more.
//! `&`, `<`, `>` and `"` are escaped as cmark-gfm escapes them in a code block, so a `<script>` in a block is text. The output is a
//! function of the block and the info string only. Pure: no I/O; what it returns was allocated with the allocator it was given.

const std = @import("std");
const scan = @import("scan.zig");
const Allocator = std.mem.Allocator;
const Kind = scan.Kind;
const Span = scan.Span;

pub const Lang = enum { sh, toml, json, python, rust, zig, mojo, sql, proto, typescript };

const tokenizers = std.EnumArray(Lang, scan.Tokenizer).init(.{
    .sh = @import("sh.zig").tokenize,
    .toml = @import("toml.zig").tokenize,
    .json = @import("json.zig").tokenize,
    .python = @import("python.zig").tokenize,
    .rust = @import("rust.zig").tokenize,
    .zig = @import("zig.zig").tokenize,
    .mojo = @import("mojo.zig").tokenize,
    .sql = @import("sql.zig").tokenize,
    .proto = @import("proto.zig").tokenize,
    .typescript = @import("typescript.zig").tokenize,
});

const names = [_]struct { []const u8, Lang }{
    .{ "bash", .sh },
    .{ "json", .json },
    .{ "mojo", .mojo },
    .{ "proto", .proto },
    .{ "python", .python },
    .{ "rust", .rust },
    .{ "sh", .sh },
    .{ "shell", .sh },
    .{ "sql", .sql },
    .{ "toml", .toml },
    .{ "typescript", .typescript },
    .{ "zig", .zig },
};

/// The language an info string names, or null for one it does not know.
pub fn lang(info: []const u8) ?Lang {
    const end = std.mem.indexOfAny(u8, info, " \t") orelse info.len;
    for (names) |n| {
        if (std.mem.eql(u8, n[0], info[0..end])) return n[1];
    }
    return null;
}

/// The spans of `code` read as `l`, in order; the caller frees them with `alloc`.
pub fn spans(alloc: Allocator, l: Lang, code: []const u8) Allocator.Error![]Span {
    return scan.collect(alloc, code, tokenizers.get(l));
}

const close_tag = "</span>";

fn openTag(kind: Kind) [3][]const u8 {
    return .{ "<span class=\"hl-", @tagName(kind), "\">" };
}

/// The highlighted HTML of `code`, a block whose info string is `info`; the caller frees it with `alloc`.
pub fn html(alloc: Allocator, info: []const u8, code: []const u8) Allocator.Error![]u8 {
    const found: []const Span = if (lang(info)) |l| try spans(alloc, l, code) else &.{};
    defer alloc.free(found);
    var size = escapedLen(code);
    for (found) |sp| {
        for (openTag(sp.kind)) |part| size += part.len;
        size += close_tag.len;
    }
    const out = try alloc.alloc(u8, size);
    var w = Fill{ .buf = out };
    var at: usize = 0;
    for (found) |sp| {
        w.escape(code[at..sp.start]);
        for (openTag(sp.kind)) |part| w.put(part);
        w.escape(code[sp.start..sp.end]);
        w.put(close_tag);
        at = sp.end;
    }
    w.escape(code[at..]);
    return out;
}

/// What a byte is written as.
fn entity(c: u8) ?[]const u8 {
    return switch (c) {
        '&' => "&amp;",
        '<' => "&lt;",
        '>' => "&gt;",
        '"' => "&quot;",
        else => null,
    };
}

fn escapedLen(text: []const u8) usize {
    var n: usize = 0;
    for (text) |c| n += if (entity(c)) |e| e.len else 1;
    return n;
}

/// Writes into memory of exactly the size `html` computed.
const Fill = struct {
    buf: []u8,
    len: usize = 0,

    fn put(w: *Fill, bytes: []const u8) void {
        @memcpy(w.buf[w.len..][0..bytes.len], bytes);
        w.len += bytes.len;
    }

    fn escape(w: *Fill, text: []const u8) void {
        for (text) |c| {
            if (entity(c)) |e| w.put(e) else w.put(&.{c});
        }
    }
};
