// SPDX-License-Identifier: Apache-2.0
//! The code blocks of one page and the refusals of its malformed fences: fence.zig finds the fences, info.zig reads each info
//! string against the runner table, and this file joins them. Pure: no I/O.
//!
//! - A code block is a fence whose info string names a language (info.zig). Its text is the fence's lines.
//! - An output fence (```output, ```output stderr) holds what the block before it prints on that stream: each line of the fence and
//!   one "\n" after it, so an empty output fence means no output. It belongs to the block whose closing fence is the last line before
//!   it that is not blank (blank lines may come between), or, past an output fence, to the block that one belongs to; that block must
//!   run: a language of the table that runs, without no_run, ignore or file=. A block takes one output fence of each stream.
//!   Anything else is `fence-output-orphan`, except an output fence after a fence whose own info string was refused: that refusal
//!   is enough, and none is added.
//! - A group=NAME that no other block of the page has is `fence-group-single`: a group of one is a misspelt name.
//! - A fence without a closing fence is `fence-unclosed`: it runs to the end of its container or of the page, and takes the text
//!   after it with it.
//! - A Mojo block takes the hidden lines of the `<!-- mojo-hidden -->` comments next to it (hidden.zig, whose refusals are the page's
//!   too). A ```mojo block (not `module`) whose hidden lines start on line 1 is `hidden-layout`: its program has no line before them
//!   for `def main() raises:` (mojo.zig). A hidden comment after a block stands between it and an output fence, which is then
//!   `fence-output-orphan`: the block and its output come first, the hidden lines before the block.
//!
//! Every refusal names the page (as the caller names it) and a line, from 1: that of the opening fence, or for a `hidden-*` refusal
//! that of its comment (line 1 for a hidden line there); they are in report order
//! (report.before). What `read` returns was allocated with the allocator it was given, which is an arena: no slice is freed alone.

const std = @import("std");
const fence = @import("fence.zig");
const hidden = @import("hidden.zig");
const info = @import("info.zig");
const report = @import("report.zig");
const Allocator = std.mem.Allocator;

/// What a block prints on one stream, as its output fence says.
pub const Output = struct {
    /// The line of the output fence's opening.
    line: u32,
    text: []const u8,
};

pub const Block = struct {
    /// The line of the opening fence in the page, from 1.
    line: u32,
    lang: []const u8,
    /// The info string as the page spells it (a slice of the page): a raw copy of the page keeps it byte for byte.
    info: []const u8,
    attrs: info.Attrs,
    /// The lines of the block.
    body: []const fence.Line,
    /// The hidden lines of a Mojo block, which run with it and are not shown.
    hidden: hidden.Lines = .{},
    stdout: ?Output = null,
    stderr: ?Output = null,
};

pub const Page = struct {
    blocks: []const Block,
    refusals: []report.Refusal,
};

const Refusals = struct {
    file: []const u8,
    list: std.ArrayList(report.Refusal) = .empty,

    /// `read` reserved room for every refusal a page can have: three per fence at most (fence-unclosed; its info string's refusal,
    /// hidden-layout or fence-output-orphan; fence-group-single), and those of the hidden comments (hidden.zig), added last.
    fn add(self: *Refusals, line: usize, code: info.Code, message: []const u8) void {
        self.list.appendAssumeCapacity(.{ .file = self.file, .line = @intCast(line), .code = @tagName(code), .message = message });
    }
};

/// Each line of `body` and one "\n" after it: the text of a block, or the bytes of an output fence.
pub fn text(alloc: Allocator, body: []const fence.Line) Allocator.Error![]const u8 {
    var n: usize = 0;
    for (body) |l| n += l.text.len + 1;
    const out = try alloc.alloc(u8, n);
    var k: usize = 0;
    for (body) |l| {
        @memcpy(out[k..][0..l.text.len], l.text);
        out[k + l.text.len] = '\n';
        k += l.text.len + 1;
    }
    return out;
}

/// Why a block of `lang` with `attrs` does not run, or null when it does.
fn notRun(lang: []const u8, attrs: info.Attrs, langs: []const info.Lang) ?[]const u8 {
    for (langs) |l| {
        if (std.mem.eql(u8, l.name, lang) and !l.runs) return "its language is only shown";
    }
    if (attrs.no_run) return "it is no_run";
    if (attrs.ignore != null) return "it is ignored";
    if (attrs.file != null) return "it is written to a file";
    return null;
}

/// The blocks of `page` (named `file` in every refusal) and its refusals, against the runner table `langs`.
pub fn read(alloc: Allocator, file: []const u8, page: []const u8, langs: []const info.Lang) Allocator.Error!Page {
    const found = try fence.findAll(alloc, page);
    const fs = found.fences;
    const hid = try hidden.attach(alloc, file, fs, found.comments);
    var refusals = Refusals{ .file = file, .list = try std.ArrayList(report.Refusal).initCapacity(alloc, 3 * fs.len + hid.refusals.len) };
    var blocks = try std.ArrayList(Block).initCapacity(alloc, fs.len);
    // For each fence: the block it is (code), or the block its output went to (output), or null.
    const owner = try alloc.alloc(?usize, fs.len);
    // For each fence: its info string was refused.
    const refused = try alloc.alloc(bool, fs.len);
    // Some info string of the page was refused: its group, if it names one, is not known.
    var any_refused = false;
    for (fs, 0..) |f, i| {
        owner[i] = null;
        refused[i] = false;
        if (f.close_line == null) {
            refusals.add(f.line, .@"fence-unclosed", "the fence is never closed: it runs to the end of its container or the page");
        }
        switch (try info.parse(alloc, f.info, langs)) {
            .refused => |p| {
                refused[i] = true;
                any_refused = true;
                refusals.add(f.line, p.code, p.message);
            },
            .code => |c| {
                const h = hid.lines[i];
                if (std.mem.eql(u8, c.lang, "mojo") and !c.attrs.module and h.before.len > 0 and h.before[0].number == 1) {
                    refusals.add(1, .@"hidden-layout", "the block's first line is page line 1, a mojo-hidden line, which leaves no line before it for `def main() raises:`");
                }
                owner[i] = blocks.items.len;
                blocks.appendAssumeCapacity(.{ .line = @intCast(f.line), .lang = c.lang, .info = f.info, .attrs = c.attrs, .body = f.body, .hidden = h });
            },
            .output => |stream| {
                const prev = f.after orelse {
                    refusals.add(f.line, .@"fence-output-orphan", "an output fence follows the code block it belongs to; no code block is just before this one");
                    continue;
                };
                if (refused[prev]) continue;
                const b = owner[prev] orelse {
                    refusals.add(f.line, .@"fence-output-orphan", try std.fmt.allocPrint(alloc, "the output fence at line {d} has no block, so neither has this one", .{fs[prev].line}));
                    continue;
                };
                const block = &blocks.items[b];
                if (notRun(block.lang, block.attrs, langs)) |why| {
                    refusals.add(f.line, .@"fence-output-orphan", try std.fmt.allocPrint(alloc, "the block at line {d} does not run: {s}", .{ block.line, why }));
                    continue;
                }
                const slot = if (stream == .stdout) &block.stdout else &block.stderr;
                if (slot.*) |taken| {
                    refusals.add(f.line, .@"fence-output-orphan", try std.fmt.allocPrint(alloc, "the block at line {d} has its {s} at line {d} already", .{ block.line, @tagName(stream), taken.line }));
                    continue;
                }
                slot.* = .{ .line = @intCast(f.line), .text = try text(alloc, f.body) };
                owner[i] = b;
            },
        }
    }
    // A group of one is only known when every block's group is: a page with a refused info string gets this check once that is fixed.
    for (blocks.items) |b| {
        if (any_refused) break;
        const g = b.attrs.group orelse continue;
        var n: usize = 0;
        for (blocks.items) |o| {
            if (o.attrs.group) |h| n += @intFromBool(std.mem.eql(u8, g, h));
        }
        if (n == 1) refusals.add(b.line, .@"fence-group-single", try std.fmt.allocPrint(alloc, "only this block has group={s}; blocks of one group share a directory, so a group of one is a misspelt name", .{g}));
    }
    refusals.list.appendSliceAssumeCapacity(hid.refusals);
    std.mem.sort(report.Refusal, refusals.list.items, {}, report.before);
    return .{ .blocks = blocks.items, .refusals = refusals.list.items };
}
