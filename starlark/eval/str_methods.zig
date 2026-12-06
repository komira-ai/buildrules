//! The methods of strings (`"abc".upper()`), as starlark-rust's `values/types/string/methods.rs` has them (the commit
//! starlark/conformance/data/PINS.tsv pins).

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
const format = @import("format.zig");

/// The methods, sorted by name.
pub const table = [_]Method{
    method("count", strCount),
    method("elems", strElems),
    method("format", strFormat),
    method("splitlines", strSplitlines),
    method("upper", strUpper),
};

/// `str.count(sub)`: how many times `sub` occurs in the string without overlapping.
fn strCount(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "count", 1, 1);
    const sub = args.positional[0];
    if (sub != .string) return ev.fail("count: for parameter sub: got {}, want string", &.{.{ .t = sub }});
    const s = self.?.string;
    if (sub.string.len == 0) return Value.of(@intCast(syntax.token.charCount(s) + 1));
    return Value.of(@intCast(std.mem.count(u8, s, sub.string)));
}

/// `str.elems()`: the string's characters, each a string of one.
fn strElems(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "elems", 0, 0);
    const s = self.?.string;
    const out = try ev.arena.alloc(Value, syntax.token.charCount(s));
    var at: usize = 0;
    for (out) |*o| {
        const n = syntax.token.charLen(s[at..]);
        o.* = .{ .string = s[at .. at + n] };
        at += n;
    }
    return .{ .tuple = out };
}

/// `str.format(*args)`: the positional fields (`{}`, `{0}`, with `!r` or `!s`).
fn strFormat(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.noNamed(ev, "format");
    return .{ .string = try format.format(ev, self.?.string, args.positional) };
}

/// `str.splitlines(keepends=False)`: the lines, split at `\n`, `\r\n` and `\r`, with their line ends when `keepends` is true. `keepends`
/// must be a bool, not any value with a truth (bool.star).
fn strSplitlines(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var keepends: Value = Value.false;
    if (args.positional.len > 1) return ev.fail("splitlines: got {} arguments, want at most 1", &.{.{ .u = args.positional.len }});
    if (args.positional.len == 1) keepends = args.positional[0];
    for (args.named) |n| {
        if (!std.mem.eql(u8, n.name, "keepends") or args.positional.len == 1) return ev.fail("splitlines: unexpected keyword argument \"{}\"", &.{.{ .s = n.name }});
        keepends = n.value;
    }
    if (keepends != .bool) return ev.fail("splitlines: for parameter keepends: got {}, want bool", &.{.{ .t = keepends }});
    const s = self.?.string;
    const l = try ops.newList(ev, 0);
    var start: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c != '\n' and c != '\r') {
            i += 1;
            continue;
        }
        const end = i;
        i += if (c == '\r' and i + 1 < s.len and s[i + 1] == '\n') 2 else 1;
        try l.items.append(ev.arena, .{ .string = s[start..if (keepends.bool) i else end] });
        start = i;
    }
    if (start < s.len) try l.items.append(ev.arena, .{ .string = s[start..] });
    return .{ .list = l };
}

/// `str.upper()`: ASCII letters in upper case; every other character as it is.
fn strUpper(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "upper", 0, 0);
    const s = self.?.string;
    const out = try ev.arena.alloc(u8, s.len);
    for (s, out) |c, *o| o.* = std.ascii.toUpper(c);
    return .{ .string = out };
}
