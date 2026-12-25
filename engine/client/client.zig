//! The `client` module of the build engine; engine/README.md says what it owns: the capture of a working tree (`capture`), the tree of a
//! directory stored as folder records and file blobs, named by the digest of its root record, the tree T a build reads; with what it
//! leaves out (`ignore`, RULES.toml's `ignore` and the tree's `.gitignore` files) and the cache of the digests of files it read
//! (`digest_cache`); the waves a pattern's targets are built in (`waves`); and the runner that sends each target's build to the farm
//! (`farm`).
pub const capture = @import("capture.zig");
pub const ignore = @import("ignore.zig");
pub const digest_cache = @import("digest_cache.zig");
pub const waves = @import("waves.zig");
pub const farm = @import("farm.zig");

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "client";
}
