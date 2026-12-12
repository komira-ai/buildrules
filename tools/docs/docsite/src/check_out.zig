// SPDX-License-Identifier: Apache-2.0
//! The codes of check-dist (check_dist.zig) and the list its checks add their refusals to. Pure: no I/O.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The rule a refusal names. Each has a fixture site under testdata/check_dist/ that breaks it alone; the llms codes are llms-lint's
/// (llms_lint.zig), which check-dist runs on the same files.
pub const Code = enum {
    @"html-scan",
    @"script-inline",
    @"style-inline",
    @"handler-attr",
    @"url-scheme",
    origin,
    csp,
    @"css-import",
    @"script-api",
    @"link-dead",
    @"anchor-dead",
    orphan,
    twin,
    title,
    contrast,
    @"file-kind",
    required,
    budget,
    @"skill-tree",
    @"skill-tarball",
    @"llms-h1",
    @"llms-summary",
    @"llms-base-url",
    @"llms-item",
    @"llms-dead-url",
    @"llms-unlisted",
    @"llms-full-order",
    @"llms-template",
};

/// One refusal: the rule, the file of dist (its path from the dist root), the line from 1 (0 when it names the whole file), and one
/// sentence saying what is wrong and what was found.
pub const Refusal = struct { code: Code, file: []const u8, line: u32, message: []const u8 };

/// The refusals being collected; every message is allocated from `alloc`.
pub const Out = struct {
    alloc: Allocator,
    list: std.ArrayList(Refusal) = .empty,

    /// Adds the refusal of `code` at `file:line` (0 for the whole file) with the message `formatted`, which the caller formats with
    /// `std.fmt.allocPrint(o.alloc, ...)`: a failure to format is handled here, and no copy of this function is made per message.
    pub fn add(o: *Out, code: Code, file: []const u8, line: usize, formatted: Allocator.Error![]u8) Allocator.Error!void {
        const message = try formatted;
        try o.list.append(o.alloc, .{ .code = code, .file = file, .line = @intCast(line), .message = message });
    }
};
