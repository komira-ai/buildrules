//! The `client` module of the build engine; engine/README.md says what it owns. It holds the capture of a working tree (`capture`): the tree
//! of a directory stored as folder records and file blobs, named by the digest of its root record, the tree T a build reads; with what it
//! leaves out (`ignore`, RULES.toml's `ignore` and the tree's `.gitignore` files) and the cache of the digests of files it read
//! (`digest_cache`). It holds the runner that sends each target's build to the farm (`farm`) and the waves a pattern's targets are built
//! in (`waves`). And it holds the local runner (`local`, docs/design/local-runner.md): the plan of a request (`plan`), the keys and
//! providers of its targets (`analyses`), the request itself (`request`, `tested`), the outputs it writes (`outputs`, `place`), and the
//! graph of a working directory for the query commands (`local_graph`), which it also writes to a store, with each target's configured node
//! and what its predicted key is made from (`configured_rows`).
pub const capture = @import("capture.zig");
pub const ignore = @import("ignore.zig");
pub const digest_cache = @import("digest_cache.zig");
pub const waves = @import("waves.zig");
pub const farm = @import("farm.zig");
pub const local = @import("local.zig");
pub const local_graph = @import("local_graph.zig");
pub const configured_rows = @import("configured_rows.zig");
pub const analyses = @import("analyses.zig");
pub const outputs = @import("outputs.zig");
pub const place = @import("place.zig");
pub const plan = @import("plan.zig");
pub const request = @import("request.zig");
pub const tested = @import("tested.zig");

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "client";
}
