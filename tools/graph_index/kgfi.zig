//! The KGFI v1 object the indexer writes for each source file: a small header, then a SCIP Document.
//!
//!   "KGFI"  0x01  <varint: header length>  <header>  <document>
//!
//! The header is a protobuf message: 1 the sha256 of the source's bytes, 2 the indexer's id, 3 its version, 4 the sha256 of the language
//! configuration, 5 the digest of the set of indexers that made the object (all five are always written). The document is SCIP's `Document`:
//! 1 relative_path, 2 occurrences, 3 symbols, 4 language, 6 position_encoding (always 1, UTF-8 code units from the start of the line). An
//! occurrence is 1 range (a packed int32 list `line, start column, end column`, 0-based, columns in bytes), 2 symbol, 3 symbol_roles (always
//! 1, a definition). A symbol information is 1 symbol, 6 display_name. Fields are written in field-number order, and an empty string is
//! left out, as proto3 leaves out a default.
//!
//! Occurrences are in canonical order (the range element by element, a shorter range list first when it is a prefix, then the symbol id)
//! and symbol informations by symbol id, so the same definitions give the same bytes. A symbol defined twice has two of each.

const std = @import("std");
const common = @import("common.zig");
const Alloc = common.Alloc;
const Out = common.Out;
const Digest = common.Digest;

pub const magic = "KGFI\x01";

/// A definition found in a source: its symbol id, its name as written, and where the name is (0-based line, byte columns).
pub const Definition = struct {
    symbol: []const u8,
    name: []const u8,
    line: u32,
    col: u32,
    end: u32,
};

pub const Header = struct {
    blob: Digest,
    indexer_id: []const u8,
    indexer_version: []const u8,
    lang_config: Digest,
    set_digest: Digest,
};

const wire_varint = 0;
const wire_bytes = 2;

fn putTag(o: *Out, field: u32, wire: u32) void {
    o.varint((@as(u64, field) << 3) | wire);
}

/// Field `field` as length-delimited bytes, written even when empty.
fn putBytes(o: *Out, field: u32, bytes: []const u8) void {
    putTag(o, field, wire_bytes);
    o.varint(bytes.len);
    o.put(bytes);
}

/// Field `field` as a string, left out when empty.
fn putString(o: *Out, field: u32, text: []const u8) void {
    if (text.len == 0) return;
    putBytes(o, field, text);
}

fn putUint(o: *Out, field: u32, v: u64) void {
    putTag(o, field, wire_varint);
    o.varint(v);
}

/// Field `field` as a message that `emit(ctx, out)` writes: its length first, so it is written twice, once to count.
fn putMessage(o: *Out, field: u32, ctx: anytype, comptime emit: fn (@TypeOf(ctx), *Out) void) void {
    var count = Out{};
    emit(ctx, &count);
    putTag(o, field, wire_bytes);
    o.varint(count.len);
    emit(ctx, o);
}

const Entry = struct {
    id: []const u8,
    version: []const u8,
};

fn emitEntry(e: Entry, o: *Out) void {
    putBytes(o, 1, e.id);
    putBytes(o, 2, e.version);
}

fn emitSet(e: Entry, o: *Out) void {
    putMessage(o, 1, e, emitEntry);
}

/// The digest of the set of indexers that made an object: the sha256 of the message `{ 1: { 1: id, 2: version } }`, one entry for the one
/// indexer.
pub fn setDigest(a: Alloc, id: []const u8, version: []const u8) Alloc.Error!Digest {
    return common.sha256(try common.built(a, Entry{ .id = id, .version = version }, emitSet));
}

fn lessOccurrence(_: void, x: Definition, y: Definition) bool {
    if (x.line != y.line) return x.line < y.line;
    if (x.col != y.col) return x.col < y.col;
    if (x.end != y.end) return x.end < y.end;
    return std.mem.lessThan(u8, x.symbol, y.symbol);
}

fn lessSymbol(_: void, x: Definition, y: Definition) bool {
    const order = std.mem.order(u8, x.symbol, y.symbol);
    if (order != .eq) return order == .lt;
    return std.mem.lessThan(u8, x.name, y.name);
}

fn emitHeader(h: Header, o: *Out) void {
    putBytes(o, 1, &h.blob);
    putBytes(o, 2, h.indexer_id);
    putBytes(o, 3, h.indexer_version);
    putBytes(o, 4, &h.lang_config);
    putBytes(o, 5, &h.set_digest);
}

fn emitRange(d: Definition, o: *Out) void {
    o.varint(d.line);
    o.varint(d.col);
    o.varint(d.end);
}

fn emitOccurrence(d: Definition, o: *Out) void {
    putMessage(o, 1, d, emitRange);
    putString(o, 2, d.symbol);
    putUint(o, 3, 1);
}

fn emitInfo(d: Definition, o: *Out) void {
    putString(o, 1, d.symbol);
    putString(o, 6, d.name);
}

/// What an object is written from: the definitions once in each order.
const Object = struct {
    header: Header,
    path: []const u8,
    language: []const u8,
    by_range: []const Definition,
    by_symbol: []const Definition,
};

fn emitDocument(obj: Object, o: *Out) void {
    putString(o, 1, obj.path);
    for (obj.by_range) |d| putMessage(o, 2, d, emitOccurrence);
    for (obj.by_symbol) |d| putMessage(o, 3, d, emitInfo);
    putString(o, 4, obj.language);
    putUint(o, 6, 1);
}

fn emitObject(obj: Object, o: *Out) void {
    var head = Out{};
    emitHeader(obj.header, &head);
    o.put(magic);
    o.varint(head.len);
    emitHeader(obj.header, o);
    emitDocument(obj, o);
}

/// The object for the source `path` in `language` that has the definitions `defs`.
pub fn encode(a: Alloc, header: Header, path: []const u8, language: []const u8, defs: []const Definition) Alloc.Error![]u8 {
    const by_range = try a.dupe(Definition, defs);
    std.mem.sort(Definition, by_range, {}, lessOccurrence);
    const by_symbol = try a.dupe(Definition, defs);
    std.mem.sort(Definition, by_symbol, {}, lessSymbol);
    return common.built(a, Object{ .header = header, .path = path, .language = language, .by_range = by_range, .by_symbol = by_symbol }, emitObject);
}
