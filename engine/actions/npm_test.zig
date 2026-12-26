//! `ctx.actions.npm_unpack`, `ctx.actions.npm_tree` and `ctx.actions.npm_scripts` (npm.zig): their records, what their results carry,
//! and their refusals. A tree's record is described as its packages, each `<path>=#<input>` or `<path>=bundled`, then its bins as
//! `{name=file, ...}`, then its links, each `<path>-><directory>`; a scripts record as `<path> <name>@<version>`.

const std = @import("std");
const kit = @import("kit_test.zig");

/// A body that unpacks two tarballs as `u` and `v`, then runs `call`.
fn tree(comptime call: []const u8) []const u8 {
    return "    u = ctx.actions.npm_unpack(\"u\", test_artifact(\"a.tgz\"), name = \"a\", version = \"1.0.0\")\n" ++
        "    v = ctx.actions.npm_unpack(\"v\", test_artifact(\"b.tgz\"), name = \"b\", version = \"2.0.0\")\n    " ++ call ++ "\n";
}

test "npm: npm_unpack registers one record: the output's path as its identifier, the tarball as its one input, a directory output, the name and version; its result carries nothing" {
    try kit.expectBody(
        \\    a = ctx.actions.npm_unpack("a", test_artifact("a.tgz"), name = "left-pad", version = "1.3.0")
        \\    o = ctx.actions.declare_output("b", dir = True)
        \\    b = ctx.actions.npm_unpack(o.as_output(), a, name = "@s/b", version = "0.0.1-rc.1")
        \\    out = [a, test_associated(a)]
    , "[<build artifact a bound to root//:t ({L})>, []]" ++
        "\nnpm_unpack a [src root//a.tgz] -> [{t}/a directory]: left-pad@1.3.0" ++
        "\nnpm_unpack b [out {t}/a #0 tree {t}/a] -> [{t}/b directory]: @s/b@0.0.1-rc.1");
}

test "npm: npm_tree registers its packages in the order of the dict, a bundled one with no input, one unpacked directory at two paths as one input, each package's bins attached to it; its result carries nothing" {
    try kit.expectBody(
        \\    u = ctx.actions.npm_unpack("u", test_artifact("a.tgz"), name = "a", version = "1.0.0")
        \\    v = ctx.actions.npm_unpack("v", test_artifact("b.tgz"), name = "b", version = "2.0.0")
        \\    r = ctx.actions.npm_tree("tree", {
        \\        "node_modules/b": v,
        \\        "node_modules/a": u,
        \\        "node_modules/a/node_modules/c": None,
        \\        "x/node_modules/a": u,
        \\    }, bins = {"x/node_modules/a": {"a": "bin/a.js", "a2": "bin/a2.js"}, "node_modules/b": {}})
        \\    out = [r, test_associated(r)]
    , "[<build artifact tree bound to root//:t ({L})>, []]" ++
        "\nnpm_unpack u [src root//a.tgz] -> [{t}/u directory]: a@1.0.0" ++
        "\nnpm_unpack v [src root//b.tgz] -> [{t}/v directory]: b@2.0.0" ++
        "\nnpm_tree tree [out {t}/v #1 tree {t}/v, out {t}/u #0 tree {t}/u] -> [{t}/tree directory]: " ++
        "node_modules/b=#0 node_modules/a=#1 node_modules/a/node_modules/c=bundled x/node_modules/a=#1{a=bin/a.js, a2=bin/a2.js}");
}

test "npm: npm_tree of no packages, and of bundled packages only with an empty `bins`, registers a tree" {
    try kit.expectBody(
        \\    ctx.actions.npm_tree("e", {})
        \\    ctx.actions.npm_tree("f", {"node_modules/p": None}, bins = {})
    , "ok" ++
        "\nnpm_tree e [] -> [{t}/e directory]: " ++
        "\nnpm_tree f [] -> [{t}/f directory]: node_modules/p=bundled");
}

test "npm: npm_tree refuses a path that is not below the tree, before anything else of the dict is looked at (defect: a package laid out above the tree)" {
    const m = "npm_tree: the path `";
    const tail = "` is not below the tree";
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"\": u})"), m ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"/node_modules/a\": u})"), m ++ "/node_modules/a" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/../a\": u})"), m ++ "node_modules/../a" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/./a\": u})"), m ++ "node_modules/./a" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules//a\": u})"), m ++ "node_modules//a" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a/\": u})"), m ++ "node_modules/a/" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"..\": u})"), m ++ ".." ++ tail);
    // The first path that is refused is named.
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u, \"/b\": v, \"c\": v})"), m ++ "/b" ++ tail);
}

test "npm: npm_tree refuses a path with no node_modules above its last name (defect: a package installed outside node_modules)" {
    const m = "npm_tree: the path `";
    const tail = "` is not in a node_modules directory";
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"a\": u})"), m ++ "a" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules\": u})"), m ++ "node_modules" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"lib/a\": u})"), m ++ "lib/a" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"a/node_modules\": u})"), m ++ "a/node_modules" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"my_node_modules/a\": u})"), m ++ "my_node_modules/a" ++ tail);
}

test "npm: npm_tree refuses `bins` naming a path that `packages` does not have (defect: a bin of no package)" {
    const m = "npm_tree: `bins` names `";
    const tail = "`, which is not a path of `packages`";
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/b\": {\"b\": \"b.js\"}})"), m ++ "node_modules/b" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {}, bins = {\"\": {}})"), m ++ tail);
}

test "npm: npm_tree refuses a bin whose name is not a name, by the path and the name (defect: a link written outside .bin)" {
    const m = "npm_tree: `node_modules/a` has the bin `";
    const tail = "`, which is not a name";
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/a\": {\"\": \"a.js\"}})"), m ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/a\": {\".\": \"a.js\"}})"), m ++ "." ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/a\": {\"..\": \"a.js\"}})"), m ++ ".." ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/a\": {\"x/y\": \"a.js\"}})"), m ++ "x/y" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/a\": {\"x\\\\y\": \"a.js\"}})"), m ++ "x\\y" ++ tail);
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/a\": {\"x\\x00y\": \"a.js\"}})"), m ++ "x\x00y" ++ tail);
    // A name is looked at before its file.
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/a\": {\"..\": \"/x\"}})"), m ++ ".." ++ tail);
}

test "npm: npm_tree refuses a bin's file that is not a path below the package (defect: a link to a file outside the package)" {
    const m = "npm_tree: `node_modules/a` has the bin `a` at `";
    const tail = "`, which is not a path below the package";
    inline for (.{ "../x", "/x", "a//b", "", "./a", "a/..", "a/" }) |f| {
        try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, bins = {\"node_modules/a\": {\"a\": \"" ++ f ++ "\"}})"), m ++ f ++ tail);
    }
}

test "npm: npm_tree registers each link to a workspace member, in the order of the dict, after the packages: its path and the member's directory, the root as `\"\"` (defect: a link lost, or its directory changed on the way)" {
    try kit.expectBody(
        \\    v = ctx.actions.npm_unpack("v", test_artifact("b.tgz"), name = "b", version = "2.0.0")
        \\    ctx.actions.npm_tree("tree", {"packages/one/node_modules/b": v}, links = {
        \\        "node_modules/one": "packages/one",
        \\        "node_modules/@s/two": "packages/two",
        \\        "node_modules/self": "",
        \\    })
        \\    ctx.actions.npm_tree("e", {}, links = {})
    , "ok" ++
        "\nnpm_unpack v [src root//b.tgz] -> [{t}/v directory]: b@2.0.0" ++
        "\nnpm_tree tree [out {t}/v #0 tree {t}/v] -> [{t}/tree directory]: " ++
        "packages/one/node_modules/b=#0 node_modules/one->packages/one node_modules/@s/two->packages/two node_modules/self->" ++
        "\nnpm_tree e [] -> [{t}/e directory]: ");
}

test "npm: npm_tree refuses a link whose path is not below the tree or not in a node_modules directory, by the words of a package's path (defect: a link made above the tree or outside node_modules)" {
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {}, links = {\"../node_modules/m\": \"m\"})"), "npm_tree: the path `../node_modules/m` is not below the tree");
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {}, links = {\"\": \"m\"})"), "npm_tree: the path `` is not below the tree");
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {}, links = {\"m\": \"m\"})"), "npm_tree: the path `m` is not in a node_modules directory");
}

test "npm: npm_tree refuses a link at a path `packages` has too (defect: a package and a link at one path, one of them silently lost)" {
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": u}, links = {\"node_modules/a\": \"packages/a\"})"), "npm_tree: the path `node_modules/a` is in `packages` and in `links`");
    try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {\"node_modules/a\": None}, links = {\"node_modules/a\": \"packages/a\"})"), "npm_tree: the path `node_modules/a` is in `packages` and in `links`");
}

test "npm: npm_tree refuses a link to a directory that is not below the tree, as a link outside the directory of the lockfile is (defect: a symlink out of the tree)" {
    const m = "npm_tree: the link `node_modules/m` points to `";
    const tail = "`, which is not a directory below the tree";
    inline for (.{ "..", "../other", "/abs", "packages/../..", "packages//m", "./m", "packages/m/" }) |d| {
        try kit.expectBodyRefused(tree("ctx.actions.npm_tree(\"t\", {}, links = {\"node_modules/m\": \"" ++ d ++ "\"})"), m ++ d ++ tail);
    }
}

test "npm: npm_scripts registers one record: the output's path as its identifier, the tree and node as its two inputs in that order, a directory output, the package's path, name and version; its result carries nothing" {
    try kit.expectBody(
        \\    u = ctx.actions.npm_unpack("u", test_artifact("a.tgz"), name = "a", version = "1.0.0")
        \\    r = ctx.actions.npm_tree("tree", {"node_modules/a": u})
        \\    s = ctx.actions.npm_scripts("scripts/node_modules/a", r, test_artifact("node"), path = "node_modules/a", name = "a", version = "1.0.0")
        \\    out = [s, test_associated(s)]
    , "[<build artifact scripts/node_modules/a bound to root//:t ({L})>, []]" ++
        "\nnpm_unpack u [src root//a.tgz] -> [{t}/u directory]: a@1.0.0" ++
        "\nnpm_tree tree [out {t}/u #0 tree {t}/u] -> [{t}/tree directory]: node_modules/a=#0" ++
        "\nnpm_scripts scripts/node_modules/a [out {t}/tree #1 tree {t}/tree, src root//node] -> [{t}/scripts/node_modules/a directory]: node_modules/a a@1.0.0");
}

test "npm: npm_scripts refuses a path that is not below the tree or not in a node_modules directory (defect: scripts run in a directory that is not a package's)" {
    const call = "    ctx.actions.npm_scripts(\"s\", test_artifact(\"t\"), test_artifact(\"n\"), path = \"{s}\", name = \"a\", version = \"1\")\n";
    const cases = [_][2][]const u8{
        .{ "", "npm_scripts: the path `` is not below the tree" },
        .{ "/node_modules/a", "npm_scripts: the path `/node_modules/a` is not below the tree" },
        .{ "node_modules/../a", "npm_scripts: the path `node_modules/../a` is not below the tree" },
        .{ "a", "npm_scripts: the path `a` is not in a node_modules directory" },
        .{ "lib/a", "npm_scripts: the path `lib/a` is not in a node_modules directory" },
    };
    inline for (cases) |c| try kit.expectBodyRefused(comptime std.fmt.comptimePrint(call, .{c[0]}), c[1]);
}

test "npm: each parameter's type is checked with Buck2's words, and a required one left out is refused" {
    const o = "Type of parameter `output` doesn't match, expected `Artifact | OutputArtifact | str`, actual `NoneType (repr: None)`";
    try kit.expectBodyRefused("    ctx.actions.npm_unpack(None, test_artifact(\"a\"), name = \"a\", version = \"1\")\n", o);
    try kit.expectBodyRefused("    ctx.actions.npm_tree(None, {})\n", o);
    try kit.expectBodyRefused("    ctx.actions.npm_unpack(\"o\", \"a.tgz\", name = \"a\", version = \"1\")\n", "Type of parameter `tarball` doesn't match, expected `Artifact`, actual `string (repr: \"a.tgz\")`");
    try kit.expectBodyRefused("    ctx.actions.npm_unpack(\"o\", test_artifact(\"a\"), name = 1, version = \"1\")\n", "Type of parameter `name` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.npm_unpack(\"o\", test_artifact(\"a\"), name = \"a\", version = None)\n", "Type of parameter `version` doesn't match, expected `str`, actual `NoneType (repr: None)`");
    try kit.expectBodyRefused("    ctx.actions.npm_unpack(\"o\", test_artifact(\"a\"), name = \"a\")\n", "npm_unpack: missing argument for version");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(\"o\")\n", "npm_tree: missing argument for packages");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(\"o\", [])\n", "Type of parameter `packages` doesn't match, expected `dict[str, Artifact | None]`, actual `list (repr: [])`");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(\"o\", {1: None})\n", "Type of parameter `packages` doesn't match, expected `dict[str, Artifact | None]`, actual `dict (repr: {1: None})`");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(\"o\", {\"node_modules/a\": \"x\"})\n", "Type of parameter `packages` doesn't match, expected `dict[str, Artifact | None]`, actual `dict (repr: {\"node_modules/a\": \"x\"})`");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(\"o\", {}, bins = 1)\n", "Type of parameter `bins` doesn't match, expected `dict[str, dict[str, str]]`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(\"o\", {}, bins = {\"a\": {\"b\": 1}})\n", "Type of parameter `bins` doesn't match, expected `dict[str, dict[str, str]]`, actual `dict (repr: {\"a\": {\"b\": 1}})`");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(\"o\", {}, links = [])\n", "Type of parameter `links` doesn't match, expected `dict[str, str]`, actual `list (repr: [])`");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(\"o\", {}, links = {\"node_modules/m\": None})\n", "Type of parameter `links` doesn't match, expected `dict[str, str]`, actual `dict (repr: {\"node_modules/m\": None})`");
    try kit.expectBodyRefused("    ctx.actions.npm_scripts(None, test_artifact(\"t\"), test_artifact(\"n\"), path = \"node_modules/a\", name = \"a\", version = \"1\")\n", o);
    try kit.expectBodyRefused("    ctx.actions.npm_scripts(\"o\", \"t\", test_artifact(\"n\"), path = \"node_modules/a\", name = \"a\", version = \"1\")\n", "Type of parameter `tree` doesn't match, expected `Artifact`, actual `string (repr: \"t\")`");
    try kit.expectBodyRefused("    ctx.actions.npm_scripts(\"o\", test_artifact(\"t\"), None, path = \"node_modules/a\", name = \"a\", version = \"1\")\n", "Type of parameter `node` doesn't match, expected `Artifact`, actual `NoneType (repr: None)`");
    try kit.expectBodyRefused("    ctx.actions.npm_scripts(\"o\", test_artifact(\"t\"), test_artifact(\"n\"), path = 1, name = \"a\", version = \"1\")\n", "Type of parameter `path` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.npm_scripts(\"o\", test_artifact(\"t\"), test_artifact(\"n\"), path = \"node_modules/a\", name = None, version = \"1\")\n", "Type of parameter `name` doesn't match, expected `str`, actual `NoneType (repr: None)`");
    try kit.expectBodyRefused("    ctx.actions.npm_scripts(\"o\", test_artifact(\"t\"), test_artifact(\"n\"), path = \"node_modules/a\", name = \"a\", version = 2)\n", "Type of parameter `version` doesn't match, expected `str`, actual `int (repr: 2)`");
    try kit.expectBodyRefused("    ctx.actions.npm_scripts(\"o\", test_artifact(\"t\"), test_artifact(\"n\"), path = \"node_modules/a\", name = \"a\")\n", "npm_scripts: missing argument for version");
}

test "npm: a tarball, and a package's directory, that no action is bound to yet are refused with Buck2's words (defect: an unpack or a tree reading an output nothing makes)" {
    const unbound = "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/o";
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.npm_unpack("u", o, name = "a", version = "1")
    , unbound);
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.npm_tree("t", {"node_modules/a": o})
    , unbound);
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.npm_scripts("s", o, test_artifact("n"), path = "node_modules/a", name = "a", version = "1")
    , unbound);
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.npm_scripts("s", test_artifact("t"), o, path = "node_modules/a", name = "a", version = "1")
    , unbound);
}

test "npm: an output declared with no kind is the action's directory, and a source artifact, or an output another action already makes, is refused as its output" {
    try kit.expectBody(
        \\    ctx.actions.npm_unpack(ctx.actions.declare_output("d"), test_artifact("a"), name = "a", version = "1")
    , "ok" ++
        "\nnpm_unpack d [src root//a] -> [{t}/d file_or_directory]: a@1");
    try kit.expectBodyRefused("    ctx.actions.npm_tree(test_artifact(\"a\"), {})\n", "attempted to use source artifact <source artifact a> as the output of an action. Source artifacts may not be outputs.");
    try kit.expectBodyRefused("    ctx.actions.npm_scripts(test_artifact(\"a\"), test_artifact(\"t\"), test_artifact(\"n\"), path = \"node_modules/a\", name = \"a\", version = \"1\")\n", "attempted to use source artifact <source artifact a> as the output of an action. Source artifacts may not be outputs.");
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.write(o, "1")
        \\    ctx.actions.npm_scripts(o.as_output(), test_artifact("t"), test_artifact("n"), path = "node_modules/a", name = "a", version = "1")
    , "Attempted to bind an artifact which was already bound\n  Artifact: `(root//:t ({L}))/o`, action: (target: `root//:t ({L})`, id: `0`)");
}
