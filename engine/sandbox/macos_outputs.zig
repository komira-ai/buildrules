//! What a macOS run finds at each declared output once its processes have ended (`check`): the verdicts of outputs.zig, reached with the
//! calls macOS has. Nothing of the sandbox runs any more, so nothing changes under the walk.
//!
//! macOS has no openat2, so an output's path is walked a name at a time below the outputs directory: each name on the way has its mode
//! read without following it, and a directory is then opened with O_NOFOLLOW, so a symbolic link anywhere on the way is found, never
//! followed (`escapes`). The output itself, a symbolic link inside a directory output, and the depth of the walk are judged as
//! outputs.zig judges them (`outputs.leaves`, `outputs.max_depth`), and a failed call is an `outputs.Failure` of the same names.

const std = @import("std");
const sys = @import("os.zig");
const m = sys.mac;
const spec = @import("spec.zig");
const outputs = @import("outputs.zig");
const Mac = sys.Mac;
const Failure = outputs.Failure;

const Judged = union(enum) { state: spec.OutputState, failed: Failure };

fn fail(what: Failure.What, rc: isize) Judged {
    return .{ .failed = .{ .what = what, .errno = m.errno(rc) } };
}

/// The longest name macOS has (NAME_MAX), and its NUL.
const name_max = 255;

/// `name` NUL-terminated in `buf`, or null when it is longer than a name can be.
fn nameZ(buf: *[name_max + 1]u8, name: []const u8) ?[*:0]const u8 {
    if (name.len > name_max) return null;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    return buf[0..name.len :0].ptr;
}

/// A link's verdict: `escapes` when it leaves, else null (which the caller maps).
fn judgeLink(sm: Mac, dir: i32, name: [*:0]const u8, depth: usize) ?Judged {
    var buf: [4096]u8 = undefined;
    const rc = m.readlinkat(sm, dir, name, &buf);
    if (m.failed(rc)) return fail(.read_link, rc);
    const n: usize = @intCast(rc);
    // A text that fills the buffer may have been cut: it is not judged on a part.
    if (n == buf.len or outputs.leaves(buf[0..n], depth)) return .{ .state = .escapes };
    return null;
}

/// Offsets in macOS's `struct dirent`: `d_reclen` (u16), `d_namlen` (u16), and `d_name`, NUL-terminated.
const reclen_at = 16;
const namlen_at = 18;
const name_at = 21;

/// Walks the directory open at `fd`, `depth` levels below the top of the directory output. Null: every entry is a file, a directory or a
/// link that stays inside the output.
fn walk(sm: Mac, fd: i32, depth: usize) ?Judged {
    if (depth > outputs.max_depth) return .{ .state = .too_deep };
    var buf: [8192]u8 align(8) = undefined;
    while (true) {
        const got = m.getdirentries(sm, fd, &buf);
        if (m.failed(got)) return fail(.read_dir, got);
        if (got == 0) return null;
        var off: usize = 0;
        while (off < @as(usize, @intCast(got))) {
            const reclen = std.mem.readInt(u16, buf[off + reclen_at ..][0..2], .little);
            const namlen = std.mem.readInt(u16, buf[off + namlen_at ..][0..2], .little);
            const name = buf[off + name_at ..][0..namlen];
            const name_z: [*:0]const u8 = @ptrCast(&buf[off + name_at]);
            off += reclen;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            if (entry(sm, fd, name_z, depth)) |j| return j;
        }
    }
}

/// One entry of a directory output.
fn entry(sm: Mac, dir: i32, name: [*:0]const u8, depth: usize) ?Judged {
    const mode = m.mode(sm, dir, name, false);
    if (m.failed(mode)) return fail(.stat, mode);
    const t = @as(u32, @intCast(mode)) & m.S_IFMT;
    if (t == m.S_IFREG) return null;
    if (t == m.S_IFLNK) return judgeLink(sm, dir, name, depth);
    if (t != m.S_IFDIR) return .{ .state = .special };
    const o = m.openat(sm, dir, name, m.O_RDONLY | m.O_DIRECTORY | m.O_NOFOLLOW | m.O_CLOEXEC);
    if (m.failed(o)) return fail(.open_dir, o);
    const sub: i32 = @intCast(o);
    defer _ = m.close(sm, sub);
    return walk(sm, sub, depth + 1);
}

/// One declared output, below the outputs directory open at `top`.
fn judge(sm: Mac, top: i32, out: spec.Output) Judged {
    var cur = top;
    const j = judgeFrom(sm, top, &cur, out);
    if (cur != top) _ = m.close(sm, cur);
    return j;
}

/// `judge`, from the outputs directory `top` (in `cur.*`): each directory on the way is opened in `cur.*`'s place, and the last one is
/// left there for `judge` to close.
fn judgeFrom(sm: Mac, top: i32, cur: *i32, out: spec.Output) Judged {
    var name: [name_max + 1]u8 = undefined;
    var it = std.mem.splitScalar(u8, out.path, '/');
    var last = it.next().?;
    // Each name on the way: a directory, opened without following a link.
    while (it.next()) |next| : (last = next) {
        const z = nameZ(&name, last) orelse return fail(.open, m.err(.NAMETOOLONG));
        const mode = m.mode(sm, cur.*, z, false);
        if (m.failed(mode)) return if (m.is(mode, .NOENT)) .{ .state = .missing } else fail(.stat, mode);
        const t = @as(u32, @intCast(mode)) & m.S_IFMT;
        if (t == m.S_IFLNK) return .{ .state = .escapes };
        if (t != m.S_IFDIR) return .{ .state = .missing };
        const o = m.openat(sm, cur.*, z, m.O_RDONLY | m.O_DIRECTORY | m.O_NOFOLLOW | m.O_CLOEXEC);
        if (m.failed(o)) return fail(.open, o);
        // The outputs directory is the caller's; each directory below it is closed once the next is open.
        if (cur.* != top) _ = m.close(sm, cur.*);
        cur.* = @intCast(o);
    }
    const z = nameZ(&name, last) orelse return fail(.open, m.err(.NAMETOOLONG));
    const mode = m.mode(sm, cur.*, z, false);
    if (m.failed(mode)) return if (m.is(mode, .NOENT)) .{ .state = .missing } else fail(.stat, mode);
    const t = @as(u32, @intCast(mode)) & m.S_IFMT;
    if (t == m.S_IFLNK) return judgeLink(sm, cur.*, z, std.mem.count(u8, out.path, "/")) orelse .{ .state = .wrong_kind };
    if (t == m.S_IFREG) return .{ .state = if (out.kind == .file) .present else .wrong_kind };
    if (t != m.S_IFDIR) return .{ .state = .special };
    if (out.kind != .directory) return .{ .state = .wrong_kind };
    const o = m.openat(sm, cur.*, z, m.O_RDONLY | m.O_DIRECTORY | m.O_NOFOLLOW | m.O_CLOEXEC);
    if (m.failed(o)) return fail(.open_dir, o);
    const sub: i32 = @intCast(o);
    const j = walk(sm, sub, 0) orelse Judged{ .state = .present };
    _ = m.close(sm, sub);
    return j;
}

/// Fills `states`, one per output, from the outputs directory `out_dir`. Null when every output was judged; else the call that failed,
/// and `states` is partly filled.
pub fn check(sm: Mac, out_dir: [*:0]const u8, outs: []const spec.Output, states: []spec.OutputState) ?Failure {
    const rc = m.open(sm, out_dir, m.O_RDONLY | m.O_DIRECTORY | m.O_CLOEXEC, 0);
    if (m.failed(rc)) return .{ .what = .open_out_dir, .errno = m.errno(rc) };
    const dir: i32 = @intCast(rc);
    defer _ = m.close(sm, dir);
    for (outs, states) |out, *state| {
        switch (judge(sm, dir, out)) {
            .state => |s| state.* = s,
            .failed => |f| return f,
        }
    }
    return null;
}
