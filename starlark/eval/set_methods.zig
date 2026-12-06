//! Sets: their methods (`set().add(x)`) and their operators (`|`, `&`, `^`, `-`), as starlark-rust's `values/types/set/value.rs` has
//! them (the commit starlark/conformance/data/PINS.tsv pins).

const std = @import("std");
const syntax = @import("starlark_syntax");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const args_ = @import("args.zig");
const methods = @import("methods.zig");
const Eval = interp.Eval;
const Error = interp.Error;
const Method = methods.Method;
const method = methods.method;
const ast = syntax.ast;

/// The methods, sorted by name.
pub const table = [_]Method{};

/// `lhs op rhs` for a set `lhs`; null for an operator sets do not have with `rhs` (ops.zig then refuses it).
pub fn binary(ev: *Eval, op: ast.BinOp, lhs: *value.Set, rhs: Value) Error!?Value {
    _ = ev;
    _ = op;
    _ = lhs;
    _ = rhs;
    return null;
}
