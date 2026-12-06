//! Formatting: `%` (`fmt % args`) and the format of f-strings and `str.format`. The float conversions of `%` (`%e`, `%f`, `%g` and their
//! upper-case forms) are float.zig's.
//!
//! Error texts are starlark-go's where the conformance scripts check them, and starlark-rust's otherwise (starlark/README.md, "The
//! evaluator").

const std = @import("std");
const Writer = std.Io.Writer;
const value = @import("value.zig");
const Value = value.Value;
const int = @import("int.zig");
const interp = @import("interp.zig");
const float = @import("float.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// `fmt % args`: `%s` (str), `%r` (repr), `%d` and `%i` (an int, or a float truncated), `%x`, `%X` and `%o`, and `%%`. `args` is a
/// tuple of the values, or one value that is not a tuple.
pub fn percent(ev: *Eval, fmt: []const u8, args: Value) Error![]const u8 {
    const xs: []const Value = if (args == .tuple) args.tuple else &.{args};
    var out: Writer.Allocating = .init(ev.arena);
    const w = &out.writer;
    var next: usize = 0;
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        if (fmt[i] != '%') {
            w.writeByte(fmt[i]) catch return ev.oom();
            continue;
        }
        i += 1;
        if (i == fmt.len) return ev.fail("incomplete format", &.{});
        const c = fmt[i];
        if (c == '%') {
            w.writeByte('%') catch return ev.oom();
            continue;
        }
        if (next == xs.len) return ev.fail("not enough arguments for format string", &.{});
        const x = xs[next];
        next += 1;
        switch (c) {
            's' => value.writeStr(w, x) catch return ev.oom(),
            'r' => value.writeRepr(w, x, 0) catch return ev.oom(),
            'd', 'i', 'x', 'X', 'o' => {
                const n: int.Int = switch (x) {
                    .int => |n| n,
                    .float => |f| if (std.math.isFinite(f)) try int.fromFloat(ev.arena, f) else return ev.fail("cannot convert float {} to integer", &.{.{ .v = x }}),
                    else => return ev.fail("%{} format requires integer: {}", &.{ .{ .s = fmt[i .. i + 1] }, .{ .t = x } }),
                };
                const text = try intText(ev, n, c);
                w.writeAll(text) catch return ev.oom();
            },
            'e', 'E', 'f', 'F', 'g', 'G' => try float.percent(ev, w, c, x),
            else => return ev.fail("unsupported format character '{}'", &.{.{ .s = fmt[i .. i + 1] }}),
        }
    }
    if (next != xs.len) return ev.fail("not all arguments converted during string formatting", &.{});
    return out.written();
}

/// `n` in decimal (`d`, `i`), hexadecimal (`x`, `X`) or octal (`o`).
fn intText(ev: *Eval, n: int.Int, c: u8) Error![]const u8 {
    var out: Writer.Allocating = .init(ev.arena);
    int.format(n, &out.writer) catch return ev.oom();
    const decimal = out.written();
    if (c == 'd' or c == 'i') return decimal;
    const base: u8 = if (c == 'o') 8 else 16;
    const negative = decimal[0] == '-';
    var big = std.math.big.int.Managed.init(ev.arena) catch return ev.oom();
    big.setString(10, decimal[@intFromBool(negative)..]) catch return ev.oom();
    const digits = big.toString(ev.arena, base, if (c == 'X') .upper else .lower) catch return ev.oom();
    return if (negative) std.mem.concat(ev.arena, u8, &.{ "-", digits }) else digits;
}

/// The f-string `format` (upstream's desugaring: `{}` for each expression, `{!r}` for one with `!r`, `{{` and `}}` for braces) with
/// `args` in its fields. Also `str.format`'s positional fields (str_methods.zig).
pub fn format(ev: *Eval, fmt: []const u8, args: []const Value) Error![]const u8 {
    var out: Writer.Allocating = .init(ev.arena);
    const w = &out.writer;
    var next: usize = 0;
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        const c = fmt[i];
        if (c == '}') {
            if (i + 1 < fmt.len and fmt[i + 1] == '}') i += 1 else return ev.fail("Standalone '}' in format string `{}`", &.{.{ .s = fmt }});
            w.writeByte('}') catch return ev.oom();
            continue;
        }
        if (c != '{') {
            w.writeByte(c) catch return ev.oom();
            continue;
        }
        if (i + 1 < fmt.len and fmt[i + 1] == '{') {
            i += 1;
            w.writeByte('{') catch return ev.oom();
            continue;
        }
        const close = std.mem.indexOfScalarPos(u8, fmt, i, '}') orelse return ev.fail("Unmatched '{' in format string `{}`", &.{.{ .s = fmt }});
        const field = fmt[i + 1 .. close];
        i = close;
        var name = field;
        var conversion: u8 = 's';
        if (std.mem.indexOfScalar(u8, field, '!')) |bang| {
            name = field[0..bang];
            if (field.len != bang + 2 or (field[bang + 1] != 'r' and field[bang + 1] != 's')) return ev.fail("Invalid format string specifier `{}`", &.{.{ .s = field }});
            conversion = field[bang + 1];
        }
        const index = if (name.len == 0) blk: {
            next += 1;
            break :blk next - 1;
        } else std.fmt.parseInt(usize, name, 10) catch return ev.fail("Invalid format string field `{}`", &.{.{ .s = name }});
        if (index >= args.len) return ev.fail("Not enough parameters in format string", &.{});
        const x = args[index];
        (if (conversion == 'r') value.writeRepr(w, x, 0) else value.writeStr(w, x)) catch return ev.oom();
    }
    return out.written();
}
