//! unknown_field_ignored_unknown_version_refused: a manifest or head with fields this reader does not know (at the top and in a table entry)
//! reads as the same manifest or head without them; a `v` other than 1 is refused by name (`error.UnknownVersion`) before any other field is
//! looked at; a table `kind` other than base or delta is refused by name (`error.UnknownTableKind`). Red if an unknown field is refused or an
//! unknown version is read as version 1.
const std = @import("std");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const t = std.testing;

const d1 = "1111111111111111111111111111111111111111111111111111111111111111";

const plain = "{\"parent_manifest\":null,\"parent_trunk\":null,\"schema\":{\"a\":1},\"tables\":[{\"first_key\":\"01\",\"key\":\"cas/l/x\"," ++
    "\"kind\":\"base\",\"last_key\":\"02\",\"level\":0,\"name\":\"a\",\"sha256\":\"" ++ d1 ++ "\",\"size\":10}],\"trunk\":5,\"v\":1}";

/// The same manifest with fields a later writer might add: of every JSON type, at the top and in the table entry, before and after the known.
const extended = "{\"added_first\":[1,{\"x\":null}],\"parent_manifest\":null,\"parent_trunk\":null,\"schema\":{\"a\":1},\"tables\":[" ++
    "{\"compression\":\"none\",\"first_key\":\"01\",\"key\":\"cas/l/x\",\"kind\":\"base\",\"last_key\":\"02\",\"level\":0,\"name\":\"a\"," ++
    "\"rows\":12345678901234567890123,\"sha256\":\"" ++ d1 ++ "\",\"size\":10,\"zz\":true}],\"trunk\":5,\"v\":1,\"writer\":\"x\",\"zz\":-1.5e3}";

fn expectSame(a: *const mf.Manifest, b: *const mf.Manifest) !void {
    const x = try mf.encode(t.allocator, a);
    defer t.allocator.free(x);
    const y = try mf.encode(t.allocator, b);
    defer t.allocator.free(y);
    try t.expectEqualStrings(x, y);
}

test "unknown_field_ignored_unknown_version_refused: unknown manifest fields are ignored" {
    var p = try mf.decode(t.allocator, plain);
    defer p.deinit();
    var e = try mf.decode(t.allocator, extended);
    defer e.deinit();
    try expectSame(&p.manifest, &e.manifest);
    // The plain bytes are canonical: they encode back to themselves.
    const again = try mf.encode(t.allocator, &p.manifest);
    defer t.allocator.free(again);
    try t.expectEqualStrings(plain, again);
    // Missing parents read as null.
    var no_parents = try mf.decode(t.allocator, "{\"schema\":{},\"tables\":[],\"trunk\":0,\"v\":1}");
    defer no_parents.deinit();
    try t.expectEqual(@as(?u64, null), no_parents.manifest.parent_trunk);
    try t.expectEqual(@as(?mf.Digest, null), no_parents.manifest.parent_manifest);
}

test "unknown_field_ignored_unknown_version_refused: another version is refused by name, before the rest is read" {
    for ([_][]const u8{
        "{\"v\":2}",
        "{\"v\":0}",
        "{\"v\":18446744073709551617}",
        "{\"schema\":5,\"tables\":\"no\",\"trunk\":-1,\"v\":2}",
        "{\"v\":1.0}",
    }) |bytes| try t.expectError(error.UnknownVersion, mf.decode(t.allocator, bytes));
    for ([_][]const u8{ "{\"v\":\"1\"}", "{\"v\":null}", "{\"trunk\":5}" }) |bytes| try t.expectError(error.BadManifest, mf.decode(t.allocator, bytes));
}

test "unknown_field_ignored_unknown_version_refused: a table kind that is not base or delta is refused by name" {
    const snapshot = "{\"schema\":{\"a\":1},\"tables\":[{\"first_key\":\"01\",\"key\":\"cas/l/x\",\"kind\":\"snapshot\",\"last_key\":\"02\"," ++
        "\"level\":0,\"name\":\"a\",\"sha256\":\"" ++ d1 ++ "\",\"size\":10}],\"trunk\":5,\"v\":1}";
    try t.expectError(error.UnknownTableKind, mf.decode(t.allocator, snapshot));
}

test "unknown_field_ignored_unknown_version_refused: the head ignores unknown fields and refuses another version" {
    const h = try hd.decode(t.allocator, "{\"by\":\"landing\",\"manifest\":\"" ++ d1 ++ "\",\"trunk\":9,\"v\":1,\"zz\":[]}");
    try t.expectEqual(@as(u64, 9), h.trunk);
    try t.expectEqualSlices(u8, &@as(mf.Digest, @splat(0x11)), &h.manifest);
    var buf: [hd.max_head_len]u8 = undefined;
    try t.expectEqualStrings("{\"manifest\":\"" ++ d1 ++ "\",\"trunk\":9,\"v\":1}", hd.encode(&buf, h));
    try t.expectError(error.UnknownVersion, hd.decode(t.allocator, "{\"manifest\":\"" ++ d1 ++ "\",\"trunk\":9,\"v\":2}"));
    try t.expectError(error.UnknownVersion, hd.decode(t.allocator, "{\"v\":3}"));
    try t.expectError(error.BadManifest, hd.decode(t.allocator, "{\"manifest\":\"" ++ d1 ++ "\",\"trunk\":9}"));
    try t.expectError(error.BadManifest, hd.decode(t.allocator, "{\"manifest\":\"11\",\"trunk\":9,\"v\":1}"));
    try t.expectError(error.BadManifest, hd.decode(t.allocator, "{\"manifest\":\"" ++ d1 ++ "\",\"trunk\":\"9\",\"v\":1}"));
    try t.expectError(error.BadManifest, hd.decode(t.allocator, "not json"));
    // The longest head: the largest trunk.
    const big = hd.encode(&buf, .{ .trunk = std.math.maxInt(u64), .manifest = @splat(0xff) });
    try t.expectEqual(@as(usize, 114), big.len);
    try t.expectEqual(std.math.maxInt(u64), (try hd.decode(t.allocator, big)).trunk);
}
