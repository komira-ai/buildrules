//! What the tests of the module share: a call of a tree written as one line of text, a digest in hex, and a run with each allocation
//! failing in turn.

const std = @import("std");
const tree = @import("tree.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

pub const Op = enum { read, list, stat, digest };

/// `op` of `path` on `tr`, as one line: `<op> ok <what it answered>` or `<op> failed <class>: <message>`. A listing is its entries as
/// `<name> <kind> <size>` joined by `, `; a digest is its hex, or `unknown`. Only OutOfMemory is an error of this function.
pub fn call(a: Allocator, tr: tree.Tree, op: Op, path: []const u8) Allocator.Error![]const u8 {
    var f: tree.Failure = .{};
    const name = @tagName(op);
    const answer: tree.Error![]const u8 = switch (op) {
        .read => tr.read(a, path, &f),
        .list => if (tr.list(a, path, &f)) |entries| listing(a, entries) else |e| e,
        .stat => if (tr.stat(a, path, &f)) |s| std.fmt.allocPrint(a, "{s} {d}", .{ @tagName(s.kind), s.size }) else |e| e,
        .digest => if (tr.digest(a, path, &f)) |d| (if (d) |known| hex(a, &known) else "unknown") else |e| e,
    };
    const text = answer catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return std.fmt.allocPrint(a, "{s} failed {s}: {s}", .{ name, @tagName(f.class), f.message }),
    };
    return std.fmt.allocPrint(a, "{s} ok {s}", .{ name, text });
}

/// The entries as `<name> <kind> <size>` joined by `, `.
pub fn listing(a: Allocator, entries: []const tree.Entry) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (entries, 0..) |e, i| {
        if (i != 0) try out.appendSlice(a, ", ");
        try out.appendSlice(a, try std.fmt.allocPrint(a, "{s} {s} {d}", .{ e.name, @tagName(e.kind), e.size }));
    }
    return out.items;
}

/// `bytes` in lowercase hex.
pub fn hex(a: Allocator, bytes: []const u8) Allocator.Error![]const u8 {
    const out = try a.alloc(u8, bytes.len * 2);
    const digits = "0123456789abcdef";
    for (bytes, 0..) |b, i| {
        out[2 * i] = digits[b >> 4];
        out[2 * i + 1] = digits[b & 15];
    }
    return out;
}

/// A run that succeeded although one of its allocations failed: it swallowed the OutOfMemory.
pub const SwallowedOutOfMemory = error{SwallowedOutOfMemory};

/// Runs `run(ctx, a)` with the allocation number 0, 1, 2, ... of `a` failing, until a run makes no failing allocation. A run whose
/// allocation failed must fail with OutOfMemory: a run that succeeds anyway fails the test with `SwallowedOutOfMemory`, and any other
/// error of a run is returned.
pub fn everyAllocationFails(ctx: anytype, comptime run: fn (@TypeOf(ctx), Allocator) anyerror!void) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        run(ctx, failing.allocator()) catch |e| {
            if (e == error.OutOfMemory and failing.has_induced_failure) continue;
            return e;
        };
        if (failing.has_induced_failure) {
            std.debug.print("allocation {d} failed and the run succeeded anyway\n", .{i});
            return error.SwallowedOutOfMemory;
        }
        return;
    }
}
