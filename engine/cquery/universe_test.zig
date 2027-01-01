//! `cquery` with an expression over a repository in memory (command.zig, universe.zig): the universe of configured targets and what a
//! literal names in it, the order of `deps()`, the filters of a traversal, the attributes `attrfilter` reads, `owner`, `testsof`, a
//! forward node, the targets skipped as incompatible, and the output. Each want writes the configurations `{L}`, `{M}` and `{E}` (kit_test.zig).

const std = @import("std");
const kit = @import("kit_test.zig");
const cquery = @import("cquery.zig");
const config = @import("config");
const query = @import("query");
const t = std.testing;

const on_linux = kit.on_linux;
const on_macos = kit.on_macos;
const files = kit.buildFiles;
const notice = kit.notice;

const select_build = kit.select_build;

test "cquery deps of a target with a select picks the configured branch" {
    const fs = files(select_build);
    try kit.expectSwept(&fs, &.{ "deps(//pkg:t)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nroot//pkg:t ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "deps(//pkg:t)", on_macos }, "exit 0\nout:\nroot//pkg:b ({M})\nroot//pkg:t ({M})\nerr:\n");
    // The platform may be named as RULES.toml names it, or given as `--target-platforms P` in two arguments.
    try kit.expectRun(&fs, &.{ "deps(//pkg:t)", "--target-platforms", "macos" }, "exit 0\nout:\nroot//pkg:b ({M})\nroot//pkg:t ({M})\nerr:\n");
}

test "cquery: attrfilter and attrregexfilter read the configured value, a select already resolved and a dependency as its configured label" {
    const fs = files(select_build);
    try kit.expectRun(&fs, &.{ "attrregexfilter(deps, 'pkg:a ', //pkg:)", on_linux }, "exit 0\nout:\nroot//pkg:t ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "attrregexfilter(deps, 'pkg:b ', //pkg:)", on_linux }, "exit 0\nout:\nerr:\n");
    try kit.expectRun(&fs, &.{ "attrregexfilter(deps, 'pkg:b ', //pkg:)", on_macos }, "exit 0\nout:\nroot//pkg:t ({M})\nerr:\n");
    // A dependency is its whole configured label, which the filter's value must be: the unconfigured label is no match.
    try kit.expectRun(&fs, &.{ "attrfilter(deps, 'root//pkg:a', //pkg:)", on_linux }, "exit 0\nout:\nerr:\n");
    try kit.expectRun(&fs, &.{ "nattrfilter(deps, 'root//pkg:zz', //pkg:)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nroot//pkg:b ({L})\nroot//pkg:t ({L})\nerr:\n");
}

test "cquery: a string attribute and the special attributes are filtered; the rule type is what kind() reads" {
    const build =
        \\node(name = "plain", flag = "x")
        \\node(name = "other", flag = "y")
        \\tool(name = "tc")
        \\
    ;
    const fs = files(build);
    try kit.expectRun(&fs, &.{ "attrfilter(flag, x, //pkg:)", on_linux }, "exit 0\nout:\nroot//pkg:plain ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "attrfilter(buck.type, 'root//prelude/prelude.bzl:node', //pkg:)", on_linux }, "exit 0\nout:\nroot//pkg:other ({L})\nroot//pkg:plain ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "kind(':tool$', //pkg:)", on_linux }, "exit 0\nout:\nroot//pkg:tc ({L}) ({E})\nerr:\n");
    try kit.expectRun(&fs, &.{ "filter('pl', //pkg:)", on_linux }, "exit 0\nout:\nroot//pkg:plain ({L})\nerr:\n");
}

test "cquery: a target of another cell is a rule of the root cell's type, with the cell of the target after the file" {
    const fs = [_][2][]const u8{.{ "other/RULES", "node(name = \"x\")\n" }};
    try kit.expectRun(&fs, &.{ "attrfilter(buck.type, 'root//prelude/prelude.bzl@other:node', other//:x)", on_linux }, "exit 0\nout:\nother//:x ({L})\nerr:\n");
}

const order_build =
    \\node(name = "a")
    \\tool(name = "tc")
    \\node(name = "e")
    \\node(name = "n", deps = [":a"], toolchain = ":tc", exec_deps = [":e"])
    \\
;

test "cquery: deps() follows a target's dependencies as dep, toolchain, then exec, and a toolchain is printed with its execution configuration" {
    const fs = files(order_build);
    try kit.expectSwept(&fs, &.{ "deps(//pkg:n)", on_linux },
        \\exit 0
        \\out:
        \\root//pkg:e ({E})
        \\root//pkg:tc ({L}) ({E})
        \\root//pkg:a ({L})
        \\root//pkg:n ({L})
        \\err:
        \\
    );
    // A depth bounds the traversal, breadth first.
    try kit.expectRun(&fs, &.{ "deps(//pkg:n, 0)", on_linux }, "exit 0\nout:\nroot//pkg:n ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "deps(//pkg:n, 1)", on_linux },
        \\exit 0
        \\out:
        \\root//pkg:n ({L})
        \\root//pkg:a ({L})
        \\root//pkg:tc ({L}) ({E})
        \\root//pkg:e ({E})
        \\err:
        \\
    );
}

const kinds_build =
    \\node(name = "a")
    \\tool(name = "tc")
    \\node(name = "e")
    \\node(name = "k", deps = [":a", "//cfg:linux_os"], toolchain = ":tc", exec_deps = [":e"])
    \\
;

test "cquery: target_deps(), exec_deps(), toolchain_deps() and configuration_deps() are the dependencies whose rule is a normal, a toolchain and a configuration rule, and the exec ones" {
    const fs = files(kinds_build);
    try kit.expectRun(&fs, &.{ "deps(//pkg:k, 1, target_deps())", on_linux }, "exit 0\nout:\nroot//pkg:k ({L})\nroot//pkg:a ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "deps(//pkg:k, 1, exec_deps())", on_linux }, "exit 0\nout:\nroot//pkg:k ({L})\nroot//pkg:e ({E})\nerr:\n");
    try kit.expectRun(&fs, &.{ "deps(//pkg:k, 1, toolchain_deps())", on_linux }, "exit 0\nout:\nroot//pkg:k ({L})\nroot//pkg:tc ({L}) ({E})\nerr:\n");
    try kit.expectRun(&fs, &.{ "deps(//pkg:k, 1, configuration_deps())", on_linux }, "exit 0\nout:\nroot//pkg:k ({L})\nroot//cfg:linux_os ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "deps(//pkg:k, 1, first_order_deps())", on_linux },
        \\exit 0
        \\out:
        \\root//pkg:k ({L})
        \\root//pkg:a ({L})
        \\root//cfg:linux_os ({L})
        \\root//pkg:tc ({L}) ({E})
        \\root//pkg:e ({E})
        \\err:
        \\
    );
    // Outside a traversal's filter they are refused.
    try kit.expectRun(&fs, &.{ "target_deps()", on_linux }, "exit 1\nout:\nerr:\n" ++ notice ++ "query function target_deps not available in this context:\n    target_deps()\n    ^" ++ "-" ** 11 ++ "^\n\n");
}

const tool_build =
    \\node(name = "tool")
    \\node(name = "user", exec_deps = [":tool"])
    \\
;

test "cquery: a literal names every configuration of the target the closure of the literals holds, an exec dependency's too" {
    const fs = files(tool_build);
    // The closure of `tool` and `user`: `tool` in the target configuration, and in the execution platform's as `user`'s exec dep. The
    // configurations of one target come by configured label.
    try kit.expectSwept(&fs, &.{ "//pkg:tool + //pkg:user", on_linux },
        \\exit 0
        \\out:
        \\root//pkg:tool ({E})
        \\root//pkg:tool ({L})
        \\root//pkg:user ({L})
        \\err:
        \\
    );
    // The closure of `user` alone has `tool` in the execution configuration only.
    try kit.expectRun(&fs, &.{ "deps(//pkg:user)", on_linux }, "exit 0\nout:\nroot//pkg:tool ({E})\nroot//pkg:user ({L})\nerr:\n");
    // The closure of `tool` alone holds it once, in the target configuration.
    try kit.expectRun(&fs, &.{ "//pkg:tool", on_linux }, "exit 0\nout:\nroot//pkg:tool ({L})\nerr:\n");
    // A package pattern names every configuration of every target of the package the closure holds.
    try kit.expectRun(&fs, &.{ "set(//pkg:)", on_linux }, "exit 0\nout:\nroot//pkg:tool ({E})\nroot//pkg:tool ({L})\nroot//pkg:user ({L})\nerr:\n");
}

test "cquery: with --target-universe the literals only select from the closure of the universe, and one it lacks is the empty set" {
    const fs = files(select_build);
    try kit.expectRun(&fs, &.{ "//pkg:b", "--target-universe", "//pkg:a", on_linux }, "exit 0\nout:\nerr:\n");
    try kit.expectRun(&fs, &.{ "//pkg:a", "--target-universe", "//pkg:t", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nerr:\n");
    // The universe is the closure of each pattern given, comma separated, configured as the platform says.
    try kit.expectRun(&fs, &.{ "//pkg:a + //pkg:b", "--target-universe=//pkg:t,//pkg:b", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nroot//pkg:b ({L})\nerr:\n");
    // A query with no literal has a universe all the same: `rdeps` over it.
    try kit.expectRun(&fs, &.{ "rdeps(//pkg:t, //pkg:a)", "--target-universe", "//pkg:t", on_linux }, "exit 0\nout:\nroot//pkg:t ({L})\nroot//pkg:a ({L})\nerr:\n");
}

test "cquery: a query with no target literal and no --target-universe says so on the error stream, and its result is empty" {
    const fs = files(select_build);
    try kit.expectRun(&fs, &.{ "set()", on_linux }, "exit 0\nout:\nerr:\n" ++ notice);
    // With a universe it does not say so.
    try kit.expectRun(&fs, &.{ "set()", "--target-universe", "//pkg:t", on_linux }, "exit 0\nout:\nerr:\n");
}

const compat_build =
    \\node(name = "ok")
    \\node(name = "mac_only", target_compatible_with = ["//cfg:is_macos"])
    \\
;

test "cquery: a literal incompatible with the platform is skipped, and the error stream lists it" {
    const fs = files(compat_build);
    try kit.expectRun(&fs, &.{ "set(//pkg:ok //pkg:mac_only)", on_linux }, "exit 0\nout:\nroot//pkg:ok ({L})\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:mac_only ({L})\n");
    // On the platform it is compatible with, none is.
    try kit.expectRun(&fs, &.{ "set(//pkg:ok //pkg:mac_only)", on_macos }, "exit 0\nout:\nroot//pkg:ok ({M})\nroot//pkg:mac_only ({M})\nerr:\n");
    // Every literal incompatible: the universe is empty and so is the result, and the exit code is still 0.
    try kit.expectRun(&fs, &.{ "set(//pkg:mac_only)", on_linux }, "exit 0\nout:\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:mac_only ({L})\n");
}

test "cquery: the skipped targets are listed by cell, then package, then name" {
    const bad = "node(name = \"z\", target_compatible_with = [\"root//cfg:is_macos\"])\nnode(name = \"y\", target_compatible_with = [\"root//cfg:is_macos\"])\n";
    const fs = [_][2][]const u8{ .{ "pkg/RULES", bad }, .{ "pkg/sub/RULES", bad }, .{ "other/RULES", bad } };
    try kit.expectRun(&fs, &.{ "set()", "--target-universe=//pkg/...,other//...", on_linux },
        \\exit 0
        \\out:
        \\err:
        \\Skipped 6 incompatible targets:
        \\  other//:y ({L})
        \\  other//:z ({L})
        \\  root//pkg:y ({L})
        \\  root//pkg:z ({L})
        \\  root//pkg/sub:y ({L})
        \\  root//pkg/sub:z ({L})
        \\
    );
}

test "cquery: with ten or more targets skipped the error stream lists the first three, `...` and the last three, sorted" {
    const build =
        \\node(name = "ok")
        \\[node(name = "m%d" % i, target_compatible_with = ["//cfg:is_macos"]) for i in range(10, 22)]
        \\
    ;
    const fs = files(build);
    try kit.expectSwept(&fs, &.{ "set(//pkg:)", on_linux },
        \\exit 0
        \\out:
        \\root//pkg:ok ({L})
        \\err:
        \\Skipped 12 incompatible targets:
        \\  root//pkg:m10 ({L})
        \\  root//pkg:m11 ({L})
        \\  root//pkg:m12 ({L})
        \\  ...
        \\  root//pkg:m19 ({L})
        \\  root//pkg:m20 ({L})
        \\  root//pkg:m21 ({L})
        \\
    );
    // Nine are all listed.
    const nine =
        \\[node(name = "m%d" % i, target_compatible_with = ["//cfg:is_macos"]) for i in range(9)]
        \\
    ;
    const fs9 = files(nine);
    try kit.expectRun(&fs9, &.{ "set(//pkg:)", on_linux },
        \\exit 0
        \\out:
        \\err:
        \\Skipped 9 incompatible targets:
        \\  root//pkg:m0 ({L})
        \\  root//pkg:m1 ({L})
        \\  root//pkg:m2 ({L})
        \\  root//pkg:m3 ({L})
        \\  root//pkg:m4 ({L})
        \\  root//pkg:m5 ({L})
        \\  root//pkg:m6 ({L})
        \\  root//pkg:m7 ({L})
        \\  root//pkg:m8 ({L})
        \\
    );
}

test "cquery: a target incompatible because of a dependency is refused, not skipped" {
    const build =
        \\node(name = "mac_only", target_compatible_with = ["//cfg:is_macos"])
        \\node(name = "user", deps = [":mac_only"])
        \\
    ;
    const fs = files(build);
    try kit.expectRun(&fs, &.{ "set(//pkg:user)", on_linux },
        \\exit 1
        \\out:
        \\err:
        \\root//pkg:user ({L}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:mac_only
        \\    is incompatible with {L} (root//cfg:is_macos unsatisfied), check the target's compatibility attributes
        \\
    );
}

const files_build =
    \\node(name = "s", srcs = ["a.txt"])
    \\node(name = "u", srcs = ["a.txt", "b.txt"])
    \\node(name = "v")
    \\node(name = "w", cmd = "cat $(source b.txt)")
    \\node(name = "x", files = {"k": "a.txt"}, either = "b.txt", pair = ("a.txt", "z"))
    \\
;

const file_tree = [_][2][]const u8{
    .{ "pkg/RULES", files_build },
    .{ "pkg/a.txt", "a" },
    .{ "pkg/b.txt", "b" },
};

test "cquery: owner() answers over the universe, the targets of the file's package by name" {
    try kit.expectRun(&file_tree, &.{ "owner(pkg/a.txt)", "--target-universe", "//pkg:", on_linux }, "exit 0\nout:\nroot//pkg:s ({L})\nroot//pkg:u ({L})\nroot//pkg:x ({L})\nerr:\n");
    // A file a `$(source ...)` macro names is an input too.
    try kit.expectRun(&file_tree, &.{ "owner(pkg/b.txt)", "--target-universe", "//pkg:", on_linux }, "exit 0\nout:\nroot//pkg:u ({L})\nroot//pkg:w ({L})\nroot//pkg:x ({L})\nerr:\n");
    try kit.expectRun(&file_tree, &.{ "owner(pkg/b.txt)", "--target-universe", "//pkg:u", on_linux }, "exit 0\nout:\nroot//pkg:u ({L})\nerr:\n");

    // A file in no package of the universe, and one the targets do not name, have no owner.
    try kit.expectRun(&file_tree, &.{ "owner(elsewhere/a.txt)", "--target-universe", "//pkg:", on_linux }, "exit 0\nout:\nerr:\n");
    try kit.expectRun(&file_tree, &.{ "owner(pkg/c.txt)", "--target-universe", "//pkg:", on_linux }, "exit 0\nout:\nerr:\n");
    // A file at the root of the cell is looked up in the root package, which the universe lacks.
    try kit.expectRun(&file_tree, &.{ "owner(RULES.toml)", "--target-universe", "//pkg:", on_linux }, "exit 0\nout:\nerr:\n");
    // The files a set of targets reads.
    try kit.expectRun(&file_tree, &.{ "inputs(//pkg:s)", on_linux }, "exit 0\nout:\npkg/a.txt\nerr:\n");
    try kit.expectRun(&file_tree, &.{ "inputs(//pkg:w)", on_linux }, "exit 0\nout:\npkg/b.txt\nerr:\n");
    // Those of a dict's values, a `one_of` and a tuple, each once.
    try kit.expectRun(&file_tree, &.{ "inputs(//pkg:x) - inputs(//pkg:s)", on_linux }, "exit 0\nout:\npkg/b.txt\nerr:\n");
    try kit.expectRun(&file_tree, &.{ "inputs(//pkg:x) ^ inputs(//pkg:s)", on_linux }, "exit 0\nout:\npkg/a.txt\nerr:\n");

}

test "cquery: owner() without a universe is empty" {
    try kit.expectRun(&file_tree, &.{ "owner(pkg/a.txt)", on_linux }, "exit 0\nout:\nerr:\n" ++ notice);
}

test "cquery: targets_in_buildfile() is refused, `function targets_in_buildfile is not implemented yet`" {
    try kit.expectRun(&file_tree, &.{ "targets_in_buildfile(pkg/RULES)", "--target-universe", "//pkg:", on_linux },
        "exit 1\nout:\nerr:\nfunction `targets_in_buildfile` is not implemented yet:\n    targets_in_buildfile(pkg/RULES)\n    ^" ++ "-" ** 29 ++ "^\n\n");
}

const tests_build =
    \\node(name = "t", tests = ["//pkg:tst"])
    \\node(name = "tst")
    \\node(name = "bad", tests = ["//pkg:mac_only"])
    \\node(name = "mac_only", target_compatible_with = ["//cfg:is_macos"])
    \\
;

test "cquery: testsof() configures each test in its target's configuration" {
    const fs = files(tests_build);
    try kit.expectRun(&fs, &.{ "testsof(//pkg:t)", on_linux }, "exit 0\nout:\nroot//pkg:tst ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "testsof(//pkg:t)", on_macos }, "exit 0\nout:\nroot//pkg:tst ({M})\nerr:\n");
    // A target with no `tests` attribute's value, and a test already in the universe, are read as they are.
    try kit.expectRun(&fs, &.{ "testsof(//pkg:tst)", on_linux }, "exit 0\nout:\nerr:\n");
    try kit.expectRun(&fs, &.{ "testsof(//pkg:t + //pkg:tst) + //pkg:tst", on_linux }, "exit 0\nout:\nroot//pkg:tst ({L})\nerr:\n");
}

test "cquery: a test incompatible with the configuration is refused with the reason, under the target's name" {
    const fs = files(tests_build);
    try kit.expectSwept(&fs, &.{ "testsof(//pkg:bad)", on_linux },
        \\exit 1
        \\out:
        \\err:
        \\Error evaluating expression:
        \\    testsof(//pkg:bad)
        \\    ^----------------^
        \\
        \\Error getting test of target root//pkg:bad ({L})
        \\root//pkg:mac_only
        \\    is incompatible with {L} (root//cfg:is_macos unsatisfied), check the target's compatibility attributes
        \\
    );
}

const moved_files = kit.moved_files;

/// The text of the configuration `//pkg:m`'s incoming transition gave on `//cfg:linux`.
fn movedConfiguration(a: std.mem.Allocator) ![]const u8 {
    var repo = try kit.Repo.init(a, &moved_files, kit.rules_src);
    var g = try repo.graph(a);
    defer g.deinit();
    const n = try g.node(try repo.label(a, "//pkg:m"));
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(&g, try repo.label(a, "//cfg:linux"));
    var targets = config.configured.Targets.init(&g);
    const m = (try targets.requested(n, cfg, .pattern)).?;
    return m.forward.?.label.cfg.text(a);
}

/// `kit.expectRun` over the files of the transition, `{LM}` in the arguments and in `want` the configuration it gives.
fn expectMoved(argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lm = try movedConfiguration(a);
    const args = try a.alloc([]const u8, argv.len);
    for (argv, args) |x, *o| o.* = try std.mem.replaceOwned(u8, a, x, "{LM}", lm);
    const wanted = try std.mem.replaceOwned(u8, a, want, "{LM}", lm);
    try kit.expectRun(&moved_files, args, wanted);
}

/// A rule `cd` of an `attrs.configured_dep`: `//pkg:u` names `:b` built for the macOS platform, and depends on `:a`.
const configured_dep_files = [_][2][]const u8{
    .{ "pkg/defs.bzl", "def _impl(ctx):\n    return [DefaultInfo()]\ncd = rule(impl = _impl, attrs = {\"pair\": attrs.configured_dep(), \"d\": attrs.list(attrs.dep(), default = [])})\n" },
    .{ "pkg/RULES", "load(\":defs.bzl\", \"cd\")\nnode(name = \"a\")\nnode(name = \"b\")\ncd(name = \"u\", pair = (\":b\", \"//cfg:macos\"), d = [\":a\"])\n" },
};

test "cquery: a configured_dep is an edge to its target in the configuration of the platform it names, whatever the target's, and its value that target" {
    try kit.expectRun(&configured_dep_files, &.{ "deps(//pkg:u, 1)", on_linux }, "exit 0\nout:\nroot//pkg:u ({L})\nroot//pkg:a ({L})\nroot//pkg:b ({M})\nerr:\n");
    try kit.expectRun(&configured_dep_files, &.{ "deps(//pkg:u, 1)", on_macos }, "exit 0\nout:\nroot//pkg:u ({M})\nroot//pkg:a ({M})\nroot//pkg:b ({M})\nerr:\n");
    // The configured value of `pair` is `:b` in the macOS configuration, not in the target's.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try kit.expectSwept(&configured_dep_files, &.{ try kit.expand(a, "attrfilter(pair, 'root//pkg:b ({M})', //pkg:u)"), on_linux }, "exit 0\nout:\nroot//pkg:u ({L})\nerr:\n");
    try kit.expectRun(&configured_dep_files, &.{ try kit.expand(a, "attrfilter(pair, 'root//pkg:b ({L})', //pkg:u)"), on_linux }, "exit 0\nout:\nerr:\n");
}

test "cquery: a target moved by its rule's transition is a forward node and the target it moved to, a literal names both" {
    try expectMoved(&.{ "//pkg:m", on_linux }, "exit 0\nout:\nroot//pkg:m ({L})\nroot//pkg:m ({LM})\nerr:\n");
    try expectMoved(&.{ "kind(forward, //pkg:m)", on_linux }, "exit 0\nout:\nroot//pkg:m ({L})\nerr:\n");
    try expectMoved(&.{ "deps(//pkg:m)", on_linux }, "exit 0\nout:\nroot//pkg:b ({LM})\nroot//pkg:m ({LM})\nroot//pkg:m ({L})\nerr:\n");
    // The forward node has the attribute `actual`, the configured label of the target it stands for.
    try expectMoved(&.{ "attrfilter(actual, 'root//pkg:m ({LM})', //pkg:m)", on_linux }, "exit 0\nout:\nroot//pkg:m ({L})\nerr:\n");
}

test "cquery: a test of a target in a configuration the universe cannot configure for is refused" {
    // `//pkg:m` is a forward node in `{L}` and the target in `{LM}`, which a transition made: the universe holds `{L}` alone.
    try expectMoved(&.{ "testsof(//pkg:m)", on_linux },
        \\exit 1
        \\out:
        \\err:
        \\Error evaluating expression:
        \\    testsof(//pkg:m)
        \\    ^--------------^
        \\
        \\Error getting test of target root//pkg:m ({LM})
        \\The configured target `root//pkg:c ({LM})` is not in the universe, and cannot be configured: its configuration is not one the universe holds
        \\
    );
}


test "universe: the view answers a node, its dependencies, its dependents, an owner and a pattern, and configures a node outside the universe; each allocation can be refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &kit.rich_files);
    defer f.deinit();
    const Run = struct {
        f: *kit.Fixture,
        fn run(r: @This(), a: std.mem.Allocator, refused: bool) !void {
            const root = try r.f.node("//pkg:t");
            var u = cquery.Universe.init(a, &r.f.graph, &r.f.targets);
            try u.add(root, r.f.cfg);
            const v = u.view();
            var failure: query.graph.Failure = .{};
            const id = cquery.nodes.idOf(root);
            const n = try v.node(a, id, &failure);
            const deps = try v.deps(a, id, &failure);
            const a_id = deps[0];
            const rdeps = try v.rdeps(a, a_id, &failure);
            const owners = try v.owner(a, .{ .cell = "root", .path = "pkg/a.txt" }, &failure);
            const named = try v.byPattern(a, .{ .target = id.label }, &failure);
            const package = try v.byPattern(a, .{ .package = .{ .cell = "root", .path = "pkg" } }, &failure);
            const nothing = try v.byPattern(a, .{ .target = .{ .cell = "root", .package = "pkg", .name = "none" } }, &failure);
            // A test the universe lacks is configured for the configuration of its target, and then held.
            const tst = cquery.nodes.idOf(try r.f.node("//pkg:tst"));
            const tst_node = try v.node(a, tst, &failure);
            // An incompatible one is refused with its reason, and a configuration the universe lacks is refused.
            const mac: query.graph.Id = .{ .label = .{ .cell = "root", .package = "pkg", .name = "mac_only" }, .cfg = id.cfg };
            const refused_text = try refusalOf(v, a, mac, &failure);
            const other: query.graph.Id = .{ .label = id.label, .cfg = .{ .name = "root//cfg:other", .hash = "0000000000000000" } };
            const unknown_text = try refusalOf(v, a, other, &failure);
            const bare_text = try refusalOf(v, a, .{ .label = id.label }, &failure);
            const exec_text = try refusalOf(v, a, .{ .label = id.label, .cfg = id.cfg, .exec = id.cfg }, &failure);
            const nope_text = try refusalOf(v, a, .{ .label = .{ .cell = "root", .package = "pkg", .name = "nope" }, .cfg = id.cfg }, &failure);
            if (refused) return;
            var check = std.heap.ArenaAllocator.init(t.allocator);
            defer check.deinit();
            const c = check.allocator();
            try t.expectEqualStrings("root//prelude/prelude.bzl:node", n.rule_type);
            try t.expectEqualStrings("root//pkg:b ({L}),root//pkg:a ({L}),root//pkg:tc ({L}) ({E}),root//pkg:e ({E})", try r.f.plainIn(c, try ids(c, deps)));
            try t.expectEqualStrings("root//pkg:t ({L})", try r.f.plainIn(c, try ids(c, rdeps)));
            try t.expectEqualStrings("root//pkg:a ({L}),root//pkg:t ({L})", try r.f.plainIn(c, try ids(c, owners)));
            try t.expectEqualStrings("root//pkg:t ({L})", try r.f.plainIn(c, try ids(c, named)));
            try t.expectEqualStrings("root//pkg:a ({L}),root//pkg:b ({L}),root//pkg:e ({E}),root//pkg:t ({L}),root//pkg:tc ({L}) ({E})", try r.f.plainIn(c, try ids(c, package)));
            try t.expectEqualStrings("", try ids(c, nothing));
            try t.expectEqualStrings("root//pkg:tst", try tst_node.label.text(c));
            try t.expect(std.mem.startsWith(u8, refused_text, "root//pkg:mac_only"));
            try t.expectEqualStrings("The configured target `root//pkg:t` is not in the universe, and cannot be configured: its configuration is not one the universe holds", bare_text);
            try t.expectEqualStrings(try r.f.plainIn(c, "The configured target `root//pkg:t ({L}) ({L})` is not in the universe, and cannot be configured: its configuration is not one the universe holds"), try r.f.plainIn(c, exec_text));
            try t.expectEqualStrings("Unknown target `nope` from package `root//pkg`.", nope_text);
            try t.expectEqualStrings(try r.f.plainIn(c, "The configured target `root//pkg:t (root//cfg:other#0000000000000000)` is not in the universe, and cannot be configured: its configuration is not one the universe holds"), unknown_text);
        }
    };
    try kit.sweepAll(Run{ .f = &f }, Run.run);
}

/// The first message of the refusal of `v.node(a, id)`: empty when it is not refused.
fn refusalOf(v: query.graph.GraphView, a: std.mem.Allocator, id: query.graph.Id, failure: *query.graph.Failure) ![]const u8 {
    if (v.node(a, id, failure)) |_| return "" else |e| return if (e == error.OutOfMemory) e else failure.chain[0];
}

fn ids(a: std.mem.Allocator, xs: []const query.graph.Id) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (xs, 0..) |x, i| try out.print(a, "{s}{s}", .{ if (i == 0) "" else ",", try x.text(a) });
    return out.items;
}

test "universe: a closure of more than eight targets is held whole; each allocation can be refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &kit.rich_files);
    defer f.deinit();
    const Run = struct {
        f: *kit.Fixture,
        fn run(r: @This(), a: std.mem.Allocator, refused: bool) !void {
            var u = cquery.Universe.init(a, &r.f.graph, &r.f.targets);
            try u.add(try r.f.node("//pkg:big"), r.f.cfg);
            var failure: query.graph.Failure = .{};
            const package = try u.view().byPattern(a, .{ .package = .{ .cell = "root", .path = "pkg" } }, &failure);
            if (refused) return;
            var check = std.heap.ArenaAllocator.init(t.allocator);
            defer check.deinit();
            const c = check.allocator();
            // The targets of the package: a, b, big, e twice (as a dependency and as an exec dependency), t, tc, tst, u and the twenty `n`s.
            try t.expectEqual(@as(usize, 29), package.len);
            try t.expectEqualStrings(try r.f.plainIn(c, "root//pkg:a ({L})"), try r.f.plainIn(c, try ids(c, package[0..1])));
            try t.expectEqualStrings("root//pkg:u ({L})", try r.f.plainIn(c, try ids(c, package[28..])));
        }
    };
    try kit.sweepAll(Run{ .f = &f }, Run.run);
}

test "cquery: testsof() of an execution dependency configures its tests for the execution platform another target holds" {
    const build =
        \\node(name = "tst")
        \\node(name = "e", tests = [":tst"])
        \\node(name = "user", exec_deps = [":e"])
        \\
    ;
    const fs = files(build);
    try kit.expectSwept(&fs, &.{ "testsof(//pkg:e)", "--target-universe=//pkg:user", on_linux }, "exit 0\nout:\nroot//pkg:tst ({E})\nerr:\n");
}

test "universe: the dependencies of a node the universe cannot configure are refused as the node is" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.rich_files);
    defer f.deinit();
    const root = try f.node("//pkg:t");
    var u = cquery.Universe.init(a, &f.graph, &f.targets);
    try u.add(root, f.cfg);
    const v = u.view();
    var failure: query.graph.Failure = .{};
    const mac: query.graph.Id = .{ .label = .{ .cell = "root", .package = "pkg", .name = "mac_only" }, .cfg = cquery.nodes.idOf(root).cfg };
    try t.expectError(error.QueryFailed, v.deps(a, mac, &failure));
    try t.expect(std.mem.startsWith(u8, failure.chain[0], "root//pkg:mac_only"));
}

test "cquery: the targets a pattern names are listed by package and then by name, whichever order the closure met them in" {
    const fs = [_][2][]const u8{
        .{ "zz/RULES", "node(name = \"z\", deps = [\"//aa:b\", \"//aa:a\", \"//aa:c\"])\n" },
        .{ "aa/RULES", "node(name = \"a\", visibility = [\"PUBLIC\"])\nnode(name = \"b\", visibility = [\"PUBLIC\"])\nnode(name = \"c\", visibility = [\"PUBLIC\"])\n" },
    };
    const want = "exit 0\nout:\nroot//aa:a ({L})\nroot//aa:b ({L})\nroot//aa:c ({L})\nroot//zz:z ({L})\nerr:\n";
    try kit.expectSwept(&fs, &.{ "set(//...)", "--target-universe=//zz:z", on_linux }, want);
    try kit.expectSwept(&fs, &.{ "set(//...)", "--target-universe=//aa:a,//zz:z", on_linux }, want);
}
