//! A release's archive put onto a fresh root the way a user unpacks it: the package of a Mac job (README.md, "A Mac job"), where no Debian package
//! applies. The archive is a tar, a gzip'd tar or an xz'd tar, told apart by its first bytes (not by a file name: a pinned download's name is the
//! rule's). Its entries are read and written by the same tar reader and the same extractor of `unpack` as a Debian package's data member (deb.zig), so
//! the same entries are refused: an absolute name, a `..`, a link that climbs out, an entry written through a link; set-uid, set-gid and sticky bits are
//! dropped.

const std = @import("std");
const bootstrap = @import("bootstrap_archive");
const deb = @import("deb.zig");

const Alloc = std.mem.Allocator;
const Oom = error{OutOfMemory};

/// The archive is named so in a message.
const label = "the archive";

/// Where the format of `bytes` is told, or why it is none this reads.
pub const Kind = union(enum) { format: bootstrap.Format, why: []const u8 };

/// The format of the archive `bytes`, by its first bytes.
pub fn kindOf(bytes: []const u8) Kind {
    if (std.mem.startsWith(u8, bytes, "!<arch>\n")) return .{ .why = "it is a Debian package: a Mac job puts a release's tar archive (.tar, .tar.gz or .tar.xz) onto its root, not a .deb" };
    if (std.mem.startsWith(u8, bytes, "\x1f\x8b")) return .{ .format = .tar_gz };
    if (std.mem.startsWith(u8, bytes, "\xfd7zXZ\x00")) return .{ .format = .tar_xz };
    // A ustar or GNU tar header has `ustar` at offset 257.
    if (bytes.len >= 262 and std.mem.eql(u8, bytes[257..262], "ustar")) return .{ .format = .tar };
    return .{ .why = "it is not a tar archive (.tar, .tar.gz or .tar.xz)" };
}

/// The paths of every entry of the archive that is not a directory, `./` taken off; read without writing anything (deb.zig, `files`).
pub fn files(a: Alloc, bytes: []const u8) Oom!deb.Listing {
    return switch (kindOf(bytes)) {
        .why => |why| .{ .why = why },
        .format => |format| deb.listTar(a, label, format, bytes),
    };
}

/// Unpacks the archive into `dir`; null when it was, else why not.
pub fn unpack(a: Alloc, bytes: []const u8, dir: std.fs.Dir) Oom!?[]const u8 {
    return switch (kindOf(bytes)) {
        .why => |why| why,
        .format => |format| deb.unpackTar(a, label, format, bytes, dir),
    };
}
