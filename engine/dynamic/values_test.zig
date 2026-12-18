//! `ArtifactValue`, the content of an artifact a step reads: `read_string` and `read_json`, and how each refuses content it cannot read;
//! and how a `ResolvedDynamicValue` is written.

const std = @import("std");
const kit = @import("kit_test.zig");
const analysis = @import("analysis");
const dynamic = @import("dynamic.zig");

/// A body that writes `content` to `in.json`, reads it in a step with `read`, and writes the repr of what it read to `out.txt`.
fn reads(comptime content: []const u8, comptime read: []const u8) []const u8 {
    return "    src = ctx.actions.write(\"in.json\", " ++ content ++ ")\n" ++
        \\    res = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        v = artifacts[src]
        \\        ctx.actions.write(outputs[res].as_output(), repr(
    ++ read ++
        \\))
        \\    ctx.actions.dynamic_output(dynamic = [src], outputs = [res.as_output()], f = f)
        \\
    ;
}

/// The outcome of `reads(content, read)` once its step ran, the write of `in.json` written `in`, the step's write `out`.
fn expectRead(comptime content: []const u8, comptime read: []const u8, in: []const u8, out: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const want = try std.fmt.allocPrint(arena.allocator(),
        \\ok
        \\write in.json [] -> [{{t}}/in.json]: "{s}"
        \\dynamic 0 f of root//defs.bzl reads [{{t}}/in.json] waits [] binds [{{t}}/out.txt] captures [src, res]
        \\step 0:
        \\  write out.txt [] -> [{{t}}/out.txt]: "{s}"
    , .{ in, out });
    try kit.expectBody("", comptime reads(content, read), &.{}, want);
}

test "ArtifactValue: read_json gives the value the file holds, its type and repr those of the artifact (defect: JSON read as text)" {
    try expectRead("'{\"b\": [1, 2.5, true, null], \"a\": \"s\"}'", "[v.read_json(), type(v), v, dir(v), hasattr(v, \"read_json\"), hasattr(v, \"nope\")]", "{\\\"b\\\": [1, 2.5, true, null], \\\"a\\\": \\\"s\\\"}",
        \\[{\"a\": \"s\", \"b\": [1, 2.5, True, None]}, \"ArtifactValue\", <build artifact in.json bound to root//:t ({L})>, [\"read_json\", \"read_string\"], True, False]
    );
}

test "ArtifactValue: read_json gives an int that fits in 32 bits as an int and any other as a float, in lists and dicts too (defect: a large count given as an int Buck2 never gives)" {
    try expectRead("'[2147483647, -2147483648, 2147483648, -2147483649, {\"k\": 4294967296}]'", "v.read_json()", "[2147483647, -2147483648, 2147483648, -2147483649, {\\\"k\\\": 4294967296}]",
        \\[2147483647, -2147483648, 2.147483648e+09, -2.147483649e+09, {\"k\": 4.294967296e+09}]
    );
}

test "ArtifactValue: read_json refuses a number no float holds, and text that is no JSON, naming the file" {
    try kit.expectBodyRefused("", comptime reads("'1' + '0' * 400", "v.read_json()"), "JSON number is outside the bounds that Starlark supports, `1" ++ "0" ** 400 ++ "`");
    // In a list and in a dict, too.
    try kit.expectBodyRefused("", comptime reads("'[1' + '0' * 400 + ']'", "v.read_json()"), "JSON number is outside the bounds that Starlark supports, `1" ++ "0" ** 400 ++ "`");
    try kit.expectBodyRefused("", comptime reads("'{\"k\": 1' + '0' * 400 + '}'", "v.read_json()"), "JSON number is outside the bounds that Starlark supports, `1" ++ "0" ** 400 ++ "`");
    try kit.expectBodyRefused("", comptime reads("'[1,'", "v.read_json()"), "Error parsing JSON file `{t}/in.json`\n\nCaused by:\n    EOF while parsing a value at line 1 column 3");
}

test "ArtifactValue: read_string gives the file's text, and each read refuses an argument" {
    try expectRead("'a\\nb'", "v.read_string()", "a\\nb", "\\\"a\\\\nb\\\"");
    try kit.expectBodyRefused("", comptime reads("'x'", "v.read_string(1)"), "read_string: got 1 arguments, want at most 0");
    try kit.expectBodyRefused("", comptime reads("'x'", "v.read_json(1)"), "read_json: got 1 arguments, want at most 0");
}

test "ArtifactValue: a source file is read as its cell path says" {
    const fs = comptime kit.pkg(
        \\def _impl(ctx):
        \\    res = ctx.actions.declare_output("out.txt")
        \\    src = ctx.attrs.file
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[res].as_output(), repr([artifacts[src], artifacts[src].read_string()]))
        \\    ctx.actions.dynamic_output(dynamic = [src], outputs = [res.as_output()], f = f)
        \\    return [DefaultInfo()]
        \\
        \\r = rule(impl = _impl, attrs = {"file": attrs.source()})
        \\
    , "r(name = \"t\", file = \"f.txt\")\n");
    const files = fs ++ [_][2][]const u8{.{ "f.txt", "src" }};
    try kit.expectOutcome(&files, "//:t", &.{.{ "root//f.txt", "src" }},
        \\ok
        \\dynamic 0 f of root//defs.bzl reads [root//f.txt] waits [] binds [{t}/out.txt] captures [res, src]
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "[<source artifact f.txt>, \"src\"]"
    );
}

test "ArtifactValue: read_string refuses a file whose bytes are no UTF-8, naming it as its cell path says (defect: bytes given as text)" {
    // A Starlark string is UTF-8, so no write makes such a file: it is a source file of the package.
    const fs = comptime kit.pkg(
        \\def _impl(ctx):
        \\    res = ctx.actions.declare_output("out.txt")
        \\    src = ctx.attrs.file
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[res].as_output(), artifacts[src].read_string())
        \\    ctx.actions.dynamic_output(dynamic = [src], outputs = [res.as_output()], f = f)
        \\    return [DefaultInfo()]
        \\
        \\r = rule(impl = _impl, attrs = {"file": attrs.source()})
        \\
    , "r(name = \"t\", file = \"f.txt\")\n");
    const files = fs ++ [_][2][]const u8{.{ "f.txt", "a\xffb" }};
    try kit.expectOutcome(&files, "//:t", &.{.{ "root//f.txt", "a\xffb" }}, "error: read_to_string(root//f.txt)\n\nCaused by:\n    stream did not contain valid UTF-8");
}

test "ResolvedDynamicValue: written with the providers it holds, each write of which can fail" {
    const providers: analysis.Collection = .{ .providers = &.{} };
    const resolved: dynamic.values.Resolved = .{ .providers = &providers };
    try kit.expectWritten(resolved.toValue(), "ResolvedDynamicValue<Providers([])>");
}
