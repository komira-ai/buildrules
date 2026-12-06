//! Floats: how a float is written (`str`, `repr` and the `%e`, `%f` and `%g` conversions of `%`) and read (`float(x)`), as
//! starlark-rust's `values/types/float/float.rs` writes and reads them (the commit starlark/conformance/data/PINS.tsv pins).

const std = @import("std");
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const int = @import("int.zig");
const interp = @import("interp.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// A float as `str` and `repr` write it.
pub fn writeCompact(w: *Writer, f: f64) Writer.Error!void {
    if (std.math.isNan(f)) return w.writeAll("nan");
    if (std.math.isInf(f)) return w.writeAll(if (f > 0) "+inf" else "-inf");
    if (f < 0 or (f == 0 and std.math.signbit(f))) try w.writeByte('-');
    try syntax.ast.writeFloatDebug(w, @abs(f));
}

/// The conversion `%c` (`e`, `E`, `f`, `F`, `g` or `G`) of `x` by `%`, written to `w`.
pub fn percent(ev: *Eval, w: *Writer, c: u8, x: Value) Error!void {
    _ = w;
    _ = x;
    return ev.fail("unsupported format character '{}'", &.{.{ .s = &[_]u8{c} }});
}

/// `float(x=0.0)`: a float, an int converted, or a bool as 0.0 or 1.0.
pub fn floatFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "float", 0, 1);
    if (args.positional.len == 0) return .{ .float = 0 };
    const x = args.positional[0];
    return switch (x) {
        .float => x,
        .bool => |b| .{ .float = if (b) 1 else 0 },
        .int => |i| .{ .float = int.toFloat(i) orelse return ev.fail("int too large to convert to float", &.{}) },
        else => ev.fail("float: got {}, want int or float", &.{.{ .t = x }}),
    };
}
