//! hpack.zig: HPACK (RFC 7541), the header compression of HTTP/2. The decoder reads every representation (indexed, literal with incremental indexing,
//! literal without indexing, literal never indexed, dynamic table size update) against the static table and a dynamic table it keeps, with integers and
//! strings, Huffman-coded ones included. The encoder writes what a server answering a few calls needs: an entry of the static table by its index where it
//! matches exactly, and any other field as a literal without indexing, so it keeps no table of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{
    OutOfMemory,
    /// The block ends inside a representation, an integer or a string.
    Truncated,
    /// An index of 0, or past the last entry of the dynamic table.
    BadIndex,
    /// An integer that does not fit in 35 bits (more than five continuation bytes).
    IntegerOverflow,
    /// A Huffman string that holds the EOS symbol.
    HuffmanEos,
    /// A Huffman string whose padding is longer than 7 bits, or is not the most significant bits of EOS.
    HuffmanPadding,
    /// A dynamic table size update above the limit the decoder was given.
    TableSizeTooLarge,
    /// A dynamic table size update after a header field in the same block.
    TableSizeUpdateMisplaced,
};

pub const Entry = struct {
    name: []const u8,
    value: []const u8,
};

/// A header field as decoded. `never_indexed` is set for the literal-never-indexed representation, which an intermediary must keep as it is.
pub const Field = struct {
    name: []const u8,
    value: []const u8,
    never_indexed: bool = false,
};

/// The size of an entry for the dynamic table's accounting (RFC 7541, section 4.1).
pub fn entrySize(name: []const u8, value: []const u8) usize {
    return name.len + value.len + 32;
}

/// The default of SETTINGS_HEADER_TABLE_SIZE.
pub const default_table_size: usize = 4096;

/// The Huffman code of RFC 7541 appendix B: symbol 0..255 are the octets, 256 is EOS.
const huff_codes = [257]u32{
    0x1ff8,     0x7fffd8,  0xfffffe2,  0xfffffe3, 0xfffffe4, 0xfffffe5,  0xfffffe6,  0xfffffe7,
    0xfffffe8,  0xffffea,  0x3ffffffc, 0xfffffe9, 0xfffffea, 0x3ffffffd, 0xfffffeb,  0xfffffec,
    0xfffffed,  0xfffffee, 0xfffffef,  0xffffff0, 0xffffff1, 0xffffff2,  0x3ffffffe, 0xffffff3,
    0xffffff4,  0xffffff5, 0xffffff6,  0xffffff7, 0xffffff8, 0xffffff9,  0xffffffa,  0xffffffb,
    0x14,       0x3f8,     0x3f9,      0xffa,     0x1ff9,    0x15,       0xf8,       0x7fa,
    0x3fa,      0x3fb,     0xf9,       0x7fb,     0xfa,      0x16,       0x17,       0x18,
    0x0,        0x1,       0x2,        0x19,      0x1a,      0x1b,       0x1c,       0x1d,
    0x1e,       0x1f,      0x5c,       0xfb,      0x7ffc,    0x20,       0xffb,      0x3fc,
    0x1ffa,     0x21,      0x5d,       0x5e,      0x5f,      0x60,       0x61,       0x62,
    0x63,       0x64,      0x65,       0x66,      0x67,      0x68,       0x69,       0x6a,
    0x6b,       0x6c,      0x6d,       0x6e,      0x6f,      0x70,       0x71,       0x72,
    0xfc,       0x73,      0xfd,       0x1ffb,    0x7fff0,   0x1ffc,     0x3ffc,     0x22,
    0x7ffd,     0x3,       0x23,       0x4,       0x24,      0x5,        0x25,       0x26,
    0x27,       0x6,       0x74,       0x75,      0x28,      0x29,       0x2a,       0x7,
    0x2b,       0x76,      0x2c,       0x8,       0x9,       0x2d,       0x77,       0x78,
    0x79,       0x7a,      0x7b,       0x7ffe,    0x7fc,     0x3ffd,     0x1ffd,     0xffffffc,
    0xfffe6,    0x3fffd2,  0xfffe7,    0xfffe8,   0x3fffd3,  0x3fffd4,   0x3fffd5,   0x7fffd9,
    0x3fffd6,   0x7fffda,  0x7fffdb,   0x7fffdc,  0x7fffdd,  0x7fffde,   0xffffeb,   0x7fffdf,
    0xffffec,   0xffffed,  0x3fffd7,   0x7fffe0,  0xffffee,  0x7fffe1,   0x7fffe2,   0x7fffe3,
    0x7fffe4,   0x1fffdc,  0x3fffd8,   0x7fffe5,  0x3fffd9,  0x7fffe6,   0x7fffe7,   0xffffef,
    0x3fffda,   0x1fffdd,  0xfffe9,    0x3fffdb,  0x3fffdc,  0x7fffe8,   0x7fffe9,   0x1fffde,
    0x7fffea,   0x3fffdd,  0x3fffde,   0xfffff0,  0x1fffdf,  0x3fffdf,   0x7fffeb,   0x7fffec,
    0x1fffe0,   0x1fffe1,  0x3fffe0,   0x1fffe2,  0x7fffed,  0x3fffe1,   0x7fffee,   0x7fffef,
    0xfffea,    0x3fffe2,  0x3fffe3,   0x3fffe4,  0x7ffff0,  0x3fffe5,   0x3fffe6,   0x7ffff1,
    0x3ffffe0,  0x3ffffe1, 0xfffeb,    0x7fff1,   0x3fffe7,  0x7ffff2,   0x3fffe8,   0x1ffffec,
    0x3ffffe2,  0x3ffffe3, 0x3ffffe4,  0x7ffffde, 0x7ffffdf, 0x3ffffe5,  0xfffff1,   0x1ffffed,
    0x7fff2,    0x1fffe3,  0x3ffffe6,  0x7ffffe0, 0x7ffffe1, 0x3ffffe7,  0x7ffffe2,  0xfffff2,
    0x1fffe4,   0x1fffe5,  0x3ffffe8,  0x3ffffe9, 0xffffffd, 0x7ffffe3,  0x7ffffe4,  0x7ffffe5,
    0xfffec,    0xfffff3,  0xfffed,    0x1fffe6,  0x3fffe9,  0x1fffe7,   0x1fffe8,   0x7ffff3,
    0x3fffea,   0x3fffeb,  0x1ffffee,  0x1ffffef, 0xfffff4,  0xfffff5,   0x3ffffea,  0x7ffff4,
    0x3ffffeb,  0x7ffffe6, 0x3ffffec,  0x3ffffed, 0x7ffffe7, 0x7ffffe8,  0x7ffffe9,  0x7ffffea,
    0x7ffffeb,  0xffffffe, 0x7ffffec,  0x7ffffed, 0x7ffffee, 0x7ffffef,  0x7fffff0,  0x3ffffee,
    0x3fffffff,
};

/// The length in bits of each code.
const huff_lens = [257]u8{
    13, 23, 28, 28, 28, 28, 28, 28, 28, 24, 30, 28, 28, 30, 28, 28,
    28, 28, 28, 28, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 28,
    6,  10, 10, 12, 13, 6,  8,  11, 10, 10, 8,  11, 8,  6,  6,  6,
    5,  5,  5,  6,  6,  6,  6,  6,  6,  6,  7,  8,  15, 6,  12, 10,
    13, 6,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,
    7,  7,  7,  7,  7,  7,  7,  7,  8,  7,  8,  13, 19, 13, 14, 6,
    15, 5,  6,  5,  6,  5,  6,  6,  6,  5,  7,  7,  6,  6,  6,  5,
    6,  7,  6,  5,  5,  6,  7,  7,  7,  7,  7,  15, 11, 14, 13, 28,
    20, 22, 20, 20, 22, 22, 22, 23, 22, 23, 23, 23, 23, 23, 24, 23,
    24, 24, 22, 23, 24, 23, 23, 23, 23, 21, 22, 23, 22, 23, 23, 24,
    22, 21, 20, 22, 22, 23, 23, 21, 23, 22, 22, 24, 21, 22, 23, 23,
    21, 21, 22, 21, 23, 22, 23, 23, 20, 22, 22, 22, 23, 22, 22, 23,
    26, 26, 20, 19, 22, 23, 22, 25, 26, 26, 26, 27, 27, 26, 24, 25,
    19, 21, 26, 27, 27, 26, 27, 24, 21, 21, 26, 26, 28, 27, 27, 27,
    20, 24, 20, 21, 22, 21, 21, 23, 22, 22, 25, 25, 24, 24, 26, 23,
    26, 27, 26, 26, 27, 27, 27, 27, 27, 28, 27, 27, 27, 27, 27, 26,
    30,
};

/// The static table of RFC 7541 appendix A: index 1 is the first entry.
const static_table = [61]Entry{
    .{ .name = ":authority", .value = "" },
    .{ .name = ":method", .value = "GET" },
    .{ .name = ":method", .value = "POST" },
    .{ .name = ":path", .value = "/" },
    .{ .name = ":path", .value = "/index.html" },
    .{ .name = ":scheme", .value = "http" },
    .{ .name = ":scheme", .value = "https" },
    .{ .name = ":status", .value = "200" },
    .{ .name = ":status", .value = "204" },
    .{ .name = ":status", .value = "206" },
    .{ .name = ":status", .value = "304" },
    .{ .name = ":status", .value = "400" },
    .{ .name = ":status", .value = "404" },
    .{ .name = ":status", .value = "500" },
    .{ .name = "accept-charset", .value = "" },
    .{ .name = "accept-encoding", .value = "gzip, deflate" },
    .{ .name = "accept-language", .value = "" },
    .{ .name = "accept-ranges", .value = "" },
    .{ .name = "accept", .value = "" },
    .{ .name = "access-control-allow-origin", .value = "" },
    .{ .name = "age", .value = "" },
    .{ .name = "allow", .value = "" },
    .{ .name = "authorization", .value = "" },
    .{ .name = "cache-control", .value = "" },
    .{ .name = "content-disposition", .value = "" },
    .{ .name = "content-encoding", .value = "" },
    .{ .name = "content-language", .value = "" },
    .{ .name = "content-length", .value = "" },
    .{ .name = "content-location", .value = "" },
    .{ .name = "content-range", .value = "" },
    .{ .name = "content-type", .value = "" },
    .{ .name = "cookie", .value = "" },
    .{ .name = "date", .value = "" },
    .{ .name = "etag", .value = "" },
    .{ .name = "expect", .value = "" },
    .{ .name = "expires", .value = "" },
    .{ .name = "from", .value = "" },
    .{ .name = "host", .value = "" },
    .{ .name = "if-match", .value = "" },
    .{ .name = "if-modified-since", .value = "" },
    .{ .name = "if-none-match", .value = "" },
    .{ .name = "if-range", .value = "" },
    .{ .name = "if-unmodified-since", .value = "" },
    .{ .name = "last-modified", .value = "" },
    .{ .name = "link", .value = "" },
    .{ .name = "location", .value = "" },
    .{ .name = "max-forwards", .value = "" },
    .{ .name = "proxy-authenticate", .value = "" },
    .{ .name = "proxy-authorization", .value = "" },
    .{ .name = "range", .value = "" },
    .{ .name = "referer", .value = "" },
    .{ .name = "refresh", .value = "" },
    .{ .name = "retry-after", .value = "" },
    .{ .name = "server", .value = "" },
    .{ .name = "set-cookie", .value = "" },
    .{ .name = "strict-transport-security", .value = "" },
    .{ .name = "transfer-encoding", .value = "" },
    .{ .name = "user-agent", .value = "" },
    .{ .name = "vary", .value = "" },
    .{ .name = "via", .value = "" },
    .{ .name = "www-authenticate", .value = "" },
};

/// The Huffman code as a binary tree walked a bit at a time, built when this file is compiled. A child greater than 0 is the index of an inner node (the
/// root, node 0, is nobody's child); a child of 0 or less is a leaf holding symbol `-child - 1`.
const huff_tree: [256][2]i16 = blk: {
    @setEvalBranchQuota(200_000);
    var nodes = [_][2]i16{.{ 0, 0 }} ** 256;
    var count: i16 = 1;
    for (huff_codes, huff_lens, 0..) |code, len, sym| {
        var node: usize = 0;
        var i: u8 = 1;
        while (i < len) : (i += 1) {
            const bit: usize = (code >> @intCast(len - i)) & 1;
            if (nodes[node][bit] == 0) {
                nodes[node][bit] = count;
                count += 1;
            }
            node = @intCast(nodes[node][bit]);
        }
        const last: usize = code & 1;
        nodes[node][last] = -@as(i16, @intCast(sym)) - 1;
    }
    // A prefix code with no gap: 257 leaves make 256 inner nodes, and every child is set.
    if (count != 256) @compileError("the Huffman code of hpack.zig is not a complete prefix code");
    for (nodes) |n| {
        if (n[0] == 0 or n[1] == 0) @compileError("the Huffman code of hpack.zig has a gap");
    }
    break :blk nodes;
};

/// The octets of the Huffman-coded string `in`, in memory of `arena`. The padding after the last symbol is at most 7 bits, all ones (a prefix of EOS), and
/// EOS itself must not appear.
pub fn huffmanDecode(arena: Allocator, in: []const u8) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var node: usize = 0;
    var since_leaf: u8 = 0;
    var all_ones = true;
    for (in) |byte| {
        var k: u8 = 0;
        while (k < 8) : (k += 1) {
            const bit: usize = (byte >> @intCast(7 - k)) & 1;
            const child = huff_tree[node][bit];
            if (child > 0) {
                node = @intCast(child);
                since_leaf += 1;
                all_ones = all_ones and bit == 1;
            } else {
                const sym: usize = @intCast(-child - 1);
                if (sym == 256) return error.HuffmanEos;
                try out.append(arena, @intCast(sym));
                node = 0;
                since_leaf = 0;
                all_ones = true;
            }
        }
    }
    if (since_leaf > 7 or !all_ones) return error.HuffmanPadding;
    return out.items;
}

/// Appends the Huffman code of `s`, padded to a whole octet with the most significant bits of EOS.
pub fn huffmanEncode(out: *std.ArrayList(u8), gpa: Allocator, s: []const u8) Allocator.Error!void {
    var acc: u64 = 0;
    var nbits: u8 = 0;
    for (s) |c| {
        acc = (acc << @intCast(huff_lens[c])) | huff_codes[c];
        nbits += huff_lens[c];
        while (nbits >= 8) {
            nbits -= 8;
            try out.append(gpa, @truncate(acc >> @intCast(nbits)));
        }
    }
    if (nbits > 0) {
        const pad: u8 = @as(u8, 0xff) >> @intCast(nbits);
        try out.append(gpa, @as(u8, @truncate(acc << @intCast(8 - nbits))) | pad);
    }
}

/// The length of the Huffman code of `s` in octets.
pub fn huffmanEncodedLen(s: []const u8) usize {
    var bits: usize = 0;
    for (s) |c| bits += huff_lens[c];
    return (bits + 7) / 8;
}

/// The integer of RFC 7541, section 5.1, whose first octet (at `pos`, which the caller has checked is in the block) carries `prefix` bits of it.
pub fn readInt(buf: []const u8, pos: *usize, prefix: u4) Error!u64 {
    const mask: u8 = @intCast((@as(u16, 1) << prefix) - 1);
    var v: u64 = buf[pos.*] & mask;
    pos.* += 1;
    if (v < mask) return v;
    var shift: u6 = 0;
    while (true) {
        if (pos.* >= buf.len) return error.Truncated;
        const b = buf[pos.*];
        pos.* += 1;
        v += @as(u64, b & 0x7f) << shift;
        if (b & 0x80 == 0) return v;
        if (shift >= 28) return error.IntegerOverflow;
        shift += 7;
    }
}

/// Appends `value` as an integer with a `prefix`-bit prefix whose other bits are `flags`.
pub fn putInt(out: *std.ArrayList(u8), gpa: Allocator, flags: u8, prefix: u4, value: u64) Allocator.Error!void {
    const mask: u64 = (@as(u64, 1) << @as(u6, prefix)) - 1;
    if (value < mask) {
        try out.append(gpa, flags | @as(u8, @intCast(value)));
        return;
    }
    try out.append(gpa, flags | @as(u8, @intCast(mask)));
    var rest = value - mask;
    while (rest >= 0x80) {
        try out.append(gpa, @as(u8, @truncate(rest)) | 0x80);
        rest >>= 7;
    }
    try out.append(gpa, @intCast(rest));
}

/// The string literal at `pos` (a length with the Huffman flag, then the octets), copied into `arena` and decoded.
fn readString(arena: Allocator, buf: []const u8, pos: *usize) Error![]const u8 {
    if (pos.* >= buf.len) return error.Truncated;
    const huffman = buf[pos.*] & 0x80 != 0;
    const n = try readInt(buf, pos, 7);
    if (n > buf.len - pos.*) return error.Truncated;
    const len: usize = @intCast(n);
    const raw = buf[pos.*..][0..len];
    pos.* += len;
    if (huffman) return huffmanDecode(arena, raw);
    return arena.dupe(u8, raw);
}

/// Appends the string literal of `s`, Huffman-coded or plain.
pub fn putString(out: *std.ArrayList(u8), gpa: Allocator, s: []const u8, huffman: bool) Allocator.Error!void {
    if (huffman) {
        try putInt(out, gpa, 0x80, 7, huffmanEncodedLen(s));
        try huffmanEncode(out, gpa, s);
    } else {
        try putInt(out, gpa, 0x00, 7, s.len);
        try out.appendSlice(gpa, s);
    }
}

/// Appends one header field: an index of the static table when an entry holds both the name and the value, else a literal without indexing (with the
/// static index of the name when it has one). The field is never added to the peer's dynamic table.
pub fn encodeField(out: *std.ArrayList(u8), gpa: Allocator, name: []const u8, value: []const u8) Allocator.Error!void {
    var name_index: usize = 0;
    for (static_table, 1..) |e, i| {
        if (!std.mem.eql(u8, e.name, name)) continue;
        if (std.mem.eql(u8, e.value, value)) {
            try putInt(out, gpa, 0x80, 7, i);
            return;
        }
        if (name_index == 0) name_index = i;
    }
    try putInt(out, gpa, 0x00, 4, name_index);
    if (name_index == 0) try putString(out, gpa, name, false);
    try putString(out, gpa, value, false);
}

/// The decoder of one connection's header blocks: the dynamic table lives as long as it does.
pub const Decoder = struct {
    gpa: Allocator,
    /// Oldest first: the entry with the lowest dynamic index is the last.
    entries: std.ArrayList(Entry) = .empty,
    /// The size of the entries (`entrySize`), never above `max_size`.
    size: usize = 0,
    /// The table's current maximum, set by a size update.
    max_size: usize,
    /// The largest maximum an update may name: what this end told the peer in SETTINGS_HEADER_TABLE_SIZE.
    limit: usize,

    pub fn init(gpa: Allocator, limit: usize) Decoder {
        return .{ .gpa = gpa, .max_size = limit, .limit = limit };
    }

    pub fn deinit(self: *Decoder) void {
        for (self.entries.items) |e| self.release(e);
        self.entries.deinit(self.gpa);
    }

    fn release(self: *Decoder, e: Entry) void {
        self.gpa.free(e.name);
        self.gpa.free(e.value);
    }

    /// The entry at `index` of the combined index space: 1 to 61 the static table, then the dynamic table newest first.
    pub fn entryAt(self: *const Decoder, index: u64) Error!Entry {
        if (index == 0) return error.BadIndex;
        if (index <= static_table.len) return static_table[@intCast(index - 1)];
        const dynamic = index - static_table.len;
        if (dynamic > self.entries.items.len) return error.BadIndex;
        return self.entries.items[self.entries.items.len - @as(usize, @intCast(dynamic))];
    }

    fn evictTo(self: *Decoder, target: usize) void {
        while (self.size > target) {
            const e = self.entries.orderedRemove(0);
            self.size -= entrySize(e.name, e.value);
            self.release(e);
        }
    }

    /// Adds a copy of the field as the newest entry, evicting the oldest as needed; a field larger than the whole table empties it (RFC 7541, 4.4).
    fn insert(self: *Decoder, name: []const u8, value: []const u8) Error!void {
        const size = entrySize(name, value);
        if (size > self.max_size) {
            self.evictTo(0);
            return;
        }
        self.evictTo(self.max_size - size);
        const n = try self.gpa.dupe(u8, name);
        errdefer self.gpa.free(n);
        const v = try self.gpa.dupe(u8, value);
        errdefer self.gpa.free(v);
        try self.entries.append(self.gpa, .{ .name = n, .value = v });
        self.size += size;
    }

    /// Decodes one header block, appending its fields to `out`. Names and values are copied into `arena`, so they outlive the table's changes. A size
    /// update is valid only before the first field. On an error the table may be partly changed: the connection is over (RFC 7541, 2.2).
    pub fn decode(self: *Decoder, arena: Allocator, block: []const u8, out: *std.ArrayList(Field)) Error!void {
        var pos: usize = 0;
        var seen_field = false;
        while (pos < block.len) {
            const b = block[pos];
            if (b & 0x80 != 0) {
                const e = try self.entryAt(try readInt(block, &pos, 7));
                try out.append(arena, .{ .name = try arena.dupe(u8, e.name), .value = try arena.dupe(u8, e.value) });
                seen_field = true;
            } else if (b & 0xe0 == 0x20) {
                if (seen_field) return error.TableSizeUpdateMisplaced;
                const n = try readInt(block, &pos, 5);
                if (n > self.limit) return error.TableSizeTooLarge;
                self.max_size = @intCast(n);
                self.evictTo(self.max_size);
            } else {
                const incremental = b & 0xc0 == 0x40;
                const index = try readInt(block, &pos, if (incremental) 6 else 4);
                const name = if (index == 0)
                    try readString(arena, block, &pos)
                else
                    try arena.dupe(u8, (try self.entryAt(index)).name);
                const value = try readString(arena, block, &pos);
                try out.append(arena, .{ .name = name, .value = value, .never_indexed = b & 0xf0 == 0x10 });
                if (incremental) try self.insert(name, value);
                seen_field = true;
            }
        }
    }
};
