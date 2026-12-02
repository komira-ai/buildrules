//! Key helpers (docs/table-format.md, "Keys"): integers are written big-endian, so bytewise order is numeric order; a hashed component is
//! `h64`, the first 8 bytes of the SHA-256 of its bytes.
const std = @import("std");

/// The first 8 bytes of SHA-256(`bytes`): read as a big-endian integer, that is the h64 of the bytes. Fixed by this format: a different hash
/// would rewrite every key that holds one.
pub fn h64(bytes: []const u8) [8]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return digest[0..8].*;
}

pub fn be16(v: u16) [2]u8 {
    var b: [2]u8 = undefined;
    std.mem.writeInt(u16, &b, v, .big);
    return b;
}

pub fn be32(v: u32) [4]u8 {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .big);
    return b;
}

pub fn be64(v: u64) [8]u8 {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, v, .big);
    return b;
}
