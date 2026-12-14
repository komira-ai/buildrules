//! The `analysis` module of the build engine (engine/README.md): the analysis of one configured target as Buck2 has it at facebook/buck2
//! commit 5b3b13d3eacefe325bf971369197e33c5f4b3968 (the commit of the buck2 release of tools/buck2): its rule's implementation called
//! with `ctx`, and the providers it returns.
//!
//! - provider.zig: `provider()`, `provider_field()`, the provider types they make and their instances, engine/config's builtin
//!   providers as provider types, and what a host gives a package evaluation whose rules are analysed (`natives`);
//! - collection.zig: the collection of providers an implementation returns, and a dependency as an implementation sees it;
//! - label.zig: the labels an implementation reads (`ctx.label`, `dep.label`, an `attrs.label` value);
//! - storable.zig: whether a provider holds only what a store can keep;
//! - context.zig: `ctx`, where an analysis reads its dependencies' providers (`DepProviders`), and one analysis run (`run`).

pub const provider = @import("provider.zig");
pub const collection = @import("collection.zig");
pub const label = @import("label.zig");
pub const storable = @import("storable.zig");
pub const context = @import("context.zig");

pub const Provider = provider.Provider;
pub const Instance = provider.Instance;
pub const Collection = collection.Collection;
pub const DepProviders = context.DepProviders;
pub const Inputs = context.Inputs;
pub const Failure = context.Failure;
pub const natives = provider.natives;
pub const run = context.run;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "analysis";
}
