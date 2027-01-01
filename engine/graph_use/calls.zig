//! The calls an evaluation made of its tree, as the `validity` table keeps them (graphstore's `validity.Call`), and whether those an edit
//! can have altered still see what they saw.
//!
//! engine/rule's `Package.validity` holds one `tree.Recording.Record` per call (its operation, its path, and the digest it saw or the class
//! it failed with). The table keeps the same: the operation's number, the path, and the digest, that nothing was recorded of the answer, or
//! the name of the class of the failure.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const rule = @import("rule");
const bg = @import("buck2_graph");
const edit = @import("edits.zig");
const vt = bg.validity;

/// The table's call for the record `r`.
pub fn callOf(r: tree.Recording.Record) vt.Call {
    return .{
        .op = switch (r.op) {
            .read => .read,
            .list => .list,
            .stat => .stat,
            .digest => .digest,
        },
        .path = r.path,
        .seen = switch (r.seen) {
            .digest => |d| .{ .digest = d },
            .unknown => .unknown,
            .failed => |class| .{ .failed = @tagName(class) },
        },
    };
}

/// The record of the table's call `c`; null when it names a class of failure engine/tree has none of (the row was written by an engine
/// that knew one this one does not).
pub fn recordOf(c: vt.Call) ?tree.Recording.Record {
    return .{
        .op = switch (c.op) {
            .read => .read,
            .list => .list,
            .stat => .stat,
            .digest => .digest,
        },
        .path = c.path,
        .seen = switch (c.seen) {
            .digest => |d| .{ .digest = d },
            .unknown => .unknown,
            .failed => |name| .{ .failed = std.meta.stringToEnum(tree.Class, name) orelse return null },
        },
    };
}

/// Whether the calls of `calls` that `edits` affect, made again at the tree `replay`, see what they saw: each sees the digest it saw, or
/// fails with the class it failed with (engine/rule's `holds`). A call that names a class this engine has none of does not hold. The calls
/// no edit affects are not made again: the paths they read are as they were. Whatever the replay makes is allocated from `a`.
pub fn holds(a: Allocator, calls: []const vt.Call, edits: *const edit.Edits, replay: tree.Tree) Allocator.Error!bool {
    var records: std.ArrayList(tree.Recording.Record) = .empty;
    for (calls) |c| {
        if (!edits.affects(c.path)) continue;
        try records.append(a, recordOf(c) orelse return false);
    }
    return rule.holds(a, records.items, replay);
}
