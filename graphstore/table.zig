//! The KGTBL001 graph table (docs/table-format.md): an immutable sorted map from byte keys to byte values, in one file of data blocks, one index
//! block and a 48-byte footer, after LevelDB's table layout.
//!
//! `TableWriter` writes a table to a sink from keys given in strictly ascending bytewise order. `Table` reads one through a `RangeReader`: a
//! callback that fills a buffer from an offset of a source whose total size it knows (`MemorySource`, `FileSource`; an object-store range GET
//! fits the same callback). `Table.open` reads the footer and the index block (two reads); `Table.get` reads at most one data block more;
//! `Iterator` seeks and scans a range `[start, end)`. `MergeIterator` (merge.zig) reads several tables as one; `keys` (keys.zig) builds keys.
//!
//! Memory: a reader allocates when a table is opened (the index block) and when an iterator loads a data block larger than any it loaded before
//! (its block buffer); never per entry. Every key and value it returns is a slice of a buffer it owns, valid until the next call on the same
//! `Iterator` (for `get`: the next `get` on the same `Table`) and never after `deinit`.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const keys = @import("keys.zig");
const merge = @import("merge.zig");
pub const MergeIterator = merge.MergeIterator;
pub const MergeEntry = merge.MergeEntry;
pub const Kind = merge.Kind;
pub const tombstone = merge.tombstone;
pub const live_version = merge.live_version;

/// The last 8 bytes of every table.
pub const magic = "KGTBL001";
/// The footer: the index block's handle, zero-padded to 40 bytes, then the magic.
pub const footer_len = 48;
/// After every block's contents: one compression-type byte (0, none, the only type of v1) and the CRC-32C of the contents and that byte (u32 LE).
pub const trailer_len = 5;
/// The data block size the writer aims at: a block is closed once its contents reach it.
pub const default_block_size = 64 * 1024;
/// The largest block size the writer accepts; a larger `Options.block_size` is clamped to it, so every restart offset fits its u32.
pub const max_block_size = 1 << 30;
/// Every 16th entry of a data block is a restart: its key is stored whole (`shared = 0`).
pub const restart_interval = 16;
/// The longest varint of a u64.
pub const max_varint = 10;

const handle_room = footer_len - magic.len;
const Crc32c = std.hash.crc.Crc32Iscsi;

/// What a reader refuses, by name. `ShortFile`: fewer bytes than a footer. `BadMagic`: the footer does not end in `KGTBL001`. `BlockCrc`: a
/// block's CRC-32C does not match its bytes. `UnknownCompression`: a block whose CRC matches has a compression byte other than 0. `BadHandle`: a
/// block handle (footer or index) that does not decode or that points outside the data area. `BadBlock`: the contents of a block whose CRC
/// matches are malformed (restart array, entry lengths, a shared prefix longer than the previous key, an index entry that is not whole).
pub const FormatError = error{ ShortFile, BadMagic, BlockCrc, UnknownCompression, BadHandle, BadBlock };

/// The writer's own refusal: a key not strictly greater than the one before it.
pub const OrderError = error{KeyOrder};

/// A block's place in the file: `size` counts the contents, not the trailer after them.
pub const Handle = struct { offset: u64, size: u64 };

/// One entry: the key and the value, borrowed from the reader's buffer (see the file comment for how long they stay valid).
pub const Entry = struct { key: []const u8, value: []const u8 };

/// Writes `v` as a LevelDB varint (7 bits per byte, low group first, high bit set on every byte but the last) at the start of `buf`; returns its length.
pub fn encodeVarint(buf: *[max_varint]u8, v: u64) usize {
    var x = v;
    var i: usize = 0;
    while (x >= 0x80) : (i += 1) {
        buf[i] = @as(u8, @truncate(x)) | 0x80;
        x >>= 7;
    }
    buf[i] = @truncate(x);
    return i + 1;
}

/// Reads a varint at `pos.*` and moves `pos.*` past it; null when the bytes end inside it or it runs past 10 bytes.
pub fn decodeVarint(data: []const u8, pos: *usize) ?u64 {
    var result: u64 = 0;
    var shift: u32 = 0;
    while (shift < 64) : (shift += 7) {
        if (pos.* >= data.len) return null;
        const b = data[pos.*];
        pos.* += 1;
        result |= @as(u64, b & 0x7f) << @intCast(shift);
        if (b & 0x80 == 0) return result;
    }
    return null;
}

/// Writes a handle (varint offset, varint size) at the start of `buf`; returns its length.
pub fn encodeHandle(buf: *[2 * max_varint]u8, h: Handle) usize {
    const n = encodeVarint(buf[0..max_varint], h.offset);
    return n + encodeVarint(buf[n..][0..max_varint], h.size);
}

/// Reads a handle at `pos.*`; null when either varint does not decode. Bytes after it are not read (room for later fields).
pub fn decodeHandle(data: []const u8, pos: *usize) ?Handle {
    const offset = decodeVarint(data, pos) orelse return null;
    const size = decodeVarint(data, pos) orelse return null;
    return .{ .offset = offset, .size = size };
}

/// The CRC-32C a block trailer holds: over the contents and the compression byte.
pub fn blockCrc(contents: []const u8, compression: u8) u32 {
    var c = Crc32c.init();
    c.update(contents);
    c.update(&.{compression});
    return c.final();
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Writing

/// The writer's settings. `block_size` is where a data block is closed (clamped to 1..`max_block_size`); the default is the format's 64 KiB.
pub const Options = struct { block_size: usize = default_block_size };

/// One block being built: entries, then (when sealed) the restart offsets, their count and the trailer.
const BlockBuilder = struct {
    buf: std.ArrayList(u8) = .empty,
    restarts: std.ArrayList(u32) = .empty,
    count: usize = 0,
    interval: usize,

    fn deinit(b: *BlockBuilder, gpa: Allocator) void {
        b.buf.deinit(gpa);
        b.restarts.deinit(gpa);
    }

    fn add(b: *BlockBuilder, gpa: Allocator, prev: []const u8, key: []const u8, value: []const u8) Allocator.Error!void {
        const restart = b.count % b.interval == 0;
        const shared = if (restart) 0 else commonPrefix(prev, key);
        try b.restarts.ensureUnusedCapacity(gpa, 1);
        // Room for the entry and for what `seal` appends after it (one more restart at most), so sealing never allocates.
        try b.buf.ensureUnusedCapacity(gpa, 3 * max_varint + (key.len - shared) + value.len + 4 * (b.restarts.items.len + 1) + 4 + trailer_len);
        if (restart) b.restarts.appendAssumeCapacity(@intCast(b.buf.items.len));
        putVarint(&b.buf, shared);
        putVarint(&b.buf, key.len - shared);
        putVarint(&b.buf, value.len);
        b.buf.appendSliceAssumeCapacity(key[shared..]);
        b.buf.appendSliceAssumeCapacity(value);
        b.count += 1;
    }

    /// The size of the contents if the block were sealed now.
    fn estimatedSize(b: *const BlockBuilder) usize {
        return b.buf.items.len + 4 * b.restarts.items.len + 4;
    }

    /// Appends the restart array, its count and the trailer; returns the whole block. An empty block has one restart, at 0, as LevelDB's has.
    /// The room was reserved by `add` (or, for an empty block, by `reserveEmpty`).
    fn seal(b: *BlockBuilder) []const u8 {
        const n = @max(b.restarts.items.len, 1);
        for (b.restarts.items) |r| putU32(&b.buf, r);
        if (b.restarts.items.len == 0) putU32(&b.buf, 0);
        putU32(&b.buf, @intCast(n));
        const crc = blockCrc(b.buf.items, 0);
        b.buf.appendAssumeCapacity(0);
        putU32(&b.buf, crc);
        return b.buf.items;
    }

    /// Reserves what `seal` appends to a block with no entry.
    fn reserveEmpty(b: *BlockBuilder, gpa: Allocator) Allocator.Error!void {
        try b.buf.ensureUnusedCapacity(gpa, 4 + 4 + trailer_len);
    }

    fn reset(b: *BlockBuilder) void {
        b.buf.clearRetainingCapacity();
        b.restarts.clearRetainingCapacity();
        b.count = 0;
    }
};

fn commonPrefix(a: []const u8, b: []const u8) usize {
    const n = @min(a.len, b.len);
    var i: usize = 0;
    while (i < n and a[i] == b[i]) i += 1;
    return i;
}

fn putVarint(list: *std.ArrayList(u8), v: u64) void {
    var tmp: [max_varint]u8 = undefined;
    list.appendSliceAssumeCapacity(tmp[0..encodeVarint(&tmp, v)]);
}

fn putU32(list: *std.ArrayList(u8), v: u32) void {
    var tmp: [4]u8 = undefined;
    std.mem.writeInt(u32, &tmp, v, .little);
    list.appendSliceAssumeCapacity(&tmp);
}

/// Writes one table to `sink`: `add` each entry in strictly ascending key order, then `finish` once. Data blocks go to the sink as they fill, so
/// the writer holds one data block and the index, not the table. The writer does not flush the sink. After any error the table is unusable:
/// `deinit` the writer and discard what the sink received.
pub const TableWriter = struct {
    gpa: Allocator,
    sink: *std.Io.Writer,
    block_size: usize,
    offset: u64 = 0,
    data: BlockBuilder = .{ .interval = restart_interval },
    index: BlockBuilder = .{ .interval = 1 },
    last: std.ArrayList(u8) = .empty,
    started: bool = false,

    pub const Error = Allocator.Error || std.Io.Writer.Error || OrderError;

    pub fn init(gpa: Allocator, sink: *std.Io.Writer, opts: Options) TableWriter {
        return .{ .gpa = gpa, .sink = sink, .block_size = std.math.clamp(opts.block_size, 1, max_block_size) };
    }

    pub fn deinit(w: *TableWriter) void {
        w.data.deinit(w.gpa);
        w.index.deinit(w.gpa);
        w.last.deinit(w.gpa);
    }

    /// Adds one entry. `error.KeyOrder` when `key` is not strictly greater (bytewise) than the key added before it; nothing is written then.
    pub fn add(w: *TableWriter, key: []const u8, value: []const u8) Error!void {
        if (w.started and !std.mem.lessThan(u8, w.last.items, key)) return error.KeyOrder;
        try w.data.add(w.gpa, w.last.items, key, value);
        w.last.clearRetainingCapacity();
        try w.last.appendSlice(w.gpa, key);
        w.started = true;
        if (w.data.estimatedSize() >= w.block_size) try w.flushData();
    }

    /// Writes the last data block, the index block and the footer.
    pub fn finish(w: *TableWriter) Error!void {
        if (w.data.count > 0) try w.flushData();
        try w.index.reserveEmpty(w.gpa);
        const block = w.index.seal();
        const h = Handle{ .offset = w.offset, .size = block.len - trailer_len };
        try w.put(block);
        var footer = [_]u8{0} ** footer_len;
        _ = encodeHandle(footer[0 .. 2 * max_varint], h);
        @memcpy(footer[handle_room..], magic);
        try w.put(&footer);
    }

    /// Closes the data block: writes it and adds its index entry (key: the block's last key; value: its handle).
    fn flushData(w: *TableWriter) Error!void {
        const block = w.data.seal();
        const h = Handle{ .offset = w.offset, .size = block.len - trailer_len };
        try w.put(block);
        w.data.reset();
        var hb: [2 * max_varint]u8 = undefined;
        try w.index.add(w.gpa, "", w.last.items, hb[0..encodeHandle(&hb, h)]);
    }

    fn put(w: *TableWriter, bytes: []const u8) std.Io.Writer.Error!void {
        try w.sink.writeAll(bytes);
        w.offset += bytes.len;
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Reading

/// A source of bytes by range: `read(offset, out)` fills all of `out` from `offset` or fails; `size` is the total size of the source. The
/// callback's errors reach the caller unchanged.
pub const RangeReader = struct {
    ctx: *const anyopaque,
    readFn: *const fn (ctx: *const anyopaque, offset: u64, out: []u8) anyerror!void,
    size: u64,

    pub fn read(r: RangeReader, offset: u64, out: []u8) anyerror!void {
        return r.readFn(r.ctx, offset, out);
    }
};

/// A table held in memory. `error.ShortRead` for a range past its end.
pub const MemorySource = struct {
    bytes: []const u8,

    pub fn reader(s: *const MemorySource) RangeReader {
        return .{ .ctx = s, .readFn = readMemory, .size = s.bytes.len };
    }

    fn readMemory(ctx: *const anyopaque, offset: u64, out: []u8) anyerror!void {
        const s: *const MemorySource = @ptrCast(@alignCast(ctx));
        if (offset +| out.len > s.bytes.len) return error.ShortRead;
        @memcpy(out, s.bytes[@intCast(offset)..][0..out.len]);
    }
};

/// A table in an open file of `size` bytes, read with pread (no shared file position). `error.ShortRead` for a range past its end.
pub const FileSource = struct {
    file: std.fs.File,
    size: u64,

    pub fn reader(s: *const FileSource) RangeReader {
        return .{ .ctx = s, .readFn = readFile, .size = s.size };
    }

    fn readFile(ctx: *const anyopaque, offset: u64, out: []u8) anyerror!void {
        const s: *const FileSource = @ptrCast(@alignCast(ctx));
        if (try s.file.preadAll(out, offset) != out.len) return error.ShortRead;
    }
};

/// A block's contents, split: the entries, then the restart offsets.
const Block = struct {
    data: []const u8,
    restarts: []const u8,

    /// Splits block contents. Refused: fewer than 4 bytes, no restart, or more restarts than the bytes hold.
    fn parse(contents: []const u8) FormatError!Block {
        if (contents.len < 4) return error.BadBlock;
        const n = std.mem.readInt(u32, contents[contents.len - 4 ..][0..4], .little);
        const room = (contents.len - 4) / 4;
        // n - 1 wraps for n == 0, so one comparison refuses both no restart and too many.
        if (@as(usize, n) -% 1 >= room) return error.BadBlock;
        const start = contents.len - 4 - 4 * @as(usize, n);
        return .{ .data = contents[0..start], .restarts = contents[start .. contents.len - 4] };
    }

    fn numRestarts(b: Block) usize {
        return b.restarts.len / 4;
    }

    fn restart(b: Block, i: usize) usize {
        return std.mem.readInt(u32, b.restarts[4 * i ..][0..4], .little);
    }
};

/// One entry as stored: the length of the prefix shared with the previous key, the rest of the key, the value, and where the next entry starts.
const Raw = struct { shared: usize, suffix: []const u8, value: []const u8, next: usize };

fn decodeEntry(data: []const u8, pos: usize) FormatError!Raw {
    var p = pos;
    var v: [3]u64 = undefined;
    for (&v) |*x| x.* = decodeVarint(data, &p) orelse return error.BadBlock;
    if (v[1] +| v[2] > data.len - p) return error.BadBlock;
    const unshared: usize = @intCast(v[1]);
    const vlen: usize = @intCast(v[2]);
    return .{
        .shared = @intCast(v[0]),
        .suffix = data[p..][0..unshared],
        .value = data[p + unshared ..][0..vlen],
        .next = p + unshared + vlen,
    };
}

/// Refuses a handle whose block and trailer do not end inside the data area (everything before the footer); returns the contents' size.
fn checkHandle(h: Handle, data_end: u64) FormatError!usize {
    if (h.offset +| (h.size +| trailer_len) > data_end) return error.BadHandle;
    return @intCast(h.size);
}

/// Reads block `h` (contents and trailer) into `buf[0 .. size + trailer_len]` and checks its CRC and compression byte.
fn readBlock(src: RangeReader, h: Handle, size: usize, buf: []u8) anyerror!Block {
    const raw = buf[0 .. size + trailer_len];
    try src.read(h.offset, raw);
    const want = std.mem.readInt(u32, raw[size + 1 ..][0..4], .little);
    if (blockCrc(raw[0..size], raw[size]) != want) return error.BlockCrc;
    if (raw[size] != 0) return error.UnknownCompression;
    return Block.parse(raw[0..size]);
}

/// The index entry `i`: every index entry is a restart (whole key) and ends where the next restart begins, so entry i is at restart i.
fn indexEntry(ix: Block, i: usize) FormatError!struct { key: []const u8, handle: Handle } {
    const r = try decodeEntry(ix.data, ix.restart(i));
    const end = if (i + 1 < ix.numRestarts()) ix.restart(i + 1) else ix.data.len;
    if (r.shared != 0 or r.next != end) return error.BadBlock;
    var p: usize = 0;
    const h = decodeHandle(r.value, &p) orelse return error.BadHandle;
    return .{ .key = r.suffix, .handle = h };
}

/// Walks one data block's entries, rebuilding each key into `key` (as long as the block's entries: a key is made of suffixes stored in it).
const Cursor = struct {
    block: Block,
    key: []u8,
    pos: usize = 0,
    key_len: usize = 0,
    value: []const u8 = "",
    // seek leaves the first entry at or after its target decoded; next returns it before decoding another.
    pending: bool = false,

    fn current(c: *const Cursor) Entry {
        return .{ .key = c.key[0..c.key_len], .value = c.value };
    }

    fn decodeNext(c: *Cursor) FormatError!?Entry {
        if (c.pos >= c.block.data.len) return null;
        const r = try decodeEntry(c.block.data, c.pos);
        if (r.shared > c.key_len) return error.BadBlock;
        @memcpy(c.key[r.shared..][0..r.suffix.len], r.suffix);
        c.key_len = r.shared + r.suffix.len;
        c.value = r.value;
        c.pos = r.next;
        return c.current();
    }

    fn next(c: *Cursor) FormatError!?Entry {
        if (c.pending) {
            c.pending = false;
            return c.current();
        }
        return c.decodeNext();
    }

    /// Positions the cursor so `next` returns the first entry whose key is >= `target`: a binary search for the last restart whose key is
    /// below the target, then a scan from it.
    fn seek(c: *Cursor, target: []const u8) FormatError!void {
        var lo: usize = 0;
        var hi: usize = c.block.numRestarts() - 1;
        while (lo < hi) {
            const mid = (lo + hi + 1) / 2;
            const r = try decodeEntry(c.block.data, c.block.restart(mid));
            if (r.shared != 0) return error.BadBlock;
            if (std.mem.lessThan(u8, r.suffix, target)) lo = mid else hi = mid - 1;
        }
        c.pos = c.block.restart(lo);
        c.key_len = 0;
        while (try c.decodeNext()) |e| {
            if (!std.mem.lessThan(u8, e.key, target)) {
                c.pending = true;
                return;
            }
        }
    }
};

const no_block = std.math.maxInt(u64);

/// An ordered walk over one table's entries. A fresh iterator starts at the first entry; `seek` and `range` reposition it. Entries are borrowed
/// (see the file comment). `deinit` frees its block buffer. It holds slices of its `Table`'s index: it must not outlive the table.
pub const Iterator = struct {
    gpa: Allocator,
    src: RangeReader,
    index: Block,
    index_count: usize,
    data_end: u64,
    next_index: usize = 0,
    buf: []u8 = &.{},
    loaded: u64 = no_block,
    block: Block = .{ .data = "", .restarts = "" },
    cur: ?Cursor = null,
    end: ?[]const u8 = null,

    pub fn deinit(it: *Iterator) void {
        it.gpa.free(it.buf);
    }

    /// Positions the iterator at the first entry whose key is >= `key`, with no end bound.
    pub fn seek(it: *Iterator, key: []const u8) anyerror!void {
        return it.range(key, null);
    }

    /// Positions the iterator at the first entry whose key is >= `start`; `next` returns null at the first key >= `end` (no bound when null).
    /// Reads at most one data block: the one whose last key is the first >= `start`.
    pub fn range(it: *Iterator, start: []const u8, end: ?[]const u8) anyerror!void {
        it.end = end;
        it.cur = null;
        var lo: usize = 0;
        var hi = it.index_count;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const e = try indexEntry(it.index, mid);
            if (std.mem.lessThan(u8, e.key, start)) lo = mid + 1 else hi = mid;
        }
        it.next_index = lo;
        if (try it.loadNext()) try it.cur.?.seek(start);
    }

    /// The next entry, or null at the end of the table or of the range.
    pub fn next(it: *Iterator) anyerror!?Entry {
        while (true) {
            if (it.cur) |*c| {
                if (try c.next()) |e| {
                    if (it.end) |end| {
                        if (!std.mem.lessThan(u8, e.key, end)) {
                            it.cur = null;
                            it.next_index = it.index_count;
                            return null;
                        }
                    }
                    return e;
                }
            }
            if (!try it.loadNext()) return null;
        }
    }

    /// Loads the data block of index entry `next_index` and starts a cursor on it; false past the last one. A block already in the buffer is
    /// not read again. `next_index` moves on only once the block is loaded, so after a failed read the next call tries the same block again.
    fn loadNext(it: *Iterator) anyerror!bool {
        if (it.next_index >= it.index_count) return false;
        const h = (try indexEntry(it.index, it.next_index)).handle;
        it.cur = null;
        const size = try checkHandle(h, it.data_end);
        if (it.loaded != h.offset) {
            it.loaded = no_block;
            const need = 2 * size + trailer_len;
            if (it.buf.len < need) it.buf = try it.gpa.realloc(it.buf, need);
            it.block = try readBlock(it.src, h, size, it.buf);
            it.loaded = h.offset;
        }
        it.cur = .{ .block = it.block, .key = it.buf[size + trailer_len ..][0..size] };
        it.next_index += 1;
        return true;
    }
};

/// An open table: its index block in memory and the source it reads data blocks from.
pub const Table = struct {
    gpa: Allocator,
    src: RangeReader,
    index_buf: []u8,
    index: Block,
    index_count: usize,
    data_end: u64,
    point: Iterator,

    /// Reads the footer and the index block (two reads). Refuses a source shorter than a footer, a bad magic, an index handle outside the data
    /// area, and a bad index block (CRC, compression byte, structure), each by name (`FormatError`); a read error is returned as the source gave it.
    pub fn open(gpa: Allocator, src: RangeReader) anyerror!Table {
        if (src.size < footer_len) return error.ShortFile;
        const data_end = src.size - footer_len;
        var footer: [footer_len]u8 = undefined;
        try src.read(data_end, &footer);
        if (!std.mem.eql(u8, footer[handle_room..], magic)) return error.BadMagic;
        var p: usize = 0;
        const h = decodeHandle(footer[0..handle_room], &p) orelse return error.BadHandle;
        const size = try checkHandle(h, data_end);
        const buf = try gpa.alloc(u8, size + trailer_len);
        errdefer gpa.free(buf);
        const index = try readBlock(src, h, size, buf);
        // An empty table's index block holds no entry and the one restart of an empty block.
        const count = if (index.data.len == 0) 0 else index.numRestarts();
        return .{
            .gpa = gpa,
            .src = src,
            .index_buf = buf,
            .index = index,
            .index_count = count,
            .data_end = data_end,
            .point = .{ .gpa = gpa, .src = src, .index = index, .index_count = count, .data_end = data_end },
        };
    }

    pub fn deinit(t: *Table) void {
        t.point.deinit();
        t.gpa.free(t.index_buf);
    }

    /// An iterator at the first entry. It reads through the table's source and must not outlive the table.
    pub fn iterator(t: *const Table) Iterator {
        return .{ .gpa = t.gpa, .src = t.src, .index = t.index, .index_count = t.index_count, .data_end = t.data_end };
    }

    /// The value of `key`, or null. At most one read: the data block that would hold the key (none when that block is the one the previous
    /// `get` read, or when the key is above every key). The value is valid until the next `get` on this table.
    pub fn get(t: *Table, key: []const u8) anyerror!?[]const u8 {
        try t.point.seek(key);
        const e = (try t.point.next()) orelse return null;
        return if (std.mem.eql(u8, e.key, key)) e.value else null;
    }
};
