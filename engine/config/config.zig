//! The `config` module of the build engine (engine/README.md): configuration as Buck2 has it at facebook/buck2 commit
//! 5b3b13d3eacefe325bf971369197e33c5f4b3968 (the commit of the buck2 release of tools/buck2): its configuration rules, a target
//! configured for a platform, `select()` resolved by the most specific match, and a target configured with its dependencies and its
//! execution platform.
//!
//! - data.zig: a configuration (a platform's label and its constraints, or a built-in one), its hash and its name as Buck2 prints them,
//!   and a configured target label;
//! - providers.zig: the providers of configuration and `DefaultInfo` as globals of every file, and what a host gives a package
//!   evaluation (`natives`: those, and engine/select's `select()`);
//! - graph.zig: the target nodes configuration reads, each package evaluated when first asked for;
//! - rules.zig: the configuration rules (`constraint_setting`, `constraint_value`, `config_setting`, `platform`, `configuration_alias`,
//!   `execution_platform`, `execution_platforms`), their providers computed by the engine;
//! - platform.zig: the platform a target is configured for, and the execution platforms;
//! - resolve.zig: a target configured: each `select()` resolved, each sum concatenated;
//! - transition.zig: a transition object, or one a target defines, applied to a configuration: its `impl` called with the platform, the
//!   providers of its `refs` and the target's attributes, what it returns read as one configuration or, split, several, each computed
//!   once per graph;
//! - modifier.zig: configuration modifiers: the configuration constructor of the root package file called for a target a command asks
//!   for and for an exec dep, the modifiers of its package and its own read by Buck2's grammar, and the prelude's modifier natives;
//! - groups.zig: the execution group of a dependency, read from its attribute's type, and the constraints of each group's platform;
//! - configured.zig: a target configured with its dependencies: its compatibility, its execution platform and each named execution group's,
//!   each `exec_dep` and `toolchain_dep` configured for its group's, each target literal of a query a `dep`, the plugins of each kind its
//!   rule uses, its rule's incoming transition and each `transition_dep` and `split_transition_dep`, a transition a target defines
//!   (`TransitionInfo`) given by the host that analyses, and the dependency of each `configured_dep` for its platform's configuration;
//! - plugins.zig: a target's plugin lists: its plugin dependencies and the plugins its dependencies push to it, by kind;
//! - cquery.zig: `cquery` and `ctargets` over a tree, configured targets printed as `buck2 cquery` and `buck2 ctargets` print them.

pub const data = @import("data.zig");
pub const providers = @import("providers.zig");
pub const graph = @import("graph.zig");
pub const rules = @import("rules.zig");
pub const platform = @import("platform.zig");
pub const resolve = @import("resolve.zig");
pub const transition = @import("transition.zig");
pub const modifier = @import("modifier.zig");
pub const groups = @import("groups.zig");
pub const configured = @import("configured.zig");
pub const plugins = @import("plugins.zig");
pub const cquery = @import("cquery.zig");

pub const Configuration = data.Configuration;
pub const Constraint = data.Constraint;
pub const Graph = graph.Graph;
pub const configure = resolve.configure;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "config";
}
