//! The target result record (`TRR`, version 1): what building one configured target gave, stored as the object `tr/<target key>` of a
//! namespace (records.zig; docs/store-layout.md). It names the final target key it answers (engine/key/target_key.zig), the blob of its
//! provider collection (the provider format's bytes, provider_format.zig), each output's digest by its declared name, the key of each action
//! it ran, the key of each test result it gave, the validity set of its key (engine/key/validity.zig), and the version of the engine that
//! built it. Its SHA-256 (`digestOf`) is the digest a dependent's target key takes as this target's result (`target_key.Dep.result`).
//!
//! The bytes:
//!
//!     "TRR"  version u8 (1)  key (32 bytes)  providers blob
//!     output_count uvarint  output*          (ac_record.zig's form: path str, kind u8 and what it says)
//!     action_count uvarint  action key*      (32 bytes each)
//!     test_count uvarint    test result key* (32 bytes each)
//!     call_count uvarint    call*            (the package's calls: validity's `package`)
//!     read_count uvarint    read*            (the key's own reads: validity's `reads`)
//!     engine str
//!     call:  op u8 (1 read, 2 list, 3 stat, 4 digest)  path str  then 1 and a digest (32 bytes), 2 (unknown), or 3 and a class str
//!     read:  path str  then 1 file, 2 directory or 3 other and a digest (32 bytes), or 4 and a class str
//!     blob, str, uvarint: as in ac_record.zig. A class is the name of engine/tree's `Class`.
//!
//! The outputs are in ac_record.zig's form (sorted by name, bytewise, each once, each a path below a root, a blob of size 0 with the SHA-256
//! of nothing), as is the providers' blob; the action keys and the test result keys are each sorted bytewise, each once. The calls and the
//! reads keep the order the validity set has them in: the order the evaluation made them. So one record has one encoding: `decode` refuses
//! whatever is not that form, `encode` a record that breaks those rules.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const tree = @import("tree");
const validity = @import("key").validity;
const ac = @import("ac_record.zig");

pub const magic = "TRR";
pub const version: u8 = 1;

pub const Digest = ac.Digest;
pub const Blob = ac.Blob;
pub const Output = ac.Output;
pub const Validity = validity.Validity;
pub const Call = tree.Recording.Record;
pub const Read = validity.Read;

/// What building one configured target gave.
pub const Record = struct {
    /// The final target key the record answers.
    key: Digest,
    /// The provider collection, in the provider format.
    providers: Blob,
    /// Each output, by its declared name: sorted by name.
    outputs: []const Output,
    /// The key of each action the target ran (engine/key/action_key.zig): sorted.
    actions: []const Digest,
    /// The key of each test result it gave: sorted.
    tests: []const Digest,
    /// The validity set of its key.
    validity: Validity,
    /// The version of the engine that built it.
    engine: []const u8,
};

/// The SHA-256 of a record's bytes: the digest a dependent's target key takes as this target's result.
pub fn digestOf(bytes: []const u8) Digest {
    var d: Digest = undefined;
    Sha256.hash(bytes, &d, .{});
    return d;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Writing.

/// The canonical bytes of `r`, made in `a`; `error.NotCanonical` when `r` breaks a rule of the form (see the file comment).
pub fn encode(a: Allocator, r: Record) (Allocator.Error || error{NotCanonical})![]u8 {
    check(r) catch return error.NotCanonical;
    var measure: ac.Out = .{};
    emit(&measure, r);
    var w: ac.Out = .{ .buf = try a.alloc(u8, measure.len) };
    emit(&w, r);
    return w.buf;
}

/// Whether the fields of `r` are in the form; the refusal `decode` gives when they are not.
fn check(r: Record) ac.Form!void {
    try ac.blobForm(r.providers);
    try ac.checkOutputs(r.outputs);
    try ascending(r.actions);
    try ascending(r.tests);
}

/// Each digest of `ds` after the one before it, bytewise.
fn ascending(ds: []const Digest) ac.Form!void {
    for (ds, 0..) |d, i| {
        if (i != 0 and std.mem.order(u8, &ds[i - 1], &d) != .lt) return error.Unsorted;
    }
}

/// The byte of each call's operation.
fn opByte(op: tree.Recording.Op) u8 {
    return switch (op) {
        .read => 1,
        .list => 2,
        .stat => 3,
        .digest => 4,
    };
}

fn emit(w: *ac.Out, r: Record) void {
    w.bytes(magic);
    w.byte(version);
    w.bytes(&r.key);
    w.blob(r.providers);
    w.uvarint(r.outputs.len);
    for (r.outputs) |o| w.output(o);
    digests(w, r.actions);
    digests(w, r.tests);
    w.uvarint(r.validity.package.len);
    for (r.validity.package) |c| {
        w.byte(opByte(c.op));
        w.str(c.path);
        switch (c.seen) {
            .digest => |d| {
                w.byte(1);
                w.bytes(&d);
            },
            .unknown => w.byte(2),
            .failed => |class| {
                w.byte(3);
                w.str(@tagName(class));
            },
        }
    }
    w.uvarint(r.validity.reads.len);
    for (r.validity.reads) |x| {
        w.str(x.path);
        switch (x.seen) {
            .file => |d| {
                w.byte(1);
                w.bytes(&d);
            },
            .directory => |d| {
                w.byte(2);
                w.bytes(&d);
            },
            .other => |d| {
                w.byte(3);
                w.bytes(&d);
            },
            .failed => |class| {
                w.byte(4);
                w.str(@tagName(class));
            },
        }
    }
    w.str(r.engine);
}

fn digests(w: *ac.Out, ds: []const Digest) void {
    w.uvarint(ds.len);
    for (ds) |d| w.bytes(&d);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Reading.

/// Why bytes are not a record: ac_record.zig's refusals, by the same names. `UnknownValue` is also an operation, a kind of what a call
/// or a read saw, or a class that is not one.
pub const DecodeError = ac.DecodeError;

/// The record `bytes` hold, its strings borrowed from `bytes` and its lists made in `a`.
pub fn decode(a: Allocator, bytes: []const u8) DecodeError!Record {
    var r: ac.In = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadMagic;
    if (try r.byte() != version) return error.UnsupportedVersion;
    const key = try r.digest();
    const providers = try r.blob();
    const outputs = try a.alloc(Output, try r.count());
    for (outputs) |*o| o.* = try r.output();
    const actions = try readDigests(a, &r);
    const tests = try readDigests(a, &r);
    const calls = try a.alloc(Call, try r.count());
    for (calls) |*c| {
        const op: tree.Recording.Op = switch (try r.byte()) {
            1 => .read,
            2 => .list,
            3 => .stat,
            4 => .digest,
            else => return error.UnknownValue,
        };
        const path = try r.str();
        const seen: tree.Recording.Seen = switch (try r.byte()) {
            1 => .{ .digest = try r.digest() },
            2 => .unknown,
            3 => .{ .failed = try readClass(&r) },
            else => return error.UnknownValue,
        };
        c.* = .{ .op = op, .path = path, .seen = seen };
    }
    const reads = try a.alloc(Read, try r.count());
    for (reads) |*x| {
        const path = try r.str();
        const seen: validity.Seen = switch (try r.byte()) {
            1 => .{ .file = try r.digest() },
            2 => .{ .directory = try r.digest() },
            3 => .{ .other = try r.digest() },
            4 => .{ .failed = try readClass(&r) },
            else => return error.UnknownValue,
        };
        x.* = .{ .path = path, .seen = seen };
    }
    const rec: Record = .{
        .key = key,
        .providers = providers,
        .outputs = outputs,
        .actions = actions,
        .tests = tests,
        .validity = .{ .package = calls, .reads = reads },
        .engine = try r.str(),
    };
    if (r.at != bytes.len) return error.TrailingBytes;
    try check(rec);
    return rec;
}

fn readDigests(a: Allocator, r: *ac.In) DecodeError![]const Digest {
    const ds = try a.alloc(Digest, try r.count());
    for (ds) |*d| d.* = try r.digest();
    return ds;
}

/// A class of engine/tree by its name; `UnknownValue` for a name that is not one.
fn readClass(r: *ac.In) DecodeError!tree.Class {
    return std.meta.stringToEnum(tree.Class, try r.str()) orelse error.UnknownValue;
}
