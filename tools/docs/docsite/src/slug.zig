// SPDX-License-Identifier: Apache-2.0
//! The id of a heading, by the rule GitHub gives a heading of a Markdown page its anchor:
//!
//! - the heading's text (render.zig says which text) in lower case;
//! - every character that is not a letter, a digit, `_`, `-` or a space taken out;
//! - each space made a `-`;
//! - a page's second heading of one id gets `-1` after it, its third `-2`, and so on, counted per id before the suffix.
//!
//! Like GitHub's, the count is by the id before the suffix only: a heading whose own text gives `a-1`, after two headings `a`, also gets
//! `a-1`. A heading with no letter or digit at all gets the empty id (and `-1`, `-2`, ... after it).
//!
//! Letters and digits are those of ASCII; a byte of a UTF-8 sequence (128 and up) is kept as it is, so a letter outside ASCII stays, but is
//! not made lower case, and punctuation outside ASCII is not taken out. Pure: no I/O; what it returns was allocated with the allocator it
//! was given.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// `text` as the id before the suffix.
pub fn base(alloc: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out = try std.ArrayList(u8).initCapacity(alloc, text.len);
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c >= 0x80) {
            out.appendAssumeCapacity(std.ascii.toLower(c));
        } else if (c == ' ') {
            out.appendAssumeCapacity('-');
        }
    }
    return out.items;
}

/// The ids of one page, in the order of its headings.
pub const Slugger = struct {
    /// Each id before the suffix the page has given so far, and how many headings had it.
    seen: std.ArrayList(Seen) = .empty,

    const Seen = struct { id: []const u8, count: usize };

    /// The id of the page's next heading, whose text is `text`.
    pub fn next(self: *Slugger, alloc: Allocator, text: []const u8) Allocator.Error![]const u8 {
        const id = try base(alloc, text);
        for (self.seen.items) |*s| {
            if (std.mem.eql(u8, s.id, id)) {
                const out = try std.fmt.allocPrint(alloc, "{s}-{d}", .{ id, s.count });
                s.count += 1;
                return out;
            }
        }
        try self.seen.append(alloc, .{ .id = id, .count = 1 });
        return id;
    }
};
