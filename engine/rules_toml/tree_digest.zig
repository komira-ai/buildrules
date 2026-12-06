//! The digest of the tree of an external cell, and the check of a tree against the `sha256` its entry in RULES.toml pins (docs/rules-toml.md,
//! "The digest of an external cell's tree").
//!
//! The digest is the SHA-256 of the tree's manifest: one line for each file, in byte order of the paths, holding the SHA-256 of the file's
//! bytes in lowercase hexadecimal, two spaces, the path of the file in the tree and a newline. That is the text `sha256sum` prints for the
//! files listed in that order, so a pin can be computed without the engine (docs/prelude-pin.md). A directory counts only through the files
//! below it: an empty directory is not part of the digest, and neither is the mode of a file.
//!
//! This file reads no file. The module that reads a tree (engine/tree, `ExternalTree`) lists the files of the cell with their digests and
//! hands them to `verifyTree` before the first read of the cell.

const std = @import("std");
const rt = @import("rules_toml.zig");
const loader = @import("load.zig");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// A file of a tree: its path, relative to the root of the tree with `/` between its parts, and the SHA-256 of its bytes.
pub const File = struct { path: []const u8, sha256: [Sha256.digest_length]u8 };

fn byPath(_: void, x: File, y: File) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

/// The digest of the tree whose files are `files`, each path once (see the file comment). `files` is sorted in place, by path in byte
/// order. A path holding a newline or a backslash has no line of its own in the manifest; `verifyTree` refuses one before it gets here.
pub fn treeDigest(files: []File) [Sha256.digest_length]u8 {
    std.mem.sort(File, files, {}, byPath);
    var h = Sha256.init(.{});
    for (files) |f| {
        h.update(&std.fmt.bytesToHex(f.sha256, .lower));
        h.update("  ");
        h.update(f.path);
        h.update("\n");
    }
    return h.finalResult();
}

/// Checks the tree of `cell`, an external cell of `rules`, whose files are `files` (sorted in place, as `treeDigest` sorts them), and
/// answers its digest when it is the one `cell.sha256` pins. Else it fails with `error.InvalidRules` and fills `refusal`, at the line of
/// the cell's `sha256`, with the message allocated from `arena`:
/// - `tree_path`: a path holding a newline or a backslash, which no line of the manifest can name;
/// - `tree_digest_mismatch`: any other tree, the message naming the digest of the tree and the pinned one.
pub fn verifyTree(arena: Allocator, rules: *const rt.Rules, cell: *const rt.ExternalCell, files: []File, refusal: *rt.Refusal) rt.Error![Sha256.digest_length]u8 {
    const key = try std.mem.concat(arena, u8, &.{ "external_cells.", cell.name, ".sha256" });
    for (files) |f| {
        if (std.mem.indexOfAny(u8, f.path, "\n\\") != null) {
            return loader.refuse(arena, refusal, .tree_path, rules.file, cell.sha256_line, &.{key}, &.{
                "the tree of the external cell `", cell.name, "` holds the path `", f.path, "`, which has a newline or a backslash: no line of the digest can name it",
            });
        }
    }
    const got = treeDigest(files);
    const hex = std.fmt.bytesToHex(got, .lower);
    if (std.mem.eql(u8, &hex, cell.sha256)) return got;
    const where = if (cell.subdir.len == 0) "" else try std.mem.concat(arena, u8, &.{ ", directory `", cell.subdir, "`" });
    return loader.refuse(arena, refusal, .tree_digest_mismatch, rules.file, cell.sha256_line, &.{key}, &.{
        "the tree of the external cell `", cell.name, "` (", cell.git, " at ", cell.commit, where, ") has the SHA-256 ", &hex, ", not the pinned ", cell.sha256,
        ": a tree that is not the pinned one is refused",
    });
}
