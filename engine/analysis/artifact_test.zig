//! Artifacts (artifact.zig): source artifacts, declared outputs before and after they are bound and once their analysis is done,
//! projections, output artifacts, and what an action may read and write. The `ctx.actions` of these tests is the kit's `Acting`, whose
//! `run(inputs = [...], outputs = [...])` reads and binds artifacts as the module of actions will.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const analysis = @import("analysis.zig");
const t = std.testing;

/// The head of `pkg/defs.bzl`: the implementation of `r` starts on line 2, its body on line 3.
const defs_head =
    \\OutInfo = provider(fields = ["out"])
    \\def _t(ctx):
    \\
;

/// The rest of `pkg/defs.bzl`: `b` declares `o/out.txt`, binds it and returns it, a projection of it and its output artifact as
/// `FileInfo`; `r` (the implementation `_t`) takes an optional source `src` and an optional dependency `d`.
const defs_tail =
    \\FileInfo = provider(fields = ["f", "p", "o"])
    \\def _b(ctx):
    \\    out = ctx.actions.declare_output("o", "out.txt")
    \\    ctx.actions.run(outputs = [out.as_output()])
    \\    return [DefaultInfo(), FileInfo(f = out, p = out.project("x"), o = out.as_output())]
    \\b = rule(impl = _b, attrs = {})
    \\r = rule(impl = _t, attrs = {
    \\    "src": attrs.option(attrs.source(allow_directory = True), default = None),
    \\    "d": attrs.option(attrs.dep(), default = None),
    \\})
    \\
;

/// The targets: `//pkg:t` reads `a.c` and depends on `//pkg:b`; `//pkg:plain` has neither; `//pkg:dir` reads the directory `sub`,
/// `//pkg:here` the package's own directory, `//pkg:lab` a target as its source; `//:top` is in the root package.
const pkg_rules =
    \\load("//pkg:defs.bzl", "b", "r")
    \\b(name = "b")
    \\r(name = "t", src = "a.c", d = ":b")
    \\r(name = "plain")
    \\r(name = "dir", src = "sub")
    \\r(name = "here", src = ".")
    \\r(name = "lab", src = ":b")
    \\
;

/// `pkg/defs.bzl` with `_t` running `body` (lines indented 4 spaces) and returning `OutInfo(out = <out>)`.
pub fn defs(comptime body: []const u8, comptime out: []const u8) []const u8 {
    return defs_head ++ body ++ "    return [DefaultInfo(), OutInfo(out = " ++ out ++ ")]\n" ++ defs_tail;
}

/// The repository of the tests: `defs(body, out)`, the packages and their files.
pub fn repo(comptime body: []const u8, comptime out: []const u8) [6][2][]const u8 {
    return .{
        .{ "pkg/defs.bzl", defs(body, out) },
        .{ "pkg/RULES", pkg_rules },
        .{ "pkg/a.c", "int a;\n" },
        .{ "pkg/sub/x.h", "int x;\n" },
        .{ "RULES", "load(\"//pkg:defs.bzl\", \"r\")\nr(name = \"top\", src = \"top.c\")\n" },
        .{ "top.c", "int top;\n" },
    };
}

/// Where `needle`, which `defs(body, out)` holds once, is written in it (out_path.zig, `site`).
pub fn siteOf(a: Allocator, comptime body: []const u8, comptime out: []const u8, needle: []const u8) ![]const u8 {
    const text = comptime defs(body, out);
    const i = std.mem.indexOf(u8, text, needle).?;
    try t.expect(std.mem.indexOfPos(u8, text, i + 1, needle) == null);
    return analysis.out_path.site(a, "root//pkg/defs.bzl", text, i, i + needle.len);
}

/// Expects the analysis of `target` (`repo(body, out)`, each `ctx.actions` the kit's `Acting`) to return `OutInfo(out = <want>)`,
/// `want` with each `@` replaced by the next of `sites`, the places in the file of the `needles`.
pub fn expectOut(comptime body: []const u8, comptime out: []const u8, target: []const u8, comptime want: []const u8, needles: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime repo(body, out);
    const filled = try fill(a, body, out, want, needles);
    try kit.expectOutcomeOf(&fs, target, try std.mem.concat(a, u8, &.{ "storable true: Providers([", pt.default_info, ", OutInfo(out=", filled, ")])" }), true);
}

/// Expects the analysis of `target` (`expectOut`) to fail with `message`, its `@`s filled as `expectOut` fills them.
pub fn expectFails(comptime body: []const u8, target: []const u8, comptime message: []const u8, needles: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime repo(body, "None");
    try kit.expectRefusedOf(&fs, target, try fill(a, body, "None", message, needles), true);
}

fn fill(a: Allocator, comptime body: []const u8, comptime out: []const u8, text: []const u8, needles: []const []const u8) ![]const u8 {
    var result: std.ArrayList(u8) = .empty;
    var next: usize = 0;
    for (text) |c| {
        if (c != '@') {
            try result.append(a, c);
            continue;
        }
        try result.appendSlice(a, try siteOf(a, body, out, needles[next]));
        next += 1;
    }
    try t.expectEqual(needles.len, next);
    return result.items;
}

test "artifact: a declared output's attributes, and how it is written before and after an action binds it" {
    const body =
        \\    out = ctx.actions.declare_output("p/q", "dir/out.tar.gz")
        \\    before = [repr(out), out.basename, out.extension, out.is_source, out.owner, out.short_path, type(out)]
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    ;
    try expectOut(body, "before + [repr(out), repr(out.owner), out.owner == ctx.label, type(out.owner)]", "//pkg:plain",
        \\["<build artifact dir/out.tar.gz declared at @>", "out.tar.gz", ".gz", False, None, "dir/out.tar.gz", "Artifact", "<build artifact dir/out.tar.gz declared at @ bound to root//pkg:plain ({L})>", "root//pkg:plain ({L})", True, "Label"]
    , &.{ "ctx.actions.declare_output(\"p/q\", \"dir/out.tar.gz\")", "ctx.actions.declare_output(\"p/q\", \"dir/out.tar.gz\")" });
}

test "artifact: dir() of an artifact, and an attribute it does not have" {
    const body =
        \\    out = ctx.actions.declare_output("out")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    ;
    try expectOut(body, "[dir(out), hasattr(out, \"nope\"), hasattr(out, \"with_associated_artifacts\"), hasattr(out, \"without_associated_artifacts\"), hasattr(out.as_output(), \"with_associated_artifacts\"), out.extension]", "//pkg:plain",
        \\[["as_output", "basename", "extension", "is_source", "owner", "project", "short_path", "with_associated_artifacts", "without_associated_artifacts"], False, True, True, False, ""]
    , &.{});
}

test "artifact: the extension of a name follows its last dot, not a leading one" {
    const body =
        \\    names = ["a", ".bashrc", "a.", "a.b.c", "x.y/z", "d/.e", "d.d/f.g"]
        \\    outs = [ctx.actions.declare_output(n) for n in names]
        \\    ctx.actions.run(outputs = outs)
        \\
    ;
    try expectOut(body, "[(o.basename, o.extension) for o in outs]", "//pkg:plain",
        \\[("a", ""), (".bashrc", ""), ("a.", "."), ("a.b.c", ".c"), ("z", ""), (".e", ""), ("f.g", ".g")]
    , &.{});
}

test "artifact: the short_path of a projected artifact: the declared name and the projection, less a prefix and what hide_prefix hides" {
    const body =
        \\    d = ctx.actions.declare_output("pre", "tree", dir = True)
        \\    ctx.actions.run(outputs = [d.as_output()])
        \\    x = d.project("a/b.txt")
        \\    h = d.project("a/b.txt", hide_prefix = True)
        \\    hh = h.project("c", hide_prefix = True)
        \\
    ;
    try expectOut(body, "[d.short_path, x.short_path, x.basename, x.extension, h.short_path, hh.short_path, d.project(\"\") == d, x == d.project(\"a\").project(\"b.txt\"), x == h, repr(x), repr(h), x.owner == d.owner]", "//pkg:plain",
        \\["tree", "tree/a/b.txt", "b.txt", ".txt", "a/b.txt", "c", True, True, False, "<build artifact tree/a/b.txt declared at @ bound to root//pkg:plain ({L})>", "<build artifact a/b.txt declared at @ bound to root//pkg:plain ({L})>", True]
    , &.{ "ctx.actions.declare_output(\"pre\", \"tree\", dir = True)", "ctx.actions.declare_output(\"pre\", \"tree\", dir = True)" });
}

test "artifact: project() takes one path by position and hide_prefix by name, and refuses a path Buck2 refuses" {
    const body = "    d = ctx.actions.declare_output(\"d\", dir = True)\n";
    try expectFails(body ++ "    d.project(1)\n", "//pkg:plain", "project: for parameter path: got int, want str", &.{});
    try expectFails(body ++ "    d.project(\"a\", hide_prefix = 1)\n", "//pkg:plain", "project: for parameter hide_prefix: got int, want bool", &.{});
    try expectFails(body ++ "    d.project()\n", "//pkg:plain", "project: missing argument for path", &.{});
    try expectFails(body ++ "    d.project(path = \"a\")\n", "//pkg:plain", "project: unexpected keyword argument \"path\"", &.{});
    try expectFails(body ++ "    d.project(\"../a\")\n", "//pkg:plain", "expected a normalized path but got an un-normalized path instead: `../a`", &.{});
    try expectFails(body ++ "    d.project(\"/a\")\n", "//pkg:plain", "expected a relative path but got an absolute path instead: `/a`", &.{});
}

test "artifact: as_output() gives the OutputArtifact of a declared output, with the attributes they share and as_input()" {
    const body =
        \\    out = ctx.actions.declare_output("sub", "o.txt")
        \\    o = out.as_output()
        \\    before = [repr(o), type(o), dir(o), o.basename, o.extension, o.short_path, o.is_source, o.owner, hasattr(o, "nope")]
        \\    same = [o == out.as_output(), o == out, o != out, o == "x", out == 1, len(dict([(o, 1), (out.as_output(), 2), (out, 3)])), o.as_input() == out]
        \\    ctx.actions.run(outputs = [o])
        \\
    ;
    try expectOut(body, "before + same + [repr(o.owner), repr(out.project(\"x\").as_output())]", "//pkg:plain",
        \\["<output artifact for o.txt>", "OutputArtifact", ["as_input", "basename", "extension", "is_source", "owner", "short_path"], "o.txt", ".txt", "o.txt", False, None, False, True, False, True, False, False, 2, True, "root//pkg:plain ({L})", "<output artifact for o.txt/x>"]
    , &.{});
    try expectFails("    ctx.actions.declare_output(\"x\").as_output(1)\n", "//pkg:plain", "as_output: got 1 arguments, want at most 0", &.{});
    try expectFails("    ctx.actions.declare_output(\"x\").as_output().as_input(1)\n", "//pkg:plain", "as_input: got 1 arguments, want at most 0", &.{});
}

test "artifact: two artifacts are one dict key when they are one file projected alike" {
    const body =
        \\    a = ctx.actions.declare_output("a")
        \\    b = ctx.actions.declare_output("b")
        \\    ctx.actions.run(outputs = [a.as_output(), b.as_output()])
        \\
    ;
    try expectOut(body, "[len(dict([(a, 1), (b, 2), (a.project(\"x\"), 3), (a.project(\"x\"), 4), (a.project(\"x\", hide_prefix = True), 5)])), a == b, a == a.project(\"\"), ctx.attrs.src == None]", "//pkg:plain",
        \\[4, False, True, True]
    , &.{});
}

test "artifact: an output is read by an action only once it is bound (defect: an unbound output read as an empty path)" {
    try expectFails(
        \\    out = ctx.actions.declare_output("out.txt")
        \\    ctx.actions.run(inputs = [out])
        \\
    , "//pkg:plain", "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:plain ({L}))/out.txt", &.{});
    // A projection of it names the output itself, as Buck2 does.
    try expectFails(
        \\    out = ctx.actions.declare_output("p", "d")
        \\    ctx.actions.run(inputs = [out.project("x")])
        \\
    , "//pkg:plain", "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:plain ({L}))/p/d", &.{});
    // Once an action binds it, a later action reads it and its projections.
    try expectOut(
        \\    out = ctx.actions.declare_output("d", dir = True)
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\    ctx.actions.run(inputs = [out, out.project("x")])
        \\
    , "out.short_path", "//pkg:plain", "\"d\"", &.{});
}

test "artifact: as_output() is taken only where an action writes; read as an input, it is refused" {
    try expectFails(
        \\    out = ctx.actions.declare_output("out.txt")
        \\    ctx.actions.run(inputs = [out.as_output()], outputs = [out.as_output()])
        \\
    , "//pkg:plain", "Cannot add an unfrozen output artifact to a command line. Output artifacts must be declared and bound to an action before they can be used in command lines (internal error)", &.{});
    // Still refused as an input once it is bound.
    try expectFails(
        \\    out = ctx.actions.declare_output("out.txt")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\    ctx.actions.run(inputs = [out.as_output()])
        \\
    , "//pkg:plain", "Cannot add an unfrozen output artifact to a command line. Output artifacts must be declared and bound to an action before they can be used in command lines (internal error)", &.{});
    // An action may also be given the declared artifact itself as its output; what is neither is no artifact to the action.
    try expectOut(
        \\    out = ctx.actions.declare_output("out.txt")
        \\    ctx.actions.run(outputs = [out])
        \\
    , "repr(out.owner)", "//pkg:plain", "\"root//pkg:plain ({L})\"", &.{});
    try expectFails("    ctx.actions.run(inputs = [\"x\"])\n", "//pkg:plain", "run: for parameter inputs: got string, want Artifact", &.{});
    try expectFails("    ctx.actions.run(outputs = [\"x\"])\n", "//pkg:plain", "run: for parameter outputs: got string, want OutputArtifact", &.{});
}

test "artifact: an output is bound to one action; binding it again to that action is no change, to another is refused" {
    try expectOut(
        \\    out = ctx.actions.declare_output("d", dir = True)
        \\    ctx.actions.run(outputs = [out.as_output(), out.project("a").as_output(), out])
        \\
    , "repr(out.owner)", "//pkg:plain", "\"root//pkg:plain ({L})\"", &.{});
    try expectFails(
        \\    out = ctx.actions.declare_output("p", "out.txt")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "//pkg:plain", "Attempted to bind an artifact which was already bound\n  Artifact: `(root//pkg:plain ({L}))/p/out.txt`, action: (target: `root//pkg:plain ({L})`, id: `0`)", &.{});
}

test "artifact: a source artifact: its attributes, how it is written, and that it is never an output" {
    const out = "[repr(s), s.basename, s.extension, s.is_source, s.owner, s.short_path, json.encode(s), s == ctx.attrs.src, repr(s.project(\"x\")), s.project(\"x\").short_path]";
    try expectOut("    s = ctx.attrs.src\n    ctx.actions.run(inputs = [s])\n", out, "//pkg:t",
        \\["<source artifact pkg/a.c>", "a.c", ".c", True, None, "a.c", "\"<source artifact pkg/a.c>\"", True, "<source artifact pkg/a.c/x>", "a.c/x"]
    , &.{});
    // A directory of the package, and a file of the root package.
    try expectOut("    s = ctx.attrs.src\n", "[repr(s), s.short_path, s.project(\"x.h\").basename, s.project(\"x.h\", hide_prefix = True).short_path]", "//pkg:dir",
        \\["<source artifact pkg/sub>", "sub", "x.h", "x.h"]
    , &.{});
    try expectOut("    s = ctx.attrs.src\n", "[repr(s), s.short_path]", "//:top",
        \\["<source artifact top.c>", "top.c"]
    , &.{});
    // The package's own directory has no name.
    try expectOut("    s = ctx.attrs.src\n", "[repr(s), s.short_path, s.project(\"a.c\").basename]", "//pkg:here",
        \\["<source artifact pkg>", "", "a.c"]
    , &.{});
    try expectFails("    ctx.attrs.src.basename\n", "//pkg:here", "Artifact has no file name: ``", &.{});
    try expectFails("    ctx.attrs.src.extension\n", "//pkg:here", "Artifact has no file name: ``", &.{});
    try expectFails("    ctx.attrs.src.as_output()\n", "//pkg:t", "attempted to use source artifact <source artifact pkg/a.c> as the output of an action. Source artifacts may not be outputs.", &.{});
    try expectFails("    ctx.actions.run(outputs = [ctx.attrs.src])\n", "//pkg:t", "attempted to use source artifact <source artifact pkg/a.c> as the output of an action. Source artifacts may not be outputs.", &.{});
}

test "artifact: a source naming a target is refused naming the attribute, as the analysis does not resolve it yet" {
    try expectFails("", "//pkg:lab", "attribute `src` of `root//pkg:lab ({L})` holds a value of kind `source_label`, which the analysis does not resolve yet", &.{});
}

test "artifact: a dependency's artifacts are those of a finished analysis: written with their path and owner, never an output again" {
    const out = "[repr(f.f), repr(f.p), repr(f.o), f.f.short_path, repr(f.f.owner), f.f.is_source, json.encode(f.f), repr(f.o.as_input()), f.o.as_input() == f.f, f.o == f.f, repr(f.o.owner)]";
    try expectOut("    f = ctx.attrs.d[FileInfo]\n    ctx.actions.run(inputs = [f.f, f.p])\n", out, "//pkg:t",
        \\["<build artifact o/out.txt bound to root//pkg:b ({L})>", "<build artifact o/out.txt/x bound to root//pkg:b ({L})>", "<output artifact for out.txt>", "out.txt", "root//pkg:b ({L})", False, "\"<build artifact o/out.txt bound to root//pkg:b ({L})>\"", "<build artifact o/out.txt bound to root//pkg:b ({L})>", True, False, "root//pkg:b ({L})"]
    , &.{});
    const refusal = "attempted to use artifact <build artifact o/out.txt bound to root//pkg:b ({L})> as the output of an action, but it was already used by another action in root//pkg:b ({L})";
    try expectFails("    ctx.attrs.d[FileInfo].f.as_output()\n", "//pkg:t", refusal, &.{});
    try expectFails("    ctx.actions.run(outputs = [ctx.attrs.d[FileInfo].f])\n", "//pkg:t", refusal, &.{});
    try expectFails("    ctx.actions.run(outputs = [ctx.attrs.d[FileInfo].o])\n", "//pkg:t", refusal, &.{});
    try expectFails("    ctx.actions.run(inputs = [ctx.attrs.d[FileInfo].o])\n", "//pkg:t", "Cannot add an unfrozen output artifact to a command line. Output artifacts must be declared and bound to an action before they can be used in command lines (internal error)", &.{});
}

test "artifact: an output is written to JSON once its analysis is done, never during it; an output artifact never" {
    try expectFails("    json.encode(ctx.actions.declare_output(\"a\"))\n", "//pkg:plain", "Operation `serde::serialize` not supported on type `Artifact`", &.{});
    try expectFails("    json.encode(ctx.actions.declare_output(\"a\").as_output())\n", "//pkg:plain", "Operation `serde::serialize` not supported on type `OutputArtifact`", &.{});
}

/// The artifacts `//pkg:t` returns in its `OutInfo` list.
fn returned(c: *const analysis.Collection) ![]const *const analysis.Artifact {
    const items = c.providers[1].values[0].list.items.items;
    const out = try t.allocator.alloc(*const analysis.Artifact, items.len);
    for (items, out) |v, *x| x.* = analysis.Artifact.fromValue(v).?;
    return out;
}

test "artifact: where an artifact is: a source's path below its cell, an output's below the project's root" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = repo(
        \\    out = ctx.actions.declare_output("p", "o.txt")
        \\    d = ctx.actions.declare_output("d", dir = True)
        \\    ctx.actions.run(outputs = [out.as_output(), d.as_output()])
        \\
    , "[ctx.attrs.src, out, d.project(\"x/y\", hide_prefix = True), ctx.attrs.d[FileInfo].p]");
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    f.acting = true;
    const xs = try returned(try f.analyse("//pkg:t"));
    defer t.allocator.free(xs);
    const hash: []const u8 = &f.cfg.bound.hash;
    const src = try analysis.artifact.location(a, xs[0]);
    try t.expectEqualStrings("root", src.source.cell);
    try t.expectEqualStrings("pkg/a.c", src.source.path);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "out/root/pkg/t__{s}/p/o.txt", .{hash}), (try analysis.artifact.location(a, xs[1])).output);
    // A projection is below its output, whatever it hides from its short path.
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "out/root/pkg/t__{s}/d/x/y", .{hash}), (try analysis.artifact.location(a, xs[2])).output);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "out/root/pkg/b__{s}/o/out.txt/x", .{hash}), (try analysis.artifact.location(a, xs[3])).output);
    try t.expect(xs[0].output() == null);
}

test "artifact: a directory output is declared with dir = True and has no tree until the executor gives it one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = repo(
        \\    d = ctx.actions.declare_output("d", dir = True)
        \\    f = ctx.actions.declare_output("f", has_content_based_path = False)
        \\    ctx.actions.run(outputs = [d.as_output(), f.as_output()])
        \\
    , "[d, f, d.project(\"x\")]");
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    f.acting = true;
    const xs = try returned(try f.analyse("//pkg:plain"));
    defer t.allocator.free(xs);
    const d = xs[0].output().?;
    const file = xs[1].output().?;
    try t.expect(d.dir and !file.dir);
    try t.expect(d.content_based and !file.content_based);
    try t.expectEqual(@as(?analysis.artifact.Digest, null), d.tree);
    try t.expectEqual(@as(?u32, 0), d.action);
    // A projection is below the same output: the tree the executor sets is the one it reads.
    try t.expect(xs[2].output().? == d);
    d.tree = [_]u8{0xab} ** 32;
    try t.expectEqual(@as(u8, 0xab), xs[2].output().?.tree.?[31]);
}

test "artifact: every artifact value is written whole, and a writer that fills up fails at any length" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = repo(
        \\    out = ctx.actions.declare_output("p", "o.txt")
        \\    early = [out, out.as_output()]
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "early + [out, ctx.attrs.src, ctx.attrs.d[FileInfo].f, ctx.attrs.d[FileInfo].o, ctx.actions]");
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &fs);
    defer f.deinit();
    f.acting = true;
    const c = try f.analyse("//pkg:t");
    try kit.expectWritten(c.toValue());
}

/// A source artifact `a`, `b` and `c`, an output `o` bound by a run, and an output `u` not bound yet.
const assoc_head =
    \\    a = test_artifact("a.c")
    \\    b = test_artifact("b.c")
    \\    c = test_artifact("c.c")
    \\    o = ctx.actions.declare_output("o")
    \\    ctx.actions.run(outputs = [o.as_output()])
    \\
;

test "artifact: with_associated_artifacts gives the artifact carrying them, read by a command line with it and kept by a projection; without_associated_artifacts drops them" {
    try expectOut(assoc_head ++
        \\    x = o.with_associated_artifacts([a])
        \\    y = x.with_associated_artifacts([b])
        \\    z = y.without_associated_artifacts()
        \\
    , "[render_args(cmd_args(x)).inputs, render_args(cmd_args(y)).inputs, render_args(cmd_args(y.project(\"p\"))).inputs, render_args(cmd_args(z)).inputs, z == o, o.without_associated_artifacts() == o, y.short_path, y.basename, type(y), repr(y) == repr(o), a.with_associated_artifacts([]) == a]", "//pkg:plain",
        \\[["a.c", "out/plain/o"], ["a.c", "b.c", "out/plain/o"], ["a.c", "b.c", "out/plain/o/p"], ["out/plain/o"], True, True, "o", "o", "Artifact", True, True]
    , &.{});
}

test "artifact: what an artifact carries is part of its identity: equal only to one carrying the same artifacts in the same order (defect: equal to the artifact it was made from)" {
    try expectOut(assoc_head ++
        \\    x = o.with_associated_artifacts([a])
        \\
    , "[x == o, o == x, x == o.with_associated_artifacts([a]), x == o.with_associated_artifacts([a, a]), x == x.with_associated_artifacts([a]), o.with_associated_artifacts([a, b]) == o.with_associated_artifacts([b, a]), o.with_associated_artifacts([a, b]) == o.with_associated_artifacts([a]).with_associated_artifacts([b]), len(dict([(o, 1), (x, 2), (o.with_associated_artifacts([a]), 3)])), len(dict([(o, 1), (o.without_associated_artifacts(), 2)])), x.project(\"p\") == o.project(\"p\").with_associated_artifacts([a])]", "//pkg:plain",
        \\[False, False, True, True, True, False, True, 2, 1, True]
    , &.{});
}

test "artifact: an artifact carrying others is equal to no other kind of value, and no output artifact is equal to it" {
    try expectOut(assoc_head ++
        \\    x = o.with_associated_artifacts([a])
        \\
    , "[x == 1, x == None, x == \"o\", x == o.as_output(), o.as_output() == x, a == a.with_associated_artifacts([b]), a.with_associated_artifacts([b]) == a.with_associated_artifacts([b]), len(dict([(a, 2), (b, 3), (a.with_associated_artifacts([b]), 4), (a.with_associated_artifacts([b]), 5)])), o.as_output() == 1, o.as_output() == None, o.as_output() == o.as_output()]", "//pkg:plain",
        \\[False, False, False, False, False, False, True, 3, False, False, True]
    , &.{});
}

test "artifact: an artifact is associated alone: what it carries is not read through the artifact that carries it" {
    try expectOut(assoc_head ++
        \\    s = b.with_associated_artifacts([c])
        \\    w = o.with_associated_artifacts([s])
        \\    both = o.with_associated_artifacts([s, b])
        \\
    , "[render_args(cmd_args(s)).inputs, render_args(cmd_args(w)).inputs, render_args(cmd_args(both)).inputs, w == o.with_associated_artifacts([b]), both == o.with_associated_artifacts([b])]", "//pkg:plain",
        \\[["b.c", "c.c"], ["b.c", "out/plain/o"], ["b.c", "out/plain/o"], True, True]
    , &.{});
}

test "artifact: with_associated_artifacts takes a list of artifacts, each bound, and nothing else, with Buck2's words" {
    const list = "Type of parameter `artifacts` doesn't match, expected `list[Artifact]`, actual `";
    try expectFails(assoc_head ++ "    o.with_associated_artifacts(a)\n", "//pkg:plain", list ++ "Artifact (repr: <source artifact a.c>)`", &.{});
    try expectFails(assoc_head ++ "    o.with_associated_artifacts((a,))\n", "//pkg:plain", list ++ "tuple (repr: (<source artifact a.c>,))`", &.{});
    try expectFails(assoc_head ++ "    o.with_associated_artifacts([a, 1])\n", "//pkg:plain", list ++ "list (repr: [<source artifact a.c>, 1])`", &.{});
    try expectFails(assoc_head ++ "    o.with_associated_artifacts([ctx.actions.declare_output(\"v\").as_output()])\n", "//pkg:plain", list ++ "list (repr: [<output artifact for v>])`", &.{});
    try expectFails(assoc_head ++ "    o.with_associated_artifacts()\n", "//pkg:plain", "with_associated_artifacts: missing argument for artifacts", &.{});
    try expectFails(assoc_head ++ "    o.without_associated_artifacts(1)\n", "//pkg:plain", "without_associated_artifacts: got 1 arguments, want at most 0", &.{});
    try expectFails(assoc_head ++
        \\    u = ctx.actions.declare_output("u")
        \\    a.with_associated_artifacts([b, u])
        \\
    , "//pkg:plain", "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:plain ({L}))/u", &.{});
}
