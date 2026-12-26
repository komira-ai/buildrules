//! The ids the farm runner (farm.zig) gives its jobs: one for a target's key in one namespace, whoever asks and in whatever request, and
//! another for the same key in the namespace of another principal; and the form the farm takes.
const std = @import("std");
const runner = @import("runner");
const farm = @import("farm.zig");
const kit = @import("farm_kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const label = "root//p:a";

fn private(name: []const u8) farm.Who {
    return .{ .principal = .{ .name = name }, .class = .untrusted };
}

/// The ids of the jobs `who` sends for the target in the request `request`, its first job ended by an error of the store when `again`.
fn idsOf(a: Allocator, who: farm.Who, request: []const u8, again: bool) ![]const []const u8 {
    const w = try kit.World.init(&.{.{ .label = label }});
    if (again) w.gateway.end(label, &.{.{ .state = "JOB_STATE_FAILED", .exit = 3 }});
    return idsIn(a, w, who, request);
}

/// `idsOf` at the farm and the store of `w`: the ids of every job on it once the request ended.
fn idsIn(a: Allocator, w: kit.World, who: farm.Who, request: []const u8) ![]const []const u8 {
    var cfg = kit.config();
    cfg.who = who;
    cfg.request = request;
    var c: kit.Client = undefined;
    c.init(w, cfg, null);
    const r = c.farm.runner();
    _ = try r.begin(a, &.{ .verb = .build, .tree = w.tree });
    const b = try r.build(a, .{ .target = kit.label(label) });
    try t.expect(b.ok());
    return a.dupe([]const u8, w.gateway.jobs.keys());
}

test "farm ids: one key in the namespaces of two principals is two jobs, each its own record's, and in one namespace one id in every request" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ann = (try idsOf(a, private("ann"), "one", false))[0];
    const bob = (try idsOf(a, private("bob"), "one", false))[0];
    const ci = (try idsOf(a, .{ .principal = .{ .name = "ci" }, .class = .trusted }, "one", false))[0];
    const key = kit.hex(kit.fakeKey(label, &.{}));
    for ([_][]const u8{ ann, bob, ci }) |id| try t.expectEqualStrings(&key, id[0..64]);
    try t.expect(!std.mem.eql(u8, ann, bob));
    try t.expect(!std.mem.eql(u8, ann, ci));
    try t.expect(!std.mem.eql(u8, bob, ci));
    try t.expectEqualStrings(ann, (try idsOf(a, private("ann"), "two", false))[0]);
    try t.expectEqualStrings(ci, (try idsOf(a, .{ .principal = .{ .name = "other" }, .class = .trusted }, "two", false))[0]);

    // On one farm: the second principal's build is a job of its own, though the first's is there under the same key.
    const w = try kit.World.init(&.{.{ .label = label }});
    _ = try idsIn(a, w, private("ann"), "one");
    const both = try idsIn(a, w, private("bob"), "two");
    try t.expectEqual(@as(usize, 2), both.len);
    try t.expectEqualStrings(ann, both[0]);
    try t.expectEqualStrings(bob, both[1]);
}

test "farm ids: the first job is `<key>-<namespace>`, a later one adds the request's tag and the attempt, and the longest is within the farm's 100 bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const key = kit.hex(kit.fakeKey(label, &.{}));
    const tag = kit.hex(kit.sha("one"))[0..8].*;
    const shared = try idsOf(a, .{ .principal = .{ .name = "ci" }, .class = .trusted }, "one", true);
    try t.expectEqual(@as(usize, 2), shared.len);
    try t.expectEqualStrings(&(key ++ "-shared".*), shared[0]);
    try t.expectEqualStrings(&(key ++ "-shared-".* ++ tag ++ "-2".*), shared[1]);

    // A principal whose name is longer than an id: its part of the id has the same length as any other's.
    const long = try idsOf(a, private("n" ** 128), "one", true);
    var text: [43]u8 = undefined;
    _ = std.base64.url_safe_no_pad.Encoder.encode(&text, &kit.sha("n" ** 128));
    const first = key ++ "-p".* ++ text[0..14].*;
    try t.expectEqualStrings(&first, long[0]);
    try t.expectEqualStrings(&(first ++ "-".* ++ tag ++ "-2".*), long[1]);
    for (long) |id| for (id) |c| try t.expect(std.ascii.isAlphanumeric(c) or c == '-' or c == '_');
    // The attempt of the longest id has the 10 digits of the largest there is.
    try t.expectEqual(@as(usize, 100), long[1].len - 1 + std.fmt.count("{d}", .{std.math.maxInt(u32)}));
}
