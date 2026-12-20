//! The bytes `ctx.actions.write_json` writes (json.zig), each fixture's expected bytes written by hand from serde_json's rules as
//! Buck2 uses them; and what it refuses, when.

const std = @import("std");
const kit = @import("kit_test.zig");
const analysis = @import("analysis");
const t = std.testing;

/// What `write_json` wrote: the record of the action that `body` registers last, its content, with `Fixture.plain`'s substitutions.
fn written(a: std.mem.Allocator, comptime body: []const u8) ![]const u8 {
    const fs = comptime kit.one(body);
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    const d = f.analyse("//:t") catch |e| {
        if (e == error.AnalysisFailed) std.debug.print("analysis failed: {s}\n", .{f.failure.message});
        return e;
    };
    const rs = d.actions.records;
    return f.plain(rs[rs.len - 1].payload.write_json.content);
}

/// Expects `ctx.actions.write_json("j.json", <args>)` after `before` (lines of the body) to write exactly `want`; and the analysis to
/// run out of memory cleanly.
fn expectJson(comptime before: []const u8, comptime args: []const u8, comptime want: []const u8) !void {
    const body = before ++ "    ctx.actions.write_json(\"j.json\", " ++ args ++ ")\n";
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try written(arena.allocator(), body));
    const fs = comptime kit.one(body);
    try kit.sweepRuns(&fs, struct {
        fn run(files: *const [2][2][]const u8, a: std.mem.Allocator, _: bool) !void {
            _ = try kit.outcome(a, files, "//:t");
        }
    }.run);
}

test "write_json: None, bools, ints at both ends of 64 bits and a string, compact: no space anywhere (fixture 1)" {
    try expectJson("", "[None, True, False, 0, -7, 9223372036854775807, -9223372036854775808, \"s\"]",
        \\[null,true,false,0,-7,9223372036854775807,-9223372036854775808,"s"]
    );
}

test "write_json: pretty is two spaces a level, `: ` after a key, empty containers on one line, and a newline at the end (fixture 2)" {
    try expectJson("", "{\"b\": [1, {\"c\": []}], \"a\": {}}, pretty = True",
        "{\n  \"b\": [\n    1,\n    {\n      \"c\": []\n    }\n  ],\n  \"a\": {}\n}\n");
}

test "write_json: serde_json's escapes, lower-case \\u00xx for the other control bytes, DEL, '/' and UTF-8 as they are (fixture 3)" {
    try expectJson("", "\"q\\\"b\\\\ \\x08\\x0c\\n\\r\\t\\x01\\x1f\\x0b\\x7f/\\u00e9\"",
        "\"q\\\"b\\\\ \\b\\f\\n\\r\\t\\u0001\\u001f\\u000b\x7f/\u{e9}\"");
}

test "write_json: a dict keeps its order; an int or a bool key is quoted (fixture 4)" {
    try expectJson("", "{\"s\": 0, 1: \"i\", True: \"b\", -2: None, False: [], \"\": {}}",
        \\{"s":0,"1":"i","true":"b","-2":null,"false":[],"":{}}
    );
}

test "write_json: a struct in its call order, a record in its declaration order, an enum value as its value, a tuple as an array (fixture 5)" {
    try expectJson("", "struct(z = 1, a = [R(a = \"x\", b = 2), E(\"y\"), (1, (2,))])",
        \\{"z":1,"a":[{"b":2,"a":"x"},"y",[1,[2]]]}
    );
}

test "write_json: a TaggedValue as the value it tags, a TaggedCommandLine as a command line: the array of its arguments (defect: a tagged value refused or written as its repr)" {
    try expectJson(
        \\    t = ctx.actions.artifact_tag()
        \\
    , "{\"v\": t.tag_artifacts([test_artifact(\"a.c\"), 1]), \"s\": t.tag_inputs(struct(x = t.tag_inputs(\"y\"))), \"c\": t.tag_inputs(test_artifact(\"b.c\"))}",
        \\{"v":["./a.c",1],"s":{"x":["y"]},"c":["./b.c"]}
    );
}

test "write_json: an artifact as its path: a source of one part `./`-prefixed, an output below the project's root (fixture 6)" {
    try expectJson(
        \\    w = ctx.actions.write("w.txt", "x")
        \\
    , "[test_artifact(\"a.c\"), test_artifact(\"src/b.c\"), w, w.as_output()]",
        \\["./a.c","src/b.c","{t}/w.txt","{t}/w.txt"]
    );
}

test "write_json: absolute = True writes each path below the project's root, in arguments and keys too (fixture 7)" {
    try expectJson(
        \\    w = ctx.actions.write("w.txt", "x")
        \\
    , "{test_artifact(\"a.c\"): [w, cmd_args(w, format = \"-o={}\")]}, absolute = True",
        \\{"/project/a.c":["/project/{t}/w.txt",["-o=/project/{t}/w.txt"]]}
    );
}

test "write_json: a cmd_args as the list of its arguments, joined into one string when it has a delimiter, in a dict (fixture 8)" {
    try expectJson("", "{\"k\": [cmd_args(\"a\", \"b c\"), cmd_args(\"a\", \"b\", delimiter = \",\"), cmd_args(), cmd_args(\"k\", \"v\", delimiter = \"=\")]}",
        \\{"k":[["a","b c"],"a,b",[],"k=v"]}
    );
}

test "write_json: a label with its configuration, a target label without, a cell path, a provider instance as its fields in declared order (fixture 9)" {
    try expectJson("", "[ctx.label, ctx.label.raw_target(), ctx.label.path, P(a = 1, b = [ctx.label.raw_target()])]",
        \\["root//:t ({L})","root//:t","root//",{"b":["root//:t"],"a":1}]
    );
}

test "write_json: a transitive set's json projection as the list of its projected values, at any depth (defect: a json projection read as a provider instance)" {
    try expectJson("", "{\"p\": test_json_projection([1, \"s\", [None], test_json_projection([])])}",
        \\{"p":[1,"s",[null],[]]}
    );
}

test "write_json: pretty nesting of objects in arrays in objects, with UTF-8 and a list holding None (fixture 10)" {
    try expectJson("", "{\"k\": [\"\\u00e9\", {\"n\": [None]}], \"e\": []}, pretty = True",
        "{\n  \"k\": [\n    \"\u{e9}\",\n    {\n      \"n\": [\n        null\n      ]\n    }\n  ],\n  \"e\": []\n}\n");
}

test "write_json: a value it does not write is refused by the parameter's type, or at any depth when called (defect: a float written as anything)" {
    const json = analysis.typing.json_text;
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", 1.5)\n", "Type of parameter `content` doesn't match, expected `" ++ json ++ "`, actual `float (repr: 1.5)`");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", {\"a\": [1.5]})\n", "Expected `" ++ json ++ "`, but got `float (repr: 1.5)`");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", [set()])\n", "Expected `" ++ json ++ "`, but got `set (repr: set([]))`");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", {ctx.label.configured_target(): 1})\n", "Expected `" ++ json ++ "`, but got `ConfiguredTargetLabel (repr: root//:t ({L}))`");
}

test "write_json: a key it cannot write as a string, and an int past 64 bits, are refused once the analysis is done, under Buck2's context" {
    const ctx = "Error converting to JSON for `write_json`\n\nCaused by:\n    ";
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", {None: 1})\n", ctx ++ "key must be a string");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", {(1,): 1})\n", ctx ++ "key must be a string");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", [2 * 9223372036854775807 + 2])\n", ctx ++ "Integer value is too big to fit in i64: 18446744073709551616");
}

test "write_json: the content as it is when the analysis is done is written, and refused if it then holds what it does not write" {
    try kit.expectBody(
        \\    c = [1]
        \\    ctx.actions.write_json("j", c)
        \\    c.append(2)
    , "ok\nwrite_json j [] -> [{t}/j file]: \"[1,2]\"");
    try kit.expectBodyRefused(
        \\    c = [1]
        \\    ctx.actions.write_json("j", c)
        \\    c.append(1.5)
    , "Error converting to JSON for `write_json`\n\nCaused by:\n    Expected `" ++ analysis.typing.json_text ++ "`, but got `float (repr: 1.5)`");
    try kit.expectBodyRefused(
        \\    c = {}
        \\    ctx.actions.write_json("j", c)
        \\    c[ctx.label.configured_target()] = 1
    , "Error converting to JSON for `write_json`\n\nCaused by:\n    Expected `" ++ analysis.typing.json_text ++ "`, but got `ConfiguredTargetLabel (repr: root//:t ({L}))`");
}

test "write_json: a list that holds itself is refused, not followed for ever, when given and when it is made so later" {
    try kit.expectBodyRefused(
        \\    c = []
        \\    c.append(c)
        \\    ctx.actions.write_json("j", c)
    , "cmd_args: arguments nested more than 1000 deep");
    try kit.expectBodyRefused(
        \\    c = []
        \\    ctx.actions.write_json("j", c)
        \\    c.append(c)
    , "Error converting to JSON for `write_json`\n\nCaused by:\n    write_json: the content is nested more than 1000 deep");
}
