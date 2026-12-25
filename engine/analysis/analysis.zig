//! The `analysis` module of the build engine (engine/README.md): the analysis of one configured target as Buck2 has it at facebook/buck2
//! commit 5b3b13d3eacefe325bf971369197e33c5f4b3968 (the commit of the buck2 release of tools/buck2): its rule's implementation called
//! with `ctx`, and the providers it returns.
//!
//! - provider.zig: `provider()`, `provider_field()`, the provider types they make and their instances, and what a host gives a
//!   package evaluation whose rules are analysed (`natives`);
//! - builtin.zig: the builtin providers of Buck2 as provider types, each with Buck2's parameters, fields, types and checks; the
//!   providers themselves are in build_info.zig (`DefaultInfo`, `RunInfo`, ...), test_info.zig (`ExternalRunnerTestInfo`) and
//!   config_info.zig (`ConfigurationInfo`, ...);
//! - typing.zig: the types of their parameters, written as Buck2 writes them, and the names of Buck2's types a type annotation writes;
//! - cmd_args.zig: `cmd_args`, a command line: its options, methods and refusals, and what it reads and writes;
//! - collection.zig: the collection of providers an implementation returns, its sub-targets, and a dependency as an implementation
//!   sees it;
//! - label.zig: the labels an implementation reads (`ctx.label`, `dep.label`, an `attrs.label` value, `ConstraintValueInfo.label`);
//! - artifact.zig: artifacts (a source file, a declared output, a projection of one) and the output artifact `as_output()` gives;
//! - outputs.zig: the outputs one analysis declares (`ctx.actions.declare_output`), each path claimed once and each bound by the end;
//! - out_path.zig: the paths of artifacts, Buck2's check of a path, and the path of an output below the project's root
//!   (docs/output-paths.md);
//! - macros.zig: an `attrs.arg` value resolved, each of its macros from the providers of the target it names: a
//!   `ResolvedStringWithMacros`, the query macros from the result of the query `Inputs.queries` evaluates (context.zig);
//! - render.zig: a command line made into what an action runs: its argument list, environment, and sorted inputs, outputs and
//!   hidden inputs;
//! - tag.zig: artifact tags (`ctx.actions.artifact_tag()`) and the values they tag;
//! - storable.zig: whether a provider holds only what a store can keep;
//! - context.zig: `ctx`, where an analysis reads its dependencies' providers (`DepProviders`), and one analysis run (`run`).

pub const build_info = @import("build_info.zig");
pub const builtin = @import("builtin.zig");
pub const cmd_args = @import("cmd_args.zig");
pub const config_info = @import("config_info.zig");
pub const provider = @import("provider.zig");
pub const test_info = @import("test_info.zig");
pub const typing = @import("typing.zig");
pub const collection = @import("collection.zig");
pub const label = @import("label.zig");
pub const storable = @import("storable.zig");
pub const context = @import("context.zig");
pub const artifact = @import("artifact.zig");
pub const outputs = @import("outputs.zig");
pub const out_path = @import("out_path.zig");
pub const render = @import("render.zig");
pub const macros = @import("macros.zig");
pub const tag = @import("tag.zig");

pub const Provider = provider.Provider;
pub const Instance = provider.Instance;
pub const Collection = collection.Collection;
pub const DepProviders = context.DepProviders;
pub const Inputs = context.Inputs;
pub const Failure = context.Failure;
pub const Finish = context.Finish;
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
