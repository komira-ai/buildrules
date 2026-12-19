//! The bytes `ctx.actions.write_json` writes, as Buck2 writes them (app/buck2_build_api/src/actions/impls/json.rs, serialized by
//! serde_json 1.0.154, at the commit analysis.zig names).
//!
//! Compact: no space anywhere. Pretty: each element and member on a line of its own, two spaces of indent for each level, `": "` between
//! a key and its value, an empty list `[]` and an empty object `{}`, and a newline after the whole (Buck2 adds it: pretty JSON is for
//! people). A string is written with serde_json's escapes: `\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`, and `\u00xx` (lower-case hex)
//! for each other byte below 0x20; DEL, `/` and every byte past ASCII as they are.
//!
//! Each value, tried in Buck2's order (its `JsonUnpack`):
//!
//! | value | JSON |
//! |---|---|
//! | None, a bool, a string | `null`, `true`/`false`, the string |
//! | an int | the int; past 64 bits refused (``Integer value is too big to fit in i64: <int>``) |
//! | a list, a tuple | an array |
//! | a dict | an object, in the dict's order |
//! | a struct, a record, a provider instance | an object of its fields, in order |
//! | an enum value | its value |
//! | a `TargetLabel`, a `Label`, a `CellPath` | its text (a `Label` with its configuration) |
//! | an artifact, an output artifact | its path, as a command line writes it (`./name` for a path of one part), or absolute |
//! | a command-line argument (`cmd_args`, `RunInfo`, `WriteJsonCliArgs`, a `TaggedCommandLine`, ...) | the array of its arguments; one string, the arguments joined, for a `cmd_args` with a `delimiter` |
//! | a `TaggedValue` (analysis/tag.zig) | the value it tags, written in its place |
//! | anything else (a float, a set, a function, another label type, ...) | refused: ``Expected `<typing.json_text>`, but got `<value>` `` |
//!
//! A key of an object goes through serde_json's key writer: a string, and any value written as a string (a label, an artifact, an enum
//! value of strings, a joined `cmd_args`), as it is; an int or a bool quoted (`"1"`, `"true"`); None, an array or an object refused
//! (``key must be a string``).
//!
//! The content is written once its analysis is done (actions.zig), every output then bound; a refusal is Buck2's, under its context:
//! ``Error converting to JSON for `write_json` `` then ``\n\nCaused by:\n    `` and the refusal. A value nested more than `max_nesting`
//! deep (a list made to hold itself after `write_json` took it; the walk at the call refuses one that already does) is refused
//! (``write_json: the content is nested more than <n> deep``).

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = analysis.Artifact;
const OutputArtifact = analysis.OutputArtifact;

/// How a JSON file is written.
pub const Layout = struct {
    pretty: bool = false,
    /// Each path below this absolute root (`absolute = True`); null: relative to the project's root.
    root: ?[]const u8 = null,
};

/// The bytes of `v` as JSON, made in `ev.arena`, its paths through `r`; a refusal under Buck2's context (see the file comment).
pub fn write(ev: *Eval, v: Value, r: analysis.Resolver, layout: Layout) Error![]const u8 {
    // Measured, then written into a buffer of that length: the same walk twice, over values that do not change in between.
    var measure: Json = .{ .ev = ev, .r = r, .layout = layout };
    measure.value(v, 0) catch |e| {
        if (e != error.Starlark) return e;
        return ev.fail("Error converting to JSON for `write_json`\n\nCaused by:\n    {}", &.{.{ .s = ev.failure.message }});
    };
    var j: Json = .{ .ev = ev, .r = r, .layout = layout, .out = try ev.arena.alloc(u8, measure.len + @intFromBool(layout.pretty)) };
    try j.value(v, 0);
    if (layout.pretty) j.put("\n");
    return j.out;
}

const Json = struct {
    ev: *Eval,
    r: analysis.Resolver,
    layout: Layout,
    /// Where the bytes go; empty while measuring.
    out: []u8 = &.{},
    len: usize = 0,

    fn put(j: *Json, s: []const u8) void {
        if (j.out.len != 0) @memcpy(j.out[j.len..][0..s.len], s);
        j.len += s.len;
    }

    fn value(j: *Json, v: Value, depth: usize) Error!void {
        const ev = j.ev;
        if (depth == eval.value.max_nesting) return ev.fail("write_json: the content is nested more than {} deep", &.{.{ .u = eval.value.max_nesting }});
        if (!analysis.typing.isJson(v)) return refuse(ev, v);
        switch (v) {
            .none => return j.put("null"),
            .bool => |b| return j.put(if (b) "true" else "false"),
            .int => return j.put(try int(ev, v)),
            .string => |s| return j.string(s),
            .list => |l| return j.array(l.items.items, depth),
            .tuple => |xs| return j.array(xs, depth),
            .dict => |d| {
                j.open("{");
                for (d.map.keys(), d.map.values(), 0..) |k, x, i| {
                    j.member(i, depth);
                    try j.key(k.value);
                    j.colon();
                    try j.value(x, depth + 1);
                }
                return j.close("}", d.map.count(), depth);
            },
            .structure => |s| return j.object(s.names, s.values, depth),
            .record => |r| return j.object(r.ty.names, r.values, depth),
            .enum_value => |e| return j.string(e.value),
            .host => {
                if (try j.text(v)) |s| return j.string(s);
                if (try j.line(v)) |items| return j.array(items, depth);
                // A transitive set's json projection: the list of its projected values.
                if (analysis.cmd_args.Projection.fromJsonValue(v)) |p| return j.array(try p.values(p, ev), depth);
                // A `TaggedValue` (a `TaggedCommandLine` is a command line, above): the value it tags.
                if (analysis.tag.Tagged.fromValue(v)) |t| return j.value(t.inner, depth);
                const i = analysis.provider.Instance.fromValue(v).?;
                const names = try ev.arena.alloc([]const u8, i.provider.fields.len);
                for (i.provider.fields, names) |f, *n| n.* = f.name;
                return j.object(names, i.values, depth);
            },
            // `isJson` took no other.
            else => unreachable,
        }
    }

    /// The string a host value is written as: a label's, a cell path's or an artifact's text, or a `cmd_args` with a delimiter, joined;
    /// null for any other.
    fn text(j: *Json, v: Value) Error!?[]const u8 {
        const ev = j.ev;
        // `isJson` takes a `Label` and a `TargetLabel` of the label types.
        if (analysis.label.Label.fromValue(v)) |l| return l.text;
        if (analysis.label.CellPath.fromValue(v)) |c| return c.text;
        // An artifact or an output artifact: every output is bound by the time the content is written.
        const artifact = if (OutputArtifact.fromValue(v)) |o| o.artifact else Artifact.fromValue(v);
        if (artifact) |x| return try analysis.render.pathText(ev.arena, try j.r.artifact(j.r.ctx, ev.arena, try analysis.artifact.expanded(ev, x)), j.layout.root);
        const c = analysis.CmdArgs.fromValue(v) orelse return null;
        const o = c.options orelse return null;
        if (o.delimiter == null) return null;
        return try std.mem.concat(ev.arena, u8, try analysis.render.argv(ev, v, j.r, j.layout.root));
    }

    /// The arguments of a command-line argument that is not a string (`text` took those it writes as one), or null.
    fn line(j: *Json, v: Value) Error!?[]const Value {
        if (!analysis.typing.isArg(v)) return null;
        const items = try analysis.render.argv(j.ev, v, j.r, j.layout.root);
        const out = try j.ev.arena.alloc(Value, items.len);
        for (items, out) |s, *x| x.* = .{ .string = s };
        return out;
    }

    /// An object key (serde_json's `MapKeySerializer`).
    fn key(j: *Json, k: Value) Error!void {
        const ev = j.ev;
        switch (k) {
            .string => |s| return j.string(s),
            .int => return j.string(try int(ev, k)),
            .bool => |b| return j.string(if (b) "true" else "false"),
            .enum_value => |e| return j.string(e.value),
            .host => if (analysis.typing.isJson(k)) if (try j.text(k)) |s| return j.string(s),
            else => {},
        }
        // A value Buck2 cannot write at all is refused as such, before its shape is.
        if (!analysis.typing.isJson(k)) return refuse(ev, k);
        return ev.fail("key must be a string", &.{});
    }

    fn array(j: *Json, xs: []const Value, depth: usize) Error!void {
        j.open("[");
        for (xs, 0..) |x, i| {
            j.member(i, depth);
            try j.value(x, depth + 1);
        }
        return j.close("]", xs.len, depth);
    }

    fn object(j: *Json, names: []const []const u8, values: []const Value, depth: usize) Error!void {
        j.open("{");
        for (names, values, 0..) |n, x, i| {
            j.member(i, depth);
            j.string(n);
            j.colon();
            try j.value(x, depth + 1);
        }
        return j.close("}", names.len, depth);
    }

    fn open(j: *Json, bracket: []const u8) void {
        return j.put(bracket);
    }

    /// What comes before the member `i` of a container at `depth`: a comma after the first; pretty, a newline and the indent.
    fn member(j: *Json, i: usize, depth: usize) void {
        if (i != 0) j.put(",");
        if (j.layout.pretty) j.newline(depth + 1);
    }

    fn colon(j: *Json) void {
        return j.put(if (j.layout.pretty) ": " else ":");
    }

    /// The end of a container at `depth` that had `n` members: pretty, a non-empty one ends on a line of its own.
    fn close(j: *Json, bracket: []const u8, n: usize, depth: usize) void {
        if (j.layout.pretty and n != 0) j.newline(depth);
        return j.put(bracket);
    }

    fn newline(j: *Json, depth: usize) void {
        j.put("\n");
        for (0..depth) |_| j.put("  ");
    }

    /// A string as serde_json writes one.
    fn string(j: *Json, s: []const u8) void {
        j.put("\"");
        for (s, 0..) |c, i| switch (c) {
            '"' => j.put("\\\""),
            '\\' => j.put("\\\\"),
            0x08 => j.put("\\b"),
            0x0c => j.put("\\f"),
            '\n' => j.put("\\n"),
            '\r' => j.put("\\r"),
            '\t' => j.put("\\t"),
            0...7, 0x0b, 0x0e...0x1f => j.put(&.{ '\\', 'u', '0', '0', '0' + (c >> 4), "0123456789abcdef"[c & 15] }),
            else => j.put(s[i .. i + 1]),
        };
        j.put("\"");
    }
};

/// The int `v` as a decimal, refused past 64 bits as Buck2 refuses it.
fn int(ev: *Eval, v: Value) Error![]const u8 {
    const n = eval.int.toI64(v.int) orelse return ev.fail("Integer value is too big to fit in i64: {}", &.{.{ .v = v }});
    return std.fmt.allocPrint(ev.arena, "{d}", .{n});
}

/// The refusal of a value `write_json` does not write (Buck2's `JsonUnpack::unpack_value_err`).
fn refuse(ev: *Eval, v: Value) Error {
    return analysis.builtin.expected(ev, analysis.typing.json_text, v);
}
