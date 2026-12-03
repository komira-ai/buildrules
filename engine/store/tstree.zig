//! The tree list, version 2 (`TSTREE`): a tree as fixed 32-byte records in breadth-first order over a table of digests, a table of pack
//! keys and a blob of names. `encode` writes it. The object is a 64-byte header and six sections, each at the next multiple of 8:
//!
//!     header       magic "TSTREE\0\0", major 1, minor 0, required flags 0, then six (offset u32, count u32), little endian
//!     entries      count x 32 bytes: the root first, then breadth first, each directory's children together and sorted by name, bytewise
//!     sha256       count x 32 bytes: the SHA-256 of entry i's bytes (zero for a directory or a link)
//!     key offsets  (keys + 1) x u32: where each pack key begins in the key blob, then where the last ends
//!     keys         the pack keys, sorted, back to back
//!     names        the names of the entries, each once, and the target of each link after its name
//!     ranges       count x 24 bytes: {key u32, 0 u32, offset u64, length u64} of the packs, sorted and merged
//!
//! An entry record is `parent u32, name offset u32, x u32, kind << 12 | mode u16, name length u8, 0 u8, a u64, b u64`, where for a
//! directory x is its first child and a its number of children; for a file x is its key, a the offset in it and b the size (key and
//! offset 0 for a file of size 0); for a link a is where its target is in the names and b the target's length. Every byte the record of a
//! kind does not use, and every padding byte, is zero. The object is named `cas/l/<SHA-256 of its bytes>`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const tstr = @import("tstr.zig");

const Digest = tstr.Digest;
const Mode = tstr.Mode;

/// The largest list, in bytes.
pub const max_bytes: usize = 256 * 1024 * 1024;
/// The longest name an entry record holds, in bytes.
pub const max_name_bytes = 255;
/// The longest path of an entry, in bytes.
pub const max_path_bytes = 4096;
/// The longest key of a pack, in bytes.
pub const max_key_bytes = 1024;
/// Two files of one pack whose bytes are at most this far apart are one range.
pub const range_merge_gap: u64 = 64 * 1024;
/// The prefix of the key a list is stored under, and of the key of a file that is a whole object: `cas/l/<64 lowercase hex>`.
pub const key_prefix = "cas/l/";
/// The key of a list or of a whole object.
pub const Key = [key_prefix.len + 64]u8;

const magic = "TSTREE\x00\x00";
const header_len = 64;
const record_len = 32;
const range_len = 24;
const kind_file: u16 = 0;
const kind_dir: u16 = 1;
const kind_symlink: u16 = 2;

/// The key `cas/l/<hex of digest>`.
pub fn keyOf(digest: Digest) Key {
    var k: Key = undefined;
    @memcpy(k[0..key_prefix.len], key_prefix);
    k[key_prefix.len..].* = std.fmt.bytesToHex(digest, .lower);
    return k;
}

/// Where a file's bytes are: the file's size in bytes at `offset` of the object `key`.
pub const Source = struct { key: []const u8, offset: u64 };

/// What an entry is.
pub const Kind = union(enum) {
    /// A regular file. `source` is null exactly for a file of size 0, which needs no bytes.
    file: struct { mode: Mode, size: u64, source: ?Source, sha256: Digest },
    /// A directory given a mode: an empty one, or one whose mode is not 0755. A directory the paths below it imply is 0755.
    dir: Mode,
    /// A symbolic link and its target.
    symlink: []const u8,
};

/// One entry: its `/`-separated names from the root and what it is.
pub const Entry = struct { path: []const u8, kind: Kind };

pub const EncodeError = error{
    /// A name over `max_name_bytes`; `Fault.path` is its entry's path.
    NameTooLong,
    /// The list would be over `max_bytes`; `Fault.size` is its size.
    TooLarge,
} || Allocator.Error;

/// What `encode` refused.
pub const Fault = struct { path: []const u8 = "", size: usize = 0 };

const Item = union(enum) {
    dir: Mode,
    file: struct { mode: Mode, size: u64, source: ?Source, sha256: Digest },
    link: []const u8,
};

const Child = struct { path: []const u8, name: []const u8, item: Item };

/// An entry in the order of the object: the root (no child) or a child, its parent's number and, for a directory, where its children
/// begin and how many there are.
const Placed = struct { child: ?Child, parent: u32, first: u32 = 0, count: u32 = 0 };

const Span = struct { key: u32, offset: u64, end: u64 };

const Children = std.StringHashMapUnmanaged(std.ArrayList(Child));

/// The bytes of the list of `entries`. Every directory the paths imply is an entry of its own, 0755 unless an entry gives its mode; the same
/// entries in any order are the same bytes. Nothing is judged that a reader judges (a path twice, a bad name, a path below a file): the
/// caller hands entries that make a tree. The bytes and the work are allocated from `arena`, which the caller frees.
pub fn encode(arena: Allocator, entries: []const Entry, fault: *Fault) EncodeError![]u8 {
    return encodeBounded(arena, entries, max_bytes, fault);
}

/// `encode` with the bound `max` in place of `max_bytes`.
pub fn encodeBounded(arena: Allocator, entries: []const Entry, max: usize, fault: *Fault) EncodeError![]u8 {
    const a = arena;

    var dirs: std.StringHashMapUnmanaged(Mode) = .empty;
    for (entries) |e| {
        var p = e.path;
        while (std.mem.lastIndexOfScalar(u8, p, '/')) |at| {
            p = p[0..at];
            const slot = try dirs.getOrPut(a, p);
            if (!slot.found_existing) slot.value_ptr.* = tstr.dir_mode;
        }
    }
    var children: Children = .empty;
    var key_set: std.StringHashMapUnmanaged(void) = .empty;
    for (entries) |e| switch (e.kind) {
        .dir => |m| try dirs.put(a, e.path, m),
        .symlink => |target| try add(a, &children, e.path, .{ .link = target }),
        .file => |f| {
            if (f.source) |s| try key_set.put(a, s.key, {});
            try add(a, &children, e.path, .{ .file = .{ .mode = f.mode, .size = f.size, .source = f.source, .sha256 = f.sha256 } });
        },
    };
    var dir_it = dirs.iterator();
    while (dir_it.next()) |d| try add(a, &children, d.key_ptr.*, .{ .dir = d.value_ptr.* });
    var lists = children.valueIterator();
    while (lists.next()) |list| std.mem.sort(Child, list.items, {}, byName);

    const placed = try breadthFirst(a, &children);
    var keys: std.ArrayList([]const u8) = .empty;
    var key_it = key_set.keyIterator();
    while (key_it.next()) |k| try keys.append(a, k.*);
    std.mem.sort([]const u8, keys.items, {}, bytesLess);

    var names: std.ArrayList(u8) = .empty;
    var interned: std.StringHashMapUnmanaged(u32) = .empty;
    const entry_bytes = try a.alloc(u8, placed.len * record_len);
    const digest_bytes = try a.alloc(u8, placed.len * record_len);
    @memset(entry_bytes, 0);
    @memset(digest_bytes, 0);
    var spans: std.ArrayList(Span) = .empty;
    for (placed, 0..) |node, i| {
        const rec = entry_bytes[i * record_len ..][0..record_len];
        const digest = digest_bytes[i * record_len ..][0..record_len];
        std.mem.writeInt(u32, rec[0..4], node.parent, .little);
        var kind = kind_dir;
        var mode: Mode = tstr.dir_mode;
        if (node.child) |c| {
            if (c.name.len > max_name_bytes) {
                fault.* = .{ .path = c.path };
                return error.NameTooLong;
            }
            const slot = try interned.getOrPut(a, c.name);
            if (!slot.found_existing) {
                slot.value_ptr.* = @truncate(names.items.len);
                try names.appendSlice(a, c.name);
            }
            std.mem.writeInt(u32, rec[4..8], slot.value_ptr.*, .little);
            rec[14] = @intCast(c.name.len);
            switch (c.item) {
                .dir => |m| mode = m,
                .file => |f| {
                    kind = kind_file;
                    mode = f.mode;
                    digest.* = f.sha256;
                    // A file of size 0 has no key: its key and offset stay 0.
                    if (f.source) |s| {
                        if (f.size > 0) {
                            const key = keyIndex(keys.items, s.key);
                            std.mem.writeInt(u32, rec[8..12], key, .little);
                            std.mem.writeInt(u64, rec[16..24], s.offset, .little);
                            try spans.append(a, .{ .key = key, .offset = s.offset, .end = s.offset +| f.size });
                        }
                    }
                    std.mem.writeInt(u64, rec[24..32], f.size, .little);
                },
                .link => |target| {
                    kind = kind_symlink;
                    mode = 0;
                    std.mem.writeInt(u64, rec[16..24], names.items.len, .little);
                    std.mem.writeInt(u64, rec[24..32], target.len, .little);
                    try names.appendSlice(a, target);
                },
            }
        }
        if (kind == kind_dir) {
            std.mem.writeInt(u32, rec[8..12], node.first, .little);
            std.mem.writeInt(u64, rec[16..24], node.count, .little);
        }
        std.mem.writeInt(u16, rec[12..14], (kind << 12) | @as(u16, mode), .little);
    }
    const ranges = merged(spans.items);
    return layout(a, .{
        .entries = entry_bytes,
        .digests = digest_bytes,
        .keys = keys.items,
        .names = names.items,
        .ranges = ranges,
        .count = placed.len,
    }, max, fault);
}

/// Puts the entry at `path` among the children of its parent ("" for the root).
fn add(a: Allocator, children: *Children, path: []const u8, item: Item) Allocator.Error!void {
    const cut = std.mem.lastIndexOfScalar(u8, path, '/');
    const parent = if (cut) |at| path[0..at] else "";
    const name = if (cut) |at| path[at + 1 ..] else path;
    const slot = try children.getOrPut(a, parent);
    if (!slot.found_existing) slot.value_ptr.* = .empty;
    try slot.value_ptr.append(a, .{ .path = path, .name = name, .item = item });
}

fn byName(_: void, x: Child, y: Child) bool {
    return std.mem.order(u8, x.name, y.name) == .lt;
}

fn bytesLess(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// The number of `key` in the sorted `keys`, which hold it: the first that does not sort before it.
fn keyIndex(keys: []const []const u8, key: []const u8) u32 {
    var lo: usize = 0;
    var hi: usize = keys.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (std.mem.order(u8, keys[mid], key) == .lt) lo = mid + 1 else hi = mid;
    }
    return @intCast(lo);
}

/// The entries breadth first from the root: each directory's children, sorted, follow the children of the directories before it.
fn breadthFirst(a: Allocator, children: *const Children) Allocator.Error![]Placed {
    var placed: std.ArrayList(Placed) = .empty;
    try placed.append(a, .{ .child = null, .parent = 0 });
    var at: usize = 0;
    while (at < placed.items.len) : (at += 1) {
        const path = if (placed.items[at].child) |c| switch (c.item) {
            .dir => c.path,
            else => continue,
        } else "";
        const kids: []const Child = if (children.get(path)) |list| list.items else &.{};
        placed.items[at].first = @intCast(placed.items.len);
        placed.items[at].count = @intCast(kids.len);
        for (kids) |kid| try placed.append(a, .{ .child = kid, .parent = @intCast(at) });
    }
    return placed.items;
}

fn spanLess(_: void, x: Span, y: Span) bool {
    if (x.key != y.key) return x.key < y.key;
    if (x.offset != y.offset) return x.offset < y.offset;
    return x.end < y.end;
}

/// The ranges of `spans`, in place: sorted, and merged where a span of a key begins at most `range_merge_gap` after the end of the range
/// before it.
fn merged(spans: []Span) []Span {
    std.mem.sort(Span, spans, {}, spanLess);
    var n: usize = 0;
    for (spans) |s| {
        if (n > 0 and spans[n - 1].key == s.key and s.offset <= spans[n - 1].end +| range_merge_gap) {
            spans[n - 1].end = @max(spans[n - 1].end, s.end);
        } else {
            spans[n] = s;
            n += 1;
        }
    }
    return spans[0..n];
}

const Sections = struct {
    entries: []const u8,
    digests: []const u8,
    keys: []const []const u8,
    names: []const u8,
    ranges: []const Span,
    count: usize,
};

/// The object: the header, then each section at the next multiple of 8, zero between them.
fn layout(a: Allocator, s: Sections, max: usize, fault: *Fault) EncodeError![]u8 {
    const offsets = try a.alloc(u8, (s.keys.len + 1) * 4);
    var blob: std.ArrayList(u8) = .empty;
    std.mem.writeInt(u32, offsets[0..4], 0, .little);
    for (s.keys, 1..) |k, i| {
        try blob.appendSlice(a, k);
        std.mem.writeInt(u32, offsets[i * 4 ..][0..4], @truncate(blob.items.len), .little);
    }
    const range_bytes = try a.alloc(u8, s.ranges.len * range_len);
    @memset(range_bytes, 0);
    for (s.ranges, 0..) |r, i| {
        const out = range_bytes[i * range_len ..][0..range_len];
        std.mem.writeInt(u32, out[0..4], r.key, .little);
        std.mem.writeInt(u64, out[8..16], r.offset, .little);
        std.mem.writeInt(u64, out[16..24], r.end - r.offset, .little);
    }
    const sections = [6]struct { bytes: []const u8, count: usize }{
        .{ .bytes = s.entries, .count = s.count },
        .{ .bytes = s.digests, .count = s.count },
        .{ .bytes = offsets, .count = s.keys.len },
        .{ .bytes = blob.items, .count = blob.items.len },
        .{ .bytes = s.names, .count = s.names.len },
        .{ .bytes = range_bytes, .count = s.ranges.len },
    };
    var places: [6]usize = undefined;
    var end: usize = header_len;
    for (sections, &places) |section, *place| {
        place.* = std.mem.alignForward(usize, end, 8);
        end = place.* + section.bytes.len;
    }
    if (end > max) {
        fault.* = .{ .size = end };
        return error.TooLarge;
    }
    const out = try a.alloc(u8, end);
    @memset(out, 0);
    @memcpy(out[0..8], magic);
    std.mem.writeInt(u16, out[8..10], 1, .little);
    for (sections, places, 0..) |section, place, i| {
        std.mem.writeInt(u32, out[16 + 8 * i ..][0..4], @intCast(place), .little);
        std.mem.writeInt(u32, out[20 + 8 * i ..][0..4], @intCast(section.count), .little);
        @memcpy(out[place..][0..section.bytes.len], section.bytes);
    }
    return out;
}
