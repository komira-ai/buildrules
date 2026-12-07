//! The arguments of a call to a builtin bound to its parameters: by position, by name, or either, as starlark-rust's `#[starlark(...)]`
//! parameters take them. The errors are the ones the builtins of this package share:
//!
//! - `<f>: got N arguments, want at most M`: more positional arguments than parameters that take one;
//! - `<f>: unexpected keyword argument "x"`: a name that no parameter taking names has;
//! - `<f>: got multiple values for parameter "x"`: a parameter given both by position and by name;
//! - `<f>: missing argument for x`: a required parameter not given;
//! - `<f>: for parameter x: got T, want W`: an argument of the wrong type (`wrongType`);
//! - `Integer value is too big to fit in i32: N`: an int argument past 32 bits where upstream takes an `i32` (`int32`).

const std = @import("std");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const int = @import("int.zig");
const interp = @import("interp.zig");
const Eval = interp.Eval;
const Error = interp.Error;

pub const Param = struct {
    name: []const u8,
    /// The call must give it.
    required: bool = false,
    /// It is given only by position (upstream's `require = pos`).
    positional_only: bool = false,
    /// It is given only by name (upstream's `require = named`); the positional arguments skip it.
    named_only: bool = false,
};

/// Binds `args` to `params`: `out[i]` is the argument of `params[i]`, or null when the call did not give it. `func` names the builtin in
/// the errors.
pub fn bind(ev: *Eval, func: []const u8, args: Args, params: []const Param, out: []?Value) Error!void {
    @memset(out, null);
    var i: usize = 0;
    for (args.positional) |v| {
        while (i < params.len and params[i].named_only) i += 1;
        if (i == params.len) return ev.fail("{}: got {} arguments, want at most {}", &.{ .{ .s = func }, .{ .u = args.positional.len }, .{ .u = positionalCount(params) } });
        out[i] = v;
        i += 1;
    }
    for (args.named) |n| {
        const k = for (params, 0..) |p, k| {
            if (!p.positional_only and std.mem.eql(u8, p.name, n.name)) break k;
        } else return ev.fail("{}: unexpected keyword argument \"{}\"", &.{ .{ .s = func }, .{ .s = n.name } });
        if (out[k] != null) return ev.fail("{}: got multiple values for parameter \"{}\"", &.{ .{ .s = func }, .{ .s = n.name } });
        out[k] = n.value;
    }
    for (params, out) |p, o| {
        if (p.required and o == null) return ev.fail("{}: missing argument for {}", &.{ .{ .s = func }, .{ .s = p.name } });
    }
}

fn positionalCount(params: []const Param) usize {
    var n: usize = 0;
    for (params) |p| n += @intFromBool(!p.named_only);
    return n;
}

/// The error of an argument `v` of the parameter `param` of `func` that is not a `want`.
pub fn wrongType(ev: *Eval, func: []const u8, param: []const u8, v: Value, want: []const u8) Error {
    return ev.fail("{}: for parameter {}: got {}, want {}", &.{ .{ .s = func }, .{ .s = param }, .{ .t = v }, .{ .s = want } });
}

/// The int `v` of the parameter `param` of `func` as upstream's `i32` parameters take it: anything but an int is a wrong type (`want`
/// names what the parameter takes), an int past 32 bits is upstream's `Integer value is too big to fit in i32: N`.
pub fn int32(ev: *Eval, func: []const u8, param: []const u8, v: Value, want: []const u8) Error!i32 {
    if (v != .int) return wrongType(ev, func, param, v, want);
    const n = int.toI64(v.int) orelse std.math.maxInt(i64);
    return std.math.cast(i32, n) orelse ev.fail("Integer value is too big to fit in i32: {}", &.{.{ .v = v }});
}
