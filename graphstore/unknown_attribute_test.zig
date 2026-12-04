//! unknown_uquery_attribute_ignored: attributes that hold no source path of the target (a later Buck2's special attributes, a rule's new
//! attribute, values of every JSON type, nested, a path of another package) leave `targets`, `edges`, `edges_rev` and `files` byte for byte as
//! they were, and the node rows of `attrs` hold the rule's new attributes (a query's `attrfilter` reads them) and none of the special ones; a
//! new attribute that does hold a source path of the target adds it, as Buck2's `owner()` does. Red if the producer refuses, or writes
//! differently for, an attribute it does not know.
const std = @import("std");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const at = @import("attrs_table.zig");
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

test "unknown_uquery_attribute_ignored: unknown attributes of every kind leave the tables as they were, and the node rows hold the rule's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g0 = try B.build(t.allocator, B.subset, x.repo);
    defer g0.deinit();
    var g1 = try B.build(t.allocator, try withExtra(a, B.subset), x.repo);
    defer g1.deinit();
    for ([_]gt.Id{ .edges, .edges_rev, .files, .targets }) |id| {
        const r0 = g0.of(id);
        const r1 = g1.of(id);
        try t.expectEqual(r0.len, r1.len);
        for (r0, r1) |p, q| {
            try t.expectEqualSlices(u8, p.key, q.key);
            try t.expectEqualSlices(u8, p.value, q.value);
        }
    }
    // Each node row has the six `future_*` attributes more, each value as the JSON gave it (a number that is not an integer as its text),
    // and no `buck.*` one; the package rows are as they were.
    try t.expectEqual(g0.of(.attrs).len, g1.of(.attrs).len);
    for (g0.of(.attrs), g1.of(.attrs)) |p, q| {
        try t.expectEqualSlices(u8, p.key, q.key);
        if (p.key[0] == at.package_row) {
            try t.expectEqualSlices(u8, p.value, q.value);
            continue;
        }
        const n0 = try at.decodeNode(a, p.value);
        const n1 = try at.decodeNode(a, q.value);
        try t.expectEqual(n0.attrs.len + 6, n1.attrs.len);
        for (n1.attrs) |attr| try t.expect(!std.mem.startsWith(u8, attr.name, "buck."));
        const want = [_]struct { []const u8, at.Value }{
            .{ "future_attr", .{ .int = 42 } },
            .{ "future_bool", .{ .bool = false } },
            .{ "future_float", .{ .string = "-0.5" } },
            .{ "future_null", .none },
            .{ "future_text", .{ .string = "buildrules//elsewhere/x.zig" } },
        };
        for (want) |w| {
            const v = for (n1.attrs) |attr| {
                if (std.mem.eql(u8, attr.name, w[0])) break attr.value;
            } else return error.MissingAttribute;
            try t.expectEqualDeep(w[1], v);
        }
    }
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
