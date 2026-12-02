//! The `rules_toml` module of the build engine; engine/README.md says what it owns. Its code comes with the change that builds it. Until then it
//! holds its name only, so that its tests and its coverage measure a line and a branch from the start.

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "rules_toml";
}
