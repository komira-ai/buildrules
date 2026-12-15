//! A dependency on a sub-target (`:b[a][b]`): the collection `DefaultInfo.sub_targets` selects, at each depth (collection.zig
//! `subTarget`, context.zig), through the analysis of `//pkg:t` after `//pkg:b` (kit `expectOutcome`, each also run with allocations
//! refused).

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");

/// `//pkg:b` returns `OutInfo(out = 0)` and sub-targets `a` (with `OutInfo(out = 1)` and the sub-targets `b`, with `OutInfo(out = 2)`,
/// and `c`, empty) and a name Rust's `Debug` escapes; `//pkg:t` depends on `dep` and returns what `<expr>` reads of it.
fn onDep(comptime dep: []const u8, comptime expr: []const u8) [2][2][]const u8 {
    return pt.files(
        \\OutInfo = provider(fields = ["out"])
        \\def _b(ctx):
        \\    inner = DefaultInfo(sub_targets = {"b": [OutInfo(out = 2)], "c": []})
        \\    return [DefaultInfo(sub_targets = {"a": [inner, OutInfo(out = 1)], "q\"\\\n\r\t\x00\x01\x7fé": []}), OutInfo(out = 0)]
        \\b = rule(impl = _b, attrs = {})
        \\def _t(ctx):
        \\    dep = ctx.attrs.d
        \\    return [DefaultInfo(), OutInfo(out =
    ++ " " ++ expr ++ ")]\n" ++
        \\t = rule(impl = _t, attrs = {"d": attrs.dep()})
        \\
    ,
        \\load("//pkg:defs.bzl", "b", "t")
        \\b(name = "b")
        \\t(name = "t", d = "
    ++ dep ++ "\")\n");
}

fn expectOnDep(comptime dep: []const u8, comptime expr: []const u8, comptime want: []const u8) !void {
    const fs = onDep(dep, expr);
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=" ++ want ++ ")])");
}

fn expectOnDepRefused(comptime dep: []const u8, message: []const u8) !void {
    const fs = onDep(dep, "1");
    try kit.expectRefused(&fs, "//pkg:t", message);
}

test "sub-target path of depth 2: :b[a][b] selects b in the sub-targets of a in the sub-targets of the target" {
    try expectOnDep(":b[a][b]", "[dep[OutInfo].out, repr(dep.label), dep.label.sub_target, len(dep.providers)]", "[2, \"root//pkg:b[a][b] ({L})\", [\"a\", \"b\"], 2]");
    try expectOnDep(":b[a]", "[dep[OutInfo].out, repr(dep.label), list(dep[DefaultInfo].sub_targets)]", "[1, \"root//pkg:b[a] ({L})\", [\"b\", \"c\"]]");
    try expectOnDep(":b", "[dep[OutInfo].out, repr(dep.label)]", "[0, \"root//pkg:b ({L})\"]");
    try expectOnDep(":b[a][c]", "[OutInfo in dep, dep[DefaultInfo]]", "[False, " ++ pt.default_info ++ "]");
}

test "sub-target: a name missing at any depth is refused naming it, the label, and the names at that depth" {
    try expectOnDepRefused(":b[a][zz]", "requested sub target named `zz` of target `root//pkg:b[a][zz] ({L})` is not available. Available subtargets are: `[\"b\", \"c\"]`");
    try expectOnDepRefused(":b[a][b][x]", "requested sub target named `x` of target `root//pkg:b[a][b][x] ({L})` is not available. Available subtargets are: `[]`");
    try expectOnDepRefused(":b[zz]", "requested sub target named `zz` of target `root//pkg:b[zz] ({L})` is not available. Available subtargets are: `[\"a\", \"q\\\"\\\\\\n\\r\\t\\0\\u{1}\\u{7f}\xc3\xa9\"]`");
}
