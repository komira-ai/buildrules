//! The test result record (`TST` version 1): what one run of a test gave, by its test key (runner.zig, docs/test-runner.md). The runner
//! stores its bytes as a blob, the one output of an ordinary action cache record under the test key (engine/store's `ac_record`), so the
//! record is found, kept in a namespace and refused when its blobs are gone as any action's is.
//!
//! The bytes:
//!
//!     "TST"  version u8 (1)  key (32 bytes)  status u8  end u8  code u8  duration_us uvarint  stdout blob  stderr blob
//!     blob:  size uvarint  sha256 (32 bytes)     (as engine/store's ac_record.zig writes one)
//!
//! `status` is 1 pass, 2 fail, 3 timeout, 4 skip. `end` is how the command ended: 1 it exited, with the exit code in `code`; 2 a signal
//! killed it, the signal's number in `code`; 3 it ran out of time, `code` 0. The two agree: `pass` is an exit with 0, `skip` an exit with
//! 77 (`skip_code`, the code of a skipped test in Automake's and Meson's test drivers), `timeout` the end by time, and `fail` any other
//! exit or a signal. Every varint is in its shortest form and a blob of size 0 has the SHA-256 of nothing. So one record has one encoding:
//! `decode` refuses whatever is not that form, and `encode` a record that breaks those rules.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ac = @import("store").ac_record;

pub const magic = "TST";
pub const version: u8 = 1;

pub const Digest = ac.Digest;
pub const Blob = ac.Blob;

/// The exit code of a test that skipped itself.
pub const skip_code: u8 = 77;

/// What a test's run says.
pub const Status = enum(u8) {
    pass = 1,
    fail = 2,
    timeout = 3,
    skip = 4,
};

/// How the command ended.
pub const End = union(enum) {
    exited: u8,
    signaled: u8,
    timed_out,

    /// The status a run that ended so has.
    pub fn status(e: End) Status {
        return switch (e) {
            .exited => |c| if (c == 0) .pass else if (c == skip_code) .skip else .fail,
            .signaled => .fail,
            .timed_out => .timeout,
        };
    }
};

pub const Record = struct {
    /// The test key the record answers.
    key: Digest,
    status: Status,
    end: End,
    /// How long the command ran, in microseconds, as its sandbox measured it.
    duration_us: u64,
    /// The log: what the command wrote to stdout and to stderr, each a blob of the store.
    stdout: Blob,
    stderr: Blob,
};

/// The rules of the form beyond ac_record.zig's.
pub const Form = error{
    /// A status that does not agree with the end.
    Disagrees,
};

/// The canonical bytes of `r`, made in `a`; `error.NotCanonical` when `r` breaks a rule of the form (the file comment).
pub fn encode(a: Allocator, r: Record) (Allocator.Error || error{NotCanonical})![]u8 {
    check(r) catch return error.NotCanonical;
    var measure: ac.Out = .{};
    emit(&measure, r);
    var w: ac.Out = .{ .buf = try a.alloc(u8, measure.len) };
    emit(&w, r);
    return w.buf;
}

fn check(r: Record) (Form || ac.Form)!void {
    if (r.end.status() != r.status) return error.Disagrees;
    try ac.blobForm(r.stdout);
    try ac.blobForm(r.stderr);
}

fn emit(w: *ac.Out, r: Record) void {
    w.bytes(magic);
    w.byte(version);
    w.bytes(&r.key);
    w.byte(@intFromEnum(r.status));
    switch (r.end) {
        .exited => |c| {
            w.byte(1);
            w.byte(c);
        },
        .signaled => |s| {
            w.byte(2);
            w.byte(s);
        },
        .timed_out => {
            w.byte(3);
            w.byte(0);
        },
    }
    w.uvarint(r.duration_us);
    w.blob(r.stdout);
    w.blob(r.stderr);
}

/// Why bytes are not a record: ac_record.zig's reasons for the parts it reads, and this form's.
pub const DecodeError = ac.DecodeError || Form;

/// The record `bytes` hold.
pub fn decode(bytes: []const u8) DecodeError!Record {
    var r: ac.In = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadMagic;
    if (try r.byte() != version) return error.UnsupportedVersion;
    const key = try r.digest();
    const status = std.enums.fromInt(Status, try r.byte()) orelse return error.UnknownValue;
    const kind = try r.byte();
    const code = try r.byte();
    const end: End = switch (kind) {
        1 => .{ .exited = code },
        2 => .{ .signaled = code },
        3 => if (code == 0) .timed_out else return error.UnknownValue,
        else => return error.UnknownValue,
    };
    const rec: Record = .{
        .key = key,
        .status = status,
        .end = end,
        .duration_us = try r.uvarint(),
        .stdout = try r.blob(),
        .stderr = try r.blob(),
    };
    if (r.at != bytes.len) return error.TrailingBytes;
    try check(rec);
    return rec;
}
