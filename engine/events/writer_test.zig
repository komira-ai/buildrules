//! The writer of a stream (writer.zig): which ids it takes, the slot it takes before its first event, the stream a job run again
//! continues, the numbers another writer took first, and its store's errors and refused allocations given unchanged.
const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("record.zig");
const writer = @import("writer.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

const end: record.Body = .request_end;

test "events writer: an id is one lowercase segment of a store's key, and a job is never called `jobs`" {
    for ([_][]const u8{ "r1", "a.b-c_d", "0f" ++ "e" ** 126 }) |ok| _ = try writer.Id.init(ok);
    for ([_][]const u8{ "", ".hidden", "Upper", "a/b", "a b", "x" ** 129 }) |bad| try t.expectError(error.BadId, writer.Id.init(bad));
    var ar = arena();
    defer ar.deinit();
    var m: kit.MemStore = .{ .a = ar.allocator() };
    try t.expectError(error.BadId, writer.Writer.init(m.store(), kit.id("r"), kit.id("jobs"), kit.zero()));
    _ = try writer.Writer.init(m.store(), kit.id("r"), kit.id("job"), kit.zero());
}

test "events writer: the first event takes the first free slot and is event 0; a second stream takes the next slot (defect: a stream a reader cannot find)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var times: kit.Times = .{ .times = &.{ 5, 9 } };
    var w = try writer.Writer.init(m.store(), kit.id("r"), kit.id("aa"), times.clock());
    try w.emit(a, .{ .request_start = .{ .targets = 1 } });
    try w.emit(a, end);
    try t.expectEqualStrings("aa", m.at("requests/r/jobs/0").?);
    try t.expectEqualDeep(record.Event{ .time_us = 5, .body = .{ .request_start = .{ .targets = 1 } } }, try record.decode(a, m.at("requests/r/aa/0").?));
    try t.expectEqualDeep(record.Event{ .time_us = 9, .body = end }, try record.decode(a, m.at("requests/r/aa/1").?));
    try t.expectEqual(@as(u64, 2), w.seq);

    var other = try writer.Writer.init(m.store(), kit.id("r"), kit.id("bb"), kit.zero());
    try other.emit(a, end);
    try t.expectEqualStrings("bb", m.at("requests/r/jobs/1").?);
    try t.expect(m.at("requests/r/bb/0") != null);
    try t.expectEqual(@as(usize, 2), m.count("requests/r/jobs/"));
}

test "events writer: a job run again continues its stream after its events and takes no second slot (defect: the first run's events overwritten or a stream listed twice)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    for ([_]u64{ 1, 2, 5, 13 }) |n| {
        var m: kit.MemStore = .{ .a = a };
        var first = try writer.Writer.init(m.store(), kit.id("r"), kit.id("aa"), kit.zero());
        for (0..n) |_| try first.emit(a, end);
        m.calls = 0;
        var again = try writer.Writer.init(m.store(), kit.id("r"), kit.id("aa"), kit.zero());
        try again.emit(a, .{ .request_start = .{ .targets = 3 } });
        try t.expectEqual(@as(usize, 1), m.count("requests/r/jobs/"));
        try t.expectEqual(n + 1, again.seq);
        try t.expectEqual(@as(u64, 3), (try record.decode(a, m.at(try writer.eventKey(a, kit.id("r"), "aa", n)).?)).body.request_start.targets);
        // Joining reads about twice the bits of n objects, not n: the probe of event 0, the doubling, the halving, and the write.
        const bits = std.math.log2_int_ceil(u64, n + 1);
        try t.expect(m.calls <= 2 * bits + 3);
    }
}

test "events writer: a number another writer took first is skipped to the next free one, and no event is lost (defect: an event dropped on a collision)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var w = try writer.Writer.init(m.store(), kit.id("r"), kit.id("aa"), kit.zero());
    try w.emit(a, end);
    // Another writer of the same stream wrote events 1 to 3 since.
    for (1..4) |i| try m.put(try writer.eventKey(a, kit.id("r"), "aa", i), "taken");
    try w.emit(a, .{ .request_start = .{ .targets = 1 } });
    try t.expectEqual(@as(u64, 5), w.seq);
    try t.expectEqual(@as(u64, 1), (try record.decode(a, m.at("requests/r/aa/4").?)).body.request_start.targets);
    try t.expectEqualStrings("taken", m.at("requests/r/aa/3").?);

    // A slot taken between the search and the write: the writer takes the next one.
    var m2: kit.MemStore = .{ .a = a };
    var slow = try writer.Writer.init(m2.store(), kit.id("r"), kit.id("bb"), kit.zero());
    var race: Race = .{ .inner = m2.store(), .m = &m2, .key = "requests/r/jobs/0", .bytes = "cc" };
    slow.store = race.store();
    try slow.emit(a, end);
    try t.expectEqualStrings("cc", m2.at("requests/r/jobs/0").?);
    try t.expectEqualStrings("bb", m2.at("requests/r/jobs/1").?);
    // And an event number taken the same way.
    var race2: Race = .{ .inner = m2.store(), .m = &m2, .key = "requests/r/bb/1", .bytes = "taken" };
    slow.store = race2.store();
    try slow.emit(a, end);
    try t.expect(m2.at("requests/r/bb/2") != null);
    try t.expectEqual(@as(u64, 3), slow.seq);
}

/// A store that, at the first create-only write of `key`, writes `bytes` there itself first: another writer won the race.
const Race = struct {
    inner: @import("buck2_graph").graph.ObjectStore,
    m: *kit.MemStore,
    key: []const u8,
    bytes: []const u8,
    done: bool = false,

    fn store(r: *Race) @import("buck2_graph").graph.ObjectStore {
        return .{ .ctx = r, .vtable = &vtable };
    }

    const G = @import("buck2_graph").graph;
    const vtable = G.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *Race {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, a: Allocator, k: []const u8) anyerror![]u8 {
        return of(ctx).inner.get(a, k);
    }

    fn getRange(ctx: *anyopaque, k: []const u8, offset: u64, buf: []u8) anyerror!void {
        return of(ctx).inner.get_range(k, offset, buf);
    }

    fn put(ctx: *anyopaque, k: []const u8, bytes: []const u8) anyerror!void {
        const r = of(ctx);
        if (!r.done and std.mem.eql(u8, k, r.key)) {
            r.done = true;
            try r.m.put(k, r.bytes);
        }
        return r.inner.put_create_only(k, bytes);
    }

    fn putReplace(ctx: *anyopaque, k: []const u8, bytes: []const u8, tag: G.object_store.Tag) anyerror!void {
        return of(ctx).inner.put_replace(k, bytes, tag);
    }
};

/// A stream of six events and a stream run again over it (so the search for its next number both doubles and halves), with a slot taken
/// by another stream: every path of `emit`.
const Scenario = struct {
    pub fn setup(_: @This(), a: Allocator, m: *kit.MemStore) !void {
        try m.put("requests/r/jobs/0", "zz");
        for (0..6) |i| try m.put(try writer.eventKey(a, kit.id("r"), "aa", i), try record.encode(a, .{ .time_us = 0, .body = end }));
    }

    pub fn run(_: @This(), a: Allocator, m: *kit.MemStore) !void {
        var again = try writer.Writer.init(m.store(), kit.id("r"), kit.id("aa"), kit.zero());
        try again.emit(a, end);
        var fresh = try writer.Writer.init(m.store(), kit.id("r"), kit.id("bb"), kit.zero());
        try fresh.emit(a, end);
        try fresh.emit(a, end);
    }
};

test "events writer: every call of the store failing in turn gives the store's error, unchanged" {
    try kit.everyStoreCallFails(Scenario{});
}

test "events writer: every allocation refused in turn is out of memory" {
    try kit.everyAllocationFails(Scenario{});
}

test "events writer: an error of the store that is not an answer is given unchanged, not read as a free number" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a, .fail_at = 0 };
    var w = try writer.Writer.init(m.store(), kit.id("r"), kit.id("aa"), kit.zero());
    try t.expectError(error.Transport, w.emit(a, end));
    try t.expectEqual(@as(usize, 0), m.objects.count());
}

/// A writer that meets another writer twice: at its slot, then at its second event. Each time it searches again from the number taken.
const Collision = struct {
    pub fn setup(_: @This(), _: Allocator, _: *kit.MemStore) !void {}

    pub fn run(_: @This(), a: Allocator, m: *kit.MemStore) !void {
        var slot: Race = .{ .inner = m.store(), .m = m, .key = "requests/r/jobs/0", .bytes = "cc" };
        var event: Race = .{ .inner = slot.store(), .m = m, .key = "requests/r/bb/1", .bytes = "taken" };
        var w = try writer.Writer.init(event.store(), kit.id("r"), kit.id("bb"), kit.zero());
        try w.emit(a, end);
        try w.emit(a, end);
        try t.expectEqual(@as(u64, 3), w.seq);
    }
};

test "events writer: every call of the store failing in turn after a collision gives the store's error, unchanged (defect: a failed search after a collision taken for a free number)" {
    try kit.everyStoreCallFails(Collision{});
}

test "events writer: every allocation refused in turn after a collision is out of memory" {
    try kit.everyAllocationFails(Collision{});
}
