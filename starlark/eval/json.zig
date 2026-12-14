//! The `json` namespace: `json.encode(x)`, `json.decode(x)` (starlark-rust's stdlib/json.rs at the commit
//! starlark/conformance/data/PINS.tsv pins, which encodes and decodes with serde_json) and `json.encode_indent(x, *, prefix, indent)`,
//! which that commit does not have (starlark/README.md, "Deliberate differences from upstream").
//!
//! `json.encode` writes compact JSON (no space anywhere): None, booleans, ints exactly at any size, floats as `ryu` writes them (a NaN
//! or an infinity is `null`, as serde_json writes it), strings with serde_json's escapes (`\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`,
//! `\u00XX` for the other control characters; `/` and non-ASCII as they are); lists, tuples and sets as arrays; dicts as objects in
//! their insertion order (a key is a string, or an int of at most 64 bits, written quoted; any other is `key must be a string`);
//! structs, namespaces and records as objects of their fields in order; an enum value as its string. Anything else fails
//! ``Operation `serde::serialize` not supported on type `function` ``. A container met again inside itself fails
//! ``Cycle detected when serializing value of type `list` to JSON``; containers nested more than `max_depth` deep fail
//! ``Value of type `list` is nested too deeply to serialize to JSON without running out of stack``.
//!
//! `json.decode` reads strict JSON (RFC 8259, as serde_json reads it) with serde_json's error texts and positions. A number without a
//! `.`, an `e` or an `E` is an int, exactly, at any size: past 2^53, and past 64 bits (`json.decode("18446744073709551616")` is that
//! int); any other number is a float, and one too large for a float fails `number out of range`. An object is a dict whose keys are
//! sorted (by their bytes) and whose repeated key keeps its last value, as upstream builds it from a `BTreeMap`. Arrays and objects
//! nest at most `max_decode_depth` deep: deeper fails `recursion limit exceeded`.
//!
//! `json.encode_indent(x, *, prefix="", indent="\t")` writes what `json.encode` writes with each element and member on a line of its
//! own, after `prefix` and one `indent` per level, and a space after each `:` (as Bazel's and starlark-go's `json.encode_indent`).

const std = @import("std");
const Writer = std.Io.Writer;
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const args_mod = @import("args.zig");
const int = @import("int.zig");
const float = @import("float.zig");
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// The deepest `json.encode` nests arrays and objects. Upstream's bound is the room left on its native stack; 10000 levels exceed it.
pub const max_depth = value.max_nesting;

/// The deepest `json.decode` nests arrays and objects (serde_json's recursion limit, 128 with the outermost).
pub const max_decode_depth = 127;

const b_encode: value.Builtin = .{ .name = "json.encode", .call = encodeFn };
const b_decode: value.Builtin = .{ .name = "json.decode", .call = decodeFn };
const b_encode_indent: value.Builtin = .{ .name = "json.encode_indent", .call = encodeIndentFn };

/// The `json` namespace, its members in the order upstream registers them.
pub var namespace: value.Struct = .{
    .names = &.{ "encode", "decode", "encode_indent" },
    .values = &.{ .{ .builtin = &b_encode }, .{ .builtin = &b_decode }, .{ .builtin = &b_encode_indent } },
    .kind = .namespace,
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Encoding.

const Encoder = struct {
    ev: *Eval,
    w: *Writer,
    /// The containers being written, outermost first: one met again is a cycle.
    open: std.ArrayList(usize) = .empty,
    /// Whether a write failed (the writer could not grow): the encoding goes on writing nothing and fails at its end, so that each write
    /// is not a way out of its own.
    failed: bool = false,
    /// For `encode_indent`: the prefix and the indent of each line; null for compact JSON.
    layout: ?struct { prefix: []const u8, indent: []const u8 } = null,

    fn put(e: *Encoder, bytes: []const u8) void {
        e.check(e.w.writeAll(bytes));
    }

    fn check(e: *Encoder, r: Writer.Error!void) void {
        r catch {
            e.failed = true;
        };
    }

    /// A new line at `depth`, with `encode_indent`; nothing in compact JSON.
    fn newline(e: *Encoder, depth: usize) void {
        const l = e.layout orelse return;
        e.put("\n");
        e.put(l.prefix);
        for (0..depth) |_| e.put(l.indent);
    }

    fn colon(e: *Encoder) void {
        e.put(if (e.layout != null) ": " else ":");
    }

    fn value_(e: *Encoder, v: Value, depth: usize) Error!void {
        switch (v) {
            .none => e.put("null"),
            .bool => |b| e.put(if (b) "true" else "false"),
            .int => |i| e.check(int.format(i, e.w)),
            .float => |f| if (std.math.isFinite(f)) e.check(float.writeRyu(e.w, f)) else e.put("null"),
            .string => |s| e.string(s),
            .enum_value => |x| e.string(x.value),
            .tuple => |t| try e.array(v, t, depth),
            .list => |l| try e.array(v, l.items.items, depth),
            .set => try e.array(v, try ops.items(e.ev, v, null), depth),
            .dict => |d| try e.object(v, d.map.keys(), null, d.map.values(), depth),
            .structure => |s| try e.object(v, null, s.names, s.values, depth),
            .record => |r| try e.object(v, null, r.ty.names, r.values, depth),
            .host => |h| if (h.kind.json) |f| try e.value_(try f(e.ev, h.ptr), depth) else return e.ev.fail("Operation `serde::serialize` not supported on type `{}`", &.{.{ .t = v }}),
            else => return e.ev.fail("Operation `serde::serialize` not supported on type `{}`", &.{.{ .t = v }}),
        }
    }

    /// Enters the container `v` at `depth`: a cycle and a depth past `max_depth` are refused.
    fn enter(e: *Encoder, v: Value, depth: usize) Error!void {
        if (depth >= max_depth) return e.ev.fail("Value of type `{}` is nested too deeply to serialize to JSON without running out of stack", &.{.{ .t = v }});
        const address: usize = switch (v) {
            .list => |l| @intFromPtr(l),
            .dict => |d| @intFromPtr(d),
            .structure => |s| @intFromPtr(s),
            .record => |r| @intFromPtr(r),
            // A tuple or a set: neither can hold itself but through a list or a dict, which are checked.
            else => 0,
        };
        if (address != 0) {
            if (std.mem.indexOfScalar(usize, e.open.items, address) != null) return e.ev.fail("Cycle detected when serializing value of type `{}` to JSON", &.{.{ .t = v }});
        }
        try e.open.append(e.ev.arena, address);
    }

    fn array(e: *Encoder, v: Value, xs: []const Value, depth: usize) Error!void {
        try e.enter(v, depth);
        e.put("[");
        for (xs, 0..) |x, i| {
            if (i != 0) e.put(",");
            e.newline(depth + 1);
            try e.value_(x, depth + 1);
        }
        if (xs.len != 0) e.newline(depth);
        e.put("]");
        _ = e.open.pop();
    }

    /// An object of a dict's `keys` or of a struct's or a record's `names`, with `values`.
    fn object(e: *Encoder, v: Value, keys: ?[]const value.Key, names: ?[]const []const u8, values: []const Value, depth: usize) Error!void {
        try e.enter(v, depth);
        e.put("{");
        for (values, 0..) |x, i| {
            if (i != 0) e.put(",");
            e.newline(depth + 1);
            if (keys) |ks| try e.key(ks[i].value) else e.string(names.?[i]);
            e.colon();
            try e.value_(x, depth + 1);
        }
        if (values.len != 0) e.newline(depth);
        e.put("}");
        _ = e.open.pop();
    }

    /// A key of a dict: a string, or an int of at most 64 bits quoted (serde_json's `MapKeySerializer`).
    fn key(e: *Encoder, k: Value) Error!void {
        switch (k) {
            .string => |s| return e.string(s),
            .int => |i| if (int.toI64(i) != null or (int.sign(i) > 0 and fitsU64(i))) {
                e.put("\"");
                e.check(int.format(i, e.w));
                return e.put("\"");
            },
            else => {},
        }
        return e.ev.fail("key must be a string", &.{});
    }

    /// A string as serde_json writes one.
    fn string(e: *Encoder, s: []const u8) void {
        e.put("\"");
        for (s, 0..) |c, i| switch (c) {
            '"' => e.put("\\\""),
            '\\' => e.put("\\\\"),
            0x08 => e.put("\\b"),
            0x0c => e.put("\\f"),
            '\n' => e.put("\\n"),
            '\r' => e.put("\\r"),
            '\t' => e.put("\\t"),
            0...7, 0x0b, 0x0e...0x1f => e.put(&.{ '\\', 'u', '0', '0', '0' + (c >> 4), "0123456789abcdef"[c & 15] }),
            else => e.put(s[i .. i + 1]),
        };
        e.put("\"");
    }
};

fn fitsU64(i: int.Int) bool {
    return switch (i) {
        .small => true,
        .big => |b| b.fits(u64),
    };
}

/// `x` as JSON, compact or (with `layout`) indented.
fn encode(ev: *Eval, x: Value, layout: ?[2][]const u8) Error!Value {
    var out: Writer.Allocating = .init(ev.arena);
    var e: Encoder = .{ .ev = ev, .w = &out.writer };
    if (layout) |l| e.layout = .{ .prefix = l[0], .indent = l[1] };
    try e.value_(x, 0);
    if (e.failed) return ev.oom();
    return .{ .string = out.written() };
}

/// `json.encode(x, /)`.
fn encodeFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_mod.bind(ev, "json.encode", args, &.{.{ .name = "x", .required = true, .positional_only = true }}, &out);
    return encode(ev, out[0].?, null);
}

/// `json.encode_indent(x, /, *, prefix="", indent="\t")`.
fn encodeIndentFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try args_mod.bind(ev, "json.encode_indent", args, &.{
        .{ .name = "x", .required = true, .positional_only = true },
        .{ .name = "prefix", .named_only = true },
        .{ .name = "indent", .named_only = true },
    }, &out);
    var layout: [2][]const u8 = .{ "", "\t" };
    for (out[1..], &layout, [_][]const u8{ "prefix", "indent" }) |o, *l, name| if (o) |v| {
        if (v != .string) return args_mod.wrongType(ev, "json.encode_indent", name, v, "string");
        l.* = v.string;
    };
    return encode(ev, out[0].?, layout);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Decoding.

const Decoder = struct {
    ev: *Eval,
    text: []const u8,
    at: usize = 0,

    /// Fails with serde_json's `message at line L column C`: C counts the bytes of the line up to the one at `at`, that byte
    /// included (up to the end of the text, at its end).
    fn fail(d: *Decoder, message: []const u8, at: usize) Error {
        const end = @min(at + 1, d.text.len);
        const line_start = if (std.mem.lastIndexOfScalar(u8, d.text[0..@min(at, d.text.len)], '\n')) |nl| nl + 1 else 0;
        const line = std.mem.count(u8, d.text[0..line_start], "\n") + 1;
        return d.ev.fail("{} at line {} column {}", &.{ .{ .s = message }, .{ .u = line }, .{ .u = end - line_start } });
    }

    fn skipSpace(d: *Decoder) void {
        while (d.at < d.text.len and std.mem.indexOfScalar(u8, " \t\n\r", d.text[d.at]) != null) d.at += 1;
    }

    fn peek(d: *Decoder) ?u8 {
        return if (d.at < d.text.len) d.text[d.at] else null;
    }

    fn value_(d: *Decoder, depth: usize) Error!Value {
        d.skipSpace();
        const c = d.peek() orelse return d.fail("EOF while parsing a value", d.at);
        switch (c) {
            'n' => return d.literal("null", .none),
            't' => return d.literal("true", Value.true),
            'f' => return d.literal("false", Value.false),
            '"' => return .{ .string = try d.string() },
            '[' => return d.array(depth + 1),
            '{' => return d.object(depth + 1),
            '-', '0'...'9' => return d.number(),
            else => return d.fail("expected value", d.at),
        }
    }

    fn literal(d: *Decoder, word: []const u8, v: Value) Error!Value {
        for (word) |want| {
            const c = d.peek() orelse return d.fail("EOF while parsing a value", d.at);
            if (c != want) return d.fail("expected ident", d.at);
            d.at += 1;
        }
        return v;
    }

    fn recursion(d: *Decoder, depth: usize) Error!void {
        if (depth > max_decode_depth) return d.fail("recursion limit exceeded", d.at);
        d.at += 1;
    }

    fn array(d: *Decoder, depth: usize) Error!Value {
        try d.recursion(depth);
        const l = try ops.newList(d.ev, 0);
        d.skipSpace();
        if (d.peek() == ']') {
            d.at += 1;
            return .{ .list = l };
        }
        while (true) {
            try l.items.append(d.ev.arena, try d.value_(depth));
            d.skipSpace();
            const c = d.peek() orelse return d.fail("EOF while parsing a list", d.at);
            d.at += 1;
            if (c == ']') return .{ .list = l };
            if (c != ',') return d.fail("expected `,` or `]`", d.at - 1);
        }
    }

    const Member = struct { key: []const u8, value: Value };

    fn lessKey(_: void, a: Member, b: Member) bool {
        return std.mem.order(u8, a.key, b.key) == .lt;
    }

    fn object(d: *Decoder, depth: usize) Error!Value {
        try d.recursion(depth);
        var members: std.ArrayList(Member) = .empty;
        d.skipSpace();
        if (d.peek() == '}') {
            d.at += 1;
        } else while (true) {
            d.skipSpace();
            const k = d.peek() orelse return d.fail("EOF while parsing an object", d.at);
            if (k != '"') return d.fail("key must be a string", d.at);
            const name = try d.string();
            d.skipSpace();
            const c = d.peek() orelse return d.fail("EOF while parsing an object", d.at);
            if (c != ':') return d.fail("expected `:`", d.at);
            d.at += 1;
            try members.append(d.ev.arena, .{ .key = name, .value = try d.value_(depth) });
            d.skipSpace();
            const next = d.peek() orelse return d.fail("EOF while parsing an object", d.at);
            d.at += 1;
            if (next == '}') break;
            if (next != ',') return d.fail("expected `,` or `}`", d.at - 1);
        }
        // Sorted by key, a repeated key keeping its last value: the sort is stable, and `put` keeps the place of a key already there.
        std.mem.sort(Member, members.items, {}, lessKey);
        const dict = try ops.newDict(d.ev);
        for (members.items) |m| try dict.put(d.ev, .{ .string = m.key }, m.value);
        return .{ .dict = dict };
    }

    /// A string, from its opening quote: its escapes decoded.
    fn string(d: *Decoder) Error![]const u8 {
        d.at += 1;
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            const c = d.peek() orelse return d.fail("EOF while parsing a string", d.at);
            d.at += 1;
            switch (c) {
                '"' => return out.items,
                '\\' => try d.escape(&out),
                0...0x1f => return d.fail("control character (\\u0000-\\u001F) found while parsing a string", d.at - 1),
                else => try out.append(d.ev.arena, c),
            }
        }
    }

    fn escape(d: *Decoder, out: *std.ArrayList(u8)) Error!void {
        const c = d.peek() orelse return d.fail("EOF while parsing a string", d.at);
        d.at += 1;
        const byte: u8 = switch (c) {
            '"', '\\', '/' => c,
            'b' => 0x08,
            'f' => 0x0c,
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'u' => {
                var cp: u21 = try d.hex4();
                if (cp >= 0xdc00 and cp <= 0xdfff) return d.fail("lone leading surrogate in hex escape", d.at - 1);
                if (cp >= 0xd800 and cp <= 0xdbff) {
                    if (!std.mem.startsWith(u8, d.text[d.at..], "\\u")) return d.fail("unexpected end of hex escape", d.at);
                    d.at += 2;
                    const low = try d.hex4();
                    if (low < 0xdc00 or low > 0xdfff) return d.fail("lone leading surrogate in hex escape", d.at - 1);
                    cp = 0x10000 + ((cp - 0xd800) << 10) + (low - 0xdc00);
                }
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &buf) catch unreachable;
                return out.appendSlice(d.ev.arena, buf[0..n]);
            },
            else => return d.fail("invalid escape", d.at - 1),
        };
        try out.append(d.ev.arena, byte);
    }

    fn hex4(d: *Decoder) Error!u21 {
        var cp: u21 = 0;
        for (0..4) |_| {
            const c = d.peek() orelse return d.fail("EOF while parsing a string", d.at);
            const digit = std.fmt.charToDigit(c, 16) catch return d.fail("invalid escape", d.at);
            cp = cp * 16 + digit;
            d.at += 1;
        }
        return cp;
    }

    fn digits(d: *Decoder) usize {
        const start = d.at;
        while (d.peek()) |c| {
            if (!std.ascii.isDigit(c)) break;
            d.at += 1;
        }
        return d.at - start;
    }

    /// A number: `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`.
    fn number(d: *Decoder) Error!Value {
        const start = d.at;
        if (d.peek() == '-') d.at += 1;
        const first = d.peek() orelse return d.fail("EOF while parsing a value", d.at);
        if (!std.ascii.isDigit(first)) return d.fail("invalid number", d.at);
        if (first == '0') {
            d.at += 1;
            if (d.peek()) |c| if (std.ascii.isDigit(c)) return d.fail("invalid number", d.at);
        } else _ = d.digits();
        var is_float = false;
        if (d.peek() == '.') {
            is_float = true;
            d.at += 1;
            if (d.digits() == 0) return d.fail(if (d.peek() == null) "EOF while parsing a value" else "invalid number", d.at);
        }
        if (d.peek()) |c| if (c == 'e' or c == 'E') {
            is_float = true;
            d.at += 1;
            if (d.peek()) |s| if (s == '+' or s == '-') {
                d.at += 1;
            };
            if (d.digits() == 0) return d.fail(if (d.peek() == null) "EOF while parsing a value" else "invalid number", d.at);
        };
        const text = d.text[start..d.at];
        if (!is_float) return @import("builtins.zig").parseInt(d.ev, text, 10);
        const f = std.fmt.parseFloat(f64, text) catch unreachable;
        // serde_json reads the number on its own, so the column is that of its last byte in it.
        if (std.math.isInf(f)) return d.ev.fail("number out of range at line 1 column {}", &.{.{ .u = text.len }});
        return .{ .float = f };
    }
};

/// `json.decode(x, /)`.
fn decodeFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_mod.bind(ev, "json.decode", args, &.{.{ .name = "x", .required = true, .positional_only = true }}, &out);
    const x = out[0].?;
    if (x != .string) return args_mod.wrongType(ev, "json.decode", "x", x, "string");
    var d: Decoder = .{ .ev = ev, .text = x.string };
    const v = try d.value_(0);
    d.skipSpace();
    if (d.at != d.text.len) return d.fail("trailing characters", d.at);
    return v;
}
