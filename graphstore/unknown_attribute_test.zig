//! unknown_uquery_attribute_ignored: attributes that hold no source path of the target (a later Buck2's special attributes, a rule's new
//! attribute, values of every JSON type, nested, a path of another package) leave every table byte for byte as it was; a new attribute that does
//! hold a source path of the target adds it, as Buck2's `owner()` does. Red if the producer refuses, or writes differently for, an attribute it
//! does not know.
const std = @import("std");
const mf = @import("manifest.zig");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

const extra =
    \\{"buck.target_hash":"0f0f","buck.later":{"kinds":[1,2.5,null,true,{"x":"y"}]},"future_attr":42,"future_float":-0.5,
    \\"future_list":[{"nested":{"deeper":["a","b"]}}],"future_null":null,"future_bool":false,"future_text":"buildrules//elsewhere/x.zig"}
;

/// `json` with the attributes of `extra` added to every target.
fn withExtra(a: std.mem.Allocator, json: []const u8) ![]const u8 {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    const more = try std.json.parseFromSliceLeaky(std.json.Value, a, extra, .{});
    for (root.object.values()) |*attrs| {
        for (more.object.keys(), more.object.values()) |k, v| try attrs.object.put(k, v);
    }
    return std.json.Stringify.valueAlloc(a, root, .{});
}

test "unknown_uquery_attribute_ignored: unknown attributes of every kind leave the tables as they were" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var digests: [2]mf.Digest = undefined;
    for ([_][]const u8{ B.subset, try withExtra(arena.allocator(), B.subset) }, &digests) |json, *d| {
        var ms: G.MemStore = .{};
        defer ms.deinit();
        var g = try B.build(t.allocator, json, x.repo);
        defer g.deinit();
        d.* = (try fb.writeBase(t.allocator, ms.store(), B.space, 1, &g)).digest;
    }
    try t.expectEqualSlices(u8, &digests[0], &digests[1]);
}

test "unknown_uquery_attribute_ignored: a new attribute that holds a source path of the target adds that path" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator,
        \\{"buildrules//p:t":{"buck.type":"x","buck.deps":[],"future_inputs":{"k":["buildrules//p/new.zig"]}}}
    , x.repo);
    defer g.deinit();
    try t.expectEqual(@as(usize, 1), g.of(.files).len);
    const f = try gt.decodeFile(t.allocator, g.of(.files)[0].value);
    defer t.allocator.free(f.owners);
    try t.expectEqualStrings("p/new.zig", f.path);
    try t.expectEqualStrings("buildrules//p:t", f.owners[0]);
}
