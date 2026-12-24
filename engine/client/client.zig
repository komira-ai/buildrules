//! The `client` module of the build engine; engine/README.md says what it owns. So far it holds the capture of a working tree
//! (`capture`): the tree of a directory stored as folder records and file blobs, named by the digest of its root record, the tree T a build
//! reads; with what it leaves out (`ignore`, RULES.toml's `ignore` and the tree's `.gitignore` files) and the cache of the digests of files
//! it read (`digest_cache`); and the runner (`runner`), the interface the commands `build`, `test` and `run` hand their targets to.
pub const capture = @import("capture.zig");
pub const ignore = @import("ignore.zig");
pub const digest_cache = @import("digest_cache.zig");
pub const runner = @import("runner.zig");

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "client";
}
