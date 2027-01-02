//! `Edits`: the paths a change edited, as a set that answers which reads of a tree the change can have altered.
//!
//! What a read of a path sees is altered by an edit only when the edit names the path, names a directory above it (the path may be in
//! something that was made, replaced or removed), or names a path below it (a listing of the path holds an entry that was made, changed or
//! removed). That is `affects`. A read it answers false for sees what it saw: no edited path is the path, above it or below it.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Edits = struct {
    /// The edited paths, from the root of the tree, as they were given.
    paths: std.StringHashMapUnmanaged(void) = .empty,
    /// Every directory above an edited path, the root (the empty path) among them.
    above: std.StringHashMapUnmanaged(void) = .empty,

    /// The set of `edited`, whose strings the set refers to: they must outlive it. The sets are allocated from `a`.
    pub fn init(a: Allocator, edited: []const []const u8) Allocator.Error!Edits {
        var e: Edits = .{};
        for (edited) |p| {
            try e.paths.put(a, p, {});
            try e.above.put(a, "", {});
            var end = p.len;
            while (std.mem.lastIndexOfScalar(u8, p[0..end], '/')) |slash| : (end = slash) try e.above.put(a, p[0..slash], {});
        }
        return e;
    }

    /// Whether `path` is an edited path, a directory above one, or below one.
    pub fn affects(e: *const Edits, path: []const u8) bool {
        if (e.paths.contains(path) or e.above.contains(path)) return true;
        var end = path.len;
        while (std.mem.lastIndexOfScalar(u8, path[0..end], '/')) |slash| : (end = slash) {
            if (e.paths.contains(path[0..slash])) return true;
        }
        return false;
    }
};
