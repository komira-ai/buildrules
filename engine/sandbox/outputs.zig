//! What a run finds at each declared output once its processes have ended (`check`), read from this side of the sandbox in the outputs
//! directory the run made. Nothing in the sandbox runs any more, so nothing changes under the walk.
//!
//! An output's path is opened with `openat2` beneath the outputs directory with no symbolic link followed on the way, so a link anywhere on
//! the path is found, never followed: any link there is `escapes`. A symbolic link is judged by its text, as the store keeps it (`leaves`).
//! A directory output is walked, every entry of every level judged; a link in it must stay inside that output, as the output is stored as
//! one tree and a link climbing out of it would lead wherever the tree is put. Then everything a link inside it reaches is in the walk: its
//! text climbs only through real directories (the walk enters no link) and then names entries of the tree, each judged the same way.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("os.zig");
const spec = @import("spec.zig");
const Os = sys.Os;

/// How deep below a directory output the walk goes; an entry deeper than this makes the output `too_deep`. The walk recurses, and this
/// bounds its stack.
pub const max_depth = 128;

/// A call that failed while the outputs were read, and its errno. The outputs directory was made by the run and the processes are gone,
/// so none of these is an outcome of the action; each is a failure of the run.
pub const Failure = struct {
    what: What,
    errno: u16,

    pub const What = enum { open_out_dir, open, stat, read_link, open_dir, read_dir };
};

/// Whether a symbolic link whose text is `target`, in a directory `depth` levels below the top of the tree it must stay in, leads out of
/// it: an empty or absolute text, more `..` than `depth`, or a `..` after a name. The kernel resolves that `..` from wherever the name
/// leads, which the text does not say: `x/..` is the parent of x's target, above the tree when x is itself a link to `.` or above.
pub fn leaves(target: []const u8, depth: usize) bool {
    if (target.len == 0 or target[0] == '/') return true;
    var level = depth;
    var named = false;
    var it = std.mem.splitScalar(u8, target, '/');
    while (it.next()) |c| {
        if (c.len == 0 or std.mem.eql(u8, c, ".")) continue;
        if (std.mem.eql(u8, c, "..")) {
            if (named or level == 0) return true;
            level -= 1;
        } else named = true;
    }
    return false;
}

/// The number of components of a relative path.
fn components(path: []const u8) usize {
    return std.mem.count(u8, path, "/") + 1;
}

const Judged = union(enum) { state: spec.OutputState, failed: Failure };

fn fail(what: Failure.What, rc: usize) Judged {
    return .{ .failed = .{ .what = what, .errno = sys.errno(rc) } };
}

/// A link's verdict: `escapes` when it leaves, else `ok` (which the caller maps).
fn judgeLink(os: Os, dir: i32, name: [*:0]const u8, depth: usize) ?Judged {
    var buf: [4096]u8 = undefined;
    const rc = sys.readlinkat(os, dir, name, &buf);
    if (sys.failed(rc)) return fail(.read_link, rc);
    // A text that fills the buffer may have been cut: it is not judged on a part.
    if (rc == buf.len or leaves(buf[0..rc], depth)) return .{ .state = .escapes };
    return null;
}

/// Walks the directory open at `fd`, `depth` levels below the top of the directory output. Null: every entry is a file, a directory or a
/// link that stays inside the output.
fn walk(os: Os, fd: i32, depth: usize) ?Judged {
    if (depth > max_depth) return .{ .state = .too_deep };
    var buf: [2048]u8 align(8) = undefined;
    while (true) {
        const got = sys.getdents64(os, fd, &buf);
        if (sys.failed(got)) return fail(.read_dir, got);
        if (got == 0) return null;
        var off: usize = 0;
        while (off < got) {
            const reclen = std.mem.readInt(u16, buf[off + 16 ..][0..2], .little);
            const name: [*:0]const u8 = @ptrCast(&buf[off + 19]);
            off += reclen;
            const n = std.mem.span(name);
            if (std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) continue;
            if (entry(os, fd, name, depth)) |j| return j;
        }
    }
}

/// One entry of a directory output.
fn entry(os: Os, dir: i32, name: [*:0]const u8, depth: usize) ?Judged {
    var st: linux.Statx = undefined;
    const rc = sys.statx(os, @bitCast(@as(isize, dir)), name, sys.AT_SYMLINK_NOFOLLOW, &st);
    if (sys.failed(rc)) return fail(.stat, rc);
    const mode: u32 = st.mode;
    if (linux.S.ISREG(mode)) return null;
    if (linux.S.ISLNK(mode)) return judgeLink(os, dir, name, depth);
    if (!linux.S.ISDIR(mode)) return .{ .state = .special };
    const o = sys.openat(os, @bitCast(@as(isize, dir)), name, .{ .DIRECTORY = true, .NOFOLLOW = true, .CLOEXEC = true }, 0);
    if (sys.failed(o)) return fail(.open_dir, o);
    const sub: i32 = @intCast(o);
    defer _ = sys.close(os, sub);
    return walk(os, sub, depth + 1);
}

/// One declared output, opened beneath the outputs directory `dir`.
fn judge(os: Os, dir: i32, out: spec.Output, path: [*:0]const u8) Judged {
    const how = sys.OpenHow{
        .flags = sys.oflags(.{ .PATH = true, .NOFOLLOW = true, .CLOEXEC = true }),
        .resolve = sys.RESOLVE_BENEATH | sys.RESOLVE_NO_SYMLINKS | sys.RESOLVE_NO_MAGICLINKS,
    };
    const rc = sys.openat2(os, dir, path, &how);
    if (sys.failed(rc)) return switch (linux.E.init(rc)) {
        .NOENT, .NOTDIR => .{ .state = .missing },
        // A symbolic link on the way (ELOOP), or a path that left the directory (EXDEV).
        .LOOP, .XDEV => .{ .state = .escapes },
        else => fail(.open, rc),
    };
    const fd: i32 = @intCast(rc);
    defer _ = sys.close(os, fd);
    var st: linux.Statx = undefined;
    const s = sys.statx(os, @bitCast(@as(isize, fd)), "", sys.AT_EMPTY_PATH | sys.AT_SYMLINK_NOFOLLOW, &st);
    if (sys.failed(s)) return fail(.stat, s);
    const mode: u32 = st.mode;
    if (linux.S.ISLNK(mode)) {
        if (judgeLink(os, fd, "", components(out.path) - 1)) |j| return j;
        return .{ .state = .wrong_kind };
    }
    if (linux.S.ISREG(mode)) return .{ .state = if (out.kind == .file) .present else .wrong_kind };
    if (!linux.S.ISDIR(mode)) return .{ .state = .special };
    if (out.kind != .directory) return .{ .state = .wrong_kind };
    const o = sys.openat(os, @bitCast(@as(isize, fd)), ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (sys.failed(o)) return fail(.open_dir, o);
    const sub: i32 = @intCast(o);
    defer _ = sys.close(os, sub);
    return walk(os, sub, 0) orelse .{ .state = .present };
}

/// Fills `states`, one per output, from the outputs directory `out_dir`. `paths` holds each output's path NUL-terminated. Null when every
/// output was judged; else the call that failed, and `states` is partly filled.
pub fn check(os: Os, out_dir: [*:0]const u8, outputs: []const spec.Output, paths: []const [*:0]const u8, states: []spec.OutputState) ?Failure {
    const rc = sys.openat(os, sys.AT_FDCWD, out_dir, .{ .PATH = true, .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (sys.failed(rc)) return .{ .what = .open_out_dir, .errno = sys.errno(rc) };
    const dir: i32 = @intCast(rc);
    defer _ = sys.close(os, dir);
    for (outputs, paths, states) |out, path, *state| {
        switch (judge(os, dir, out, path)) {
            .state => |s| state.* = s,
            .failed => |f| return f,
        }
    }
    return null;
}
