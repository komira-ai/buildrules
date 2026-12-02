//! Where the keys and values of a parsed tree stand in their source: the line of every key and value of every table, and of every element
//! of every array, as `parseLines` (parse.zig) records them while it parses.
//!
//! A table's records are in the order of its keys (`Table.keys`), one for each, so the record of key `i` is `entry(table, i)`. The root
//! table has no line of its own; its keys do. Nothing here is read from the tree: a table or an array built by hand, or a key added after
//! the parse, has no record, and `entry` and `element` answer null for it.

const std = @import("std");
const tree = @import("toml.zig");
const Allocator = std.mem.Allocator;
const Table = tree.Table;
const Array = tree.Array;

/// The lines, from 1, of one key/value pair of a table.
pub const Place = struct {
    /// The line of the key. A table a `[header]` defines is at that header's line, even when an earlier header's path or dotted key
    /// created it; a table nothing defined (the parent `a` of `[a.b]`, or of `a.b = 1`) is at the line of its first mention.
    key: u32,
    /// The line the value starts on: for a table, the line of its key; for an array of tables (`[[a]]`), the line of its first header.
    value: u32,
};

pub const Lines = struct {
    /// The offset of the first byte of each line: line n starts at `starts[n - 1]`, and `starts[0]` is 0.
    starts: []const usize = &[_]usize{0},
    tables: std.AutoHashMapUnmanaged(*const Table, std.ArrayList(Place)) = .empty,
    arrays: std.AutoHashMapUnmanaged(*const Array, std.ArrayList(u32)) = .empty,

    /// The lines of `src`, with no record yet; everything is allocated from `arena`. A line ends after a line feed, so a carriage return
    /// before one is part of the line it ends.
    pub fn index(arena: Allocator, src: []const u8) Allocator.Error!Lines {
        const starts = try arena.alloc(usize, std.mem.count(u8, src, "\n") + 1);
        starts[0] = 0;
        var n: usize = 1;
        for (src, 0..) |c, i| {
            if (c != '\n') continue;
            starts[n] = i + 1;
            n += 1;
        }
        return .{ .starts = starts };
    }

    /// The line, from 1, of the byte at `offset` (an offset past the end is on the last line).
    pub fn lineOf(self: *const Lines, offset: usize) u32 {
        // starts[lo] <= offset always holds (starts[0] is 0); the answer is the last such lo.
        var lo: usize = 0;
        var hi: usize = self.starts.len;
        while (hi - lo > 1) {
            const mid = lo + (hi - lo) / 2;
            if (self.starts[mid] <= offset) lo = mid else hi = mid;
        }
        return @intCast(lo + 1);
    }

    /// The record of key `i` of `table`, or null when the parse made none.
    pub fn entry(self: *const Lines, table: *const Table, i: usize) ?Place {
        const list = self.tables.get(table) orelse return null;
        if (i >= list.items.len) return null;
        return list.items[i];
    }

    /// The line element `i` of `array` starts on, or null when the parse made no record of it.
    pub fn element(self: *const Lines, array: *const Array, i: usize) ?u32 {
        const list = self.arrays.get(array) orelse return null;
        if (i >= list.items.len) return null;
        return list.items[i];
    }

    /// Records the key the parser just added to `table` (the last of its keys), the key at offset `key_at` and its value at `value_at`.
    pub fn addKey(self: *Lines, arena: Allocator, table: *const Table, key_at: usize, value_at: usize) Allocator.Error!void {
        const slot = try self.tables.getOrPut(arena, table);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        try slot.value_ptr.append(arena, .{ .key = self.lineOf(key_at), .value = self.lineOf(value_at) });
    }

    /// Records the element the parser just appended to `array`, which starts at offset `at`.
    pub fn addElement(self: *Lines, arena: Allocator, array: *const Array, at: usize) Allocator.Error!void {
        const slot = try self.arrays.getOrPut(arena, array);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        try slot.value_ptr.append(arena, self.lineOf(at));
    }

    /// Moves `key` of `table` and its value to the line of offset `at`: a header defined the table the key holds, which an earlier
    /// header's path created. Does nothing for a key the parse made no record of.
    pub fn define(self: *Lines, table: *const Table, key: []const u8, at: usize) void {
        const list = self.tables.getPtr(table) orelse return;
        const i = table.index.get(key) orelse return;
        if (i >= list.items.len) return;
        const line = self.lineOf(at);
        list.items[i] = .{ .key = line, .value = line };
    }
};
