//! The records of a build in a store (records.zig), in a local directory (graphstore's `DirStore` over a scratch directory): namespaces
//! kept apart, the lookup order of a private lookup, a hit whose blobs are gone taken as a miss, create-only writes, records read back as
//! written, where each object is, and every refusal and error by its name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const key = @import("key");
const target_key = key.target_key;
const action_key = key.action_key;
const ac = @import("ac_record.zig");
const tr = @import("tr_record.zig");
const records = @import("records.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Namespace = records.Namespace;

fn sha(bytes: []const u8) ac.Digest {
    var d: ac.Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return d;
}

fn blobOf(bytes: []const u8) ac.Blob {
    return .{ .size = bytes.len, .sha256 = sha(bytes) };
}

fn hex(d: ac.Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

/// A store over a scratch directory of its own.
const Fixture = struct {
    tmp: t.TmpDir,
    dir: graph.DirStore,

    fn init(a: Allocator) Fixture {
        const tmp = t.tmpDir(.{ .iterate = true });
        return .{ .tmp = tmp, .dir = graph.DirStore.init(a, tmp.dir) };
    }

    fn deinit(f: *Fixture) void {
        f.tmp.cleanup();
    }

    fn store(f: *Fixture) ObjectStore {
        return f.dir.store();
    }

    /// Whether the scratch directory holds a file at `path`.
    fn holds(f: *Fixture, path: []const u8) bool {
        f.tmp.dir.access(path, .{}) catch return false;
        return true;
    }
};

const one: Namespace = .{ .private = records.Principal.init("user-1") catch unreachable };
const two: Namespace = .{ .private = records.Principal.init("user-2") catch unreachable };

fn final(b: u8) target_key.Key {
    return .{ .digest = kit.fill(b), .final = true };
}

/// The result record of the key `fill(k)`: providers `providers`, one file output `lib.a` holding `out`, built by `engine`.
fn result(a: Allocator, k: u8, providers: []const u8, out: []const u8, engine: []const u8) !tr.Record {
    return .{
        .key = kit.fill(k),
        .providers = blobOf(providers),
        .outputs = try a.dupe(ac.Output, &.{.{ .path = "lib.a", .what = .{ .file = .{ .mode = 0o644, .blob = blobOf(out) } } }}),
        .actions = try a.dupe(ac.Digest, &.{kit.fill(0x70)}),
        .tests = &.{},
        .validity = .{ .package = &.{}, .reads = &.{} },
        .engine = engine,
    };
}

/// The action record of the key `fill(k)`: one file output `out/a.o` holding `out`, stdout `stdout`, run for `us` microseconds.
fn action(a: Allocator, k: u8, out: []const u8, stdout: []const u8, us: u64) !ac.Record {
    return .{
        .key = kit.fill(k),
        .outputs = try a.dupe(ac.Output, &.{.{ .path = "out/a.o", .what = .{ .file = .{ .mode = 0o644, .blob = blobOf(out) } } }}),
        .exit_code = 0,
        .stdout = blobOf(stdout),
        .stderr = ac.Blob.empty,
        .duration_us = us,
    };
}

fn akey(b: u8) action_key.Key {
    return .{ .digest = kit.fill(b) };
}

/// Stores each of `blobs`.
fn putBlobs(s: ObjectStore, blobs: []const []const u8) !void {
    for (blobs) |b| _ = try records.put_blob(s, b);
}

test "records: a private write is invisible to a shared lookup (defect: a shared lookup that reads a private namespace)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();
    try putBlobs(s, &.{ "providers", "lib", "obj", "log" });

    try t.expectEqual(.written, try records.put_target_result(a, s, one, final(1), try result(a, 1, "providers", "lib", "v1")));
    try t.expectEqual(.written, try records.put_ac(a, s, one, try action(a, 2, "obj", "log", 5)));

    try t.expect(try records.get_target_result(a, s, .shared, final(1)) == null);
    try t.expect(try records.get_ac(a, s, .shared, akey(2)) == null);
    // The principal that wrote them reads them.
    try t.expect((try records.get_target_result(a, s, one, final(1))).?.namespace == .private);
    try t.expect((try records.get_ac(a, s, one, akey(2))).?.namespace == .private);
}

test "records: two principals' private records are invisible to each other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();
    try putBlobs(s, &.{ "providers", "lib", "obj", "log" });

    _ = try records.put_target_result(a, s, one, final(1), try result(a, 1, "providers", "lib", "v1"));
    _ = try records.put_ac(a, s, one, try action(a, 2, "obj", "log", 5));
    _ = try records.put_target_result(a, s, two, final(3), try result(a, 3, "providers", "lib", "v1"));
    _ = try records.put_ac(a, s, two, try action(a, 4, "obj", "log", 5));

    try t.expect(try records.get_target_result(a, s, two, final(1)) == null);
    try t.expect(try records.get_ac(a, s, two, akey(2)) == null);
    try t.expect(try records.get_target_result(a, s, one, final(3)) == null);
    try t.expect(try records.get_ac(a, s, one, akey(4)) == null);
    try t.expect(try records.get_target_result(a, s, one, final(1)) != null);
    try t.expect(try records.get_target_result(a, s, two, final(3)) != null);
    try t.expect(try records.get_ac(a, s, one, akey(2)) != null);
    try t.expect(try records.get_ac(a, s, two, akey(4)) != null);
}

test "records: a private lookup reads the principal's namespace, then the shared one; a shared lookup reads the shared one alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();
    try putBlobs(s, &.{ "providers", "lib", "obj", "log" });
    const shared_tr = try result(a, 1, "providers", "lib", "shared");
    const shared_ac = try action(a, 2, "obj", "log", 1);
    _ = try records.put_target_result(a, s, .shared, final(1), shared_tr);
    _ = try records.put_ac(a, s, .shared, shared_ac);

    // A shared record is seen by every principal, as read from the shared namespace.
    for ([_]Namespace{ .shared, one, two }) |ns| {
        const hit = (try records.get_target_result(a, s, ns, final(1))).?;
        try t.expect(hit.namespace == .shared);
        try t.expectEqualDeep(shared_tr, hit.record);
        const ahit = (try records.get_ac(a, s, ns, akey(2))).?;
        try t.expect(ahit.namespace == .shared);
        try t.expectEqualDeep(shared_ac, ahit.record);
    }

    // A principal's own record of the same key comes first for it, and for it alone.
    const private_tr = try result(a, 1, "providers", "lib", "private");
    const private_ac = try action(a, 2, "obj", "log", 2);
    _ = try records.put_target_result(a, s, one, final(1), private_tr);
    _ = try records.put_ac(a, s, one, private_ac);
    try t.expectEqualDeep(private_tr, (try records.get_target_result(a, s, one, final(1))).?.record);
    try t.expectEqualDeep(private_ac, (try records.get_ac(a, s, one, akey(2))).?.record);
    try t.expectEqualDeep(shared_tr, (try records.get_target_result(a, s, .shared, final(1))).?.record);
    try t.expectEqualDeep(shared_tr, (try records.get_target_result(a, s, two, final(1))).?.record);
    try t.expectEqualDeep(shared_ac, (try records.get_ac(a, s, .shared, akey(2))).?.record);
}

test "records: a hit whose output blob is missing is a miss (defect: a cached result whose bytes the store lost taken as a hit)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();

    // A target result whose output blob is not held, then whose providers' blob is not held.
    _ = try records.put_target_result(a, s, .shared, final(1), try result(a, 1, "providers", "lib", "v1"));
    _ = try records.put_blob(s, "providers");
    try t.expect(try records.get_target_result(a, s, .shared, final(1)) == null);
    _ = try records.put_target_result(a, s, .shared, final(2), try result(a, 2, "providers2", "lib", "v1"));
    _ = try records.put_blob(s, "lib");
    try t.expect(try records.get_target_result(a, s, .shared, final(2)) == null);
    // Its blobs held: a hit.
    try t.expect(try records.get_target_result(a, s, .shared, final(1)) != null);

    // A directory output whose folder record is not held.
    var dir_tr = try result(a, 3, "providers", "lib", "v1");
    dir_tr.outputs = try a.dupe(ac.Output, &.{.{ .path = "gen", .what = .{ .directory = kit.fill(0x44) } }});
    _ = try records.put_target_result(a, s, .shared, final(3), dir_tr);
    try t.expect(try records.get_target_result(a, s, .shared, final(3)) == null);

    // An action record whose output blob, then whose stdout, is not held.
    _ = try records.put_ac(a, s, .shared, try action(a, 4, "obj", "", 1));
    try t.expect(try records.get_ac(a, s, .shared, akey(4)) == null);
    _ = try records.put_ac(a, s, .shared, try action(a, 5, "lib", "log", 1));
    try t.expect(try records.get_ac(a, s, .shared, akey(5)) == null);
    _ = try records.put_blob(s, "obj");
    _ = try records.put_blob(s, "log");
    try t.expect(try records.get_ac(a, s, .shared, akey(4)) != null);
    try t.expect(try records.get_ac(a, s, .shared, akey(5)) != null);

    // A private record whose blob is gone is a miss there, and the lookup goes on to the shared record, whose blobs are held.
    _ = try records.put_target_result(a, s, one, final(1), try result(a, 1, "providers", "gone", "private"));
    _ = try records.put_ac(a, s, one, try action(a, 4, "gone", "", 9));
    const hit = (try records.get_target_result(a, s, one, final(1))).?;
    try t.expect(hit.namespace == .shared);
    try t.expectEqualStrings("v1", hit.record.engine);
    const ahit = (try records.get_ac(a, s, one, akey(4))).?;
    try t.expect(ahit.namespace == .shared);
    try t.expectEqual(1, ahit.record.duration_us);
}

test "records: a create-only blob write twice is a no-op" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();

    const first = try records.put_blob(s, "bytes");
    const second = try records.put_blob(s, "bytes");
    try t.expectEqualDeep(blobOf("bytes"), first);
    try t.expectEqualDeep(first, second);
    try t.expectEqualStrings("bytes", (try records.get_blob(a, s, first)).?);
    // One object, and no file left beside it.
    var cas = try f.tmp.dir.openDir("cas/l", .{ .iterate = true });
    defer cas.close();
    var it = cas.iterate();
    const only = (try it.next()).?;
    try t.expectEqualStrings(&hex(sha("bytes")), only.name);
    try t.expect(try it.next() == null);

    // The blob of size 0 has no object: nothing is written, and it reads back as no bytes.
    var g = Fixture.init(a);
    defer g.deinit();
    try t.expectEqualDeep(ac.Blob.empty, try records.put_blob(g.store(), ""));
    try t.expect(!g.holds("cas"));
    try t.expectEqualStrings("", (try records.get_blob(a, g.store(), ac.Blob.empty)).?);
    // A blob not held: null.
    try t.expect(try records.get_blob(a, g.store(), blobOf("absent")) == null);
}

test "records: get_blob refuses bytes whose SHA-256 is not the blob's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();
    const b = blobOf("abc");
    try s.put_create_only(&ac.blobKey(b.sha256), "abd");
    try t.expectError(error.BlobWrongDigest, records.get_blob(a, s, b));
}

test "records: a record read back equals the record written, and a second write of its key leaves the first" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();
    try putBlobs(s, &.{ "providers", "lib", "obj", "log" });
    for ([_]Namespace{ .shared, one }) |ns| {
        const r = try result(a, 1, "providers", "lib", "first");
        try t.expectEqual(.written, try records.put_target_result(a, s, ns, final(1), r));
        const hit = (try records.get_target_result(a, s, ns, final(1))).?;
        try t.expectEqualDeep(r, hit.record);
        try t.expectEqualSlices(u8, &tr.digestOf(try tr.encode(a, r)), &hit.digest);
        try t.expectEqual(.existed, try records.put_target_result(a, s, ns, final(1), try result(a, 1, "providers", "lib", "second")));
        try t.expectEqualDeep(r, (try records.get_target_result(a, s, ns, final(1))).?.record);

        const x = try action(a, 2, "obj", "log", 10);
        try t.expectEqual(.written, try records.put_ac(a, s, ns, x));
        try t.expectEqualDeep(x, (try records.get_ac(a, s, ns, akey(2))).?.record);
        try t.expectEqual(.existed, try records.put_ac(a, s, ns, try action(a, 2, "obj", "log", 11)));
        try t.expectEqualDeep(x, (try records.get_ac(a, s, ns, akey(2))).?.record);
    }
}

test "records: the objects are where docs/store-layout.md puts them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();
    _ = try records.put_blob(s, "lib");
    _ = try records.put_target_result(a, s, .shared, final(1), try result(a, 1, "p", "lib", ""));
    _ = try records.put_target_result(a, s, one, final(1), try result(a, 1, "p", "lib", ""));
    _ = try records.put_ac(a, s, .shared, try action(a, 2, "lib", "", 0));
    _ = try records.put_ac(a, s, two, try action(a, 2, "lib", "", 0));
    const k1 = hex(kit.fill(1));
    const k2 = hex(kit.fill(2));
    try t.expect(f.holds(try std.fmt.allocPrint(a, "cas/l/{s}", .{&hex(sha("lib"))})));
    try t.expect(f.holds(try std.fmt.allocPrint(a, "ns/shared/tr/{s}", .{&k1})));
    try t.expect(f.holds(try std.fmt.allocPrint(a, "ns/private/user-1/tr/{s}", .{&k1})));
    try t.expect(f.holds(try std.fmt.allocPrint(a, "ns/shared/ac/{s}", .{&k2})));
    try t.expect(f.holds(try std.fmt.allocPrint(a, "ns/private/user-2/ac/{s}", .{&k2})));
    // Nothing outside them.
    var root = try f.tmp.dir.openDir(".", .{ .iterate = true });
    defer root.close();
    var walk = try root.walk(a);
    var files: usize = 0;
    while (try walk.next()) |e| files += @intFromBool(e.kind == .file);
    try t.expectEqual(5, files);
}

test "records: a predicted key is never written nor looked up, and a record of another key is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();
    const predicted: target_key.Key = .{ .digest = kit.fill(1), .final = false };
    try t.expectError(error.PredictedKey, records.put_target_result(a, s, .shared, predicted, try result(a, 1, "p", "l", "")));
    try t.expectError(error.PredictedKey, records.get_target_result(a, s, .shared, predicted));
    try t.expectError(error.KeyMismatch, records.put_target_result(a, s, .shared, final(2), try result(a, 1, "p", "l", "")));
    var bad = try result(a, 3, "p", "l", "");
    bad.actions = &.{ kit.fill(2), kit.fill(1) };
    try t.expectError(error.NotCanonical, records.put_target_result(a, s, .shared, final(3), bad));
    var bad_ac = try action(a, 4, "o", "", 0);
    bad_ac.stdout = .{ .size = 0, .sha256 = kit.fill(9) };
    try t.expectError(error.NotCanonical, records.put_ac(a, s, .shared, bad_ac));
    try t.expect(!f.holds("ns"));

    // A record stored under a key it does not answer: refused, not a miss.
    const k5 = hex(kit.fill(5));
    try s.put_create_only(try std.fmt.allocPrint(a, "ns/shared/tr/{s}", .{&k5}), try tr.encode(a, try result(a, 6, "p", "l", "")));
    try t.expectError(error.KeyMismatch, records.get_target_result(a, s, .shared, final(5)));
    try s.put_create_only(try std.fmt.allocPrint(a, "ns/shared/ac/{s}", .{&k5}), try ac.encode(a, try action(a, 6, "o", "", 0)));
    try t.expectError(error.KeyMismatch, records.get_ac(a, s, .shared, akey(5)));

    // Bytes that are not a record: refused as decode refuses them.
    const k7 = hex(kit.fill(7));
    try s.put_create_only(try std.fmt.allocPrint(a, "ns/private/user-1/tr/{s}", .{&k7}), "TRR\x01");
    try t.expectError(error.Truncated, records.get_target_result(a, s, one, final(7)));
    try s.put_create_only(try std.fmt.allocPrint(a, "ns/private/user-1/ac/{s}", .{&k7}), "ACR");
    try t.expectError(error.Truncated, records.get_ac(a, s, one, akey(7)));
}

test "records: a principal is one segment of a store's key, and any other name is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "a", "ci-runner_1.x", "0", "a" ** records.Principal.max_len }) |name| {
        try t.expectEqualStrings(name, (try records.Principal.init(name)).name);
    }
    // Upper case is refused: on a store whose names ignore case, `User-1` would be `user-1`'s namespace.
    for ([_][]const u8{ "", ".hidden", "a/b", "a b", "..", "é", "User-1", "A", "a" ** (records.Principal.max_len + 1) }) |name| {
        try t.expectError(error.BadPrincipal, records.Principal.init(name));
    }
    // A principal made without `init` is refused by every read and write, and nothing is written.
    var f = Fixture.init(a);
    defer f.deinit();
    const s = f.store();
    const forged: Namespace = .{ .private = .{ .name = "user-1/../shared" } };
    try t.expectError(error.BadPrincipal, records.put_target_result(a, s, forged, final(1), try result(a, 1, "p", "l", "")));
    try t.expectError(error.BadPrincipal, records.get_target_result(a, s, forged, final(1)));
    try t.expectError(error.BadPrincipal, records.put_ac(a, s, forged, try action(a, 2, "o", "", 0)));
    try t.expectError(error.BadPrincipal, records.get_ac(a, s, forged, akey(2)));
    try t.expect(!f.holds("ns"));
}

/// A store over another that fails each kind of call with an error of its own when it is set.
const Faulty = struct {
    inner: ObjectStore,
    get_fails: ?anyerror = null,
    range_fails: ?anyerror = null,
    put_fails: ?anyerror = null,

    fn store(x: *Faulty) ObjectStore {
        return .{ .ctx = x, .vtable = &vtable };
    }

    const vtable = ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = replace };

    fn of(ctx: *anyopaque) *Faulty {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, k: []const u8) anyerror![]u8 {
        if (of(ctx).get_fails) |e| return e;
        return of(ctx).inner.get(gpa, k);
    }

    fn getRange(ctx: *anyopaque, k: []const u8, offset: u64, out: []u8) anyerror!void {
        if (of(ctx).range_fails) |e| return e;
        return of(ctx).inner.get_range(k, offset, out);
    }

    fn put(ctx: *anyopaque, k: []const u8, bytes: []const u8) anyerror!void {
        if (of(ctx).put_fails) |e| return e;
        return of(ctx).inner.put_create_only(k, bytes);
    }

    fn replace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Unsupported;
    }
};

test "records: an error of the store is given unchanged, never taken for a miss or for an existing object" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Fixture.init(a);
    defer f.deinit();
    var x: Faulty = .{ .inner = f.store() };
    const s = x.store();
    try putBlobs(s, &.{ "providers", "lib", "obj" });
    _ = try records.put_target_result(a, s, .shared, final(1), try result(a, 1, "providers", "lib", ""));
    var dir_tr = try result(a, 2, "providers", "lib", "");
    dir_tr.outputs = try a.dupe(ac.Output, &.{.{ .path = "gen", .what = .{ .directory = kit.fill(0x44) } }});
    _ = try records.put_target_result(a, s, .shared, final(2), dir_tr);
    _ = try records.put_ac(a, s, .shared, try action(a, 3, "obj", "", 0));

    x.put_fails = error.AccessDenied;
    try t.expectError(error.AccessDenied, records.put_blob(s, "new"));
    try t.expectError(error.AccessDenied, records.put_target_result(a, s, .shared, final(4), try result(a, 4, "p", "l", "")));
    try t.expectError(error.AccessDenied, records.put_ac(a, s, .shared, try action(a, 5, "o", "", 0)));

    x.get_fails = error.ConnectionResetByPeer;
    try t.expectError(error.ConnectionResetByPeer, records.get_blob(a, s, blobOf("lib")));
    try t.expectError(error.ConnectionResetByPeer, records.get_target_result(a, s, one, final(1)));
    try t.expectError(error.ConnectionResetByPeer, records.get_ac(a, s, one, akey(3)));
    x.get_fails = null;

    // Reading the record works, checking its blobs fails: the providers', an output's, a directory output's folder record.
    x.range_fails = error.ConnectionResetByPeer;
    try t.expectError(error.ConnectionResetByPeer, records.get_target_result(a, s, .shared, final(1)));
    try t.expectError(error.ConnectionResetByPeer, records.get_ac(a, s, .shared, akey(3)));
    x.range_fails = null;
    // The folder record of `gen` is read whole (`get`), after the record itself: the second get fails.
    var counting: Counting = .{ .inner = f.store(), .fail_at = 1 };
    try t.expectError(error.ConnectionResetByPeer, records.get_target_result(a, counting.store(), .shared, final(2)));
}

/// A store over another whose `get` fails at the `fail_at`-th call (from 0) and after.
const Counting = struct {
    inner: ObjectStore,
    fail_at: usize,
    gets: usize = 0,

    fn store(x: *Counting) ObjectStore {
        return .{ .ctx = x, .vtable = &vtable };
    }

    const vtable = ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = Faulty.replace };

    fn of(ctx: *anyopaque) *Counting {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, k: []const u8) anyerror![]u8 {
        const c = of(ctx);
        c.gets += 1;
        if (c.gets > c.fail_at) return error.ConnectionResetByPeer;
        return c.inner.get(gpa, k);
    }

    fn getRange(ctx: *anyopaque, k: []const u8, offset: u64, out: []u8) anyerror!void {
        return of(ctx).inner.get_range(k, offset, out);
    }

    fn put(ctx: *anyopaque, k: []const u8, bytes: []const u8) anyerror!void {
        return of(ctx).inner.put_create_only(k, bytes);
    }
};

test "records: every allocation failing in turn gives OutOfMemory, for each read and write" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const s = m.store();
    try putBlobs(s, &.{ "providers", "lib", "obj", "log" });
    const r = try result(a, 1, "providers", "lib", "v1");
    const x = try action(a, 2, "obj", "log", 3);
    _ = try records.put_target_result(a, s, .shared, final(1), r);
    _ = try records.put_ac(a, s, .shared, x);
    const Ctx = struct {
        s: ObjectStore,
        r: tr.Record,
        x: ac.Record,
        pub fn run(c: @This(), y: Allocator) !void {
            try t.expect(try records.get_target_result(y, c.s, one, final(1)) != null);
            try t.expect(try records.get_ac(y, c.s, one, akey(2)) != null);
            try t.expect(try records.get_blob(y, c.s, blobOf("lib")) != null);
            _ = try records.put_target_result(y, c.s, two, final(1), c.r);
            _ = try records.put_ac(y, c.s, two, c.x);
        }
    };
    try kit.everyAllocationFails(Ctx{ .s = s, .r = r, .x = x });
}
