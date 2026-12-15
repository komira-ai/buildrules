//! The evaluator's memory: a budget of bytes (the memory limit of `Limits`) and allocators that count what they hand out against it.
//!
//! Each module has an arena of its own (module.zig): the values its code makes live there and are freed together when the session ends.
//! The evaluation allocates from a `Counting` allocator over that arena, so every value is counted against the budget when it is made,
//! and the allocation that would pass the limit is the one refused. The frames of function calls whose variables no nested function can
//! read come from a `Counting` allocator over the session's backing allocator, and are given back when the call returns. A host's call
//! of a value after its module ran (`Session.call`) allocates from a `Counting` allocator over an arena the host gives, so what the call
//! makes is counted against the same budget and lives as long as the host's arena.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// What an evaluation may hold: at most `cap` bytes at once (null: no cap).
pub const Budget = struct {
    cap: ?usize,
    held: usize = 0,
    /// Once the cap refused an allocation: the bytes held with it (what the evaluation needed past the cap).
    refused: ?usize = null,
    /// When set, how many more allocations (and growths of one) are made before the machine is made to refuse them: from then on every
    /// one is refused as out of memory, not as the cap (`exhausted`). The tests set it to make each allocation of an evaluation fail in
    /// turn (testkit.zig), as `std.testing.FailingAllocator` does.
    fail_after: ?usize = null,
    exhausted: bool = false,

    /// Whether `n` more bytes fit under the cap; records the refusal when they do not.
    fn admit(b: *Budget, n: usize) bool {
        if (b.fail_after) |k| {
            b.fail_after = if (k == 0) null else k - 1;
            b.exhausted = k == 0;
        }
        if (b.exhausted) return false;
        const cap = b.cap orelse return true;
        if (n <= cap -| b.held) return true;
        b.refused = b.held +| n;
        return false;
    }
};

/// An allocator over `backing` whose allocations count against `budget`; one past it fails as out of memory, and the budget records it,
/// so the evaluator can tell its own limit from the machine's.
pub const Counting = struct {
    backing: Allocator,
    budget: *Budget,

    pub fn allocator(self: *Counting) Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (!self.budget.admit(len)) return null;
        const p = self.backing.rawAlloc(len, alignment, ra) orelse return null;
        self.budget.held += len;
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len and !self.budget.admit(new_len - memory.len)) return false;
        if (!self.backing.rawResize(memory, alignment, new_len, ra)) return false;
        self.budget.held = self.budget.held - memory.len + new_len;
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len and !self.budget.admit(new_len - memory.len)) return null;
        const p = self.backing.rawRemap(memory, alignment, new_len, ra) orelse return null;
        self.budget.held = self.budget.held - memory.len + new_len;
        return p;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ra: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ra);
        self.budget.held -= memory.len;
    }
};
