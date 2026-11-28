//! toy-fuse: a FUSE file system that holds one read-only file, the service of the black-box test that mounts FUSE (rules/blackbox/tests, `fuse`; its
//! driver is fuse_driver.zig). It speaks the kernel's FUSE protocol itself, with no library and no `fusermount3`:
//!
//!   toy-fuse MOUNTPOINT NAME TEXT
//!
//! It opens `/dev/fuse`, mounts a `fuse` file system on MOUNTPOINT with mount(2) and the `fd=` option naming that descriptor, says `mounted MOUNTPOINT`
//! on stdout, and then answers the kernel's requests: the root directory holds NAME, a file whose bytes are TEXT. It exits 0 when the file system is
//! unmounted. The mount needs the power to mount in the caller's mount namespace: the driver runs it inside a user namespace and a mount namespace of
//! its own, so the job needs no capability (fuse is a file system a user namespace may mount). Each request is said on stderr; stdout carries only the
//! one line, so a driver can wait for it without reading the log. A fixture of the tests: it is not measured (rules/blackbox/BUCK).

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;

const MS_NOSUID = 0x2;
const MS_NODEV = 0x4;

// The messages of the FUSE protocol this file system answers (include/uapi/linux/fuse.h), with the layout the kernel uses.
const InHeader = extern struct { len: u32, opcode: u32, unique: u64, nodeid: u64, uid: u32, gid: u32, pid: u32, total_extlen: u16, padding: u16 };
const OutHeader = extern struct { len: u32, err: i32, unique: u64 };
const Attr = extern struct {
    ino: u64,
    size: u64,
    blocks: u64,
    atime: u64,
    mtime: u64,
    ctime: u64,
    atimensec: u32,
    mtimensec: u32,
    ctimensec: u32,
    mode: u32,
    nlink: u32,
    uid: u32,
    gid: u32,
    rdev: u32,
    blksize: u32,
    flags: u32,
};
const EntryOut = extern struct {
    nodeid: u64,
    generation: u64,
    entry_valid: u64,
    attr_valid: u64,
    entry_valid_nsec: u32,
    attr_valid_nsec: u32,
    attr: Attr,
};
const AttrOut = extern struct { attr_valid: u64, attr_valid_nsec: u32, dummy: u32, attr: Attr };
const OpenOut = extern struct { fh: u64, open_flags: u32, backing_id: i32 };
const InitIn = extern struct { major: u32, minor: u32, max_readahead: u32, flags: u32 };
const InitOut = extern struct {
    major: u32,
    minor: u32,
    max_readahead: u32,
    flags: u32,
    max_background: u16,
    congestion_threshold: u16,
    max_write: u32,
    time_gran: u32,
    max_pages: u16,
    map_alignment: u16,
    flags2: u32,
    max_stack_depth: u32,
    unused: [6]u32,
};
const ReadIn = extern struct { fh: u64, offset: u64, size: u32, read_flags: u32, lock_owner: u64, flags: u32, padding: u32 };

comptime {
    std.debug.assert(@sizeOf(InHeader) == 40);
    std.debug.assert(@sizeOf(OutHeader) == 16);
    std.debug.assert(@sizeOf(Attr) == 88);
    std.debug.assert(@sizeOf(EntryOut) == 128);
    std.debug.assert(@sizeOf(AttrOut) == 104);
    std.debug.assert(@sizeOf(OpenOut) == 16);
    std.debug.assert(@sizeOf(InitOut) == 64);
    std.debug.assert(@sizeOf(ReadIn) == 40);
}

const Op = enum(u32) {
    lookup = 1,
    forget = 2,
    getattr = 3,
    open = 14,
    read = 15,
    release = 18,
    flush = 25,
    init = 26,
    interrupt = 36,
    destroy = 38,
    batch_forget = 42,
    _,
};

const root_node = 1;
const file_node = 2;

const ENOENT = 2;
const EISDIR = 21;
const ENOSYS = 38;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "toy-fuse: " ++ fmt ++ "\n", args) catch return;
    std.fs.File.stderr().writeAll(line) catch {};
}

const Fs = struct {
    fd: posix.fd_t,
    name: []const u8,
    text: []const u8,
    uid: u32,
    gid: u32,

    fn attr(self: *const Fs, node: u64) Attr {
        var a = std.mem.zeroes(Attr);
        a.ino = node;
        a.uid = self.uid;
        a.gid = self.gid;
        a.blksize = 4096;
        if (node == root_node) {
            a.mode = posix.S.IFDIR | 0o755;
            a.nlink = 2;
        } else {
            a.mode = posix.S.IFREG | 0o444;
            a.nlink = 1;
            a.size = self.text.len;
            a.blocks = (self.text.len + 511) / 512;
        }
        return a;
    }

    /// Writes one answer: the header and `body` in one write, as the kernel requires. A request the kernel gave up on (ENOENT) needs no answer.
    fn reply(self: *const Fs, unique: u64, err: i32, body: []const u8) void {
        const head = OutHeader{ .len = @intCast(@sizeOf(OutHeader) + body.len), .err = err, .unique = unique };
        const iov = [_]posix.iovec_const{
            .{ .base = std.mem.asBytes(&head), .len = @sizeOf(OutHeader) },
            .{ .base = body.ptr, .len = body.len },
        };
        const rc = linux.writev(self.fd, &iov, if (body.len == 0) 1 else 2);
        switch (posix.errno(rc)) {
            .SUCCESS, .NOENT => {},
            else => |e| say("the answer to request {d} was not taken: {s}", .{ unique, @tagName(e) }),
        }
    }

    fn fail(self: *const Fs, unique: u64, errno: i32) void {
        self.reply(unique, -errno, "");
    }

    /// Answers one request; false when the file system is to stop (DESTROY).
    fn handle(self: *const Fs, req: []const u8) bool {
        if (req.len < @sizeOf(InHeader)) {
            say("a request of {d} bytes is shorter than its header", .{req.len});
            return true;
        }
        const in = std.mem.bytesToValue(InHeader, req[0..@sizeOf(InHeader)]);
        const data = req[@sizeOf(InHeader)..];
        const op: Op = @enumFromInt(in.opcode);
        if (std.enums.tagName(Op, op)) |name| {
            say("request {d}: {s} of node {d}", .{ in.unique, name, in.nodeid });
        } else {
            say("request {d}: opcode {d} of node {d}, not served (ENOSYS)", .{ in.unique, in.opcode, in.nodeid });
        }
        switch (op) {
            .init => {
                if (data.len < @sizeOf(InitIn)) {
                    self.fail(in.unique, 22);
                    return true;
                }
                const init = std.mem.bytesToValue(InitIn, data[0..@sizeOf(InitIn)]);
                var out = std.mem.zeroes(InitOut);
                out.major = 7;
                out.minor = 31;
                out.max_readahead = init.max_readahead;
                out.max_write = 64 * 1024;
                out.time_gran = 1;
                self.reply(in.unique, 0, std.mem.asBytes(&out));
            },
            .lookup => {
                const name = std.mem.sliceTo(data, 0);
                if (in.nodeid != root_node or !std.mem.eql(u8, name, self.name)) {
                    self.fail(in.unique, ENOENT);
                    return true;
                }
                var out = std.mem.zeroes(EntryOut);
                out.nodeid = file_node;
                out.attr = self.attr(file_node);
                self.reply(in.unique, 0, std.mem.asBytes(&out));
            },
            .getattr => {
                if (in.nodeid != root_node and in.nodeid != file_node) {
                    self.fail(in.unique, ENOENT);
                    return true;
                }
                var out = std.mem.zeroes(AttrOut);
                out.attr = self.attr(in.nodeid);
                self.reply(in.unique, 0, std.mem.asBytes(&out));
            },
            .open => {
                if (in.nodeid != file_node) {
                    self.fail(in.unique, EISDIR);
                    return true;
                }
                const out = std.mem.zeroes(OpenOut);
                self.reply(in.unique, 0, std.mem.asBytes(&out));
            },
            .read => {
                if (data.len < @sizeOf(ReadIn)) {
                    self.fail(in.unique, 22);
                    return true;
                }
                const r = std.mem.bytesToValue(ReadIn, data[0..@sizeOf(ReadIn)]);
                const from: usize = @intCast(@min(r.offset, self.text.len));
                const to: usize = @min(from + r.size, self.text.len);
                self.reply(in.unique, 0, self.text[from..to]);
            },
            .flush, .release => self.reply(in.unique, 0, ""),
            // No answer is sent to these.
            .forget, .batch_forget, .interrupt => {},
            .destroy => {
                self.reply(in.unique, 0, "");
                return false;
            },
            _ => self.fail(in.unique, ENOSYS),
        }
        return true;
    }
};

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    if (argv.len != 4) {
        say("usage: toy-fuse MOUNTPOINT NAME TEXT", .{});
        return 2;
    }
    const mountpoint = argv[1];
    const fd = posix.open("/dev/fuse", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0) catch |e| {
        const why = "this job was not given the FUSE device (a blackbox_test asks for it with `devices = [\"fuse\"]`)";
        say("cannot open /dev/fuse: {s}: {s}", .{ @errorName(e), why });
        return 1;
    };
    const fs = Fs{ .fd = fd, .name = argv[2], .text = argv[3], .uid = linux.getuid(), .gid = linux.getgid() };
    const opts = std.fmt.allocPrintSentinel(a, "fd={d},rootmode=40000,user_id={d},group_id={d}", .{ fd, fs.uid, fs.gid }, 0) catch return 1;
    const dir = a.dupeZ(u8, mountpoint) catch return 1;
    const rc = linux.mount("toy-fuse", dir, "fuse", MS_NOSUID | MS_NODEV, @intFromPtr(opts.ptr));
    if (posix.errno(rc) != .SUCCESS) {
        say("cannot mount a fuse file system on {s} ({s}): {s}", .{ mountpoint, opts, @tagName(posix.errno(rc)) });
        return 1;
    }
    say("mounted {s} ({s})", .{ mountpoint, opts });
    const line = std.fmt.allocPrint(a, "mounted {s}\n", .{mountpoint}) catch return 1;
    std.fs.File.stdout().writeAll(line) catch return 1;

    // The kernel's read buffer must hold the largest request: a write of max_write bytes and its header.
    const buf = a.alloc(u8, 64 * 1024 + 4096) catch return 1;
    while (true) {
        const n = linux.read(fd, buf.ptr, buf.len);
        switch (posix.errno(n)) {
            .SUCCESS => if (!fs.handle(buf[0..n])) return 0,
            // A request taken back before it was read, or a signal.
            .INTR, .AGAIN, .NOENT => continue,
            // The file system was unmounted.
            .NODEV => {
                say("unmounted", .{});
                return 0;
            },
            else => |e| {
                say("cannot read /dev/fuse: {s}", .{@tagName(e)});
                return 1;
            },
        }
    }
}
