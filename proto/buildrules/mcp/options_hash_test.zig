// SPDX-License-Identifier: Apache-2.0
//! //proto/buildrules/mcp:options_hash: options.proto is held to its sha256. Every repository that uses `(buildrules.mcp.access)` keeps a
//! byte-for-byte copy of the file and a test of the same hash, so a change here is a change of the hash in each of them; the constant is
//! written by hand, never computed by a tool.

const std = @import("std");
const t = std.testing;

/// The sha256 of options.proto, in lower-case hex.
pub const options_sha256 = "4a1bcd39d9d7fec5000fc21cfe16dfb690226f7890f80f40835891039500d117";

/// The sha256 of `bytes`, in lower-case hex.
fn hex(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

test "hash_of_options_proto_matches" {
    const got = hex(@embedFile("options.proto"));
    try t.expectEqualStrings(options_sha256, &got);
}

test "the hash is of the bytes: one byte more is another hash" {
    // The sha256 of the empty input, as FIPS 180-4's examples give it, so the function above is the standard one.
    try t.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", &hex(""));
    const changed = @embedFile("options.proto") ++ "\n";
    try t.expect(!std.mem.eql(u8, options_sha256, &hex(changed)));
}
