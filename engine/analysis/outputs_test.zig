//! The outputs one analysis declares (outputs.zig): `ctx.actions.declare_output`, each path claimed once, the names Buck2 refuses,
//! every output bound by the end; and the path of an output, which is the same in every checkout of the repository.

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const at = @import("artifact_test.zig");
const analysis = @import("analysis.zig");
const tree = @import("tree");
const t = std.testing;

/// Expects `declare_output(<args>)` to be refused with `message`.
fn expectDeclareRefused(comptime args: []const u8, comptime message: []const u8) !void {
    try at.expectFails("    ctx.actions.declare_output(" ++ args ++ ")\n", "//pkg:plain", message, &.{});
}

test "outputs: declaring one name twice is refused, naming where it was first declared (defect: the second silently replaces the first)" {
    try at.expectFails(
        \\    ctx.actions.declare_output("a.txt")
        \\    ctx.actions.declare_output("a.txt", dir = True)
        \\
    , "//pkg:plain", "Multiple artifacts and/or metadata files are declared at the same output location `a.txt` declared at `@`.", &.{"ctx.actions.declare_output(\"a.txt\")"});
    // One path, once as a prefix and a name, once as a name.
    try at.expectFails(
        \\    ctx.actions.declare_output("p", "a")
        \\    ctx.actions.declare_output("p/a")
        \\
    , "//pkg:plain", "Multiple artifacts and/or metadata files are declared at the same output location `p/a` declared at `@`.", &.{"ctx.actions.declare_output(\"p\", \"a\")"});
}

test "outputs: a path above or below one declared is refused, naming each it conflicts with in the order of a walk by name" {
    try at.expectFails(
        \\    ctx.actions.declare_output("d/x")
        \\    ctx.actions.declare_output("d/y-z")
        \\    ctx.actions.declare_output("d/y/w")
        \\    ctx.actions.declare_output("d")
        \\
    , "//pkg:plain",
        \\Multiple artifacts and/or metadata files are declared at conflicting output locations. Output path `d` conflicts with the following output paths: ["d/x declared at @", "d/y/w declared at @", "d/y-z declared at @"].
    , &.{ "ctx.actions.declare_output(\"d/x\")", "ctx.actions.declare_output(\"d/y/w\")", "ctx.actions.declare_output(\"d/y-z\")" });
    try at.expectFails(
        \\    ctx.actions.declare_output("f")
        \\    ctx.actions.declare_output("f", "g")
        \\
    , "//pkg:plain",
        \\Multiple artifacts and/or metadata files are declared at conflicting output locations. Output path `f/g` conflicts with the following output paths: ["f declared at @"].
    , &.{"ctx.actions.declare_output(\"f\")"});
    // Rust writes a control character of a path escaped.
    try at.expectFails(
        \\    ctx.actions.declare_output("t\tn\nr\r0\0b\x7f/x")
        \\    ctx.actions.declare_output("t\tn\nr\r0\0b\x7f")
        \\
    , "//pkg:plain", "Multiple artifacts and/or metadata files are declared at conflicting output locations. Output path `t\tn\nr\r0\x00b\x7f` conflicts with the following output paths: [\"t\\tn\\nr\\r0\\0b\\u{7f}/x declared at @\"].", &.{"ctx.actions.declare_output(\"t\\tn\\nr\\r0\\0b\\x7f/x\")"});
    try at.expectFails(
        \\    ctx.actions.declare_output("f", "g")
        \\    ctx.actions.declare_output("f/g/h")
        \\
    , "//pkg:plain",
        \\Multiple artifacts and/or metadata files are declared at conflicting output locations. Output path `f/g/h` conflicts with the following output paths: ["f/g declared at @"].
    , &.{"ctx.actions.declare_output(\"f\", \"g\")"});
    // A quote in a path is escaped in the list, as Rust writes a string's debug text.
    try at.expectFails(
        \\    ctx.actions.declare_output("say\"hi\"/x")
        \\    ctx.actions.declare_output("say\"hi\"")
        \\
    , "//pkg:plain",
        \\Multiple artifacts and/or metadata files are declared at conflicting output locations. Output path `say"hi"` conflicts with the following output paths: ["say\"hi\"/x declared at @"].
    , &.{"ctx.actions.declare_output(\"say\\\"hi\\\"/x\")"});
    // Paths that share a beginning but no directory do not conflict.
    try at.expectOut(
        \\    outs = [ctx.actions.declare_output(n) for n in ["d", "dx", "d.txt", "e/d"]]
        \\    ctx.actions.run(outputs = outs)
        \\
    , "[o.short_path for o in outs]", "//pkg:plain",
        \\["d", "dx", "d.txt", "e/d"]
    , &.{});
}

test "outputs: a name or prefix with `..`, `.`, a leading `/`, a backslash or an empty part is refused with Buck2's words" {
    const unnormalized = "expected a normalized path but got an un-normalized path instead: ";
    try expectDeclareRefused("\"a/../b\"", unnormalized ++ "`a/../b`");
    try expectDeclareRefused("\"..\"", unnormalized ++ "`..`");
    try expectDeclareRefused("\".\"", unnormalized ++ "`.`");
    try expectDeclareRefused("\"p\", \"../x\"", unnormalized ++ "`../x`");
    try expectDeclareRefused("\"../p\", \"x\"", unnormalized ++ "`../p`");
    // The name is checked before the prefix.
    try expectDeclareRefused("\"../p\", \"x/..\"", unnormalized ++ "`x/..`");
    try expectDeclareRefused("\"/abs\"", "expected a relative path but got an absolute path instead: `/abs`");
    try expectDeclareRefused("\"a\\\\b\"", "Relative path contains a backslash: `a\\b`");
    try expectDeclareRefused("\"a//b\"", "Relative path contains an empty path component: `a//b`");
    try expectDeclareRefused("\"a/\"", "Relative path contains an empty path component: `a/`");
    try expectDeclareRefused("\"\"", "Can't declare an artifact with an empty filename component");
    try expectDeclareRefused("\"p\", \"\"", "Can't declare an artifact with an empty filename component");
    // An empty name is named before a bad prefix, as Buck2 checks it first.
    try expectDeclareRefused("\"../p\", \"\"", "Can't declare an artifact with an empty filename component");
    // An empty prefix is no prefix.
    try at.expectOut(
        \\    out = ctx.actions.declare_output("", "x")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "out.short_path", "//pkg:plain", "\"x\"", &.{});
}

test "outputs: declare_output takes a name, or a prefix and a name, by position, and dir and has_content_based_path by name" {
    try expectDeclareRefused("1", "declare_output: for parameter prefix: got int, want str");
    try expectDeclareRefused("\"a\", 1", "declare_output: for parameter filename: got int, want None | str");
    try expectDeclareRefused("\"a\", dir = 1", "declare_output: for parameter dir: got int, want bool");
    try expectDeclareRefused("\"a\", has_content_based_path = 1", "declare_output: for parameter has_content_based_path: got int, want None | bool");
    try expectDeclareRefused("", "declare_output: missing argument for prefix");
    try expectDeclareRefused("\"a\", \"b\", \"c\"", "declare_output: got 3 arguments, want at most 2");
    try expectDeclareRefused("prefix = \"a\"", "declare_output: unexpected keyword argument \"prefix\"");
    try expectDeclareRefused("\"a\", filename = \"b\"", "declare_output: unexpected keyword argument \"filename\"");
    try at.expectOut(
        \\    outs = [ctx.actions.declare_output("a", None), ctx.actions.declare_output("b", has_content_based_path = None), ctx.actions.declare_output("c", dir = False, has_content_based_path = True)]
        \\    ctx.actions.run(outputs = outs)
        \\
    , "[o.short_path for o in outs]", "//pkg:plain",
        \\["a", "b", "c"]
    , &.{});
}

test "outputs: a call that spans lines is written with the line and column of each end" {
    const body =
        \\    m = ctx.actions.declare_output(
        \\        "multi.txt")
        \\    ctx.actions.run(outputs = [m.as_output()])
        \\
    ;
    try at.expectOut(body, "repr(m)", "//pkg:plain", "\"<build artifact multi.txt declared at @ bound to root//pkg:plain ({L})>\"", &.{"ctx.actions.declare_output(\n        \"multi.txt\")"});
}

test "outputs: an output not bound when the implementation returns fails the analysis, naming the first in the order declared" {
    // `ctx.actions` with no caller's handle declares outputs, and binds none.
    const fs = at.repo("    ctx.actions.declare_output(\"p\", \"a.txt\")\n", "None");
    try kit.expectRefused(&fs, "//pkg:plain", "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:plain ({L}))/p/a.txt");
    try at.expectFails(
        \\    a = ctx.actions.declare_output("a")
        \\    b = ctx.actions.declare_output("b")
        \\    c = ctx.actions.declare_output("c")
        \\    ctx.actions.run(outputs = [a.as_output()])
        \\
    , "//pkg:plain", "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:plain ({L}))/b", &.{});
    // The providers are checked first, as Buck2 does.
    try at.expectFails("    ctx.actions.declare_output(\"a\")\n    return 1\n", "//pkg:plain", "expected a list of Provider objects, got 1", &.{});
    // An analysis that declares nothing has nothing to bind; the handle has no attribute but `declare_output`.
    const none = at.repo("", "[hasattr(ctx.actions, \"run\"), repr(ctx.actions)]");
    try kit.expectOutcome(&none, "//pkg:plain", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=[False, \"<ctx.actions>\"])])");
}

test "outputs: an output's path is the same in two checkouts of the repository at different paths" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = at.repo(
        \\    out = ctx.actions.declare_output("p", "o.txt")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "[out, ctx.attrs.d[FileInfo].f]");
    var seen: [3][]const u8 = undefined;
    // Two directories at different depths, and the repository in memory.
    for (&seen, [_]?[]const u8{ "one", "checkout/two/deeper", null }) |*s, where| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        var dir: tree.DirTree = undefined;
        var root: ?std.fs.Dir = null;
        defer if (root) |*r| r.close();
        if (where) |w| {
            try tmp.dir.makePath(w);
            root = try tmp.dir.openDir(w, .{});
            try kit.writeRepo(root.?, &fs);
            dir = tree.DirTree.init(root.?);
        }
        var f: kit.Fixture = undefined;
        try f.initOn(a, &fs, if (where != null) dir.tree() else null);
        defer f.deinit();
        f.acting = true;
        const c = try f.analyse("//pkg:t");
        const items = c.providers[1].values[0].list.items.items;
        const mine = (try analysis.artifact.location(a, analysis.Artifact.fromValue(items[0]).?)).output;
        const dep = (try analysis.artifact.location(a, analysis.Artifact.fromValue(items[1]).?)).output;
        var none = t.FailingAllocator.init(a, .{ .fail_index = 0 });
        try t.expectError(error.OutOfMemory, analysis.artifact.location(none.allocator(), analysis.Artifact.fromValue(items[0]).?));
        s.* = try std.mem.concat(a, u8, &.{ mine, "\n", dep, "\n", try kit.repr(a, c.toValue()) });
        const hash: []const u8 = &f.cfg.bound.hash;
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "out/root/pkg/t__{s}/p/o.txt", .{hash}), mine);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "out/root/pkg/b__{s}/o/out.txt", .{hash}), dep);
    }
    try t.expectEqualStrings(seen[0], seen[1]);
    try t.expectEqualStrings(seen[0], seen[2]);
}

test "outputs: the list of conflicting outputs is written whole, and a writer that fills up fails at any length" {
    const owner: analysis.artifact.Owner = .{ .label = undefined, .text = "root//pkg:t (cfg)" };
    const one: analysis.artifact.Output = .{ .owner = &owner, .path = "q\"\\\t\n\r\x00\x01\x7f\u{e9}", .hidden = 0, .dir = false, .content_based = true, .declared_at = "f:1:1" };
    const two: analysis.artifact.Output = .{ .owner = &owner, .path = "d", .hidden = 0, .dir = true, .content_based = true, .declared_at = "f:2:3-4" };
    const list = [_]*const analysis.artifact.Output{ &one, &two };
    const want = "[\"q\\\"\\\\\\t\\n\\r\\0\\u{1}\\u{7f}\u{e9} declared at f:1:1\", \"d declared at f:2:3-4\"]";
    var buf: [want.len]u8 = undefined;
    for (0..want.len) |k| {
        var w: std.Io.Writer = .fixed(buf[0..k]);
        try t.expectError(error.WriteFailed, analysis.outputs.writeList(&w, &list));
    }
    var w: std.Io.Writer = .fixed(&buf);
    try analysis.outputs.writeList(&w, &list);
    try t.expectEqualStrings(want, w.buffered());
}
