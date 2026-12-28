//! The `configured` table of the build graph (docs/build-graph-tables.md, "configured"): the parts of each configured target's predicted key
//! that engine/key's encoding takes (what its `gather.parts` gives of a configured node), so that a reader of the graph makes the key from the
//! store alone. Two kinds of row, told apart by the first byte of the key:
//!
//! - a node row, under `0x01 ‖ h64(configured label)`: the configured label, the label, the rule's file and name, each attribute's configured
//!   value in engine/attrs's canonical text, the reads of its sources and of the `.bzl` modules its package loaded (each with what it saw),
//!   the config keys' digest, the configuration, the engine's version, the execution platform and the configured labels of its dependencies;
//! - a target row, under `0x02 ‖ h64(label)`: the label and the configured label of the node a build of the target builds.
//!
//! Values follow graph_tables.zig: the version byte 0x00, then the fields in order, strings and lists as there, a digest 32 bytes. A reader
//! reads the fields it knows and ignores any bytes after them; a value whose version byte is not 0x00 is `error.UnknownRowVersion`, one that
//! ends inside a field or holds a read kind or a flag this table does not define is `error.BadRow`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const table = @import("table.zig");
const gt = @import("graph_tables.zig");

/// The table's name and the version a producer lists it at in its manifest's schema.
pub const name = "configured";
pub const version: u32 = 1;

/// The first byte of a node row's key.
pub const node_row: u8 = 1;
/// The first byte of a target row's key.
pub const target_row: u8 = 2;

pub const key_len = 9;

/// `kind ‖ h`: the key of a node row (`h` the h64 of the configured label) or of a target row (`h` the h64 of the label).
pub fn key(kind: u8, h: gt.H64) [key_len]u8 {
    var k: [key_len]u8 = undefined;
    k[0] = kind;
    k[1..9].* = h;
    return k;
}

pub const Digest = [32]u8;

/// What a read of one path saw (engine/key's `validity.Seen`): a file's SHA-256, a directory's listing digest, another kind's stat digest, or
/// the name of the class of the failure (engine/tree's `Class`).
pub const Seen = union(enum) {
    file: Digest,
    directory: Digest,
    other: Digest,
    failed: []const u8,
};

/// One read: its path from the root of the repository and what it saw.
pub const Read = struct { path: []const u8, seen: Seen };

/// One attribute: its name and its configured value in engine/attrs's canonical text.
pub const Attribute = struct { name: []const u8, canonical: []const u8 };

/// A configuration: its name and its hash, empty when it has none.
pub const Configuration = struct { name: []const u8, hash: []const u8 };

/// An execution platform: its name in RULES.toml and its configuration.
pub const Execution = struct { name: []const u8, configuration: Configuration };

/// A node row. Each list is in the order engine/key's encoding takes (docs/target-key.md, "Inputs"): attributes by name, reads by path,
/// dependencies by configured label.
pub const Node = struct {
    /// The configured label's text, `cell//package:name (cfg)`, the text the row's key hashes.
    configured: []const u8,
    /// The label without its configuration, `cell//package:name`.
    label: []const u8,
    /// The rule's file and name, `cell//path.bzl:name`.
    rule: []const u8,
    attributes: []const Attribute = &.{},
    sources: []const Read = &.{},
    modules: []const Read = &.{},
    config_keys: Digest,
    configuration: Configuration,
    engine: []const u8,
    execution: ?Execution = null,
    /// The configured label of each dependency.
    deps: []const []const u8 = &.{},
};

/// A target row: the label and the configured label of its node.
pub const Target = struct { label: []const u8, configured: []const u8 };

/// The value bytes of a row: counted first (`buf` null), then written into a slice of exactly that size, so encoding allocates once.
const Out = struct {
    buf: ?[]u8 = null,
    n: usize = 0,

    fn bytes(o: *Out, s: []const u8) void {
        if (o.buf) |b| @memcpy(b[o.n..][0..s.len], s);
        o.n += s.len;
    }

    fn byte(o: *Out, x: u8) void {
        o.bytes(&.{x});
    }

    fn varint(o: *Out, v: u64) void {
        var buf: [table.max_varint]u8 = undefined;
        o.bytes(buf[0..table.encodeVarint(&buf, v)]);
    }

    fn str(o: *Out, s: []const u8) void {
        o.varint(s.len);
        o.bytes(s);
    }

    fn configuration(o: *Out, c: Configuration) void {
        o.str(c.name);
        o.str(c.hash);
    }

    /// A count, then each read: its path, one byte `f`, `d`, `o` and the digest, or `x` and the class's name.
    fn reads(o: *Out, rs: []const Read) void {
        o.varint(rs.len);
        for (rs) |r| {
            o.str(r.path);
            switch (r.seen) {
                .file, .directory, .other => |d| {
                    o.byte(@tagName(r.seen)[0]);
                    o.bytes(&d);
                },
                .failed => |class| {
                    o.byte('x');
                    o.str(class);
                },
            }
        }
    }
};

fn encode(gpa: Allocator, x: anytype, comptime fill: fn (*Out, @TypeOf(x)) void) Allocator.Error![]u8 {
    var size = Out{};
    fill(&size, x);
    const buf = try gpa.alloc(u8, size.n);
    var o = Out{ .buf = buf };
    fill(&o, x);
    return buf;
}

fn fillNode(o: *Out, n: Node) void {
    o.byte(table.live_version);
    o.str(n.configured);
    o.str(n.label);
    o.str(n.rule);
    o.varint(n.attributes.len);
    for (n.attributes) |x| {
        o.str(x.name);
        o.str(x.canonical);
    }
    o.reads(n.sources);
    o.reads(n.modules);
    o.bytes(&n.config_keys);
    o.configuration(n.configuration);
    o.str(n.engine);
    o.byte(@intFromBool(n.execution != null));
    if (n.execution) |x| {
        o.str(x.name);
        o.configuration(x.configuration);
    }
    o.varint(n.deps.len);
    for (n.deps) |d| o.str(d);
}

pub fn encodeNode(gpa: Allocator, n: Node) Allocator.Error![]u8 {
    return encode(gpa, n, fillNode);
}

fn fillTarget(o: *Out, x: Target) void {
    o.byte(table.live_version);
    o.str(x.label);
    o.str(x.configured);
}

pub fn encodeTarget(gpa: Allocator, x: Target) Allocator.Error![]u8 {
    return encode(gpa, x, fillTarget);
}

pub const Error = Allocator.Error || gt.RowError;

/// Reads the fields of one value in order. Strings are slices of the value.
const Cursor = struct {
    data: []const u8,
    pos: usize = 1,

    fn start(v: []const u8) gt.RowError!Cursor {
        if (v.len == 0) return error.BadRow;
        if (v[0] != table.live_version) return error.UnknownRowVersion;
        return .{ .data = v };
    }

    fn varint(c: *Cursor) gt.RowError!u64 {
        return table.decodeVarint(c.data, &c.pos) orelse error.BadRow;
    }

    fn bytes(c: *Cursor, n: u64) gt.RowError![]const u8 {
        if (n > c.data.len - c.pos) return error.BadRow;
        const s = c.data[c.pos..][0..@intCast(n)];
        c.pos += s.len;
        return s;
    }

    fn byte(c: *Cursor) gt.RowError!u8 {
        return (try c.bytes(1))[0];
    }

    fn digest(c: *Cursor) gt.RowError!Digest {
        return (try c.bytes(32))[0..32].*;
    }

    fn str(c: *Cursor) gt.RowError![]const u8 {
        return c.bytes(try c.varint());
    }

    /// A count of items each at least `least` bytes long: one above what the bytes left can hold is refused before anything is allocated.
    fn count(c: *Cursor, least: usize) gt.RowError!usize {
        const n = try c.varint();
        if (n > (c.data.len - c.pos) / least) return error.BadRow;
        return @intCast(n);
    }

    fn configuration(c: *Cursor) gt.RowError!Configuration {
        return .{ .name = try c.str(), .hash = try c.str() };
    }

    /// The reads, their list allocated with `a`.
    fn reads(c: *Cursor, a: Allocator) Error![]const Read {
        // A read is at least a path's length, its kind and a class's length.
        const out = try a.alloc(Read, try c.count(3));
        for (out) |*r| {
            const path = try c.str();
            r.* = .{ .path = path, .seen = switch (try c.byte()) {
                'f' => .{ .file = try c.digest() },
                'd' => .{ .directory = try c.digest() },
                'o' => .{ .other = try c.digest() },
                'x' => .{ .failed = try c.str() },
                else => return error.BadRow,
            } };
        }
        return out;
    }
};

/// A node row. Every list is allocated with `a`, which is meant to be an arena (nothing is freed on a refusal); the strings are slices of
/// `v`.
pub fn decodeNode(a: Allocator, v: []const u8) Error!Node {
    var c = try Cursor.start(v);
    const configured = try c.str();
    const label = try c.str();
    const rule = try c.str();
    // An attribute is at least its name's length and its text's.
    const attributes = try a.alloc(Attribute, try c.count(2));
    for (attributes) |*x| x.* = .{ .name = try c.str(), .canonical = try c.str() };
    const sources = try c.reads(a);
    const modules = try c.reads(a);
    const config_keys = try c.digest();
    const configuration = try c.configuration();
    const engine = try c.str();
    const execution: ?Execution = switch (try c.byte()) {
        0 => null,
        1 => .{ .name = try c.str(), .configuration = try c.configuration() },
        else => return error.BadRow,
    };
    const deps = try a.alloc([]const u8, try c.count(1));
    for (deps) |*d| d.* = try c.str();
    return .{
        .configured = configured,
        .label = label,
        .rule = rule,
        .attributes = attributes,
        .sources = sources,
        .modules = modules,
        .config_keys = config_keys,
        .configuration = configuration,
        .engine = engine,
        .execution = execution,
        .deps = deps,
    };
}

/// A target row; its strings are slices of `v`.
pub fn decodeTarget(v: []const u8) gt.RowError!Target {
    var c = try Cursor.start(v);
    return .{ .label = try c.str(), .configured = try c.str() };
}
