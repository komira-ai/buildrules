//! The constructs a build file can use that the build engine does not read as Buck2 reads them, and the scan that finds them in a file.
//!
//! `buildrules convert` copies a BUCK file to RULES byte for byte, so a construct whose meaning differs under the engine would build
//! differently under the two systems while the two files say the same. Such a file is refused, with the line of each use, and not
//! copied. The table is two lists:
//!
//! - `read_differently`: the names of Buck2 that the engine does not read (README.md, "Refused constructs", lists them with the reason);
//! - the engine's stubs (`rule.stubs.all`, docs/prelude-stubs.md): the natives the engine gives every file and fails when called (none
//!   now). Read from the engine itself, so a stub the engine implements is accepted here in the same change.
//!
//! A use is an identifier token of the name, as the engine's own lexer gives the tokens: a name in a string or a comment is not a use,
//! and a name in an f-string's expression is. Every identifier is a use, whether it is called, read, or the field of a struct
//! (`native.enforce_visibility_intersection`): the scan errs toward refusing a file, never toward copying one that builds differently.

const std = @import("std");
const syntax = @import("starlark_syntax");
const stubs = @import("rule").stubs;
const Allocator = std.mem.Allocator;

/// A name of Buck2 that the engine does not read, and why the file is refused.
pub const Construct = struct { name: []const u8, why: []const u8 };

/// The names of Buck2 the engine does not read, sorted by name. README.md's table lists the same, and a test holds the two equal.
pub const read_differently = [_]Construct{
    .{ .name = "enforce_visibility_intersection", .why = "the build engine does not read it (engine/rule/package_file.zig), so a package's visibility is not intersected with its parent's" },
};

/// Why a file that calls a stub is refused.
pub const stub_why = "the build engine does not implement it yet (docs/prelude-stubs.md)";

/// Why the use of `name` is refused, or null when the engine reads it as Buck2 does.
pub fn why(name: []const u8) ?[]const u8 {
    for (read_differently) |c| if (std.mem.eql(u8, c.name, name)) return c.why;
    for (stubs.all) |s| if (std.mem.eql(u8, s, name)) return stub_why;
    return null;
}

/// One use of a refused name: the line it is on (from 1), the name, and why it is refused.
pub const Use = struct { line: usize, name: []const u8, why: []const u8 };

/// What the scan of a file found.
pub const Scan = union(enum) {
    /// Every use of a refused name, in the order of the file; empty when there is none.
    uses: []const Use,
    /// The file is not Starlark: the line of the lexer's error and its message.
    not_starlark: struct { line: usize, message: []const u8 },
};

/// The uses of refused names in the Starlark source `src`. Allocates the result, and the lexer's tokens, in `a` (an arena suits it).
pub fn scan(a: Allocator, src: []const u8) Allocator.Error!Scan {
    var uses: std.ArrayList(Use) = .empty;
    var lx = syntax.lexer.Lexer.init(a, src);
    while (true) {
        const t = lx.next() catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Lex => {
                const f = lx.failure.?;
                return .{ .not_starlark = .{ .line = lineAt(src, f.begin), .message = try std.fmt.allocPrint(a, "{f}", .{f}) } };
            },
        } orelse break;
        const name = switch (t.token) {
            .identifier => |n| n,
            else => continue,
        };
        const reason = why(name) orelse continue;
        try uses.append(a, .{ .line = lineAt(src, t.begin), .name = name, .why = reason });
    }
    return .{ .uses = uses.items };
}

/// The line (from 1) of the byte at `offset` in `src`.
pub fn lineAt(src: []const u8, offset: usize) usize {
    return std.mem.count(u8, src[0..offset], "\n") + 1;
}
