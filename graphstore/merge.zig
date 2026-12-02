//! MergeIterator: several tables read as one ordered stream (docs/table-format.md, "Merging tables").
//!
//! The sources are iterators, newest table first. On a key that more than one holds, the newest table's entry wins and the older ones are
//! skipped. A tombstone (a value of exactly the one byte 0xFF) is returned as an entry of kind `tombstone`, so the older values under it stay
//! hidden and a compaction can keep the tombstone; every other value is `live` (its first byte is the caller's version byte, 0x00 today). The
//! format has no delete flag: this value rule is the callers' contract, fixed here.
const std = @import("std");
const Allocator = std.mem.Allocator;
const table = @import("table.zig");

/// The value of a deleted key.
pub const tombstone = [_]u8{0xFF};
/// The first byte of every live value written today.
pub const live_version: u8 = 0x00;

pub const Kind = enum { live, tombstone };

/// One merged entry, borrowed from the iterator of the table it came from: valid until the next `next` on the merge.
pub const MergeEntry = struct { key: []const u8, value: []const u8, kind: Kind };

const Head = struct { entry: ?table.Entry = null, stale: bool = true };

pub const MergeIterator = struct {
    gpa: Allocator,
    sources: []table.Iterator,
    heads: []Head,

    /// `sources` are newest first and stay the caller's (positioned with `seek` or `range` before the first `next`, deinited by the caller after
    /// the merge). The merge advances them; the caller does not call them while it is in use.
    pub fn init(gpa: Allocator, sources: []table.Iterator) Allocator.Error!MergeIterator {
        const heads = try gpa.alloc(Head, sources.len);
        @memset(heads, .{});
        return .{ .gpa = gpa, .sources = sources, .heads = heads };
    }

    pub fn deinit(m: *MergeIterator) void {
        m.gpa.free(m.heads);
    }

    /// The next smallest key of all sources, with the newest table's entry for it; null when every source has ended.
    pub fn next(m: *MergeIterator) anyerror!?MergeEntry {
        // The sources whose entry was the key returned last move on only now, so that entry stayed valid until this call.
        for (m.heads, m.sources) |*h, *s| {
            if (h.stale) {
                h.entry = try s.next();
                h.stale = false;
            }
        }
        var win: ?table.Entry = null;
        for (m.heads) |h| {
            const e = h.entry orelse continue;
            // Strictly less: on equal keys the earlier (newer) source keeps the win.
            if (win == null or std.mem.lessThan(u8, e.key, win.?.key)) win = e;
        }
        const top = win orelse return null;
        for (m.heads) |*h| {
            if (h.entry) |e| h.stale = std.mem.eql(u8, e.key, top.key);
        }
        return .{ .key = top.key, .value = top.value, .kind = if (std.mem.eql(u8, top.value, &tombstone)) .tombstone else .live };
    }
};
