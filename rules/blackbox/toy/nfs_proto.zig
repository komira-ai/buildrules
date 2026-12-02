//! The protocol of toy-nfs (nfs.zig), with no sockets in it: ONC RPC (RFC 1831) calls answered with replies, the MOUNT protocol version 3 (RFC 1813,
//! appendix I) and NFS version 3 (RFC 1813), serving one read-only directory that holds one file, `greeting.txt`, so that the `mount_nfs` of a Mac has
//! something to mount. XDR (RFC 4506) is encoded by hand. The same bytes travel over TCP, where each call and reply is a record (RFC 1831, record
//! marking: a four-byte head whose top bit marks the last fragment of the record and whose other bits are the fragment's length), and over UDP, where
//! each datagram is one call or one reply. `answer` turns the bytes of a call into the bytes of its reply and does nothing else; `readRecord` and
//! `frame` are the record marking. Any credential is accepted, `AUTH_NONE` and `AUTH_SYS` among them. A fixture of the tests: it is measured by the
//! unit test beside it (nfs_test.zig) only.
//!
//! The root directory is file id 1 and the file is file id 2; a file handle is the id in eight bytes, so a handle of any other length or value was not
//! made by this server and is answered `STALE`. The directory is mode 0555 and the file mode 0444, both owned by root, every time stamp is the same.

const std = @import("std");

/// The name of the one file the server holds, and what it holds.
pub const FILE_NAME = "greeting.txt";
pub const FILE_BODY = "served over nfs by toy-nfs\n";

pub const MOUNT_PROGRAM: u32 = 100_005;
pub const NFS_PROGRAM: u32 = 100_003;
/// The version of both programs this server speaks.
pub const VERSION: u32 = 3;

// The accept statuses of a reply.
pub const SUCCESS: u32 = 0;
pub const PROG_UNAVAIL: u32 = 1;
pub const PROG_MISMATCH: u32 = 2;
pub const PROC_UNAVAIL: u32 = 3;
pub const GARBAGE_ARGS: u32 = 4;

/// The authentication flavor `AUTH_SYS`, the one the mount reply names.
pub const AUTH_SYS: u32 = 1;
/// The most a record of a call may hold.
pub const MAX_RECORD: usize = 1 << 20;
/// The bit that marks the last fragment of a record.
pub const LAST_FRAGMENT: u32 = 0x8000_0000;

/// The MOUNT procedure that mounts a path, and the MOUNT status of a path that is not exported.
pub const MNT: u32 = 1;
pub const MNT3ERR_NOENT: u32 = 2;

// The NFS procedures this server runs besides NULL (0).
pub const GETATTR: u32 = 1;
pub const LOOKUP: u32 = 3;
pub const ACCESS: u32 = 4;
pub const READ: u32 = 6;
pub const READDIR: u32 = 16;
pub const READDIRPLUS: u32 = 17;
pub const FSSTAT: u32 = 18;
pub const FSINFO: u32 = 19;
pub const PATHCONF: u32 = 20;

// The NFS statuses.
pub const OK: u32 = 0;
pub const NOENT: u32 = 2;
pub const NOTDIR: u32 = 20;
pub const ISDIR: u32 = 21;
pub const STALE: u32 = 70;

/// The access bits granted: read, look up and execute.
pub const ACCESS_GRANTED: u32 = 1 | 2 | 32;
/// The `FSINFO` property of a file system whose files all have the same properties.
const FSF_HOMOGENEOUS: u32 = 8;
/// The time every file holds, in seconds.
const STAMP: u32 = 1_000_000;

/// The file id of the root directory, which is also its file handle, and the file's.
pub const ROOT_ID: u64 = 1;
pub const FILE_ID: u64 = 2;
/// The entries of the root directory in cookie order: the cookie of the entry at index `n` is `n + 1`.
const ENTRIES = [_]struct { name: []const u8, id: u64 }{
    .{ .name = ".", .id = ROOT_ID },
    .{ .name = "..", .id = ROOT_ID },
    .{ .name = FILE_NAME, .id = FILE_ID },
};

/// The parameters of a call, read from the front. An item that runs past the end of the call is `error.Short`.
const Xdr = struct {
    rest: []const u8,

    fn take(x: *Xdr, n: usize) error{Short}![]const u8 {
        if (x.rest.len < n) return error.Short;
        const head = x.rest[0..n];
        x.rest = x.rest[n..];
        return head;
    }

    fn u32_(x: *Xdr) error{Short}!u32 {
        return std.mem.readInt(u32, (try x.take(4))[0..4], .big);
    }

    fn u64_(x: *Xdr) error{Short}!u64 {
        const high = try x.u32_();
        const low = try x.u32_();
        return (@as(u64, high) << 32) | low;
    }

    /// Variable-length opaque data: a length, the bytes and the padding to four bytes.
    fn opaque_(x: *Xdr) error{Short}![]const u8 {
        const len: usize = try x.u32_();
        const bytes = try x.take(len);
        _ = try x.take(std.mem.alignForward(usize, len, 4) - len);
        return bytes;
    }
};

const Error = error{ Short, OutOfMemory };

/// The results of a reply, written at the back.
const Out = struct {
    a: std.mem.Allocator,
    list: std.ArrayList(u8) = .empty,

    fn u32_(o: *Out, v: u32) error{OutOfMemory}!void {
        var raw: [4]u8 = undefined;
        std.mem.writeInt(u32, &raw, v, .big);
        try o.list.appendSlice(o.a, &raw);
    }

    fn u64_(o: *Out, v: u64) error{OutOfMemory}!void {
        try o.u32_(@intCast(v >> 32));
        try o.u32_(@truncate(v));
    }

    fn opaque_(o: *Out, bytes: []const u8) error{OutOfMemory}!void {
        try o.u32_(@intCast(bytes.len));
        try o.list.appendSlice(o.a, bytes);
        try o.list.appendNTimes(o.a, 0, std.mem.alignForward(usize, bytes.len, 4) - bytes.len);
    }
};

/// The file handle of the file with id `id`: its id in eight bytes.
fn handleOf(id: u64) [8]u8 {
    var raw: [8]u8 = undefined;
    std.mem.writeInt(u64, &raw, id, .big);
    return raw;
}

/// The id of the file a file handle in the parameters names, or null for one that names none of the two files.
fn handle(x: *Xdr) error{Short}!?u64 {
    const bytes = try x.opaque_();
    if (bytes.len != 8) return null;
    const id = std.mem.readInt(u64, bytes[0..8], .big);
    return if (id == ROOT_ID or id == FILE_ID) id else null;
}

/// The attributes of the file `id` (`fattr3`, 84 bytes).
fn attrs(o: *Out, id: u64) error{OutOfMemory}!void {
    const dir = id == ROOT_ID;
    const size: u64 = if (dir) 4096 else FILE_BODY.len;
    try o.u32_(if (dir) 2 else 1);
    try o.u32_(if (dir) 0o555 else 0o444);
    try o.u32_(if (dir) 2 else 1);
    try o.u32_(0);
    try o.u32_(0);
    try o.u64_(size);
    try o.u64_(size);
    try o.u32_(0);
    try o.u32_(0);
    try o.u64_(1);
    try o.u64_(id);
    for (0..3) |_| {
        try o.u32_(STAMP);
        try o.u32_(0);
    }
}

/// An optional attributes item (`post_op_attr`).
fn postOp(o: *Out, id: ?u64) error{OutOfMemory}!void {
    if (id) |i| {
        try o.u32_(1);
        try attrs(o, i);
    } else try o.u32_(0);
}

/// The status of a handle that names no file, with no attributes.
fn stale(o: *Out) error{OutOfMemory}!void {
    try o.u32_(STALE);
    try postOp(o, null);
}

/// `LOOKUP`: `.` and `..` name the root, and the file's name names the file.
fn lookup(o: *Out, dir: ?u64, name: []const u8) error{OutOfMemory}!void {
    const d = dir orelse return stale(o);
    if (d != ROOT_ID) {
        try o.u32_(NOTDIR);
        return postOp(o, d);
    }
    const found: ?u64 = if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) ROOT_ID else if (std.mem.eql(u8, name, FILE_NAME)) FILE_ID else null;
    if (found) |id| {
        try o.u32_(OK);
        try o.opaque_(&handleOf(id));
        try postOp(o, id);
        try postOp(o, d);
    } else {
        try o.u32_(NOENT);
        try postOp(o, d);
    }
}

/// `READ`: the bytes of the file from `offset`, at most `count`.
fn read(o: *Out, id: ?u64, offset: u64, count: u32) error{OutOfMemory}!void {
    const i = id orelse return stale(o);
    if (i == ROOT_ID) {
        try o.u32_(ISDIR);
        return postOp(o, i);
    }
    try o.u32_(OK);
    try postOp(o, i);
    const body = FILE_BODY;
    const from: usize = if (offset > body.len) body.len else @intCast(offset);
    const to = @min(body.len, from +| count);
    try o.u32_(@intCast(to - from));
    try o.u32_(@intFromBool(to == body.len));
    try o.opaque_(body[from..to]);
}

/// `READDIR` and, with `plus`, `READDIRPLUS`: every entry after the one `cookie` names, in one reply.
fn readdir(o: *Out, id: ?u64, cookie: u64, plus: bool) error{OutOfMemory}!void {
    const i = id orelse return stale(o);
    if (i == FILE_ID) {
        try o.u32_(NOTDIR);
        return postOp(o, i);
    }
    try o.u32_(OK);
    try postOp(o, i);
    try o.u64_(0);
    const after: usize = if (cookie > ENTRIES.len) ENTRIES.len else @intCast(cookie);
    for (ENTRIES[after..], after..) |e, n| {
        try o.u32_(1);
        try o.u64_(e.id);
        try o.opaque_(e.name);
        try o.u64_(n + 1);
        if (plus) {
            try postOp(o, e.id);
            try o.u32_(1);
            try o.opaque_(&handleOf(e.id));
        }
    }
    try o.u32_(0);
    try o.u32_(1);
}

/// What the results of the procedures that name a file and then write only a body share: the status, the attributes, and `body`, or `STALE`.
fn onNode(o: *Out, id: ?u64, comptime body: fn (*Out, u64) error{OutOfMemory}!void) error{OutOfMemory}!void {
    const i = id orelse return stale(o);
    try o.u32_(OK);
    try postOp(o, i);
    try body(o, i);
}

fn fsstat(o: *Out, _: u64) error{OutOfMemory}!void {
    try o.u64_(1 << 20);
    try o.u64_(0);
    try o.u64_(0);
    try o.u64_(3);
    try o.u64_(0);
    try o.u64_(0);
    try o.u32_(0);
}

fn fsinfo(o: *Out, _: u64) error{OutOfMemory}!void {
    for (0..2) |_| {
        try o.u32_(65_536);
        try o.u32_(65_536);
        try o.u32_(512);
    }
    try o.u32_(4096);
    try o.u64_(1 << 40);
    try o.u32_(1);
    try o.u32_(0);
    try o.u32_(FSF_HOMOGENEOUS);
}

fn pathconf(o: *Out, _: u64) error{OutOfMemory}!void {
    try o.u32_(1);
    try o.u32_(255);
    try o.u32_(1);
    try o.u32_(1);
    try o.u32_(0);
    try o.u32_(1);
}

fn accessResult(o: *Out, wanted: u32) error{OutOfMemory}!void {
    try o.u32_(wanted & ACCESS_GRANTED);
}

/// Runs the NFS procedure `procedure`; false for one this server does not run.
fn nfsCall(o: *Out, procedure: u32, x: *Xdr) Error!bool {
    switch (procedure) {
        0 => {},
        GETATTR => if (try handle(x)) |id| {
            try o.u32_(OK);
            try attrs(o, id);
        } else try o.u32_(STALE),
        LOOKUP => {
            const dir = try handle(x);
            const name = try x.opaque_();
            try lookup(o, dir, name);
        },
        ACCESS => {
            const id = try handle(x);
            const wanted = try x.u32_();
            if (id) |i| {
                try o.u32_(OK);
                try postOp(o, i);
                try accessResult(o, wanted);
            } else try stale(o);
        },
        READ => {
            const id = try handle(x);
            const offset = try x.u64_();
            const count = try x.u32_();
            try read(o, id, offset, count);
        },
        READDIR, READDIRPLUS => {
            const id = try handle(x);
            const cookie = try x.u64_();
            try readdir(o, id, cookie, procedure == READDIRPLUS);
        },
        FSSTAT => try onNode(o, try handle(x), fsstat),
        FSINFO => try onNode(o, try handle(x), fsinfo),
        PATHCONF => try onNode(o, try handle(x), pathconf),
        else => return false,
    }
    return true;
}

/// Runs the MOUNT procedure `procedure`; false for one this server does not run. `MNT` of `/` gives the root's file handle and the flavor `AUTH_SYS`,
/// any other path is not exported.
fn mountCall(o: *Out, procedure: u32, x: *Xdr) Error!bool {
    switch (procedure) {
        0 => {},
        MNT => if (std.mem.eql(u8, try x.opaque_(), "/")) {
            try o.u32_(OK);
            try o.opaque_(&handleOf(ROOT_ID));
            try o.u32_(1);
            try o.u32_(AUTH_SYS);
        } else try o.u32_(MNT3ERR_NOENT),
        else => return false,
    }
    return true;
}

/// An accepted reply to the call `xid`: no verifier, the accept status `stat` and `tail`.
fn accepted(a: std.mem.Allocator, xid: u32, stat: u32, tail: []const u8) error{OutOfMemory}![]u8 {
    var o = Out{ .a = a };
    errdefer o.list.deinit(a);
    for ([_]u32{ xid, 1, 0, 0, 0, stat }) |w| try o.u32_(w);
    try o.list.appendSlice(a, tail);
    return o.list.toOwnedSlice(a);
}

/// The reply to one call, or null when the bytes are not a call that can be answered (too short to hold a call's head, or a reply). The caller frees the
/// reply. A call of another RPC version is answered with the denied reply `RPC_MISMATCH` (versions 2 to 2).
pub fn answer(a: std.mem.Allocator, call: []const u8) error{OutOfMemory}!?[]u8 {
    var x = Xdr{ .rest = call };
    const xid = x.u32_() catch return null;
    if ((x.u32_() catch return null) != 0) return null;
    const rpc_version = x.u32_() catch return null;
    const program = x.u32_() catch return null;
    const version = x.u32_() catch return null;
    const procedure = x.u32_() catch return null;
    if (rpc_version != 2) {
        var o = Out{ .a = a };
        errdefer o.list.deinit(a);
        for ([_]u32{ xid, 1, 1, 0, 2, 2 }) |w| try o.u32_(w);
        return try o.list.toOwnedSlice(a);
    }
    for (0..2) |_| {
        _ = x.u32_() catch return null;
        _ = x.opaque_() catch return null;
    }
    const is_mount = program == MOUNT_PROGRAM;
    if (program != MOUNT_PROGRAM and program != NFS_PROGRAM) return try accepted(a, xid, PROG_UNAVAIL, &.{});
    if (version != VERSION) {
        var range = Out{ .a = a };
        defer range.list.deinit(a);
        try range.u32_(VERSION);
        try range.u32_(VERSION);
        return try accepted(a, xid, PROG_MISMATCH, range.list.items);
    }
    var o = Out{ .a = a };
    defer o.list.deinit(a);
    const served = (if (is_mount) mountCall(&o, procedure, &x) else nfsCall(&o, procedure, &x)) catch |e| switch (e) {
        error.Short => return try accepted(a, xid, GARBAGE_ARGS, &.{}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (!served) return try accepted(a, xid, PROC_UNAVAIL, &.{});
    return try accepted(a, xid, SUCCESS, o.list.items);
}

/// Reads exactly `buf.len` bytes from `stream` (anything with `read([]u8) !usize`); `error.EndOfStream` when it ends first, `got` saying how many
/// bytes came.
fn readAll(stream: anytype, buf: []u8, got: *usize) !void {
    got.* = 0;
    while (got.* < buf.len) {
        const n = try stream.read(buf[got.*..]);
        if (n == 0) return error.EndOfStream;
        got.* += n;
    }
}

/// The next record of a stream, joined from its fragments, or null at the end of the stream between records. A stream that ends inside a record is
/// `error.EndOfStream`, and a record over `max` bytes is `error.RecordTooLong`. The caller frees the record.
pub fn readRecord(a: std.mem.Allocator, stream: anytype, max: usize) !?[]u8 {
    var record: std.ArrayList(u8) = .empty;
    errdefer record.deinit(a);
    while (true) {
        var head: [4]u8 = undefined;
        var got: usize = 0;
        readAll(stream, &head, &got) catch |e| {
            if (e == error.EndOfStream and got == 0 and record.items.len == 0) {
                record.deinit(a);
                return null;
            }
            return e;
        };
        const word = std.mem.readInt(u32, &head, .big);
        const len: usize = word & ~LAST_FRAGMENT;
        if (record.items.len + len > max) return error.RecordTooLong;
        const start = record.items.len;
        try record.resize(a, start + len);
        try readAll(stream, record.items[start..], &got);
        if (word & LAST_FRAGMENT != 0) return try record.toOwnedSlice(a);
    }
}

/// `reply` as one record of one fragment: the head and the bytes. The caller frees it.
pub fn frame(a: std.mem.Allocator, reply: []const u8) error{OutOfMemory}![]u8 {
    const out = try a.alloc(u8, reply.len + 4);
    std.mem.writeInt(u32, out[0..4], LAST_FRAGMENT | @as(u32, @intCast(reply.len)), .big);
    @memcpy(out[4..], reply);
    return out;
}
