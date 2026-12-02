//! The object store a graph is kept in (docs/manifest-and-head.md, "The object store"): four operations by key, and nothing else. No listing,
//! no delete, no metadata. `get` reads a whole object, `get_range` a part of one, `put_create_only` writes a key that must not exist yet, and
//! `put_replace` replaces a key only while it still holds the bytes the writer read (a compare-and-set on their `Tag`).
//!
//! `DirStore` keeps the objects as files under a directory, a key's `/`-separated segments as its path (`cas/l/<sha256>`, `graph/<space>/head`).
//! It does all four. `HttpStore` (http_store.zig) talks to an S3 front and does the first three.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// The tag `put_replace` compares: the SHA-256 of the bytes the writer read.
pub const Tag = [Sha256.digest_length]u8;

pub fn tagOf(bytes: []const u8) Tag {
    var d: Tag = undefined;
    Sha256.hash(bytes, &d, .{});
    return d;
}

/// What a store answers by name. `NotFound`: no object under the key. `Exists`: a create-only put of a key that holds an object. `Conflict`: a
/// replace whose tag is not the tag of the object the key holds now. `Unsupported`: an operation this store does not do. `ShortRead`: a range
/// that does not end inside the object. `BadKey`: a key outside the key rules (`checkKey`). Every other error is the transport's, unchanged.
pub const StoreError = error{ NotFound, Exists, Conflict, Unsupported, ShortRead, BadKey };

/// The longest key a store takes.
pub const max_key_len = 512;

/// A key is 1 to `max_key_len` bytes of `/`-separated segments; a segment is not empty, does not start with `.`, and is made of ASCII letters,
/// digits, `-`, `_` and `.` (characters a URL path carries as they are). So no key is absolute, has `..` or a hidden segment, or needs escaping.
pub fn checkKey(key: []const u8) StoreError!void {
    if (key.len == 0 or key.len > max_key_len) return error.BadKey;
    var segments = std.mem.splitScalar(u8, key, '/');
    while (segments.next()) |s| {
        if (s.len == 0 or s[0] == '.') return error.BadKey;
        for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.')) return error.BadKey;
    }
}

/// The store: a context and the four operations. Errors are `StoreError` by name, or the transport's.
pub const ObjectStore = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        get: *const fn (ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8,
        get_range: *const fn (ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void,
        put_create_only: *const fn (ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void,
        put_replace: *const fn (ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: Tag) anyerror!void,
    };

    /// The whole object, allocated with `gpa`; `error.NotFound` when there is none.
    pub fn get(s: ObjectStore, gpa: Allocator, key: []const u8) anyerror![]u8 {
        return s.vtable.get(s.ctx, gpa, key);
    }

    /// Fills `out` from byte `offset` of the object; `error.ShortRead` when the object ends before `offset + out.len`.
    pub fn get_range(s: ObjectStore, key: []const u8, offset: u64, out: []u8) anyerror!void {
        return s.vtable.get_range(s.ctx, key, offset, out);
    }

    /// Writes a new object; `error.Exists` (and nothing written) when the key holds one.
    pub fn put_create_only(s: ObjectStore, key: []const u8, bytes: []const u8) anyerror!void {
        return s.vtable.put_create_only(s.ctx, key, bytes);
    }

    /// Replaces the object only if its bytes are still those whose tag is `if_match`, in one step: `error.Conflict` when they are not,
    /// `error.NotFound` when there is no object.
    pub fn put_replace(s: ObjectStore, key: []const u8, bytes: []const u8, if_match: Tag) anyerror!void {
        return s.vtable.put_replace(s.ctx, key, bytes, if_match);
    }
};

/// Objects as files under `root`. A create-only put writes a temporary file and links it to its name (the link fails if the name exists, so
/// it is create-only across processes); a replace takes an exclusive lock on the key's lock file, compares the tag, writes a temporary file and
/// renames it over the name. A reader never sees half an object. Temporary and lock files have names that start with `.`, which no key segment
/// does; a put that fails after writing its temporary file can leave it behind, and no key reads it.
pub const DirStore = struct {
    gpa: Allocator,
    root: std.fs.Dir,
    /// With `seq`, the name of the next temporary file: random per store (`init`), so two stores over one directory do not meet.
    nonce: u64,
    seq: u64 = 0,

    pub fn init(gpa: Allocator, root: std.fs.Dir) DirStore {
        return .{ .gpa = gpa, .root = root, .nonce = std.crypto.random.int(u64) };
    }

    pub fn store(d: *DirStore) ObjectStore {
        return .{ .ctx = d, .vtable = &vtable };
    }

    const vtable = ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn fromCtx(ctx: *anyopaque) *DirStore {
        return @ptrCast(@alignCast(ctx));
    }

    /// `to` when `e` is `from`, else `e`.
    fn mapErr(e: anyerror, from: anyerror, to: anyerror) anyerror {
        return if (e == from) to else e;
    }

    /// A missing file is `error.NotFound`; any other error stays as it is.
    fn notFound(e: anyerror) anyerror {
        return mapErr(e, error.FileNotFound, error.NotFound);
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        try checkKey(key);
        return fromCtx(ctx).root.readFileAlloc(gpa, key, std.math.maxInt(usize)) catch |e| return notFound(e);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        try checkKey(key);
        const f = fromCtx(ctx).root.openFile(key, .{}) catch |e| return notFound(e);
        defer f.close();
        if (try f.preadAll(out, offset) != out.len) return error.ShortRead;
    }

    /// The directory of a checked key (made when missing) and the key's last segment.
    const Parent = struct { dir: std.fs.Dir, name: []const u8 };

    fn parent(d: *DirStore, key: []const u8) !Parent {
        const slash = std.mem.lastIndexOfScalar(u8, key, '/');
        const dir_path = if (slash) |i| key[0..i] else ".";
        const name = if (slash) |i| key[i + 1 ..] else key;
        return .{ .dir = try d.root.makeOpenPath(dir_path, .{}), .name = name };
    }

    /// `.<name><suffix>` in `buf` (a key segment is at most `max_key_len` bytes, the suffix at most 41).
    fn hidden(buf: *[max_key_len + 48]u8, name: []const u8, suffix: []const u8) []const u8 {
        buf[0] = '.';
        @memcpy(buf[1..][0..name.len], name);
        @memcpy(buf[1 + name.len ..][0..suffix.len], suffix);
        return buf[0 .. 1 + name.len + suffix.len];
    }

    /// Writes `bytes` to a new temporary file beside `name` in `dir`; returns its name (in `buf`).
    fn writeTemp(d: *DirStore, dir: std.fs.Dir, name: []const u8, bytes: []const u8, buf: *[max_key_len + 48]u8) ![]const u8 {
        d.seq += 1;
        var suffix: [41]u8 = undefined;
        @memcpy(suffix[0..5], ".tmp-");
        suffix[5..21].* = std.fmt.bytesToHex(std.mem.toBytes(d.nonce), .lower);
        suffix[21] = '-';
        suffix[22..38].* = std.fmt.bytesToHex(std.mem.toBytes(d.seq), .lower);
        const tmp = hidden(buf, name, suffix[0..38]);
        try dir.writeFile(.{ .sub_path = tmp, .data = bytes, .flags = .{ .exclusive = true } });
        return tmp;
    }

    /// Writes a temporary file and puts it in place: linked to the name (create-only: an existing name is `error.Exists`) or renamed over
    /// it. The temporary name is removed either way (after a rename it is already gone).
    fn install(d: *DirStore, p: Parent, bytes: []const u8, replace: bool) anyerror!void {
        var buf: [max_key_len + 48]u8 = undefined;
        const tmp = try d.writeTemp(p.dir, p.name, bytes, &buf);
        defer p.dir.deleteFile(tmp) catch {};
        const placed = if (replace) p.dir.rename(tmp, p.name) else std.posix.linkat(p.dir.fd, tmp, p.dir.fd, p.name, 0);
        placed catch |e| return mapErr(e, error.PathAlreadyExists, error.Exists);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        try checkKey(key);
        const d = fromCtx(ctx);
        var p = try d.parent(key);
        defer p.dir.close();
        return d.install(p, bytes, false);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: Tag) anyerror!void {
        try checkKey(key);
        const d = fromCtx(ctx);
        var p = try d.parent(key);
        defer p.dir.close();
        var lock_buf: [max_key_len + 48]u8 = undefined;
        const lock = try p.dir.createFile(hidden(&lock_buf, p.name, ".lock"), .{ .truncate = false, .lock = .exclusive });
        defer lock.close();
        const cur = p.dir.readFileAlloc(d.gpa, p.name, std.math.maxInt(usize)) catch |e| return notFound(e);
        const same = std.mem.eql(u8, &tagOf(cur), &if_match);
        d.gpa.free(cur);
        if (!same) return error.Conflict;
        return d.install(p, bytes, true);
    }
};
