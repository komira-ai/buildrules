//! The tests of the `rules_toml` module, one file each: the loader on texts written for one rule each (load_test.zig), the schema's
//! examples in docs/rules-toml.md (docs_test.zig), the digest of an external cell's tree and its check against the pin (tree_digest_test.zig),
//! and the prelude of this repository's RULES.toml against the archive of its pinned commit (upstream_test.zig).

test {
    _ = @import("load_test.zig");
    _ = @import("docs_test.zig");
    _ = @import("tree_digest_test.zig");
    _ = @import("upstream_test.zig");
}
