// SPDX-License-Identifier: Apache-2.0
//! The methods a .proto file declares, as `<Service>/<Method>`: what an `[api.excluded]` key of docs.toml must name (excluded-unused).
//!
//! It is a scan of tokens, not a parser of protobuf: comments (`//` to the end of the line, `/* */`) and string literals are skipped; a
//! method is the name after `rpc` directly inside the braces of a `service <Name> {`. A file it cannot make sense of yields the methods it
//! found; the reference pages, built from the descriptors protoc writes, are where a malformed file fails.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Token = union(enum) { word: []const u8, open, close, other };

const Tokens = struct {
    s: []const u8,
    i: usize = 0,

    fn wordChar(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_' or c == '.';
    }

    fn next(t: *Tokens) ?Token {
        while (t.i < t.s.len) {
            const c = t.s[t.i];
            const rest = t.s[t.i..];
            if (std.ascii.isWhitespace(c)) {
                t.i += 1;
            } else if (std.mem.startsWith(u8, rest, "//")) {
                t.i = std.mem.indexOfScalarPos(u8, t.s, t.i, '\n') orelse t.s.len;
            } else if (std.mem.startsWith(u8, rest, "/*")) {
                t.i = if (std.mem.indexOfPos(u8, t.s, t.i + 2, "*/")) |end| end + 2 else t.s.len;
            } else if (c == '"' or c == '\'') {
                t.i += 1;
                while (t.i < t.s.len and t.s[t.i] != c) t.i += if (t.s[t.i] == '\\') 2 else 1;
                t.i += 1;
            } else if (wordChar(c)) {
                var j = t.i;
                while (j < t.s.len and wordChar(t.s[j])) j += 1;
                const word = t.s[t.i..j];
                t.i = j;
                return .{ .word = word };
            } else {
                t.i += 1;
                return switch (c) {
                    '{' => .open,
                    '}' => .close,
                    else => .other,
                };
            }
        }
        return null;
    }
};

/// The methods of `text`, each `<Service>/<Method>`, in the order declared; allocated in `arena`.
pub fn methods(arena: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var tokens: Tokens = .{ .s = text };
    var depth: usize = 0;
    // The service whose braces the scan is in, and their depth.
    var service: ?[]const u8 = null;
    var service_depth: usize = 0;
    // The word before: `service` or `rpc`; then the service's name, until its `{`.
    var after: enum { none, service_kw, service_name, rpc_kw } = .none;
    var name: []const u8 = "";
    while (tokens.next()) |tok| {
        switch (tok) {
            .word => |w| {
                if (after == .service_kw) {
                    name = w;
                    after = .service_name;
                } else if (after == .rpc_kw) {
                    try out.append(arena, try std.mem.concat(arena, u8, &.{ service.?, "/", w }));
                    after = .none;
                } else if (std.mem.eql(u8, w, "service")) {
                    after = .service_kw;
                } else if (service != null and depth == service_depth and std.mem.eql(u8, w, "rpc")) {
                    after = .rpc_kw;
                } else {
                    after = .none;
                }
            },
            .open => {
                depth += 1;
                if (after == .service_name) {
                    service = name;
                    service_depth = depth;
                }
                after = .none;
            },
            .close => {
                if (service != null and depth == service_depth) service = null;
                depth -|= 1;
                after = .none;
            },
            .other => after = .none,
        }
    }
    return out.items;
}
