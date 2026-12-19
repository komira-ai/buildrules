//! The `key` module of the build engine (engine/README.md): the target key, a hash of what a target's result is made from, with its
//! encoding written down in docs/target-key.md, and the key of an anon target (`anon_key`), written down there too; and the action key
//! (`action_key`, `AKEY` version 1, docs/action-cache.md): what an action does and reads once its inputs are laid out, as canonical bytes
//! and their SHA-256, the name of the cache record `ac/<key>` that answers it.
//!
//! | file | what |
//! |---|---|
//! | action_key.zig | the action key: an action's canonical bytes and their SHA-256 |
//! | target_key.zig | the parts of a key (`Inputs`), their canonical encoding (`encode`) and the key (`key`): final or predicted; what a dependency contributes (`contribution`) |
//! | gather.zig | `of`: the key of one configured target, from its node, its analysis when it has one, its dependencies' keys and results, and the repository's tree; and its validity set |
//! | validity.zig | the validity set of a key: the package's calls and the key's own reads, and whether they hold at another tree (`validAt`) |
//! | anon_key.zig | the key of an anon target (`anon_key.of`): its rule, its attributes with each reference to the job written by its content, its sources, modules, config keys, engine and execution configuration; no name |

pub const action_key = @import("action_key.zig");
pub const target_key = @import("target_key.zig");
pub const gather = @import("gather.zig");
pub const validity = @import("validity.zig");
pub const anon_key = @import("anon_key.zig");

pub const Digest = target_key.Digest;
pub const Inputs = target_key.Inputs;
pub const Dep = target_key.Dep;
pub const Key = target_key.Key;
pub const Contribution = target_key.Contribution;
pub const contribution = target_key.contribution;
pub const encode = target_key.encode;
pub const Context = gather.Context;
pub const DepKey = gather.DepKey;
pub const DepKeys = gather.DepKeys;
pub const Failure = gather.Failure;
pub const Gathered = gather.Gathered;
pub const of = gather.of;
pub const Validity = validity.Validity;
pub const validAt = validity.validAt;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "key";
}
