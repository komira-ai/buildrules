//! The `store` module of the build engine; engine/README.md says what it owns. So far it holds the input tree of a job: the folder records of
//! a tree (`tstr`, the `TSTR` format), the version 2 tree list (`tstree`, the `TSTREE` format) and the input tree made of them
//! (`input_tree`), read through graphstore's object store interface.
pub const tstr = @import("tstr.zig");
pub const tstree = @import("tstree.zig");
pub const input_tree = @import("input_tree.zig");

pub const inputTree = input_tree.inputTree;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "store";
}
