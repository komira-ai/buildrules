//! What the driver and the indexer share: the streams and the working directory they are given, the one way a refusal is said, sha256 digests
//! and their hexadecimal text, the rule for a source's logical name, and reading and writing files.
//!
//! Nothing is freed before the process ends (`main` gives an arena); every allocation is a `try`, so a failed allocation ends the run.

const std = @import("std");

pub const Alloc = std.mem.Allocator;

/// The ways a step ends other than by succeeding: an allocation that failed, or a refusal whose line is in `Diag.message`.
pub const Error = error{ OutOfMemory, Refused };

/// The most a file read here may hold.
pub const max_file = 1 << 30;

/// What `run` of the driver and of the indexer are given: where a relative path is resolved (`main` passes the process's working directory;
/// the tests pass a temporary one) and the two streams.
pub const Io = struct {
    a: Alloc,
    cwd: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
};

/// The line that says why a run was refused. `fail` builds it (`<prefix>: <parts>`) and returns the error that ends the run.
pub const Diag = struct {
    a: Alloc,
    /// The program's name: every message starts `<prefix>: `.
    prefix: []const u8,
    message: []const u8 = "",

    pub fn fail(d: *Diag, parts: []const []const u8) Error {
        var n: usize = d.prefix.len + 2;
        for (parts) |p| n += p.len;
        const out = d.a.alloc(u8, n) catch return error.OutOfMemory;
        @memcpy(out[0..d.prefix.len], d.prefix);
        @memcpy(out[d.prefix.len..][0..2], ": ");
        var at = d.prefix.len + 2;
        for (parts) |p| {
            @memcpy(out[at..][0..p.len], p);
            at += p.len;
        }
        d.message = out;
        return error.Refused;
    }
};

pub const Digest = [32]u8;
pub const Hex = [64]u8;

pub fn sha256(bytes: []const u8) Digest {
    var out: Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
    return out;
}

/// The digest as 64 lowercase hexadecimal digits.
pub fn hex(d: Digest) Hex {
    const digits = "0123456789abcdef";
    var out: Hex = undefined;
    for (d, 0..) |b, i| {
        out[2 * i] = digits[b >> 4];
        out[2 * i + 1] = digits[b & 15];
    }
    return out;
}

/// `n` in decimal, written at the end of `buf`; the digits are the returned slice.
pub fn decimal(n: u64, buf: *[20]u8) []const u8 {
    var at: usize = buf.len;
    var rest = n;
    while (true) {
        at -= 1;
        buf[at] = '0' + @as(u8, @intCast(rest % 10));
        rest /= 10;
        if (rest == 0) break;
    }
    return buf[at..];
}

pub fn lessBytes(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Whether `name` is a usable logical source name: not empty, relative, and made of segments that are not empty, `.` or `..`, so that a path
/// built from it stays under the directory it is joined to.
pub fn validName(name: []const u8) bool {
    if (name.len == 0) return false;
    var it = std.mem.splitScalar(u8, name, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

/// The whole file at `path`; a refusal naming `what` and the reason when it cannot be read.
pub fn readAll(d: *Diag, cwd: std.fs.Dir, path: []const u8, what: []const u8) Error![]u8 {
    return cwd.readFileAlloc(d.a, path, max_file) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return d.fail(&.{ "cannot read ", what, " ", path, ": ", @errorName(e) }),
    };
}

/// Makes the directory `path` and its parents.
pub fn makeDir(d: *Diag, cwd: std.fs.Dir, path: []const u8) Error!void {
    cwd.makePath(path) catch |e| return d.fail(&.{ "cannot make the directory ", path, ": ", @errorName(e) });
}

/// Writes `bytes` as the file `path`, making its directory first.
pub fn writeFile(d: *Diag, cwd: std.fs.Dir, path: []const u8, bytes: []const u8) Error!void {
    if (std.fs.path.dirname(path)) |dir| try makeDir(d, cwd, dir);
    cwd.writeFile(.{ .sub_path = path, .data = bytes }) catch |e| return d.fail(&.{ "cannot write ", path, ": ", @errorName(e) });
}

/// Whether the extension of `path` (with its dot) is one of `list`.
pub fn hasExt(path: []const u8, list: []const []const u8) bool {
    const ext = std.fs.path.extension(path);
    for (list) |e| {
        if (std.mem.eql(u8, ext, e)) return true;
    }
    return false;
}

/// The path with its directory and the name joined by `/`.
pub fn joinPath(a: Alloc, dir: []const u8, name: []const u8) Alloc.Error![]u8 {
    return std.mem.concat(a, u8, &.{ dir, "/", name });
}

/// A source named for the index (its logical path) and the place it is read from.
pub const Named = struct {
    name: []const u8,
    path: []const u8,
};

/// `NAME=PATH` as the option `opt` gave it.
pub fn splitNamed(d: *Diag, opt: []const u8, arg: []const u8) Error!Named {
    const eq = std.mem.indexOfScalar(u8, arg, '=') orelse return d.fail(&.{ opt, " needs NAME=PATH, got ", arg });
    const name = arg[0..eq];
    const path = arg[eq + 1 ..];
    if (!validName(name)) return d.fail(&.{ "the name ", name, " (", opt, ") is not a relative path of plain segments" });
    if (path.len == 0) return d.fail(&.{ opt, " ", arg, " has no path" });
    return .{ .name = name, .path = path };
}

/// A refusal when a name is in the list twice.
pub fn checkUnique(d: *Diag, names: []const []const u8) Error!void {
    const sorted = try d.a.dupe([]const u8, names);
    std.mem.sort([]const u8, sorted, {}, lessBytes);
    for (sorted, 0..) |name, k| {
        if (k > 0 and std.mem.eql(u8, name, sorted[k - 1])) return d.fail(&.{ "the source name ", name, " is given twice" });
    }
}

/// The value of the option at `args[i.*]`: the argument after it, which `i` is moved to.
pub fn valueOf(d: *Diag, args: []const []const u8, i: *usize) Error![]const u8 {
    if (i.* + 1 >= args.len) return d.fail(&.{ args[i.*], " needs a value" });
    i.* += 1;
    return args[i.*];
}

/// The value of a required option, or a refusal naming it.
pub fn need(d: *Diag, value: ?[]const u8, opt: []const u8) Error![]const u8 {
    return value orelse d.fail(&.{ "missing ", opt });
}

/// What a command line holds: the value of each option of `single` (null when not given), every value of each option of `repeated` in the order
/// given, and the arguments after `--` when the command line has one.
pub const Parsed = struct {
    single: []?[]const u8,
    repeated: []const []const []const u8,
    rest: []const []const u8,
};

/// Reads `args` for the options named. An option not named, an option with no value, and an option of `single` given twice are refused.
pub fn parseOptions(d: *Diag, args: []const []const u8, single: []const []const u8, repeated: []const []const u8, allow_rest: bool) Error!Parsed {
    const a = d.a;
    const one = try a.alloc(?[]const u8, single.len);
    @memset(one, null);
    const many = try a.alloc(std.ArrayList([]const u8), repeated.len);
    for (many) |*m| m.* = .empty;
    var rest: []const []const u8 = &.{};
    var i: usize = 0;
    scanning: while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (allow_rest and std.mem.eql(u8, arg, "--")) {
            rest = args[i + 1 ..];
            break;
        }
        for (single, 0..) |opt, k| {
            if (!std.mem.eql(u8, arg, opt)) continue;
            const value = try valueOf(d, args, &i);
            if (one[k] != null) return d.fail(&.{ opt, " is given twice" });
            one[k] = value;
            continue :scanning;
        }
        for (repeated, 0..) |opt, k| {
            if (!std.mem.eql(u8, arg, opt)) continue;
            try many[k].append(a, try valueOf(d, args, &i));
            continue :scanning;
        }
        return d.fail(&.{ "unknown option ", arg });
    }
    const lists = try a.alloc([]const []const u8, repeated.len);
    for (many, 0..) |m, k| lists[k] = m.items;
    return .{ .single = one, .repeated = lists, .rest = rest };
}

/// Says why a run ended on `io.err` and returns the exit status 1: the refusal's line, or `out of memory`.
pub fn report(io: Io, d: *Diag, e: Error) u8 {
    if (e == error.OutOfMemory) {
        io.err.writeAll(d.prefix) catch {};
        io.err.writeAll(": out of memory\n") catch {};
    } else {
        io.err.writeAll(d.message) catch {};
        io.err.writeAll("\n") catch {};
    }
    return 1;
}

/// A byte sink that is run twice: first only counting, then writing into a buffer of exactly that size. A result built with it takes one
/// allocation and nothing in the writing can fail, so the one allocation is the only place a failure is to be tested.
pub const Out = struct {
    buf: ?[]u8 = null,
    len: usize = 0,

    pub fn put(o: *Out, bytes: []const u8) void {
        if (o.buf) |b| @memcpy(b[o.len..][0..bytes.len], bytes);
        o.len += bytes.len;
    }

    pub fn byte(o: *Out, c: u8) void {
        o.put(&.{c});
    }

    /// `v` as a protobuf varint: seven bits at a time, the low ones first, the high bit of each byte but the last set.
    pub fn varint(o: *Out, v: u64) void {
        var x = v;
        while (x >= 0x80) {
            o.byte(@as(u8, @truncate(x)) | 0x80);
            x >>= 7;
        }
        o.byte(@truncate(x));
    }
};

/// The bytes that `emit(ctx, out)` writes, in one allocation.
pub fn built(a: Alloc, ctx: anytype, comptime emit: fn (@TypeOf(ctx), *Out) void) Alloc.Error![]u8 {
    var count = Out{};
    emit(ctx, &count);
    const buf = try a.alloc(u8, count.len);
    var out = Out{ .buf = buf };
    emit(ctx, &out);
    return buf;
}
