//! The `validity` table of the build graph (docs/build-graph-tables.md, "validity"): what a package's evaluation depended on, so that a producer
//! that read the graph of an earlier trunk tells which packages that edit left as they were. One row for each package, under
//! `0x01 ‖ h64("cell//dir")`: the package, its build file and the outcome of its evaluation:
//!
//! - evaluated: whether the package holds a target of a rule of kind configuration (a platform, a constraint, a config_setting), every call the
//!   evaluation made of the tree (its operation, its path and what the call saw) and every `load()` edge it followed (the file that loaded and
//!   the file loaded), both in the order the evaluation made them;
//! - failed: the message the evaluation failed with.
//!
//! Values follow graph_tables.zig: the version byte 0x00, then the fields in order, strings as there, a count a varint, a digest 32 bytes. A
//! call's operation byte and what it saw are those of a call record in engine/store (docs/store-layout.md, "calls"). A reader reads the fields it
//! knows and ignores any bytes after them; a value whose version byte is not 0x00 is `error.UnknownRowVersion`, one that ends inside a field or
//! holds an operation, a kind of what was seen, an outcome or a flag this table does not define is `error.BadRow`, and so is a count above the
//! bytes left, which is refused before anything is allocated.
const std = @import("std");
const Allocator = std.mem.Allocator;
const table = @import("table.zig");
const gt = @import("graph_tables.zig");

/// The table's name and the version a producer lists it at in its manifest's schema.
pub const name = "validity";
pub const version: u32 = 1;

/// The first byte of a package row's key.
pub const package_row: u8 = 0x01;

pub const key_len = 9;

/// `0x01 ‖ h`: the key of a package's row (`h` the h64 of `cell//dir`).
pub fn key(h: gt.H64) [key_len]u8 {
    var k: [key_len]u8 = undefined;
    k[0] = package_row;
    k[1..9].* = h;
    return k;
}

/// The operation of a call: a read of a file, a listing of a directory, a stat of a path, or a digest of a path.
pub const Op = enum(u8) { read = 1, list = 2, stat = 3, digest = 4 };

/// What a call saw: the digest of the file, directory listing or stat it answered, that nothing was recorded of the answer, or the name of the
/// class of the failure (engine/tree's `Class`).
pub const Seen = union(enum) { digest: [32]u8, unknown, failed: []const u8 };

/// One call of the evaluation to the tree: the operation, the path from the root of the repository and what it saw.
pub const Call = struct { op: Op, path: []const u8, seen: Seen };

/// One `load()` edge: the file whose `load()` it is and the file it names, each `cell//path`.
pub const Load = struct { loader: []const u8, loaded: []const u8 };

/// What an evaluation that finished depended on. `configuration`: the package holds a target of a rule of kind configuration.
pub const Evaluated = struct { configuration: bool, calls: []const Call, loads: []const Load };

/// How a package's evaluation ended: with its dependencies, or with the message of its failure.
pub const Outcome = union(enum) { evaluated: Evaluated, failed: []const u8 };

/// A package's row: the package, `cell//dir`, its build file, `cell//dir/BUCK`, and the outcome.
pub const Package = struct { package: []const u8, build_file: []const u8, outcome: Outcome };

const outcome_evaluated: u8 = 0x00;
const outcome_failed: u8 = 0x01;
const seen_digest: u8 = 0x01;
const seen_unknown: u8 = 0x02;
const seen_failed: u8 = 0x03;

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

    fn call(o: *Out, c: Call) void {
        o.byte(@intFromEnum(c.op));
        o.str(c.path);
        switch (c.seen) {
            .digest => |d| {
                o.byte(seen_digest);
                o.bytes(&d);
            },
            .unknown => o.byte(seen_unknown),
            .failed => |class| {
                o.byte(seen_failed);
                o.str(class);
            },
        }
    }
};

fn fillPackage(o: *Out, p: Package) void {
    o.byte(table.live_version);
    o.str(p.package);
    o.str(p.build_file);
    switch (p.outcome) {
        .failed => |message| {
            o.byte(outcome_failed);
            o.str(message);
        },
        .evaluated => |e| {
            o.byte(outcome_evaluated);
            o.byte(@intFromBool(e.configuration));
            o.varint(e.calls.len);
            for (e.calls) |c| o.call(c);
            o.varint(e.loads.len);
            for (e.loads) |l| {
                o.str(l.loader);
                o.str(l.loaded);
            }
        },
    }
}

/// The value of `p`'s row, allocated with `gpa`.
pub fn encodePackage(gpa: Allocator, p: Package) Allocator.Error![]u8 {
    var size = Out{};
    fillPackage(&size, p);
    const buf = try gpa.alloc(u8, size.n);
    var o = Out{ .buf = buf };
    fillPackage(&o, p);
    return buf;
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

    fn str(c: *Cursor) gt.RowError![]const u8 {
        return c.bytes(try c.varint());
    }

    /// A count of items each at least `least` bytes long: one above what the bytes left can hold is refused before anything is allocated.
    fn count(c: *Cursor, least: usize) gt.RowError!usize {
        const n = try c.varint();
        if (n > (c.data.len - c.pos) / least) return error.BadRow;
        return @intCast(n);
    }

    fn call(c: *Cursor) gt.RowError!Call {
        const op = std.meta.intToEnum(Op, try c.byte()) catch return error.BadRow;
        const path = try c.str();
        const seen: Seen = switch (try c.byte()) {
            seen_digest => .{ .digest = (try c.bytes(32))[0..32].* },
            seen_unknown => .unknown,
            seen_failed => .{ .failed = try c.str() },
            else => return error.BadRow,
        };
        return .{ .op = op, .path = path, .seen = seen };
    }
};

/// A package's row. Every list is allocated with `a`, which is meant to be an arena (nothing is freed on a refusal); the strings are slices of
/// `v`.
pub fn decodePackage(a: Allocator, v: []const u8) Error!Package {
    var c = try Cursor.start(v);
    const package = try c.str();
    const build_file = try c.str();
    const outcome: Outcome = switch (try c.byte()) {
        outcome_failed => .{ .failed = try c.str() },
        outcome_evaluated => blk: {
            const configuration = switch (try c.byte()) {
                0 => false,
                1 => true,
                else => return error.BadRow,
            };
            // A call is at least its operation, its path's length and its kind of seen.
            const calls = try a.alloc(Call, try c.count(3));
            for (calls) |*x| x.* = try c.call();
            // A load is at least the length of each of its two strings.
            const loads = try a.alloc(Load, try c.count(2));
            for (loads) |*l| l.* = .{ .loader = try c.str(), .loaded = try c.str() };
            break :blk .{ .evaluated = .{ .configuration = configuration, .calls = calls, .loads = loads } };
        },
        else => return error.BadRow,
    };
    return .{ .package = package, .build_file = build_file, .outcome = outcome };
}
