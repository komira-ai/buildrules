//! The `key` module of the build engine; engine/README.md says what it owns. So far it holds the action key (`action_key`, `AKEY`
//! version 1, docs/action-cache.md): what an action does and reads once its inputs are laid out, as canonical bytes and their
//! SHA-256, the name of the cache record `ac/<key>` that answers it.
pub const action_key = @import("action_key.zig");

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "key";
}
