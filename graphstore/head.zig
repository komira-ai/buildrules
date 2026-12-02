//! The head pointer (docs/manifest-and-head.md, "The head"): `graph/<space>/head`, the one object of a space that changes. It names the newest
//! trunk and its manifest: `{"manifest":"<hex digest>","trunk":N,"v":1}`, canonical as the manifest is (keys sorted, no whitespace).
//!
//! `advance` moves it forward by exactly one trunk, through the store's compare-and-set: it reads the head, and writes trunk N + 1 only over the
//! bytes it read. A writer that loses a race reads the head once more: the head it wanted is a no-op, anything else is `error.HeadConflict`.
//! It never writes over a head it did not read. `HeadCache` keeps a head a reader read for at most its cache life (2 seconds unless told).
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const mf = @import("manifest.zig");

pub const Head = struct { trunk: u64, manifest: mf.Digest };

/// What `advance` refuses, by name. `HeadConflict`: the head is at the trunk the writer names, or got there while it wrote, with another
/// manifest. `HeadBehind`: the head is past the trunk the writer names. `HeadGap`: the writer skips a trunk (its trunk is above head + 1).
pub const AdvanceError = error{ HeadConflict, HeadBehind, HeadGap };

/// Room for the longest canonical head (114 bytes: the fixed text, 64 hex digits and a 20-digit trunk).
pub const max_head_len = 128;

/// The canonical bytes of `h` in `buf`.
pub fn encode(buf: *[max_head_len]u8, h: Head) []const u8 {
    // The longest head is 114 bytes (a 20-digit trunk).
    const hex = std.fmt.bytesToHex(h.manifest, .lower);
    var digits: [20]u8 = undefined;
    const trunk = digits[0..std.fmt.printInt(&digits, h.trunk, 10, .lower, .{})];
    return mf.concat(buf, &.{ "{\"manifest\":\"", &hex, "\",\"trunk\":", trunk, ",\"v\":1}" });
}

/// Reads head bytes: unknown fields ignored, a `v` other than 1 refused (`error.UnknownVersion`), anything else wrong `error.BadManifest`.
pub fn decode(gpa: Allocator, bytes: []const u8) (Allocator.Error || mf.ManifestError)!Head {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const obj = try mf.parseObject(arena.allocator(), bytes);
    try mf.checkVersion(obj);
    return .{ .trunk = try mf.uint(u64, obj.get("trunk")), .manifest = try mf.digest(obj.get("manifest")) };
}

/// `graph/<space>/head` in `buf`; `error.BadKey` for a space that is not a valid name.
pub fn headKey(buf: *[mf.max_name_len + 16]u8, space: []const u8) os.StoreError![]const u8 {
    if (!mf.validName(space)) return error.BadKey;
    return mf.concat(buf, &.{ "graph/", space, "/head" });
}

/// A head and the tag of the bytes it was read from (what a replace over it names).
pub const Read = struct { head: Head, tag: os.Tag };

/// Reads the head of `space`: one `get`. `error.NotFound` when the space has none.
pub fn read(gpa: Allocator, store: os.ObjectStore, space: []const u8) anyerror!Read {
    var kb: [mf.max_name_len + 16]u8 = undefined;
    const bytes = try store.get(gpa, try headKey(&kb, space));
    defer gpa.free(bytes);
    return .{ .head = try decode(gpa, bytes), .tag = os.tagOf(bytes) };
}

pub const Advanced = enum {
    /// The head now names the writer's trunk and manifest.
    advanced,
    /// It already did (a writer that repeats itself, or the winner of a race it lost wrote the same).
    unchanged,
};

/// Moves the head of `space` to `new`. With no head, the first one is created (any trunk). With a head at N: `new` at N with its manifest is
/// `unchanged`; at N + 1 it is written over the bytes read; at N with another manifest `HeadConflict`; below N `HeadBehind`; above N + 1
/// `HeadGap`. When the write loses a race (the head changed after it was read) the head is read again and `new` is `unchanged` if the head
/// is now `new`, else `HeadConflict`.
pub fn advance(gpa: Allocator, store: os.ObjectStore, space: []const u8, new: Head) anyerror!Advanced {
    var kb: [mf.max_name_len + 16]u8 = undefined;
    const key = try headKey(&kb, space);
    var hb: [max_head_len]u8 = undefined;
    const bytes = encode(&hb, new);
    const cur = read(gpa, store, space) catch |e| {
        if (e != error.NotFound) return e;
        store.put_create_only(key, bytes) catch |pe| return if (pe == error.Exists) settle(gpa, store, space, new) else pe;
        return .advanced;
    };
    if (new.trunk == cur.head.trunk) return if (std.mem.eql(u8, &new.manifest, &cur.head.manifest)) .unchanged else error.HeadConflict;
    if (new.trunk < cur.head.trunk) return error.HeadBehind;
    if (new.trunk - cur.head.trunk > 1) return error.HeadGap;
    store.put_replace(key, bytes, cur.tag) catch |e| return if (e == error.Conflict) settle(gpa, store, space, new) else e;
    return .advanced;
}

/// After a lost race: `unchanged` when the head is now `new`, else `HeadConflict`.
fn settle(gpa: Allocator, store: os.ObjectStore, space: []const u8, new: Head) anyerror!Advanced {
    const cur = try read(gpa, store, space);
    return if (cur.head.trunk == new.trunk and std.mem.eql(u8, &cur.head.manifest, &new.manifest)) .unchanged else error.HeadConflict;
}

/// The cache life of a head unless the caller gives one: 2 seconds.
pub const default_cache_life_ns: u64 = 2 * std.time.ns_per_s;

/// A clock in nanoseconds. Only differences between two readings are used.
pub const Clock = struct {
    ctx: ?*anyopaque = null,
    nowFn: *const fn (ctx: ?*anyopaque) i128 = systemNow,

    pub fn now(c: Clock) i128 {
        return c.nowFn(c.ctx);
    }

    fn systemNow(_: ?*anyopaque) i128 {
        return std.time.nanoTimestamp();
    }
};

/// The head a reader read last, kept for at most `life_ns`: a later `get` within that time (by `clock`) for the same space returns it without
/// reading the store. A clock that went back reads the store again. A query that must see the newest head does not use a cache; one that must
/// see a given trunk opens the reader at its manifest digest instead.
pub const HeadCache = struct {
    life_ns: u64 = default_cache_life_ns,
    clock: Clock = .{},
    space_buf: [mf.max_name_len]u8 = undefined,
    space_len: usize = 0,
    head: ?Head = null,
    read_at: i128 = 0,

    pub fn get(c: *HeadCache, gpa: Allocator, store: os.ObjectStore, space: []const u8) anyerror!Head {
        const now = c.clock.now();
        if (c.head) |h| {
            const same = std.mem.eql(u8, c.space_buf[0..c.space_len], space);
            if (same and now >= c.read_at and now - c.read_at < c.life_ns) return h;
        }
        const h = (try read(gpa, store, space)).head;
        // read refused a space that is not a valid name, so it fits.
        @memcpy(c.space_buf[0..space.len], space);
        c.space_len = space.len;
        c.head = h;
        c.read_at = now;
        return h;
    }
};
