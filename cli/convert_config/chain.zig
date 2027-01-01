//! A list built by appending, whose every `add` allocates one node. The review lines, the reads and the skipped files are kept in one:
//! since each `add` allocates, each call can run out of memory, and the tests' allocation sweep (kit_test.zig) reaches the error path
//! of every call, where an array list that still has room would not allocate.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn Chain(comptime T: type) type {
    return struct {
        first: ?*Node = null,
        last: ?*Node = null,
        len: usize = 0,

        const Self = @This();
        const Node = struct { item: T, next: ?*Node = null };

        pub fn add(c: *Self, a: Allocator, item: T) Allocator.Error!void {
            const n = try a.create(Node);
            n.* = .{ .item = item };
            if (c.last) |last| last.next = n else c.first = n;
            c.last = n;
            c.len += 1;
        }

        /// The items in the order they were added.
        pub fn slice(c: Self, a: Allocator) Allocator.Error![]T {
            const out = try a.alloc(T, c.len);
            var at = c.first;
            for (out) |*o| {
                o.* = at.?.item;
                at = at.?.next;
            }
            return out;
        }
    };
}
