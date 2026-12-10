// SPDX-License-Identifier: Apache-2.0
//! The files every page of the site links to, written by hand beside this file: theme.css (colours and type) and site.css (the layout).
//! docsite writes them into dist under `assets/<hash>/`, and each page links to them there (src/layout.zig), so a page is never served
//! with a style sheet of another build: a change to any byte of any of them moves them all to a new directory.
//!
//! The hash is the first 16 hex digits (lower case) of one sha256 over the files in the order of their names: for each, its name, a zero
//! byte, its length as 8 bytes little-endian, then its bytes. The name and the length are hashed so that a byte moved from the end of one
//! file to the start of the next, or a file renamed, is a new hash too. Pure: no I/O; the files are compiled into the program.

const std = @import("std");

pub const File = struct { name: []const u8, bytes: []const u8 };

/// The files, in the order of their names.
pub const files = [_]File{
    .{ .name = "site.css", .bytes = @embedFile("site.css") },
    .{ .name = "theme.css", .bytes = @embedFile("theme.css") },
};

/// 16 hex digits: the name of the directory the files are written to.
pub const Hash = [16]u8;

/// The hash of `sorted`, files in the order of their names (see the file comment).
pub fn hashOf(sorted: []const File) Hash {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    for (sorted) |f| {
        h.update(f.name);
        h.update(&[_]u8{0});
        var len: [8]u8 = undefined;
        std.mem.writeInt(u64, &len, f.bytes.len, .little);
        h.update(&len);
        h.update(f.bytes);
    }
    const digest = h.finalResult();
    return std.fmt.bytesToHex(digest[0..8], .lower);
}
