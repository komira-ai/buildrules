//! What the evaluator writes, into a writer too short for it: `repr` and `str` of every kind of value (value.zig) and of every kind of
//! type (types.zig), an error's message (interp.zig, `writeMessage`) and a rendered error (module.zig, `render`). Each is written whole
//! into a writer of each shorter length, and each of those writes must fail rather than write part of it as if it were all.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const eval = kit.eval;
const Value = eval.value.Value;
const Writer = std.Io.Writer;

/// Writes with `write` into an unlimited writer, then into a writer of each shorter length: the first gives `want`, each other fails.
fn expectEachLength(want: []const u8, ctx: anytype, comptime write: fn (@TypeOf(ctx), *Writer) Writer.Error!void) !void {
    var full: Writer.Allocating = .init(t.allocator);
    defer full.deinit();
    try write(ctx, &full.writer);
    try t.expectEqualStrings(want, full.written());
    const buf = try t.allocator.alloc(u8, want.len);
    defer t.allocator.free(buf);
    for (0..want.len) |n| {
        var w = Writer.fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, write(ctx, &w));
    }
}

const program =
    \\R = record(a = int, b = field(str, "x"))
    \\E = enum("p", "q")
    \\cs = struct(l = [])
    \\cs.l.append(cs)
    \\values = [
    \\    None, True, False, 1, -2, 1 << 70, 1.5, -0.0, -2.5, 1e400, -1e400,
    \\    "q\"\\\n\r\t\x01\x7fé",
    \\    (), (1,), (1, 2), [], [1, [2]], {}, {"a": 1, "b": [2]}, set(), set([1, 2]),
    \\    range(3), range(1, 10, 2), struct(), struct(a = 1, b = "x"),
    \\    len, "".upper, lambda: 1, typing.Any, typing.Callable,
    \\    -1.5e300, 1e-07, range(1, 10),
    \\    R, R(a = 1), field(int), field(str, "x"), E, E("p"), enum("z")("z"), enum(),
    \\    partial(len, 1, "a", k = 2, j = [3]), json, cs,
    \\]
    \\looped = []
    \\looped.append(looped)
    \\cyclic = {}
    \\cyclic["self"] = cyclic
;

const Of = struct {
    v: Value,
    fn repr(o: Of, w: *Writer) Writer.Error!void {
        return eval.value.writeRepr(w, o.v, 0);
    }
    fn str(o: Of, w: *Writer) Writer.Error!void {
        return eval.value.writeStr(w, o.v);
    }
};

test "repr and str of every kind of value fail in a writer too short for them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .dialect = kit.Dialect.bzl });
    defer session.deinit();
    const m = try session.run(.{ .path = "main.star", .text = program, .predeclared = eval.builtins.universe });
    const values = m.exported("values").?;
    const want = [_][]const u8{
        "None",
        "True",
        "False",
        "1",
        "-2",
        "1180591620717411303424",
        "1.5",
        "-0.0",
        "-2.5",
        "+inf",
        "-inf",
        "\"q\\\"\\\\\\n\\r\\t\\x01\\x7fé\"",
        "()",
        "(1,)",
        "(1, 2)",
        "[]",
        "[1, [2]]",
        "{}",
        "{\"a\": 1, \"b\": [2]}",
        "set([])",
        "set([1, 2])",
        "range(3)",
        "range(1, 10, 2)",
        "struct()",
        "struct(a=1, b=\"x\")",
        "<built-in function len>",
        "<built-in method upper of string value>",
        "<function lambda>",
        "typing.Any",
        "typing.Callable",
        "-1.5e+300",
        "1e-07",
        "range(1, 10)",
        "record(a=field(int), b=field(str, \"x\"))",
        "record[R](a=1, b=\"x\")",
        "field(int)",
        "field(str, \"x\")",
        "enum(\"p\", \"q\")",
        "E(\"p\")",
        "enum()(\"z\")",
        "enum()",
        "partial(<built-in function len>, *[1,\"a\"], **{k:2,j:[3]})",
        "namespace(encode=<built-in function json.encode>, decode=<built-in function json.decode>, encode_indent=<built-in function json.encode_indent>)",
        "struct(l=[struct(...)])",
    };
    try t.expectEqual(want.len, values.list.items.items.len);
    for (values.list.items.items, want) |v, w| try expectEachLength(w, Of{ .v = v }, Of.repr);
    try expectEachLength(try std.fmt.allocPrint(a, "[{s}]", .{try std.mem.join(a, ", ", &want)}), Of{ .v = values }, Of.repr);
    try expectEachLength("[[...]]", Of{ .v = m.exported("looped").? }, Of.repr);
    try expectEachLength("{\"self\": {...}}", Of{ .v = m.exported("cyclic").? }, Of.repr);
    // str is repr but for a string, which is itself.
    try expectEachLength("q\"\\\n\r\t\x01\x7fé", Of{ .v = values.list.items.items[11] }, Of.str);
    try expectEachLength("(1, 2)", Of{ .v = values.list.items.items[14] }, Of.str);
}

const Message = struct {
    fn write(_: Message, w: *Writer) Writer.Error!void {
        return eval.interp.writeMessage(w, "s {} n {} u {} v {} t {} end", &.{ .{ .s = "text" }, .{ .n = -3 }, .{ .u = 4 }, .{ .v = Value.of(5) }, .{ .t = Value.of(6) } });
    }
};

test "an error's message, with each kind of argument, fails in a writer too short for it" {
    try expectEachLength("s text n -3 u 4 v 5 t int end", Message{}, Message.write);
}

const Rendered = struct {
    session: *eval.module.Session,
    err: eval.interp.Error,
    fn write(r: Rendered, w: *Writer) Writer.Error!void {
        return r.session.render(w, r.err) catch |e| switch (e) {
            error.WriteFailed => error.WriteFailed,
            error.OutOfMemory => unreachable,
        };
    }
};

fn expectRenderEachLength(src: []const u8, limits: eval.interp.Limits, want: []const u8) !void {
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .dialect = kit.Dialect.bzl, .limits = limits });
    defer session.deinit();
    const err = if (session.run(.{ .path = "main.star", .text = src, .predeclared = eval.builtins.universe })) |_| unreachable else |e| e;
    try expectEachLength(want, Rendered{ .session = &session, .err = err }, Rendered.write);
}

test "a rendered error, of each kind, fails in a writer too short for it" {
    try expectRenderEachLength("x = 1 // 0", .{},
        \\error: floored division by zero
        \\ --> main.star:1:5
        \\  |
        \\1 | x = 1 // 0
        \\  |     ^^^^^^
        \\
    );
    try expectRenderEachLength("for i in range(10):\n    pass", .{ .max_steps = 3 }, "error: evaluation stopped: the step limit (3) was exceeded\n");
    try expectRenderEachLength("x = [1] * 1000", .{ .max_bytes = 100 }, "error: evaluation stopped: the memory limit (100 bytes) was exceeded\n");
}

test "a rendered failure with no location, and running out of memory, fail in a writer too short for them" {
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .dialect = kit.Dialect.bzl });
    defer session.deinit();
    session.ev.failure = .{ .message = "no place" };
    try expectEachLength("error: no place\n", Rendered{ .session = &session, .err = error.Starlark }, Rendered.write);
    try expectEachLength("error: out of memory\n", Rendered{ .session = &session, .err = error.OutOfMemory }, Rendered.write);
}

const Type = eval.types.Type;

fn anyValue(_: u64, _: Value) bool {
    return true;
}

const OfType = struct {
    ty: *const Type,
    fn write(o: OfType, w: *Writer) Writer.Error!void {
        return o.ty.format(w);
    }
};

test "every kind of type, as an annotation names it, fails in a writer too short for it" {
    const int: Type = .int;
    const str: Type = .str;
    const none: Type = .none;
    const any: Type = .any;
    const list_int: Type = .{ .list = &int };
    const record: eval.types.Custom = .{ .name = "Record", .id = 0, .matches = anyValue };
    const cases = [_]struct { Type, []const u8 }{
        .{ .any, "typing.Any" },
        .{ .none, "None" },
        .{ .bool, "bool" },
        .{ .int, "int" },
        .{ .float, "float" },
        .{ .str, "str" },
        .{ .callable, "typing.Callable" },
        .{ .{ .list = &any }, "list" },
        .{ list_int, "list[int]" },
        .{ .{ .dict = .{ &any, &any } }, "dict" },
        .{ .{ .dict = .{ &str, &list_int } }, "dict[str, list[int]]" },
        .{ .{ .dict = .{ &any, &int } }, "dict[typing.Any, int]" },
        .{ .tuple, "tuple" },
        .{ .{ .tuple_of = &.{ &int, &str } }, "tuple[int, str]" },
        .{ .{ .tuple_variadic = &int }, "tuple[int, ...]" },
        .{ .{ .@"union" = &.{ &int, &none, &str } }, "int | None | str" },
        .{ .{ .custom = &record }, "Record" },
    };
    for (&cases) |*c| try expectEachLength(c[1], OfType{ .ty = &c[0] }, OfType.write);
}
