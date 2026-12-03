//! An allocator that hands every allocation to its child and frees them all together (`deinit`): an arena that does not pool. Each allocation
//! of the code that uses it is an allocation of the child, so an allocation that fails in the child fails that very allocation (a test that
//! fails the child's n-th allocation reaches the n-th of the code; a pooling arena serves most from a block it already holds). As in an arena,
//! `free` does nothing and a block never grows in place; one may shrink, and keeps its room.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

pub const Bulk = struct {
    child: Allocator,
    /// The newest block; each names the one before.
    last: ?*Header = null,

    /// Just before the memory handed out: what the child gave, to give back.
    const Header = struct { prev: ?*Header, base: [*]u8, len: usize, alignment: Alignment };

    pub fn init(child: Allocator) Bulk {
        return .{ .child = child };
    }

    pub fn allocator(b: *Bulk) Allocator {
        return .{ .ptr = b, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// Frees every block.
    pub fn deinit(b: *Bulk) void {
        while (b.last) |h| {
            b.last = h.prev;
            b.child.rawFree(h.base[0..h.len], h.alignment, @returnAddress());
        }
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ra: usize) ?[*]u8 {
        const b: *Bulk = @ptrCast(@alignCast(ctx));
        const al = Alignment.max(alignment, .of(Header));
        const off = al.forward(@sizeOf(Header));
        // A length so large the sum saturates is one the child cannot give.
        const total = off +| len;
        const base = b.child.rawAlloc(total, al, ra) orelse return null;
        const h: *Header = @ptrCast(@alignCast(base + off - @sizeOf(Header)));
        h.* = .{ .prev = b.last, .base = base, .len = total, .alignment = al };
        b.last = h;
        return base + off;
    }

    fn resize(_: *anyopaque, memory: []u8, _: Alignment, new_len: usize, _: usize) bool {
        return new_len <= memory.len;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) ?[*]u8 {
        return if (resize(ctx, memory, alignment, new_len, ra)) memory.ptr else null;
    }

    fn free(_: *anyopaque, _: []u8, _: Alignment, _: usize) void {}
};
