//! The `select` module of the build engine (engine/README.md): `select()` values, building and adding them, and their coercion at any
//! depth of an attribute, as Buck2 has them at facebook/buck2 commit 5b3b13d3eacefe325bf971369197e33c5f4b3968
//! (app/buck2_interpreter_for_build/src/interpreter/selector.rs, app/buck2_interpreter_for_build/src/attrs/coerce/coerced_attr.rs and
//! app/buck2_node/src/attrs/coerced/select.rs), with Buck2's texts.
//!
//! - value.zig: the values `select()`, `select_fail()` and `select_incompatible()` make, host values of the interpreter, and `+` between
//!   a select and any value.
//! - functions.zig: the globals `select`, `select_fail`, `select_incompatible`, `select_map` and `select_test`.
//! - coerce.zig: the coercion of a select to an attribute's type (`selector`), each branch coerced to the type, and of a sum to a
//!   `concat`.
//! - json.zig: a coerced value, a select's above all, as Buck2 writes it in the JSON of a target node.
//!
//! A host gives a file the globals (`predeclared`, beside engine/attrs's `attrs`), and every coercion of an attribute the selector
//! (`selector`: `attrs.coerce.Ctx.selector` for a target's values, `attrs.Env.selector` for an attribute's default). Picking the branch
//! of a select for a platform is engine/config's. The prelude's `selects.bzl` (`selects.apply`, `selects.tie_n`, `selects.apply_n`,
//! `selects.is_select`) needs nothing more: it is Starlark over `select_map`, `partial` and `type`.

const std = @import("std");
const eval = @import("starlark_eval");

pub const value = @import("value.zig");
pub const functions = @import("functions.zig");
pub const coerce = @import("coerce.zig");
pub const json = @import("json.zig");

pub const Selector = value.Selector;
pub const selector = coerce.selector;

/// The globals as the names a file of the build engine predeclares (sorted by name), made in `a`.
pub fn predeclared(a: std.mem.Allocator) std.mem.Allocator.Error!eval.resolve.Predeclared {
    const vs = try a.alloc(eval.value.Value, functions.globals.len);
    for (vs, &functions.globals) |*v, *g| v.* = .{ .builtin = g };
    return .{ .names = &functions.names, .values = vs };
}
