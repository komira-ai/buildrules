//! The `integrity` of a package-lock.json entry, an SRI string, to the pin of the package (docs/design/npm-from-package-lock.md, section
//! 3): the strongest of its SHA-512, SHA-384 and SHA-256 hashes. A SHA-1 alone is not a pin; two different hashes of one algorithm are
//! refused; a hash of another algorithm beside a pin is not read.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The algorithm of a pin, from the weakest to the strongest.
pub const Algo = enum {
    sha256,
    sha384,
    sha512,

    /// The bytes of a hash of this algorithm.
    pub fn digestLength(algo: Algo) usize {
        return switch (algo) {
            .sha256 => 32,
            .sha384 => 48,
            .sha512 => 64,
        };
    }
};

/// The pin of a package: its hash kind and hash. An npm pin has no size: the lockfile holds none.
pub const Pin = struct {
    algo: Algo,
    /// The hash, `algo.digestLength()` bytes.
    digest: []const u8,
    /// The hash as the lockfile wrote it: `<algo>-<base64>`, one item of the integrity.
    text: []const u8,

    pub fn eql(p: Pin, q: Pin) bool {
        return p.algo == q.algo and std.mem.eql(u8, p.digest, q.digest);
    }
};

/// What an integrity reads as.
pub const Parsed = union(enum) {
    /// The strongest of its SHA-512, SHA-384 and SHA-256 hashes.
    pin: Pin,
    /// A SHA-1 hash and no SHA-512, SHA-384 or SHA-256.
    sha1,
    /// Two different hashes of this algorithm.
    two: Algo,
    /// Empty, an item that is not `<algo>-<base64>`, an item of a pin's algorithm whose base64 is not one hash, or no item of SHA-1 or of a
    /// pin's algorithm.
    malformed,
};

/// Reads `integrity`: items separated by spaces, tabs or line ends, each `<algo>-<base64>`. The digest and text of the pin are allocated
/// with `a`.
pub fn parse(a: Allocator, integrity: []const u8) Allocator.Error!Parsed {
    var best: [3]?Pin = .{ null, null, null };
    var sha1 = false;
    var items = std.mem.tokenizeAny(u8, integrity, " \t\r\n");
    while (items.next()) |item| {
        const dash = std.mem.indexOfScalar(u8, item, '-') orelse return .malformed;
        const name = item[0..dash];
        if (std.mem.eql(u8, name, "sha1")) {
            sha1 = true;
            continue;
        }
        const algo = std.meta.stringToEnum(Algo, name) orelse continue;
        const digest = try decode(a, algo, item[dash + 1 ..]) orelse return .malformed;
        const slot = &best[@intFromEnum(algo)];
        if (slot.*) |held| {
            if (!std.mem.eql(u8, held.digest, digest)) return .{ .two = algo };
        } else slot.* = .{ .algo = algo, .digest = digest, .text = try a.dupe(u8, item) };
    }
    var i: usize = best.len;
    while (i > 0) {
        i -= 1;
        if (best[i]) |p| return .{ .pin = p };
    }
    return if (sha1) .sha1 else .malformed;
}

/// The hash `base64` holds, when it is padded base64 of exactly one hash of `algo`.
fn decode(a: Allocator, algo: Algo, base64: []const u8) Allocator.Error!?[]const u8 {
    const d = std.base64.standard.Decoder;
    const size = d.calcSizeForSlice(base64) catch return null;
    if (size != algo.digestLength()) return null;
    const out = try a.alloc(u8, size);
    d.decode(out, base64) catch return null;
    return out;
}
