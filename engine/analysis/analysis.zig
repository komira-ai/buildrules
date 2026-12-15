//! The `analysis` module of the build engine (engine/README.md): the analysis of one configured target as Buck2 has it at facebook/buck2
//! commit 5b3b13d3eacefe325bf971369197e33c5f4b3968 (the commit of the buck2 release of tools/buck2): its rule's implementation called
//! with `ctx`, and the providers it returns.
//!
//! - provider.zig: `provider()`, `provider_field()`, the provider types they make and their instances, engine/config's builtin
//!   providers as provider types, and what a host gives a package evaluation whose rules are analysed (`natives`);
//! - collection.zig: the collection of providers an implementation returns, and a dependency as an implementation sees it;
//! - label.zig: the labels an implementation reads (`ctx.label`, `dep.label`, an `attrs.label` value);
//! - artifact.zig: artifacts (a source file, a declared output, a projection of one) and the output artifact `as_output()` gives;
//! - outputs.zig: the outputs one analysis declares (`ctx.actions.declare_output`), each path claimed once and each bound by the end;
//! - out_path.zig: the paths of artifacts, Buck2's check of a path, and the path of an output below the project's root
//!   (docs/output-paths.md);
//! - cmd_args.zig: `cmd_args` (its options, methods and refusals, what it reads and writes) and `RunInfo`;
//! - render.zig: a command line made into what an action runs: its argument list, environment, and sorted inputs, outputs and hidden inputs;
//! - storable.zig: whether a provider holds only what a store can keep;
//! - context.zig: `ctx`, where an analysis reads its dependencies' providers (`DepProviders`), and one analysis run (`run`).

pub const provider = @import("provider.zig");
pub const collection = @import("collection.zig");
pub const label = @import("label.zig");
pub const storable = @import("storable.zig");
pub const context = @import("context.zig");
pub const artifact = @import("artifact.zig");
pub const outputs = @import("outputs.zig");
pub const out_path = @import("out_path.zig");
pub const cmd_args = @import("cmd_args.zig");
pub const render = @import("render.zig");

pub const Provider = provider.Provider;
pub const Instance = provider.Instance;
pub const Collection = collection.Collection;
pub const DepProviders = context.DepProviders;
pub const Inputs = context.Inputs;
pub const Failure = context.Failure;
pub const Artifact = artifact.Artifact;
pub const OutputArtifact = artifact.OutputArtifact;
pub const Outputs = outputs.Outputs;
pub const CmdArgs = cmd_args.CmdArgs;
pub const Rendered = render.Rendered;
pub const Resolver = render.Resolver;
pub const natives = provider.natives;
pub const run = context.run;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "analysis";
}
