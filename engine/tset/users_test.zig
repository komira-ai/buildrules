//! Transitive sets as rule sets that compile packages use them: each library's package a node over its dependencies' nodes, kept in
//! a provider with its definition; a binary's command line made of the include directories and package flags of every package below
//! it, each once; the packages walked with `traverse()`; and a chain of sets built one link at a time.

const std = @import("std");
const kit = @import("kit_test.zig");

const defs =
    \\PkgSet = transitive_set(args_projections = {
    \\    "include": lambda pkg: cmd_args(pkg, format = "-I{}", parent = 1),
    \\    "pkg": lambda pkg: cmd_args(pkg, format = "--pkg={}"),
    \\})
    \\PkgInfo = provider(fields = ["pkgs", "pkgs_def"])
    \\
    \\def _lib(ctx):
    \\    pkg = test_artifact(ctx.label.name + "/" + ctx.label.name + ".pkg")
    \\    pkgs = ctx.actions.tset(PkgSet, value = pkg, children = [d[PkgInfo].pkgs for d in ctx.attrs.deps])
    \\    return [DefaultInfo(), PkgInfo(pkgs = pkgs, pkgs_def = PkgSet)]
    \\
    \\lib = rule(impl = _lib, attrs = {"deps": attrs.list(attrs.dep(), default = [])})
    \\
    \\def _bin(ctx):
    \\    infos = [d[PkgInfo] for d in ctx.attrs.deps]
    \\    same = [info.pkgs_def == PkgSet for info in infos]
    \\    pkgs = ctx.actions.tset(PkgSet, children = [info.pkgs for info in infos])
    \\    cmd = cmd_args("compile", pkgs.project_as_args("include", ordering = "preorder"), pkgs.project_as_args("pkg"))
    \\    walked = []
    \\    for pkg in pkgs.traverse():
    \\        walked.append(pkg.short_path)
    \\    chain = None
    \\    for x in ["x1", "x2", "x3"]:
    \\        chain = ctx.actions.tset(PkgSet, value = test_artifact(x + "/" + x + ".pkg"), children = [chain] if chain else [])
    \\    return [DefaultInfo(), PkgInfo(pkgs = [same, get_args(cmd), len(cmd.inputs), walked, list(pkgs.traverse())[0].basename, get_args(chain.project_as_args("pkg"))], pkgs_def = PkgSet)]
    \\
    \\bin = rule(impl = _bin, attrs = {"deps": attrs.list(attrs.dep())})
    \\
;

const build =
    \\load("//pkg:defs.bzl", "bin", "lib")
    \\lib(name = "a")
    \\lib(name = "b", deps = [":a"])
    \\lib(name = "c", deps = [":a", ":b"])
    \\bin(name = "t", deps = [":b", ":c"])
    \\
;

test "users: a binary's command line holds each package below it once, include directories and package flags in preorder" {
    const fs = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build } };
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ kit.default_info ++ ", PkgInfo(pkgs=[" ++
        "[True, True], " ++
        "[\"compile\", \"-I./b\", \"-I./a\", \"-I./c\", \"--pkg=b/b.pkg\", \"--pkg=a/a.pkg\", \"--pkg=c/c.pkg\"], " ++
        "2, " ++
        "[\"b/b.pkg\", \"a/a.pkg\", \"c/c.pkg\"], " ++
        "\"b.pkg\", " ++
        "[\"--pkg=x3/x3.pkg\", \"--pkg=x2/x2.pkg\", \"--pkg=x1/x1.pkg\"]" ++
        "], pkgs_def=PkgSet)])");
}
