//! `ctx.label.cell_root` and `ctx.label.project_root` (label.zig, `CellRoot` and `projectRoot`) and their use as a command-line argument
//! and as the origin of `relative_to` (render.zig). Each Starlark test runs in the analysis of `//pkg:t` of artifact_test.zig's
//! repository, as render_test.zig's do (`src` is `pkg/a.c`, `dep.f` is at `out/b/o/out.txt`), or in `other//:plain`, a target of the cell
//! `other`, whose root is the directory `other` below the project's root.

const std = @import("std");
const at = @import("artifact_test.zig");
const pt = @import("provider_test.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const head =
    \\    src = ctx.attrs.src
    \\    dep = ctx.attrs.d[FileInfo]
    \\
;

fn expect(comptime body: []const u8, comptime out: []const u8, comptime want: []const u8) !void {
    return at.expectOut(head ++ body, out, "//pkg:t", want, &.{});
}

fn fails(comptime body: []const u8, comptime message: []const u8) !void {
    return at.expectFails(head ++ body, "//pkg:t", message, &.{});
}

/// The repository of artifact_test.zig and the target `other//:plain` of the rule `r`.
fn otherRepo(comptime body: []const u8, comptime out: []const u8) [7][2][]const u8 {
    return at.repo(body, out) ++ [1][2][]const u8{.{ "other/RULES", "load(\"@root//pkg:defs.bzl\", \"r\")\nr(name = \"plain\")\n" }};
}

fn expectOther(comptime body: []const u8, comptime out: []const u8, comptime want: []const u8) !void {
    const fs = comptime otherRepo(body, out);
    try kit.expectOutcomeOf(&fs, "other//:plain", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=" ++ want ++ ")])", true);
}

test "roots: a Label has cell_root and project_root, written as Buck2 writes them, and neither has an attribute or is equal to another value" {
    try expect("",
        \\[repr(ctx.label.cell_root), str(ctx.label.cell_root), repr(ctx.label.project_root), str(ctx.label.project_root), type(ctx.label.cell_root), type(ctx.label.project_root), dir(ctx.label.cell_root), dir(ctx.label.project_root), hasattr(ctx.label.cell_root, "x"), ctx.label.project_root == ctx.label.project_root, ctx.label.cell_root == ctx.label.cell_root, ctx.label.cell_root == ctx.label.project_root, "cell_root" in dir(ctx.label), "project_root" in dir(ctx.label)]
    ,
        \\["root//", "root//", "StarlarkProjectRoot", "StarlarkProjectRoot", "CellRoot", "ProjectRoot", [], [], False, True, False, False, True, True]
    );
}

test "roots: only a Label has them, not a TargetLabel or a ConfiguredTargetLabel" {
    try expect("",
        \\[hasattr(ctx.label.raw_target(), "cell_root"), hasattr(ctx.label.raw_target(), "project_root"), hasattr(ctx.label.configured_target(), "cell_root"), hasattr(ctx.label.configured_target(), "project_root")]
    ,
        \\[False, False, False, False]
    );
}

test "roots: neither is hashable" {
    try pt.expectShowsRefused("", "{ctx.label.cell_root: 1}", "Value of type `CellRoot` is not hashable");
    try pt.expectShowsRefused("", "{ctx.label.project_root: 1}", "Value of type `ProjectRoot` is not hashable");
}

test "roots: as a command-line argument each is the path of its root, `.` for the project's and for the root cell's, below the absolute root when asked" {
    try expect("",
        \\[get_args(cmd_args(ctx.label.project_root)), get_args(cmd_args(ctx.label.cell_root)), get_args(cmd_args(ctx.label.cell_root, ctx.label.project_root, format = "x{}")), test_argv(cmd_args(ctx.label.cell_root, ctx.label.project_root), root = "/r"), get_args(cmd_args(ctx.label.project_root, absolute_prefix = "p", absolute_suffix = "s"))]
    ,
        \\[["."], ["."], ["x.", "x."], ["/r", "/r"], ["p.s"]]
    );
    try fails("    get_args(cmd_args(ctx.label.project_root, parent = 1))\n", "Path `` does not have 1 parent(s)");
    try fails("    get_args(cmd_args(ctx.label.cell_root, parent = 2))\n", "Path `` does not have 2 parent(s)");
}

test "roots: relative_to a root, as an argument and as a method, writes the path from that root (the paths of a command are below the project's root)" {
    try expect("",
        \\[get_args(x) for x in [
        \\        cmd_args(src, dep.f, relative_to = ctx.label.project_root),
        \\        cmd_args(src, dep.f, relative_to = ctx.label.cell_root),
        \\        cmd_args(ctx.label.project_root, relative_to = dep.f),
        \\        cmd_args(ctx.label.cell_root, relative_to = (dep.f, 1)),
        \\        cmd_args(src).relative_to(ctx.label.cell_root),
        \\        cmd_args(src).relative_to(ctx.label.project_root, parent = 0),
        \\        cmd_args(ctx.label.path, relative_to = ctx.label.cell_root),
        \\        cmd_args(src, relative_to = (ctx.label.cell_root, 0)),
        \\    ]]
    ,
        \\[["pkg/a.c", "out/b/o/out.txt"], ["pkg/a.c", "out/b/o/out.txt"], ["../../../.."], ["../../.."], ["pkg/a.c"], ["pkg/a.c"], ["./pkg"], ["pkg/a.c"]]
    );
}

test "roots: relative_to a root with more parents than it has is refused with Buck2's words" {
    try fails("    get_args(cmd_args(src, relative_to = (ctx.label.cell_root, 1)))\n", "Path `` does not have 1 parent(s)");
    try fails("    get_args(cmd_args(src, relative_to = (ctx.label.project_root, 2)))\n", "Path `` does not have 2 parent(s)");
    try fails("    get_args(cmd_args(src).relative_to(ctx.label.project_root, parent = 3))\n", "Path `` does not have 3 parent(s)");
}

test "roots: the cell root of a target of another cell is that cell's directory, below the project's root" {
    try expectOther(
        \\    out = ctx.actions.declare_output("o.txt")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    ,
        \\[repr(ctx.label.cell_root), get_args(cmd_args(ctx.label.cell_root)), get_args(cmd_args(ctx.label.project_root)), get_args(cmd_args(out, relative_to = ctx.label.cell_root)), get_args(cmd_args(out, relative_to = ctx.label.project_root)), get_args(cmd_args(ctx.label.cell_root, relative_to = ctx.label.project_root)), get_args(cmd_args(ctx.label.project_root, relative_to = ctx.label.cell_root)), test_argv(cmd_args(ctx.label.cell_root), root = "/r"), get_args(cmd_args(ctx.label.project_root, relative_to = (ctx.label.cell_root, 1)))]
    ,
        \\["other//", ["./other"], ["."], ["../out/plain/o.txt"], ["out/plain/o.txt"], ["./other"], ["./.."], ["/r/other"], ["."]]
    );
}

test "roots: relative_to an output artifact writes the path from the artifact it is the output of" {
    try expect(
        \\    out = ctx.actions.declare_output("o.txt")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "[get_args(cmd_args(src, relative_to = out.as_output())) == get_args(cmd_args(src, relative_to = out)), get_args(cmd_args(src, relative_to = out.as_output())) == get_args(cmd_args(src))]",
        \\[True, False]
    );
}

test "roots: a value that is no host value is neither a cell root nor the project root" {
    const label = @import("label.zig");
    try t.expect(label.CellRoot.fromValue(.{ .string = "cell//" }) == null);
    try t.expect(!label.isProjectRoot(.{ .string = "StarlarkProjectRoot" }));
    try t.expect(label.CellRoot.fromValue(label.projectRoot()) == null);
    try t.expect(label.isProjectRoot(label.projectRoot()));
}
