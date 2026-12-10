//! The `json` namespace (json.zig): `json.encode` of every kind of value, with its escapes and its refusals; `json.decode` of every
//! JSON form, with its numbers' rule and serde_json's errors; and `json.encode_indent`.

const kit = @import("testkit.zig");

test "json.encode writes compact JSON: dicts in insertion order, ints exactly, floats as ryu writes them" {
    try kit.expectRuns(
        \\assert_eq(json.encode([10]), "[10]")
        \\assert_eq(json.encode(1), "1")
        \\assert_eq(json.encode(None), "null")
        \\assert_eq(json.encode(True), "true")
        \\assert_eq(json.encode(False), "false")
        \\assert_eq(json.encode(9223372036854775807), "9223372036854775807")
        \\assert_eq(json.encode(18446744073709551616), "18446744073709551616")
        \\assert_eq(json.encode(-9223372036854775809), "-9223372036854775809")
        \\assert_eq(json.encode([(1 << 256) + 1]), "[115792089237316195423570985008687907853269984665640564039457584007913129639937]")
        \\assert_eq(json.encode({"b": 1, "a": 2, "c": [1, (2, 3)]}), '{"b":1,"a":2,"c":[1,[2,3]]}')
        \\assert_eq(json.encode({1: "x", -2: "y", 18446744073709551615: "z"}), '{"1":"x","-2":"y","18446744073709551615":"z"}')
        \\assert_eq(json.encode(set([3, 1])), "[3,1]")
        \\assert_eq(json.encode(()), "[]")
        \\assert_eq(json.encode({}), "{}")
        \\assert_eq(json.encode(1.0), "1.0")
        \\assert_eq(json.encode(-0.0), "-0.0")
        \\assert_eq(json.encode(0.5), "0.5")
        \\assert_eq(json.encode(123.456), "123.456")
        \\assert_eq(json.encode(1e15), "1000000000000000.0")
        \\assert_eq(json.encode(1e16), "1e16")
        \\assert_eq(json.encode(1.5e21), "1.5e21")
        \\assert_eq(json.encode(0.0001), "0.0001")
        \\assert_eq(json.encode(0.00001234), "0.00001234")
        \\assert_eq(json.encode(0.000001234), "1.234e-6")
        \\assert_eq(json.encode(1.5e-7), "1.5e-7")
        \\assert_eq(json.encode(float("nan")), "null")
        \\assert_eq(json.encode([float("inf"), float("-inf")]), "[null,null]")
    );
}

test "json.encode escapes as serde_json does: quotes, backslashes, the short escapes and other control characters" {
    try kit.expectRuns(
        \\assert_eq(json.encode(struct(key = 'value"')), '{"key":"value\\""}')
        \\assert_eq(json.encode(struct(key = 'value\\')), '{"key":"value\\\\"}')
        \\assert_eq(json.encode(struct(key = 'value/')), '{"key":"value/"}')
        \\assert_eq(json.encode(struct(key = 'value\u0008')), '{"key":"value\\b"}')
        \\assert_eq(json.encode(struct(key = 'value\u000C')), '{"key":"value\\f"}')
        \\assert_eq(json.encode(struct(key = 'value\n')), '{"key":"value\\n"}')
        \\assert_eq(json.encode(struct(key = 'value\r')), '{"key":"value\\r"}')
        \\assert_eq(json.encode(struct(key = 'value\t')), '{"key":"value\\t"}')
        \\assert_eq(json.encode("\x00\x07\x0b\x0e\x1f\x7f é"), '"\\u0000\\u0007\\u000b\\u000e\\u001f\x7f é"')
        \\assert_eq(json.encode(struct(foo = 42, bar = "some")), '{"foo":42,"bar":"some"}')
        \\assert_eq(json.encode(struct(foo = [struct(bar = "some")])), '{"foo":[{"bar":"some"}]}')
    );
}

test "json.encode writes records as objects of their fields, enum values as their strings, and json as an object" {
    try kit.expectRuns(
        \\R = record(host = str, port = int)
        \\assert_eq(json.encode(R(host = "h", port = 80)), '{"host":"h","port":80}')
        \\E = enum("a", "b")
        \\assert_eq(json.encode([E("b")]), '["b"]')
        \\assert_eq(json.encode(struct()), "{}")
    );
}

test "json.encode refuses what is not data, a key that is not a string or a small int, a cycle and too deep a nesting" {
    try kit.expectError("json.encode(len)", "Operation `serde::serialize` not supported on type `function`");
    try kit.expectError("json.encode([range(3)])", "Operation `serde::serialize` not supported on type `range`");
    try kit.expectError("json.encode(json)", "Operation `serde::serialize` not supported on type `function`");
    try kit.expectError("json.encode({None: 1})", "key must be a string");
    try kit.expectError("json.encode({1.5: 1})", "key must be a string");
    try kit.expectError("json.encode({18446744073709551616: 1})", "key must be a string");
    try kit.expectError("json.encode({-9223372036854775809: 1})", "key must be a string");
    try kit.expectError(
        \\x = []
        \\x.append(x)
        \\json.encode(x)
    , "Cycle detected when serializing value of type `list` to JSON");
    try kit.expectError(
        \\l = []
        \\s = struct(f = l)
        \\l.append(s)
        \\json.encode(s)
    , "Cycle detected when serializing value of type `struct` to JSON");
    try kit.expectError(
        \\d = {}
        \\d["d"] = d
        \\json.encode(d)
    , "Cycle detected when serializing value of type `dict` to JSON");
    try kit.expectError(
        \\R = record(xs = list)
        \\l = []
        \\l.append(R(xs = l))
        \\json.encode(l)
    , "Cycle detected when serializing value of type `list` to JSON");
    try kit.expectErrorWith(
        \\def f():
        \\    x = []
        \\    for _ in range(10000):
        \\        x = [x]
        \\    return json.encode(x)
        \\f()
    , "Value of type `list` is nested too deeply to serialize to JSON without running out of stack", .{ .sweep = false });
    try kit.expectErrorWith(
        \\def f():
        \\    x = {}
        \\    for _ in range(10000):
        \\        x = {"a": x}
        \\    return json.encode(x)
        \\f()
    , "Value of type `dict` is nested too deeply to serialize to JSON without running out of stack", .{ .sweep = false });
    try kit.expectRunsWith(
        \\def f():
        \\    x = 0
        \\    for _ in range(50):
        \\        x = [x]
        \\    return json.encode(x)
        \\assert_eq(f(), "[" * 50 + "0" + "]" * 50)
    , .{ .sweep = false });
    try kit.expectError("json.encode()", "json.encode: missing argument for x");
    try kit.expectError("json.encode(x = 1)", "json.encode: unexpected keyword argument \"x\"");
}

test "json.decode reads every JSON form; an int is exact at any size, past 2^53 and past 64 bits; a number with . e or E is a float" {
    try kit.expectRuns(
        \\assert_eq(json.decode('[10, null, false, {"k": "v"}]'), [10, None, False, {"k": "v"}])
        \\assert_eq(json.decode("true"), True)
        \\assert_eq(json.decode("3.142"), 3.142)
        \\assert_eq(json.decode("123456789123456789123456789"), 123456789123456789123456789)
        \\assert_eq(json.decode("9007199254740993"), 9007199254740993)
        \\assert_eq(json.decode("9007199254740993") == 9007199254740992, False)
        \\assert_eq(type(json.decode("18446744073709551616")), "int")
        \\assert_eq(str(json.decode("-9223372036854775809")), "-9223372036854775809")
        \\assert_eq(str(json.decode(' { "a" :\n\t[ 123456789123456789123456789 ] } ')), '{"a": [123456789123456789123456789]}')
        \\assert_eq(type(json.decode("1e3")), "float")
        \\assert_eq(type(json.decode("1.0")), "float")
        \\assert_eq(type(json.decode("1E-2")), "float")
        \\assert_eq(json.decode("-1.5e+2"), -150.0)
        \\assert_eq(str(json.decode("1.8446744073709552e19")), "1.8446744073709552e+19")
        \\assert_eq(type(json.decode("0")), "int")
        \\assert_eq(str(json.decode("-0")), "0")
        \\assert_eq(json.decode("1e-400"), 0.0)
        \\assert_eq(str(json.decode("[" * 50 + "0" + "]" * 50)), "[" * 50 + "0" + "]" * 50)
        \\assert_eq(json.decode("[]"), [])
        \\assert_eq(json.decode(" {} "), {})
        \\digits = "1234567890" * 300 + "7"
        \\assert_eq(digits, str(json.decode(digits)))
        \\assert_eq("-" + digits, str(json.decode("-" + digits)))
        \\for n in [1 << 64, 1 << 100, (1 << 128) - 1, -(1 << 200), 1 << 512, int("1" + "0" * 308)]:
        \\    assert_eq(json.decode(str(n)), n)
        \\    assert_eq(json.decode(json.encode(n)), n)
    );
}

test "json.decode sorts an object's keys by their bytes, keeps a repeated key's last value, and decodes string escapes" {
    try kit.expectRuns(
        \\d = json.decode('{"b": 1, "a": 2, "é": 3, "B": 4, "a": 5}')
        \\assert_eq(list(d.keys()), ["B", "a", "b", "é"])
        \\assert_eq(d["a"], 5)
        \\assert_eq(json.decode('"\\"\\\\\\/\\b\\f\\n\\r\\t"'), "\"\\/\x08\x0c\n\r\t")
        \\assert_eq(json.decode('"\\u0041\\u00e9\\u4e2d\\ud83d\\ude00"'), "Aé中😀")
        \\assert_eq(json.decode('"\\uD83D\\uDE00"'), "😀")
        \\assert_eq(json.decode('"é"'), "é")
        \\d2 = json.decode('{"x": [1]}')
        \\d2["x"].append(2)
        \\assert_eq(d2, {"x": [1, 2]})
    );
}

test "json.decode refuses what is not strict JSON, with serde_json's message and position" {
    const cases = [_][2][]const u8{
        .{ "json.decode('1e999')", "number out of range at line 1 column 5" },
        .{ "json.decode('[1e999]')", "number out of range at line 1 column 5" },
        .{ "json.decode('01')", "invalid number at line 1 column 2" },
        .{ "json.decode('-')", "EOF while parsing a value at line 1 column 1" },
        .{ "json.decode('-a')", "invalid number at line 1 column 2" },
        .{ "json.decode('1.')", "EOF while parsing a value at line 1 column 2" },
        .{ "json.decode('1.x')", "invalid number at line 1 column 3" },
        .{ "json.decode('1e')", "EOF while parsing a value at line 1 column 2" },
        .{ "json.decode('1e+x')", "invalid number at line 1 column 4" },
        .{ "json.decode('[1,]')", "expected value at line 1 column 4" },
        .{ "json.decode('[1 2]')", "expected `,` or `]` at line 1 column 4" },
        .{ "json.decode('[1')", "EOF while parsing a list at line 1 column 2" },
        .{ "json.decode('')", "EOF while parsing a value at line 1 column 0" },
        .{ "json.decode('  \\n ')", "EOF while parsing a value at line 2 column 1" },
        .{ "json.decode('[\\n  x]')", "expected value at line 2 column 3" },
        .{ "json.decode('nul')", "EOF while parsing a value at line 1 column 3" },
        .{ "json.decode('nulx')", "expected ident at line 1 column 4" },
        .{ "json.decode('1 2')", "trailing characters at line 1 column 3" },
        .{ "json.decode('{1: 2}')", "key must be a string at line 1 column 2" },
        .{ "json.decode('{\"a\" 2}')", "expected `:` at line 1 column 6" },
        .{ "json.decode('{\"a\": 2 \"b\"}')", "expected `,` or `}` at line 1 column 9" },
        .{ "json.decode('{\"a\": 2,}')", "key must be a string at line 1 column 9" },
        .{ "json.decode('{')", "EOF while parsing an object at line 1 column 1" },
        .{ "json.decode('{\"a\"')", "EOF while parsing an object at line 1 column 4" },
        .{ "json.decode('{\"a\":1')", "EOF while parsing an object at line 1 column 6" },
        .{ "json.decode('\"abc')", "EOF while parsing a string at line 1 column 4" },
        .{ "json.decode('\"\\\\')", "EOF while parsing a string at line 1 column 2" },
        .{ "json.decode('\"\\\\x\"')", "invalid escape at line 1 column 3" },
        .{ "json.decode('\"\\\\u12\"')", "invalid escape at line 1 column 6" },
        .{ "json.decode('\"\\\\u12')", "EOF while parsing a string at line 1 column 5" },
        .{ "json.decode('\"\\\\ude00\"')", "lone leading surrogate in hex escape at line 1 column 7" },
        .{ "json.decode('\"\\\\ud83d\"')", "unexpected end of hex escape at line 1 column 8" },
        .{ "json.decode('\"\\\\ud83d\\\\u0041\"')", "lone leading surrogate in hex escape at line 1 column 13" },
        .{ "json.decode('\"a\\tb\"')", "control character (\\u0000-\\u001F) found while parsing a string at line 1 column 3" },
        .{ "json.decode('NaN')", "expected value at line 1 column 1" },
        .{ "json.decode(\"'a'\")", "expected value at line 1 column 1" },
        .{ "json.decode('[' * 200 + ']' * 200)", "recursion limit exceeded at line 1 column 128" },
        .{ "json.decode('{\"a\":' * 200 + '0' + '}' * 200)", "recursion limit exceeded at line 1 column 636" },
        .{ "json.decode(1)", "json.decode: for parameter x: got int, want string" },
        .{ "json.decode()", "json.decode: missing argument for x" },
    };
    for (cases) |c| try kit.expectError(c[0], c[1]);
    try kit.expectRuns(
        \\assert_eq(len(str(json.decode("[" * 127 + "]" * 127))), 254)
    );
}

test "json.encode_indent puts each element and member on a line, after the prefix and an indent per level" {
    try kit.expectRuns(
        \\assert_eq(json.encode_indent({"a": [1, 2], "b": {}, "c": []}), '{\n\t"a": [\n\t\t1,\n\t\t2\n\t],\n\t"b": {},\n\t"c": []\n}')
        \\assert_eq(json.encode_indent([1], prefix = ">", indent = "  "), "[\n>  1\n>]")
        \\assert_eq(json.encode_indent(1), "1")
        \\assert_eq(json.encode_indent(struct(x = None)), '{\n\t"x": null\n}')
    );
    try kit.expectError("json.encode_indent(1, prefix = 1)", "json.encode_indent: for parameter prefix: got int, want string");
    try kit.expectError("json.encode_indent(1, indent = None)", "json.encode_indent: for parameter indent: got NoneType, want string");
    try kit.expectError("json.encode_indent(1, \"\")", "json.encode_indent: got 2 arguments, want at most 1");
}

test "json is a namespace of its three functions" {
    try kit.expectRuns(
        \\assert_eq(type(json), "namespace")
        \\assert_eq(dir(json), ["decode", "encode", "encode_indent"])
        \\assert_eq(repr(json.encode), "<built-in function json.encode>")
        \\assert_eq(repr(json), "namespace(encode=<built-in function json.encode>, decode=<built-in function json.decode>, encode_indent=<built-in function json.encode_indent>)")
        \\assert_eq(json == json, True)
        \\assert_eq({json: 1}[json], 1)
        \\assert_eq(type(typing), "namespace")
    );
}
