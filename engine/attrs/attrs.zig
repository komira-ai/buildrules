//! The `attrs` module of the build engine (engine/README.md): the `attrs.*` constructors of the attributes of the value kinds and the
//! dependency kinds, and the coercion of a literal value to an attribute's type, as Buck2 has them at facebook/buck2 commit
//! 5b3b13d3eacefe325bf971369197e33c5f4b3968 (app/buck2_interpreter_for_build/src/attrs and app/buck2_node/src/attrs), with Buck2's texts.
//!
//! - types.zig: the attribute types (`AttrType`) and the attributes (`Attr`), values of the interpreter whose `repr` is Buck2's.
//! - namespace.zig: the `attrs` namespace a `.bzl` file sees (`predeclared`), and its constructors.
//! - coerce.zig: `coerce`, a Starlark value to a node value of a type, and `coerceAttribute`, a target's value for one attribute; a
//!   refusal as the chain of Buck2's messages.
//! - deps.zig: the coercion of the dependency kinds (`dep`, `exec_dep`, `toolchain_dep`, `transition_dep`, `configured_dep`, `source`, `label`, `arg`,
//!   `query`, `plugin_dep`): a label parsed by engine/labels where the value is read (`Labels`), a source checked against the package's
//!   tree (`Package`), each path the check reads read once and through that tree, and a query parsed (engine/query_syntax) with its target
//!   literals read as labels.
//! - reprint.zig: the value of `attrs.query()` and of a query macro, the reprint of the parsed query with its literals as spans of it.
//! - macros.zig: the value of `attrs.arg`, a string read into its literals and macros (`$(location ...)`, `$(exe ...)`, a user's
//!   placeholder, ...) with Buck2's parser, its texts and its refusals.
//! - exec_group.zig: `exec_group()`, `DefaultExecGroup` and the values of type `ExecGroup`, which the `exec_group` of `attrs.exec_dep`,
//!   `attrs.toolchain_dep` and `attrs.arg`, and `attrs.exec_compatible_with`, take.
//! - transition.zig: the transition object `transition()` makes, which `attrs.transition_dep`, `attrs.split_transition_dep` and a
//!   rule's `cfg` take.
//! - node_value.zig: the node value (`NodeValue`): a coerced value that never changes, its equality and hash, Buck2's text of it and its
//!   canonical text.

pub const types = @import("types.zig");
pub const namespace = @import("namespace.zig");
pub const coerce = @import("coerce.zig");
pub const node_value = @import("node_value.zig");
pub const deps = @import("deps.zig");
pub const macros = @import("macros.zig");
pub const transition = @import("transition.zig");
pub const exec_group = @import("exec_group.zig");

pub const AttrType = types.AttrType;
pub const Attr = types.Attr;
pub const NodeValue = node_value.NodeValue;
pub const Labels = deps.Labels;
pub const Package = deps.Package;
pub const Env = namespace.Env;

const eval = @import("starlark_eval");

/// A coercion's refusal as the error of the Starlark call that coerced: the text of its chain (coerce.zig, `Failure.write`). An error of
/// the interpreter stays as it is, and no memory is the evaluation's (`Eval.oom`: the memory limit when the budget refused).
pub fn raise(ctx: *coerce.Ctx, e: coerce.Error) eval.interp.Error {
    const ev = ctx.ev;
    if (e == error.Coerce) return ev.fail("{}", &.{.{ .s = ctx.text() catch return ev.oom() }});
    if (e == error.OutOfMemory) return ev.oom();
    return @errorCast(e);
}
