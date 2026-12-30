//! prebuilt_unpack: the `.mojoc` of a registry package, and its static native libraries, out of its `.conda`.
//!
//! usage: prebuilt_unpack <package.conda> <name> <out.mojoc> [--natives <out-dir> [--native <soname>=<sha256>]... [--native-from <soname>=<file>]...]
//!
//! `--native-from` is `--native` with the digest taken from a file the caller has: the package this build just packed must hold exactly
//! the library the build made (rules/mojo/pack.bzl, `mojo_conda_holds`).
//!
//! `--holds <member>=<file>` (repeated) holds the package to carrying the member `<member>` of its payload (`lib/mojo/<name>.bins/<program name>.mojo`, where
//! `mopm pack` ships the source of a program, named by the program and not by its path) with exactly the bytes of `<file>`. A member path that is empty, absolute, has an empty, `.` or `..` component, or is named
//! twice (by `--holds`, or as the `.mojoc` or a native) is refused. Nothing is written for it: it is checked, as the natives are, before anything is written.
//!
//! `--source-digest <path>=<file>` (repeated) holds the `source_sha256` that `lib/mojo/<name>.mopm.json` records to mopm's digest of exactly those files
//! (mopm `src/core/source_digest.zig`: the sha256 of a line `<sha256 of the file, lowercase hex> <path>\n` per file, sorted by the bytes of the path, each
//! path relative to the package's directory): the caller names every file the digest must cover and gives its copy of each. A path that is empty, absolute,
//! has an empty, `.` or `..` component, or is named twice is refused, and so is a `.mopm.json` that records no `source_sha256`. It is checked before
//! anything is written.
//!
//! `--sole` holds the package to being itself: no member under `lib/mojo/` but its own `.mojoc`, `.mopm.json` and programs (`lib/mojo/<name>.bins/`) (a package that was packed from
//! a workspace holds none of its siblings). `--depends <spec>` (repeated) or `--no-depends` holds `info/index.json` to `mojo-compiler <pin>` and then
//! exactly those `depends` entries in that order (`mojo-<name> <range>`: each sibling is an ordinary versioned dependency). Both are checked before
//! anything is written.
//!
//! A registry package is a `.conda` holding `lib/mojo/<name>.mojoc` (and `lib/mojo/<name>.mopm.json`), written by
//! `mopm pack` (spec/package-metadata.schema.json). The zip walk and the zstd/tar reading are those of
//! conda_unpack.zig (the compiler closure's unpacker), which cannot be used here: it insists on the compiler's
//! members and on `info/paths.json`, which a mopm package does not carry. Only the named members are written. A `.conda`
//! with more than one `pkg-*.tar.zst` is refused.
//!
//! What is pinned. The `.mojoc` is NOT hashed against anything here: the lock pins the `.conda` as a whole, its sha256 and
//! size were checked when it was downloaded (pinned_file), and that is the only guard of the `.mojoc`; here only its shape
//! is checked (a regular file that is not empty). The native libraries are pinned one by one: each `--native` is one the
//! package's lock entry records (`soname`, `sha256`, from mopm's unit graph), and the member's bytes are hashed against that
//! value before anything is written.
//!
//! A static native library is the member `lib/<soname>` of the same file (`lib/lib<stem>.a`; mopm packs one `.conda` per
//! subdir). A soname that is not `lib<stem>.a`, a member that is missing, duplicated, empty, not a regular file (a symlink, a
//! hard link, a directory) or whose declared size is over 512 MiB (the bound is on each member, not on the file, and on the size
//! the tar header declares), and a hash that differs are all refused, and when any one is, no output file is written at all.
//! The natives are written flat, by soname, into `<out-dir>`, which is the layout of `mopm unit build --natives`.

const std = @import("std");

const window_len: u32 = 1 << 27;

/// The largest member taken: 512 MiB, per member and on the size its tar header declares (the registry bounds a whole unpacked package at 512 MB).
pub const max_member: u64 = 512 << 20;

fn le16(b: []const u8, at: usize) u16 {
    return std.mem.readInt(u16, b[at..][0..2], .little);
}
fn le32(b: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, b[at..][0..4], .little);
}
fn le64(b: []const u8, at: usize) u64 {
    return std.mem.readInt(u64, b[at..][0..8], .little);
}

fn zip64CompressedSize(extra: []const u8, usize_is_64: bool) ?u64 {
    var i: usize = 0;
    while (i + 4 <= extra.len) {
        const id = le16(extra, i);
        const len = le16(extra, i + 2);
        if (i + 4 + len > extra.len) return null;
        if (id == 0x0001) {
            var at = i + 4;
            if (usize_is_64) at += 8;
            if (at + 8 > i + 4 + len) return null;
            return le64(extra, at);
        }
        i += 4 + len;
    }
    return null;
}

pub const Error = anyerror;

/// The body of the `pkg-*.tar.zst` member of a `.conda` (a zip of stored members).
pub fn payload(data: []const u8) Error![]const u8 {
    return tarOf(data, "pkg-");
}

/// The body of the `info-*.tar.zst` member of a `.conda`: `info/index.json` and the other facts about the package.
pub fn infoPayload(data: []const u8) Error![]const u8 {
    return tarOf(data, "info-");
}

fn tarOf(data: []const u8, prefix: []const u8) Error![]const u8 {
    var pkg: ?[]const u8 = null;
    var off: usize = 0;
    while (off + 30 <= data.len and le32(data, off) == 0x04034b50) {
        const flags = le16(data, off + 6);
        const method = le16(data, off + 8);
        var csize: u64 = le32(data, off + 18);
        const usize32 = le32(data, off + 22);
        const nlen = le16(data, off + 26);
        const xlen = le16(data, off + 28);
        const start = off + 30 + nlen + xlen;
        if (start > data.len) return error.BadZip;
        const name = data[off + 30 .. off + 30 + nlen];
        const extra = data[off + 30 + nlen .. start];
        if (flags & 0x8 != 0 or method != 0) return error.BadZip;
        if (csize == 0xffffffff) csize = zip64CompressedSize(extra, usize32 == 0xffffffff) orelse return error.BadZip;
        if (start + csize > data.len) return error.BadZip;
        const body = data[start .. start + @as(usize, @intCast(csize))];
        off = start + @as(usize, @intCast(csize));
        if (std.mem.startsWith(u8, name, prefix) and std.mem.endsWith(u8, name, ".tar.zst")) {
            // A `.conda` has one; with two, which one an unpacker takes is its own business, so there is no right answer.
            if (pkg != null) return error.DuplicatePayload;
            pkg = body;
        }
    }
    return pkg orelse error.NoPayload;
}

/// The bytes of each member of `wants` (full member names) in the zstd-compressed tar `tar_zst`, in the order of `wants`, in one pass over
/// the archive. Refused, with `bad.*` naming the member: `NoMember` (absent), `DuplicateMember` (named twice in the archive: which one a
/// tar extractor keeps is its own business, so there is no right answer), `NotAFile` (a symlink or a directory; a hard link is the tar
/// reader's `TarUnsupportedHeader`), `EmptyMember`, `TooLarge`. On an error nothing is left allocated.
pub fn members(a: std.mem.Allocator, tar_zst: []const u8, wants: []const []const u8, bad: *[]const u8) Error![][]u8 {
    const found = try a.alloc(?[]u8, wants.len);
    defer a.free(found);
    @memset(found, null);
    errdefer for (found) |f| if (f) |bytes| a.free(bytes);
    const window = try a.alloc(u8, window_len + std.compress.zstd.block_size_max);
    defer a.free(window);
    var name_buf: [std.fs.max_path_bytes]u8 = undefined;
    var link_buf: [std.fs.max_path_bytes]u8 = undefined;
    var zin: std.Io.Reader = .fixed(tar_zst);
    var dz = std.compress.zstd.Decompress.init(&zin, window, .{ .window_len = window_len });
    var it = std.tar.Iterator.init(&dz.reader, .{ .file_name_buffer = &name_buf, .link_name_buffer = &link_buf });
    while (true) {
        bad.* = "(the tar)";
        const f = (try it.next()) orelse break;
        const at = indexOf(wants, f.name) orelse {
            // The iterator would discard the body itself, but the discard of this release's zstd reader asserts: stream it into nothing.
            if (f.size != 0) {
                var sink = std.Io.Writer.Discarding.init(&.{});
                try it.streamRemaining(f, &sink.writer);
            }
            continue;
        };
        bad.* = wants[at];
        if (found[at] != null) return error.DuplicateMember;
        if (f.kind != .file) return error.NotAFile;
        if (f.size == 0) return error.EmptyMember;
        if (f.size > max_member) return error.TooLarge;
        found[at] = try it.reader.readAlloc(a, @intCast(f.size));
        it.unread_file_bytes = 0;
    }
    const out = try a.alloc([]u8, wants.len);
    for (found, 0..) |f, i| {
        out[i] = f orelse {
            bad.* = wants[i];
            a.free(out);
            return error.NoMember;
        };
    }
    return out;
}

/// The name of every member of the zstd-compressed tar `tar_zst`, in archive order, whatever its kind.
pub fn listNames(a: std.mem.Allocator, tar_zst: []const u8) Error![][]const u8 {
    var names = std.ArrayList([]const u8).empty;
    const window = try a.alloc(u8, window_len + std.compress.zstd.block_size_max);
    defer a.free(window);
    var name_buf: [std.fs.max_path_bytes]u8 = undefined;
    var link_buf: [std.fs.max_path_bytes]u8 = undefined;
    var zin: std.Io.Reader = .fixed(tar_zst);
    var dz = std.compress.zstd.Decompress.init(&zin, window, .{ .window_len = window_len });
    var it = std.tar.Iterator.init(&dz.reader, .{ .file_name_buffer = &name_buf, .link_name_buffer = &link_buf });
    while (try it.next()) |f| {
        try names.append(a, try a.dupe(u8, f.name));
        // The iterator would discard the body itself, but the discard of this release's zstd reader asserts: stream it into nothing.
        if (f.size != 0) {
            var sink = std.Io.Writer.Discarding.init(&.{});
            try it.streamRemaining(f, &sink.writer);
        }
    }
    return names.items;
}

/// Whether `depends`, the `depends` of an `info/index.json`, is `mojo-compiler <pin>` and then exactly `want`, in order. When it is not, `why.*` says what it is.
fn dependsAre(a: std.mem.Allocator, index_json: []const u8, want: []const []const u8, why: *[]const u8) Error!bool {
    const parsed = std.json.parseFromSlice(std.json.Value, a, index_json, .{}) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => {
            why.* = "info/index.json is not JSON";
            return false;
        },
    };
    if (parsed.value != .object) {
        why.* = "info/index.json is not an object";
        return false;
    }
    const field = parsed.value.object.get("depends") orelse {
        why.* = "info/index.json has no depends";
        return false;
    };
    if (field != .array) {
        why.* = "the depends of info/index.json is not a list";
        return false;
    }
    var seen = std.ArrayList(u8).empty;
    var same = field.array.items.len == 1 + want.len;
    for (field.array.items, 0..) |item, i| {
        const text: []const u8 = if (item == .string) item.string else "(not text)";
        if (i != 0) try seen.appendSlice(a, ", ");
        try seen.appendSlice(a, text);
        if (i == 0) {
            same = same and std.mem.startsWith(u8, text, "mojo-compiler ");
        } else if (i - 1 < want.len) {
            same = same and std.mem.eql(u8, text, want[i - 1]);
        }
    }
    if (!same) why.* = try std.fmt.allocPrint(a, "depends is [{s}]; wanted mojo-compiler and then exactly the {d} given by --depends", .{ seen.items, want.len });
    return same;
}

fn indexOf(names: []const []const u8, name: []const u8) ?usize {
    for (names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
    return null;
}

/// One static native library the lock pins: `lib/<soname>` in the package, `sha256` of its bytes.
pub const Native = struct { soname: []const u8, sha256: [32]u8 };

/// `lib<stem>.a`, one path component of the plain characters a library name has. A name that could leave the output directory
/// (`/`, `..`), start a dotfile, or name something that is not a static archive is refused before it is used as a path.
pub fn checkSoname(soname: []const u8) error{BadSoname}!void {
    if (!std.mem.startsWith(u8, soname, "lib") or !std.mem.endsWith(u8, soname, ".a") or soname.len <= "lib.a".len) return error.BadSoname;
    for (soname) |c| {
        const ok = std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.' or c == '+';
        if (!ok) return error.BadSoname;
    }
    if (std.mem.indexOf(u8, soname, "..") != null) return error.BadSoname;
}

/// `<soname>=<64 lowercase hex digits>`.
pub fn parseNative(arg: []const u8) error{ BadNative, BadSoname }!Native {
    const eq = std.mem.indexOfScalar(u8, arg, '=') orelse return error.BadNative;
    try checkSoname(arg[0..eq]);
    const digits = arg[eq + 1 ..];
    if (digits.len != 64) return error.BadNative;
    var sha: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&sha, digits) catch return error.BadNative;
    for (digits) |c| if (std.ascii.isUpper(c)) return error.BadNative;
    return .{ .soname = arg[0..eq], .sha256 = sha };
}

/// A static native library the caller has the file of (a package that was just built): the member must be that file's bytes.
pub const NativeFile = struct { soname: []const u8, path: []const u8 };

pub const Options = struct {
    conda: []const u8,
    name: []const u8,
    out: []const u8,
    natives_dir: ?[]const u8 = null,
    natives: []const Native = &.{},
    files: []const NativeFile = &.{},
    /// `--sole`: the package holds nothing under `lib/mojo/` but its own `.mojoc` and `.mopm.json`.
    sole: bool = false,
    /// `--depends` / `--no-depends`: the Mojo packages the `.conda` depends on, exactly, in order (null: not checked).
    depends: ?[]const []const u8 = null,
    /// `--holds`: members the package must carry with exactly a file's bytes.
    holds: []const Held = &.{},
    /// `--source-digest`: the files the package's recorded `source_sha256` is the digest of (none: not checked).
    digested: []const Digested = &.{},
};

const usage = "usage: prebuilt_unpack <package.conda> <name> <out.mojoc> [--natives <out-dir> [--native <soname>=<sha256>]... [--native-from <soname>=<file>]...]] [--holds <member>=<file>]... [--source-digest <path>=<file>]... [--sole] [--depends <spec>... | --no-depends]";

/// A member of the package's payload that must be the bytes of a file the caller has (`--holds`).
pub const Held = struct { member: []const u8, path: []const u8 };

/// A file of the package's source digest (`--source-digest`): `path` as its line names it, relative to the package's directory, and the caller's copy `file`.
pub const Digested = struct { path: []const u8, file: []const u8 };

/// A member path of the payload: relative, every component a plain name (not empty, `.` or `..`).
pub fn checkMember(member: []const u8) error{BadHolds}!void {
    if (member.len == 0 or member[0] == '/') return error.BadHolds;
    var it = std.mem.splitScalar(u8, member, '/');
    while (it.next()) |c| {
        if (c.len == 0 or std.mem.eql(u8, c, ".") or std.mem.eql(u8, c, "..")) return error.BadHolds;
    }
}

/// The command line, or `BadUsage` / `BadNative` / `BadSoname` / `DuplicateNative` with the reason in `why.*`.
pub fn parseArgs(a: std.mem.Allocator, args: []const []const u8, why: *[]const u8) Error!Options {
    if (args.len < 3) return refuse(why, error.BadUsage, usage);
    var o = Options{ .conda = args[0], .name = args[1], .out = args[2] };
    var natives = std.ArrayList(Native).empty;
    var files = std.ArrayList(NativeFile).empty;
    var depends = std.ArrayList([]const u8).empty;
    var holds = std.ArrayList(Held).empty;
    var digested = std.ArrayList(Digested).empty;
    var depends_given = false;
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        const flag = args[i];
        if (std.mem.eql(u8, flag, "--sole")) {
            o.sole = true;
            continue;
        }
        if (std.mem.eql(u8, flag, "--no-depends")) {
            // Either none or some, not both: a list that was asked to be empty and is not is the thing this flag is for.
            if (depends.items.len != 0) return refuse(why, error.BadUsage, usage);
            depends_given = true;
            continue;
        }
        if (std.mem.eql(u8, flag, "--holds")) {
            if (i + 1 >= args.len) return refuse(why, error.BadUsage, usage);
            i += 1;
            const arg = args[i];
            const eq = std.mem.indexOfScalar(u8, arg, '=') orelse {
                why.* = try std.fmt.allocPrint(a, "--holds {s}: expected <member>=<file>", .{arg});
                return error.BadHolds;
            };
            checkMember(arg[0..eq]) catch |e| {
                why.* = try std.fmt.allocPrint(a, "--holds {s}: the member must be a relative path of plain names", .{arg});
                return e;
            };
            if (eq + 1 == arg.len) {
                why.* = try std.fmt.allocPrint(a, "--holds {s}: expected <member>=<file>", .{arg});
                return error.BadHolds;
            }
            try holds.append(a, .{ .member = arg[0..eq], .path = arg[eq + 1 ..] });
            continue;
        }
        if (std.mem.eql(u8, flag, "--source-digest")) {
            if (i + 1 >= args.len) return refuse(why, error.BadUsage, usage);
            i += 1;
            const arg = args[i];
            const eq = std.mem.indexOfScalar(u8, arg, '=') orelse 0;
            if (eq == 0 or eq + 1 == arg.len) {
                why.* = try std.fmt.allocPrint(a, "--source-digest {s}: expected <path>=<file>", .{arg});
                return error.BadSourceDigest;
            }
            checkMember(arg[0..eq]) catch {
                why.* = try std.fmt.allocPrint(a, "--source-digest {s}: the path must be relative, of plain names", .{arg});
                return error.BadSourceDigest;
            };
            for (digested.items) |d| {
                if (!std.mem.eql(u8, d.path, arg[0..eq])) continue;
                why.* = try std.fmt.allocPrint(a, "--source-digest names {s} twice", .{d.path});
                return error.BadSourceDigest;
            }
            try digested.append(a, .{ .path = arg[0..eq], .file = arg[eq + 1 ..] });
            continue;
        }
        if (std.mem.eql(u8, flag, "--depends")) {
            if (i + 1 >= args.len or (depends_given and depends.items.len == 0)) return refuse(why, error.BadUsage, usage);
            i += 1;
            try depends.append(a, args[i]);
            depends_given = true;
            continue;
        }
        const is_dir = std.mem.eql(u8, flag, "--natives");
        const is_native = std.mem.eql(u8, flag, "--native");
        const is_from = std.mem.eql(u8, flag, "--native-from");
        if ((!is_dir and !is_native and !is_from) or i + 1 >= args.len) return refuse(why, error.BadUsage, usage);
        i += 1;
        if (is_dir) {
            if (o.natives_dir != null) return refuse(why, error.BadUsage, usage);
            o.natives_dir = args[i];
            continue;
        }
        var soname: []const u8 = "";
        if (is_from) {
            const eq = std.mem.indexOfScalar(u8, args[i], '=') orelse {
                why.* = try std.fmt.allocPrint(a, "--native-from {s}: expected <soname>=<file>", .{args[i]});
                return error.BadNative;
            };
            soname = args[i][0..eq];
            checkSoname(soname) catch |e| {
                why.* = try std.fmt.allocPrint(a, "--native-from {s}: the soname must be lib<stem>.a ({s})", .{ args[i], @errorName(e) });
                return e;
            };
            if (eq + 1 == args[i].len) {
                why.* = try std.fmt.allocPrint(a, "--native-from {s}: expected <soname>=<file>", .{args[i]});
                return error.BadNative;
            }
            try files.append(a, .{ .soname = soname, .path = args[i][eq + 1 ..] });
        } else {
            const n = parseNative(args[i]) catch |e| {
                why.* = try std.fmt.allocPrint(a, "--native {s}: expected <soname>=<64 lowercase hex digits> with a soname lib<stem>.a ({s})", .{ args[i], @errorName(e) });
                return e;
            };
            soname = n.soname;
            try natives.append(a, n);
        }
        var named: usize = 0;
        for (natives.items) |m| named += @intFromBool(std.mem.eql(u8, m.soname, soname));
        for (files.items) |m| named += @intFromBool(std.mem.eql(u8, m.soname, soname));
        if (named > 1) {
            why.* = try std.fmt.allocPrint(a, "--native names {s} twice", .{soname});
            return error.DuplicateNative;
        }
    }
    if ((natives.items.len != 0 or files.items.len != 0) and o.natives_dir == null) return refuse(why, error.BadUsage, usage);
    o.natives = natives.items;
    o.files = files.items;
    o.holds = holds.items;
    o.digested = digested.items;
    if (depends_given) o.depends = depends.items;
    return o;
}

fn refuse(why: *[]const u8, e: anyerror, msg: []const u8) anyerror {
    why.* = msg;
    return e;
}

fn lessDigested(_: void, x: Digested, y: Digested) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

/// mopm's source digest of `files`, read from `cwd`: the sha256 of `<sha256 of the file> <path>\n` for each, sorted by the bytes of the path.
pub fn sourceDigest(a: std.mem.Allocator, cwd: std.fs.Dir, files: []const Digested, why: *[]const u8) Error![64]u8 {
    const sorted = try a.dupe(Digested, files);
    defer a.free(sorted);
    std.mem.sort(Digested, sorted, {}, lessDigested);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    for (sorted) |f| {
        const bytes = cwd.readFileAlloc(a, f.file, 1 << 30) catch |e| {
            why.* = try std.fmt.allocPrint(a, "cannot read {s}: {s}", .{ f.file, @errorName(e) });
            return e;
        };
        defer a.free(bytes);
        h.update(&hex(bytes));
        h.update(" ");
        h.update(f.path);
        h.update("\n");
    }
    var d: [32]u8 = undefined;
    h.final(&d);
    return std.fmt.bytesToHex(d, .lower);
}

/// The `source_sha256` a `.mopm.json` records, or null when it is not a JSON object with that field as text.
fn recordedDigest(a: std.mem.Allocator, mopm_json: []const u8) Error!?[]const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, a, mopm_json, .{}) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => return null,
    };
    if (parsed.value != .object) return null;
    const field = parsed.value.object.get("source_sha256") orelse return null;
    return if (field == .string) field.string else null;
}

/// `--source-digest`: the package's `.mopm.json` records mopm's digest of exactly `o.digested`.
fn checkDigest(a: std.mem.Allocator, cwd: std.fs.Dir, o: Options, pkg: []const u8, why: *[]const u8) Error!void {
    const want = try sourceDigest(a, cwd, o.digested, why);
    const meta = try std.fmt.allocPrint(a, "lib/mojo/{s}.mopm.json", .{o.name});
    var bad: []const u8 = "";
    const body = members(a, pkg, &.{meta}, &bad) catch |e| {
        why.* = try std.fmt.allocPrint(a, "{s}: {s}: {s}", .{ o.conda, bad, @errorName(e) });
        return e;
    };
    const got = (try recordedDigest(a, body[0])) orelse {
        why.* = try std.fmt.allocPrint(a, "{s}: {s} records no source_sha256", .{ o.conda, meta });
        return error.NoSourceDigest;
    };
    if (!std.mem.eql(u8, got, &want)) {
        var paths = std.ArrayList(u8).empty;
        for (o.digested, 0..) |d, k| {
            if (k != 0) try paths.appendSlice(a, ", ");
            try paths.appendSlice(a, d.path);
        }
        why.* = try std.fmt.allocPrint(a, "{s}: {s} records source_sha256 {s}; the digest of {s} is {s}", .{ o.conda, meta, got, paths.items, want });
        return error.SourceDigestMismatch;
    }
}

fn hex(bytes: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

/// Unpack: every refusal happens before the first write.
pub fn run(a: std.mem.Allocator, cwd: std.fs.Dir, args: []const []const u8, why: *[]const u8) Error!void {
    const o = try parseArgs(a, args, why);
    const data = cwd.readFileAlloc(a, o.conda, 1 << 30) catch |e| {
        why.* = try std.fmt.allocPrint(a, "cannot read {s}: {s}", .{ o.conda, @errorName(e) });
        return e;
    };
    const pkg = payload(data) catch |e| {
        why.* = try std.fmt.allocPrint(a, "{s}: {s}", .{ o.conda, @errorName(e) });
        return e;
    };
    if (o.sole) {
        const own = [_][]const u8{
            try std.fmt.allocPrint(a, "lib/mojo/{s}.mojoc", .{o.name}),
            try std.fmt.allocPrint(a, "lib/mojo/{s}.mopm.json", .{o.name}),
        };
        const listed = listNames(a, pkg) catch |e| {
            why.* = try std.fmt.allocPrint(a, "{s}: {s}", .{ o.conda, @errorName(e) });
            return e;
        };
        // The package's programs (`[targets] bins`) are its own too: mopm ships each as `lib/mojo/<name>.bins/<program name>.mojo`.
        const own_bins = try std.fmt.allocPrint(a, "lib/mojo/{s}.bins/", .{o.name});
        for (listed) |n| {
            if (std.mem.startsWith(u8, n, "lib/mojo/") and indexOf(&own, n) == null and !std.mem.startsWith(u8, n, own_bins)) {
                why.* = try std.fmt.allocPrint(a, "{s} holds {s}, which is not the package {s} itself", .{ o.conda, n, o.name });
                return error.ForeignMember;
            }
        }
    }
    if (o.depends) |want| {
        const info = infoPayload(data) catch |e| {
            why.* = try std.fmt.allocPrint(a, "{s}: {s}", .{ o.conda, @errorName(e) });
            return e;
        };
        var bad_info: []const u8 = "";
        const index = members(a, info, &.{"info/index.json"}, &bad_info) catch |e| {
            why.* = try std.fmt.allocPrint(a, "{s}: {s}: {s}", .{ o.conda, bad_info, @errorName(e) });
            return e;
        };
        var reason: []const u8 = "";
        if (!try dependsAre(a, index[0], want, &reason)) {
            why.* = try std.fmt.allocPrint(a, "{s}: {s}", .{ o.conda, reason });
            return error.WrongDepends;
        }
    }
    if (o.digested.len != 0) try checkDigest(a, cwd, o, pkg, why);
    // The libraries to hold the package to: the lock's values, then the hashes of the files the caller has.
    var wanted = std.ArrayList(Native).empty;
    try wanted.appendSlice(a, o.natives);
    for (o.files) |f| {
        const bytes = cwd.readFileAlloc(a, f.path, 1 << 30) catch |e| {
            why.* = try std.fmt.allocPrint(a, "cannot read {s}: {s}", .{ f.path, @errorName(e) });
            return e;
        };
        var d: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
        try wanted.append(a, .{ .soname = f.soname, .sha256 = d });
    }
    const natives = wanted.items;
    const names = try a.alloc([]const u8, 1 + natives.len + o.holds.len);
    names[0] = try std.fmt.allocPrint(a, "lib/mojo/{s}.mojoc", .{o.name});
    for (natives, 1..) |n, i| names[i] = try std.fmt.allocPrint(a, "lib/{s}", .{n.soname});
    // The files the package must carry: read before the package is, and each member named once (two wants of one member would leave the second unfound).
    const held_bytes = try a.alloc([]const u8, o.holds.len);
    for (o.holds, 0..) |h, k| {
        const at = 1 + natives.len + k;
        if (indexOf(names[0..at], h.member) != null) {
            why.* = try std.fmt.allocPrint(a, "--holds names {s}, which is already checked", .{h.member});
            return error.BadHolds;
        }
        names[at] = h.member;
        held_bytes[k] = cwd.readFileAlloc(a, h.path, 1 << 30) catch |e| {
            why.* = try std.fmt.allocPrint(a, "cannot read {s}: {s}", .{ h.path, @errorName(e) });
            return e;
        };
    }
    var bad: []const u8 = "";
    const bodies = members(a, pkg, names, &bad) catch |e| {
        why.* = try std.fmt.allocPrint(a, "{s}: {s}: {s}", .{ o.conda, bad, @errorName(e) });
        return e;
    };
    for (o.holds, held_bytes, 1 + natives.len..) |h, want, i| {
        if (!std.mem.eql(u8, bodies[i], want)) {
            why.* = try std.fmt.allocPrint(a, "{s}: {s} hashes to {s}, {s} to {s}", .{ o.conda, h.member, hex(bodies[i]), h.path, hex(want) });
            return error.HeldMismatch;
        }
    }
    for (natives, 1..) |n, i| {
        const got = hex(bodies[i]);
        const want = std.fmt.bytesToHex(n.sha256, .lower);
        if (!std.mem.eql(u8, &got, &want)) {
            why.* = try std.fmt.allocPrint(a, "{s}: {s} hashes to {s}, the lock pins {s}", .{ o.conda, names[i], got, want });
            return error.Sha256Mismatch;
        }
    }
    cwd.writeFile(.{ .sub_path = o.out, .data = bodies[0] }) catch |e| {
        why.* = try std.fmt.allocPrint(a, "cannot write {s}: {s}", .{ o.out, @errorName(e) });
        return e;
    };
    if (o.natives_dir) |dir| {
        cwd.makePath(dir) catch |e| {
            why.* = try std.fmt.allocPrint(a, "cannot create {s}: {s}", .{ dir, @errorName(e) });
            return e;
        };
        for (natives, 1..) |n, i| {
            const path = try std.fs.path.join(a, &.{ dir, n.soname });
            cwd.writeFile(.{ .sub_path = path, .data = bodies[i] }) catch |e| {
                why.* = try std.fmt.allocPrint(a, "cannot write {s}: {s}", .{ path, @errorName(e) });
                return e;
            };
        }
    }
}

pub fn main() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena_state.allocator();
    const args = try std.process.argsAlloc(a);
    var why: []const u8 = "";
    run(a, std.fs.cwd(), args[1..], &why) catch |e| {
        std.debug.print("prebuilt_unpack: {s}\n", .{if (why.len != 0) why else @errorName(e)});
        std.process.exit(2);
    };
}
