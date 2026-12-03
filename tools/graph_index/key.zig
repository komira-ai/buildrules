//! The key file of a library's graph: the text that says what was indexed, written by the driver after everything else.
//!
//!   graph.key 1
//!   indexer <sha256 hex of the indexer file>
//!   src <sha256 hex> <name>        one per source, sorted by name (bytewise)
//!   dep <sha256 hex>               one per dependency's public.syms, sorted by hex, a repeat kept
//!   doc <sha256 hex>               or `doc none` when there is no doc JSON
//!   key <sha256 hex of every byte above this line>
//!
//! The key has exactly four parts: the indexer, the sources, the dependencies' public.syms and the doc JSON. The language and the package
//! are not in it: the rule fixes them for a target, and they reach the indexer only as its arguments. Lines end with LF, the last one too.

const std = @import("std");
const common = @import("common.zig");
const Alloc = common.Alloc;
const Digest = common.Digest;

pub const first_line = "graph.key 1\n";

pub const Source = struct {
    name: []const u8,
    digest: Digest,
};

pub const Parts = struct {
    indexer: Digest,
    sources: []const Source,
    deps: []const Digest,
    doc: ?Digest,
};

fn lessSource(_: void, x: Source, y: Source) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// Hex order is the order of the digests' bytes.
fn lessDigest(_: void, x: Digest, y: Digest) bool {
    return std.mem.lessThan(u8, &x, &y);
}

/// The parts with the sources and the dependencies in order: what the lines above the key line are written from.
const Sorted = struct {
    indexer: Digest,
    sources: []const Source,
    deps: []const Digest,
    doc: ?Digest,
};

fn emitAbove(s: Sorted, o: *common.Out) void {
    o.put(first_line);
    o.put("indexer ");
    o.put(&common.hex(s.indexer));
    o.byte('\n');
    for (s.sources) |src| {
        o.put("src ");
        o.put(&common.hex(src.digest));
        o.byte(' ');
        o.put(src.name);
        o.byte('\n');
    }
    for (s.deps) |d| {
        o.put("dep ");
        o.put(&common.hex(d));
        o.byte('\n');
    }
    o.put("doc ");
    if (s.doc) |d| o.put(&common.hex(d)) else o.put("none");
    o.byte('\n');
}

/// The text of the key file for `parts`, whatever the order of the sources and the dependencies in it.
pub fn text(a: Alloc, parts: Parts) Alloc.Error![]u8 {
    const sources = try a.dupe(Source, parts.sources);
    std.mem.sort(Source, sources, {}, lessSource);
    const deps = try a.dupe(Digest, parts.deps);
    std.mem.sort(Digest, deps, {}, lessDigest);
    const above = try common.built(a, Sorted{ .indexer = parts.indexer, .sources = sources, .deps = deps, .doc = parts.doc }, emitAbove);
    return std.mem.concat(a, u8, &.{ above, "key ", &common.hex(common.sha256(above)), "\n" });
}
