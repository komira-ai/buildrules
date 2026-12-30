//! The `store` module of the build engine; engine/README.md says what it owns. So far it holds the input tree of a job: the folder records of
//! a tree (`tstr`, the `TSTR` format), the version 2 tree list (`tstree`, the `TSTREE` format) and the input tree made of them
//! (`input_tree`), read through graphstore's object store interface; and what an analysis gives a store to keep: its providers, the
//! transitive set nodes they hold and its action records, in the provider format (`provider_format`, `PRV` versions 1 and 2,
//! docs/provider-format.md), made from what the analysis returned by `provider_values`, which refuses a value a store cannot keep; the
//! action cache record (`ac_record`, `ACR` version 1, engine/key/docs/action-cache.md), what one run of an action gave, stored as
//! `ac/<key>`; the target result record (`tr_record`, `TRR` version 1, docs/store-layout.md), what building one target gave, stored as
//! `tr/<key>`; and the records of a build in a store (`records`, docs/store-layout.md): blobs, target result records and action cache
//! records read and written in the shared namespace or a principal's private one.
pub const tstr = @import("tstr.zig");
pub const tstree = @import("tstree.zig");
pub const input_tree = @import("input_tree.zig");
pub const provider_format = @import("provider_format.zig");
pub const provider_values = @import("provider_values.zig");
pub const ac_record = @import("ac_record.zig");
pub const tr_record = @import("tr_record.zig");
pub const records = @import("records.zig");

pub const inputTree = input_tree.inputTree;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "store";
}
