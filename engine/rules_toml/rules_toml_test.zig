//! The tests of the `rules_toml` module, one file each: the loader on texts written for one rule each (load_test.zig), and the schema's
//! examples in docs/rules-toml.md (docs_test.zig).

test {
    _ = @import("load_test.zig");
    _ = @import("docs_test.zig");
}
