//! An allocator for the tests whose `fail_at`th allocation fails and which never grows a block in place, so every growth of an output
//! is one allocation a sweep can fail: layout_test.zig, render_test.zig and sitemap_test.zig. Not a test of its own.

const std = @import("std");

pub const Flaky = struct {
    backing: std.mem.Allocator,
    fail_at: usize,
    calls: usize = 0,
    failed: bool = false,

    pub fn allocator(self: *Flaky) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Flaky = @ptrCast(@alignCast(ctx));
        const i = self.calls;
        self.calls += 1;
        if (i == self.fail_at) {
            self.failed = true;
            return null;
        }
        return self.backing.rawAlloc(len, alignment, ra);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Flaky = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ra);
    }
};
