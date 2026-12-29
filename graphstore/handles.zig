//! The handle table of the C ABI (capi.zig, docs/capi.md "Handles"): what a C caller holds instead of a pointer. A handle is a 64-bit number
//! that names a slot of the table, the generation of that slot and the kind of object in it:
//!
//!     bits 56..63  kind (`Kind`: 1 store, 2 reader, 3 scan, 4 table builder, 5 manifest builder)
//!     bits 24..55  generation of the slot (from 1)
//!     bits  0..23  slot index
//!
//! Closing a handle empties its slot and moves the slot to its next generation, so the closed handle, and a handle of the wrong kind, no
//! longer match any slot: a use after close is `error.InvalidHandle`, never a read of freed memory. 0 is never a handle (no generation is 0).
//! A slot whose generation reaches the largest one is retired rather than reused, so a closed handle never comes back to life. The table is
//! guarded by a mutex: handles of different objects may be added, looked up and removed from several threads at once.
//!
//! `Table(Kind)` is the table over any library's kinds (the module `//graphstore:handles`); `Handles` is this library's.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Kind = enum(u8) { store = 1, reader = 2, scan = 3, table_builder = 4, manifest_builder = 5 };

/// `InvalidHandle`: no open object of the kind asked for has this handle (never opened, closed, or another kind).
pub const LookupError = error{InvalidHandle};

/// `TooManyHandles`: every slot the table may hold is in use or retired.
pub const AddError = Allocator.Error || error{TooManyHandles};

/// The number of slots a table holds unless told fewer: what the index bits can name.
pub const max_slots: u32 = 1 << 24;

const index_bits = 24;
const no_slot: u32 = std.math.maxInt(u32);

const Slot = struct {
    /// The generation a handle of this slot carries. Moves on when the slot is emptied.
    gen: u32,
    /// The kind of the object in the slot; 0 when the slot is empty.
    kind: u8,
    /// The next empty slot, when this one is empty and on the free list.
    next_free: u32,
    /// The object; left as it was when the slot is emptied (`kind` 0 says it is not one).
    ptr: *anyopaque,
};

/// The handles of this library.
pub const Handles = Table(Kind);

/// A table of handles of the kinds `K`, an enum of `u8` whose values are above 0.
pub fn Table(comptime K: type) type {
    return struct {
        /// The object a handle names.
        pub const Entry = struct { kind: K, ptr: *anyopaque };

        const Self = @This();

        mutex: std.Thread.Mutex = .{},
        slots: std.ArrayListUnmanaged(Slot) = .empty,
        /// The most recently emptied slot that may be used again (a list through `next_free`), or `no_slot`.
        free_head: u32 = no_slot,
        /// The number of open handles.
        live: usize = 0,
        /// The most slots the table holds (`max_slots` unless a test sets fewer).
        limit: u32 = max_slots,

        /// Frees the table itself. The objects of handles still open are the caller's.
        pub fn deinit(h: *Self, gpa: Allocator) void {
            h.slots.deinit(gpa);
        }

        /// A new handle of `kind` for `ptr`: an emptied slot when there is one, else a new slot.
        pub fn add(h: *Self, gpa: Allocator, kind: K, ptr: *anyopaque) AddError!u64 {
            h.mutex.lock();
            defer h.mutex.unlock();
            var i = h.free_head;
            if (i != no_slot) {
                h.free_head = h.slots.items[i].next_free;
            } else {
                if (h.slots.items.len >= h.limit) return error.TooManyHandles;
                try h.slots.append(gpa, .{ .gen = 1, .kind = 0, .next_free = no_slot, .ptr = ptr });
                i = @intCast(h.slots.items.len - 1);
            }
            const s = &h.slots.items[i];
            s.kind = @intFromEnum(kind);
            s.next_free = no_slot;
            s.ptr = ptr;
            h.live += 1;
            return (@as(u64, s.kind) << 56) | (@as(u64, s.gen) << index_bits) | i;
        }

        /// The object `handle` names, of whatever kind.
        pub fn lookup(h: *Self, handle: u64) LookupError!Entry {
            h.mutex.lock();
            defer h.mutex.unlock();
            return h.find(handle);
        }

        /// The object `handle` names when it is of `kind`.
        pub fn get(h: *Self, handle: u64, kind: K) LookupError!*anyopaque {
            const e = try h.lookup(handle);
            if (e.kind != kind) return error.InvalidHandle;
            return e.ptr;
        }

        /// Empties the slot of `handle`, which `lookup` has just found open (on the thread that uses the handle), and moves the slot to its next
        /// generation; a slot at the last generation is retired.
        pub fn remove(h: *Self, handle: u64) void {
            h.mutex.lock();
            defer h.mutex.unlock();
            const i: u32 = @truncate(handle & ((1 << index_bits) - 1));
            const s = &h.slots.items[i];
            s.kind = 0;
            h.live -= 1;
            if (s.gen == std.math.maxInt(u32)) return;
            s.gen += 1;
            s.next_free = h.free_head;
            h.free_head = i;
        }

        fn find(h: *Self, handle: u64) LookupError!Entry {
            const i: usize = @intCast(handle & ((1 << index_bits) - 1));
            if (i >= h.slots.items.len) return error.InvalidHandle;
            const s = h.slots.items[i];
            const kind: u8 = @truncate(handle >> 56);
            const gen: u32 = @truncate(handle >> index_bits);
            if (s.kind == 0 or s.kind != kind or s.gen != gen) return error.InvalidHandle;
            return .{ .kind = @enumFromInt(s.kind), .ptr = s.ptr };
        }
    };
}
