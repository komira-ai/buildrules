//! Formatting: `%` (`fmt % args`) and the format of f-strings and `str.format` (starlark-rust's `values/types/string/dot_format.rs` over the
//! parser of `starlark_syntax/src/dot_format_parser.rs`). The float conversions of `%` (`%e`, `%f`, `%g` and their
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
                    .float => |f| if (std.math.isNan(f))
                        return ev.fail("cannot convert float NaN to integer", &.{})
                    else if (std.math.isInf(f))
                        return ev.fail("cannot convert float infinity to integer", &.{})
                    else
                        try int.fromFloat(ev.arena, f),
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
/// `args` in its fields.
pub fn format(ev: *Eval, fmt: []const u8, args: []const Value) Error![]const u8 {
    return formatNamed(ev, fmt, args, &.{});
}

/// How a field is written: `str` or `repr` of its value.
const Conversion = enum { str, repr };

/// A token of a format string: text to copy, a doubled brace (`{{` or `}}`, the one brace it stands for), or a field.
const Token = union(enum) {
    text: []const u8,
    brace: u8,
    field: struct { name: []const u8, conversion: Conversion },
};

/// The next token of `fmt` from `pos` (moved past it), or null at its end; upstream's `FormatParser::next`. The errors name the whole
/// format string.
fn nextToken(ev: *Eval, fmt: []const u8, pos: *usize) Error!?Token {
    const rest = fmt[pos.*..];
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const c = rest[i];
        if ((c == '{' or c == '}') and i != 0) {
            pos.* += i;
            return .{ .text = rest[0..i] };
        }
        if (c == '}') {
            if (!std.mem.startsWith(u8, rest, "}}")) return ev.fail("Standalone '}' in format string `{}`", &.{.{ .s = fmt }});
            pos.* += 2;
            return .{ .brace = '}' };
        }
        if (c == '{') return try fieldToken(ev, fmt, pos);
    }
    if (i == 0) return null;
    pos.* += i;
    return .{ .text = rest };
}

/// The token that starts with the `{` at `pos`: a field, or the escape `{{`.
fn fieldToken(ev: *Eval, fmt: []const u8, pos: *usize) Error!Token {
    const rest = fmt[pos.*..];
    var i: usize = 1;
    while (i < rest.len) : (i += 1) {
        switch (rest[i]) {
            '}' => {
                pos.* += i + 1;
                return .{ .field = .{ .name = rest[1..i], .conversion = .str } };
            },
            '!' => {
                const after = rest[i + 1 ..];
                const conversion: Conversion = if (std.mem.startsWith(u8, after, "r"))
                    .repr
                else if (std.mem.startsWith(u8, after, "s"))
                    .str
                else if (std.mem.startsWith(u8, after, "}"))
                    return ev.fail("Missing conversion character in format string `{}`", &.{.{ .s = fmt }})
                else
                    return ev.fail("Invalid conversion in format string `{}`", &.{.{ .s = fmt }});
                if (!std.mem.startsWith(u8, after[1..], "}")) break;
                pos.* += i + 3;
                return .{ .field = .{ .name = rest[1..i], .conversion = conversion } };
            },
            '{' => {
                if (i != 1) break;
                pos.* += 2;
                return .{ .brace = '{' };
            },
            else => {},
        }
    }
    return ev.fail("Unmatched '{' in format string `{}`", &.{.{ .s = fmt }});
}

/// How the fields of a format string pick their values: all in order (`{}`) or all by index (`{0}`), never both.
const Fields = struct {
    args: []const Value,
    named: []const value.Named,
    next: usize = 0,
    by_order: bool = false,
    by_index: bool = false,

    const mixed = "Cannot mix manual field specification and automatic field numbering in format string";

    fn ordered(f: *Fields, ev: *Eval) Error!Value {
        if (f.by_index) return ev.fail(mixed, &.{});
        f.by_order = true;
        if (f.next == f.args.len) return ev.fail("Not enough parameters in format string", &.{});
        f.next += 1;
        return f.args[f.next - 1];
    }

    fn indexed(f: *Fields, ev: *Eval, index: usize) Error!Value {
        if (f.by_order) return ev.fail(mixed, &.{});
        f.by_index = true;
        if (index >= f.args.len) return ev.fail("Index `{}` is out of bound", &.{.{ .n = @as(i32, @bitCast(@as(u32, @truncate(index)))) }});
        return f.args[index];
    }

    /// The value of the field `name` (what stands between `{` and `!` or `}`): empty, digits or a keyword argument.
    fn lookup(f: *Fields, ev: *Eval, name: []const u8) Error!Value {
        if (name.len == 0) return f.ordered(ev);
        if (for (name) |c| {
            if (!std.ascii.isDigit(c)) break false;
        } else true) {
            const index = std.fmt.parseInt(usize, name, 10) catch
                return ev.fail("Error parsing `{}` as a format string index: number too large to fit in target type", &.{.{ .s = name }});
            return f.indexed(ev, index);
        }
        if (std.mem.indexOfAny(u8, name, ".,[]")) |at| {
            return ev.fail("Invalid character '{}' inside replacement field", &.{.{ .s = name[at .. at + 1] }});
        }
        for (f.named) |n| if (std.mem.eql(u8, n.name, name)) return n.value;
        return ev.fail("Key `{}` was not found", &.{.{ .s = name }});
    }
};

/// `str.format`: `fmt` with its fields (`{}`, `{0}`, `{name}`, each with `!r` or `!s`) taken from the positional arguments `args` and the
/// keyword arguments `named`; `{{` and `}}` are braces.
pub fn formatNamed(ev: *Eval, fmt: []const u8, args: []const Value, named: []const value.Named) Error![]const u8 {
    var out: Writer.Allocating = .init(ev.arena);
    const w = &out.writer;
    var fields: Fields = .{ .args = args, .named = named };
    var pos: usize = 0;
    while (try nextToken(ev, fmt, &pos)) |token| switch (token) {
        .text => |t| w.writeAll(t) catch return ev.oom(),
        .brace => |b| w.writeByte(b) catch return ev.oom(),
        .field => |f| {
            const x = try fields.lookup(ev, f.name);
            (switch (f.conversion) {
                .str => value.writeStr(w, x),
                .repr => value.writeRepr(w, x, 0),
            }) catch return ev.oom();
        },
    };
    return out.written();
}
