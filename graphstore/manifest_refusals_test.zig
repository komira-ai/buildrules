//! malformed_manifests_refused: each rule of the manifest layout (docs/manifest-and-head.md, "What a reader refuses"), broken one at a time in
//! an otherwise valid manifest, is refused by name on read; the writer refuses a manifest that breaks a rule of `check` before writing it.
//! Red if a reader accepts a manifest whose layering or fields it would misread.
const std = @import("std");
const mf = @import("manifest.zig");
const t = std.testing;

const d1 = "1" ** 64;
const d2 = "2" ** 64;

/// Valid: no parents, two names, a delta of `a` over a base of `a`.
const valid = "{\"parent_manifest\":null,\"parent_trunk\":null,\"schema\":{\"a\":1,\"b\":1},\"tables\":[" ++
    "{\"first_key\":\"01\",\"key\":\"cas/l/x1\",\"kind\":\"delta\",\"last_key\":\"02\",\"level\":0,\"name\":\"a\",\"sha256\":\"" ++ d1 ++ "\",\"size\":10}," ++
    "{\"first_key\":\"01\",\"key\":\"cas/l/x2\",\"kind\":\"base\",\"last_key\":\"03\",\"level\":1,\"name\":\"a\",\"sha256\":\"" ++ d2 ++ "\",\"size\":20}]," ++
    "\"trunk\":5,\"v\":1}";

/// `valid` with the first `old` replaced by `new`.
fn variant(old: []const u8, new: []const u8) ![]u8 {
    const at = std.mem.indexOf(u8, valid, old) orelse return error.TestPatternMissing;
    return std.mem.concat(t.allocator, u8, &.{ valid[0..at], new, valid[at + old.len ..] });
}

const Case = struct { old: []const u8, new: []const u8, err: anyerror = error.BadManifest };

const cases = [_]Case{
    // Not an object of JSON, or a field twice.
    .{ .old = valid, .new = "nope" },
    .{ .old = valid, .new = "[1]" },
    .{ .old = "\"trunk\":5,", .new = "\"trunk\":5,\"trunk\":6," },
    // trunk
    .{ .old = "\"trunk\":5,", .new = "" },
    .{ .old = "\"trunk\":5,", .new = "\"trunk\":\"5\"," },
    .{ .old = "\"trunk\":5,", .new = "\"trunk\":-5," },
    .{ .old = "\"trunk\":5,", .new = "\"trunk\":5.5," },
    .{ .old = "\"trunk\":5,", .new = "\"trunk\":18446744073709551616," },
    // parents: both or neither, the parent below the trunk, a digest of 64 lowercase hex digits
    .{ .old = "\"parent_trunk\":null", .new = "\"parent_trunk\":4" },
    .{ .old = "\"parent_manifest\":null", .new = "\"parent_manifest\":\"" ++ d1 ++ "\"" },
    .{ .old = "\"parent_manifest\":null,\"parent_trunk\":null", .new = "\"parent_manifest\":\"" ++ d1 ++ "\",\"parent_trunk\":5" },
    .{ .old = "\"parent_manifest\":null,\"parent_trunk\":null", .new = "\"parent_manifest\":\"" ++ d1 ++ "\",\"parent_trunk\":9" },
    .{ .old = "\"parent_trunk\":null", .new = "\"parent_trunk\":true" },
    .{ .old = "\"parent_manifest\":null", .new = "\"parent_manifest\":7" },
    // sha256
    .{ .old = "\"sha256\":\"" ++ d1, .new = "\"sha256\":\"" ++ d1[1..] },
    .{ .old = "\"sha256\":\"" ++ d1, .new = "\"sha256\":\"A" ++ d1[1..] },
    .{ .old = "\"sha256\":\"" ++ d1, .new = "\"sha256\":\"1g" ++ d1[2..] },
    .{ .old = "\"sha256\":\"" ++ d1 ++ "\"", .new = "\"sha256\":5" },
    .{ .old = "\"sha256\":\"" ++ d1 ++ "\",", .new = "" },
    // tables
    .{ .old = "\"tables\":[", .new = "\"tables\":5,\"old\":[" },
    .{ .old = "\"tables\":[", .new = "\"tables\":[5," },
    .{ .old = "\"tables\":[", .new = "\"old\":[" },
    .{ .old = "\"level\":0", .new = "\"level\":4294967296" },
    .{ .old = "\"level\":0,", .new = "" },
    .{ .old = "\"size\":10", .new = "\"size\":-10" },
    .{ .old = "\"size\":10", .new = "\"old\":10" },
    .{ .old = "\"key\":\"cas/l/x1\"", .new = "\"key\":\"cas/../x1\"" },
    .{ .old = "\"key\":\"cas/l/x1\"", .new = "\"key\":5" },
    .{ .old = "\"first_key\":\"01\"", .new = "\"first_key\":\"0\"" },
    .{ .old = "\"first_key\":\"01\"", .new = "\"first_key\":\"zz\"" },
    .{ .old = "\"first_key\":\"01\"", .new = "\"first_key\":\"03\"" },
    .{ .old = "\"last_key\":\"02\"", .new = "\"last_key\":[]" },
    .{ .old = "\"last_key\":\"02\"", .new = "\"last_key\":\"023\"" },
    .{ .old = "\"kind\":\"delta\"", .new = "\"kind\":1" },
    .{ .old = "\"kind\":\"delta\"", .new = "\"kind\":\"base\"" },
    .{ .old = "\"name\":\"a\"", .new = "\"name\":\"c\"" },
    .{ .old = "\"name\":\"a\"", .new = "\"name\":null" },
    // schema: an object of valid names, strictly ascending, to u32
    .{ .old = "\"schema\":{\"a\":1,\"b\":1}", .new = "\"schema\":{\"b\":1,\"a\":1}" },
    .{ .old = "\"schema\":{\"a\":1,\"b\":1}", .new = "\"schema\":{\"a\":1,\"b c\":1}" },
    .{ .old = "\"schema\":{\"a\":1,\"b\":1}", .new = "\"schema\":{\"a\":\"1\",\"b\":1}" },
    .{ .old = "\"schema\":{\"a\":1,\"b\":1}", .new = "\"schema\":[]" },
    .{ .old = "\"schema\":{\"a\":1,\"b\":1},", .new = "" },
    // kind and version, by name
    .{ .old = "\"kind\":\"delta\"", .new = "\"kind\":\"Delta\"", .err = error.UnknownTableKind },
    .{ .old = "\"v\":1", .new = "\"v\":2", .err = error.UnknownVersion },
};

test "malformed_manifests_refused: the valid manifest reads, and every broken rule is refused by name" {
    var ok = try mf.decode(t.allocator, valid);
    ok.deinit();
    for (cases, 0..) |c, i| {
        const bytes = try variant(c.old, c.new);
        defer t.allocator.free(bytes);
        if (mf.decode(t.allocator, bytes)) |got| {
            var g = got;
            g.deinit();
            std.debug.print("case {d} read: {s}\n", .{ i, bytes });
            return error.TestExpectedError;
        } else |e| {
            if (e != c.err) std.debug.print("case {d}: {s}\n", .{ i, bytes });
            try t.expectEqual(c.err, e);
        }
    }
}

test "malformed_manifests_refused: a parent below the trunk with its digest reads" {
    const bytes = try variant("\"parent_manifest\":null,\"parent_trunk\":null", "\"parent_manifest\":\"" ++ d2 ++ "\",\"parent_trunk\":4");
    defer t.allocator.free(bytes);
    var m = try mf.decode(t.allocator, bytes);
    defer m.deinit();
    try t.expectEqual(@as(?u64, 4), m.manifest.parent_trunk);
    try t.expectEqualSlices(u8, &@as(mf.Digest, @splat(0x22)), &m.manifest.parent_manifest.?);
}

test "malformed_manifests_refused: the writer refuses what the reader would" {
    const base = mf.TableRef{ .name = "a", .level = 0, .key = "cas/l/x", .sha256 = @splat(0), .size = 1, .first_key = "a", .last_key = "b", .kind = .base };
    const one = [_]mf.SchemaEntry{.{ .table = "a", .version = 1 }};
    var bad_key = base;
    bad_key.key = "/abs";
    var reversed = base;
    reversed.first_key = "c";
    var unlisted = base;
    unlisted.name = "b";
    const bad = [_]mf.Manifest{
        .{ .trunk = 1, .parent_trunk = 0, .tables = &.{}, .schema = &.{} },
        .{ .trunk = 1, .parent_trunk = 1, .parent_manifest = @splat(0), .tables = &.{}, .schema = &.{} },
        .{ .trunk = 1, .tables = &.{}, .schema = &.{ .{ .table = "b", .version = 1 }, .{ .table = "a", .version = 1 } } },
        .{ .trunk = 1, .tables = &.{}, .schema = &.{ .{ .table = "a", .version = 1 }, .{ .table = "a", .version = 1 } } },
        .{ .trunk = 1, .tables = &.{}, .schema = &.{.{ .table = "", .version = 1 }} },
        .{ .trunk = 1, .tables = &.{bad_key}, .schema = &one },
        .{ .trunk = 1, .tables = &.{reversed}, .schema = &one },
        .{ .trunk = 1, .tables = &.{unlisted}, .schema = &one },
        .{ .trunk = 1, .tables = &.{ base, base }, .schema = &one },
    };
    for (bad) |m| try t.expectError(error.BadManifest, mf.encode(t.allocator, &m));
    // A base under deltas of its name, a base of another name after it, and equal first and last keys are all valid.
    var delta = base;
    delta.kind = .delta;
    var other = base;
    other.name = "b";
    const two = [_]mf.SchemaEntry{ .{ .table = "a", .version = 1 }, .{ .table = "b", .version = 1 } };
    var same = base;
    same.last_key = "a";
    const good = mf.Manifest{ .trunk = 1, .tables = &.{ delta, delta, same, other }, .schema = &two };
    const bytes = try mf.encode(t.allocator, &good);
    defer t.allocator.free(bytes);
    var back = try mf.decode(t.allocator, bytes);
    defer back.deinit();
    try t.expectEqual(@as(usize, 4), back.manifest.tables.len);
}
