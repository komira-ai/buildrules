//! The mapping (map.zig), through the command: each section RULES.toml has an equivalent of, what is dropped with its reason, and what is
//! noted. Each command line runs through the harness (kit_test.zig), which also runs it with failing streams and failing allocations.
const std = @import("std");
const cc = @import("convert_config.zig");
const map = @import("map.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const head = "# RULES.toml mapped from .buckconfig by `buildrules convert-config` (docs/rules-toml.md). Review the lines below.\n";

test "map: cells, aliases, the bundled prelude, globals, detectors deepest first, execution platforms and ignore map to their RULES.toml keys" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig",
        \\[cells]
        \\  root = .
        \\  prelude = prelude
        \\  tools = ./tools/
        \\  sub = sub
        \\[cell_aliases]
        \\  config = prelude
        \\  cfg = config
        \\  r = root
        \\[external_cells]
        \\  prelude = bundled
        \\[buildfile]
        \\  name = BUCK
        \\[parser]
        \\  target_platform_detector_spec = target:root//...->root//platforms:linux target:sub//...->sub//platforms:host \
        \\    target:tools//deep/...->root//platforms:linux target:config//...->root//platforms:linux
        \\[build]
        \\  execution_platforms = root//platforms/exec:exec
        \\[project]
        \\  ignore = .git, out, **/*.tmp, !out/keep
        \\
    );
    try h.put("sub/.buckconfig", "[s]\n  k = v\n");
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(head ++
        \\#
        \\# Not mapped, and left out of this file:
        \\#   [parser] target_platform_detector_spec `target:config//...->root//platforms:linux` (line 15): a detector of RULES.toml matches the packages of the repository by path, not those of an external cell
        \\#
        \\# Mapped with a change to look at:
        \\#   [external_cells] prelude = bundled (line 11): pinned to the prelude of buck2 5b3b13d3eacefe325bf971369197e33c5f4b3968 (docs/prelude-pin.md): if this repository runs another buck2 release, set commit and sha256 to its prelude
        \\#   [buildfile] name (line 13): the engine reads RULES, the default of build_file_name: `buildrules convert` writes a RULES beside each BUCK file
        \\#   globals: prelude//prelude.bzl, the file Buck2 gives every build file when a cell is named prelude
        \\#   platform_detectors: cell tools (tools): its packages that no deeper detector matches get the platform linux from the detector of ., where Buck2 gave them none
        \\#
        \\# Files whose read_config calls are not known:
        \\#   prelude//: an external cell, whose files are not in the tree: the read_config calls of the files loaded from it (first as the globals file) are not known
        \\#   sub/.buckconfig: the .buckconfig of the cell sub is not read: the values it sets for the read_config calls of that cell are not known
        \\
        \\execution_platforms = ["exec"]
        \\globals = "prelude//prelude.bzl"
        \\ignore = [".git", "out", "**/*.tmp", "!out/keep"]
        \\
        \\[cell_aliases]
        \\cfg = "config"
        \\config = "prelude"
        \\r = "root"
        \\
        \\[cells]
        \\root = "."
        \\sub = "sub"
        \\tools = "tools"
        \\
        \\[external_cells]
        \\
        \\[external_cells.prelude]
        \\commit = "5b3b13d3eacefe325bf971369197e33c5f4b3968"
        \\git = "https://github.com/facebook/buck2.git"
        \\sha256 = "96131a16b3225163db59426940cb78dbc4fb70342dadb41d086725dfb34c922c"
        \\subdir = "prelude"
        \\
        \\[[platform_detectors]]
        \\path = "tools/deep"
        \\platform = "linux"
        \\
        \\[[platform_detectors]]
        \\path = "sub"
        \\platform = "host"
        \\
        \\[[platform_detectors]]
        \\path = "."
        \\platform = "linux"
        \\
        \\[platforms]
        \\exec = "root//platforms/exec:exec"
        \\host = "sub//platforms:host"
        \\linux = "root//platforms:linux"
        \\
    , r.out);
}

test "map: [buck2], [http], [buck2_re_client] and [buildrules_re] are listed key by key with why they are gone, and no value of theirs reaches the output (defect: an endpoint copied into RULES.toml)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig",
        \\[cells]
        \\  root = .
        \\[buck2]
        \\  materializations = deferred
        \\[http]
        \\[buck2_re_client]
        \\  engine_address = grpc://re.example.invalid:8980
        \\[buildrules_re]
        \\  linux_x86_64_properties = OSFamily=Linux,container-image=docker://img@sha256:00
        \\  mode = remote
        \\<?file:.buckconfig.local>
        \\
    );
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings(head ++
        \\#
        \\# Not mapped, and left out of this file:
        \\#   [buck2] materializations (line 4): it set options of the buck2 program; RULES.toml describes the build, not one program that runs it
        \\#   [http] (line 5): it set the HTTP client of buck2; each download of the engine is a pinned file, and the engine needs no settings to get it
        \\#   [buck2_re_client] engine_address (line 7): it told buck2 where to send actions; the client that runs a build makes that choice, not the repository, so it is never copied into RULES.toml
        \\#   [buildrules_re] linux_x86_64_properties (line 9): it says where a build runs (worker properties, endpoints): the client that runs a build chooses that, so it is never copied into RULES.toml
        \\#   [buildrules_re] mode (line 10): it says where a build runs (worker properties, endpoints): the client that runs a build chooses that, so it is never copied into RULES.toml
        \\#   <file:.buckconfig.local> (line 11): an include of another file is not read: .buckconfig.local and its like hold one machine's settings, which RULES.toml does not hold
        \\
        \\[cells]
        \\root = "."
        \\
    , r.out);
    for ([_][]const u8{ "grpc", "8980", "OSFamily", "docker", "deferred", "remote\n", "= \"remote" }) |value| try t.expect(!kit.contains(r.out, value));
}

test "map: a cell, alias, external cell, include, ignore entry, spec or execution platform RULES.toml refuses is listed with the reason and left out (defect: a result the engine refuses)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig",
        \\[cells]
        \\  root = .
        \\  bad.name = x
        \\  abs = /abs
        \\  up = ../up
        \\  hidden = .external/x
        \\  same = ./
        \\  gitcell = vendor/g
        \\[repositories]
        \\  root = other
        \\  legacy = legacy
        \\[external_cells]
        \\  gitcell = git
        \\  other = bundled
        \\  odd = local
        \\[external_cell_gitcell]
        \\  git_origin = https://example.invalid/g.git
        \\[cell_aliases]
        \\  bad.alias = root
        \\  root = legacy
        \\  lost = nowhere
        \\  g = gitcell
        \\  a1 = legacy
        \\  a2 = a1
        \\  a3 = a2
        \\[repository_aliases]
        \\  a1 = root
        \\[buildfile]
        \\  name = BUCK.v2,BUCK
        \\  includes = //rules/globals.bzl cell//x:y.bzl //not_bzl.txt bad.cell//x.bzl nocell.bzl //a/../b.bzl //./x.bzl
        \\  other = 1
        \\[project]
        \\  ignore = ok, bad[, !, a//b
        \\  watchman = no
        \\[parser]
        \\  target_platform_detector_spec = host:x->y target:root//... target:root//x->root//p:a target:legacy//sub/x/...->root//p:a \
        \\    target:nocell//...->root//p:a target:root//...->nolabel target:legacy//sub/x/...->root//p:a target:root//a/../b/...->root//p:a \
        \\    target:root//q/...->root//p:bad.name target:root//w/...->x:p target://...->other//p:a target:a1//al/...->root//p:a \
        \\    target:root//./x/...->root//p:a target:root//deep/...->root//p:a target:foo->root//p:a
        \\  other = 1
        \\[build]
        \\  execution_platforms = root//p:a, root//p:a, notalabel, root//p:, root//p, a:b//c, //q:a, bad.cell//q:a, other//p:a, root//r:a
        \\  threads = 4
        \\[repository_aliases]
        \\  c1 = c2
        \\  c2 = c1
        \\
    );
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings(head ++
        \\#
        \\# Not mapped, and left out of this file:
        \\#   [external_cells] gitcell (line 13): RULES.toml pins an external cell by the digest of its tree (sha256), which .buckconfig does not hold: write [external_cells.gitcell] with git, commit and sha256 by hand (docs/rules-toml.md)
        \\#   [external_cells] other (line 14): Buck2 bundles one cell, prelude
        \\#   [external_cells] odd (line 15): an external cell of RULES.toml is a git repository pinned by commit and tree digest; this origin is not one
        \\#   [external_cell_gitcell] git_origin (line 17): the origin of an external cell, which does not map (see [external_cells])
        \\#   [cells] bad.name (line 3): a cell of RULES.toml is named with letters, digits, `_` and `-` only
        \\#   [cells] abs (line 4): a path of RULES.toml is relative, with no empty, `.` or `..` part
        \\#   [cells] up (line 5): a path of RULES.toml is relative, with no empty, `.` or `..` part
        \\#   [cells] hidden (line 6): the engine keeps the files of external cells below .external/
        \\#   [cells] same (line 7): the cell root has the same path
        \\#   [cells] gitcell (line 8): its external cell does not map (see [external_cells])
        \\#   [repositories] root (line 10): the cell is named twice
        \\#   [cell_aliases] bad.alias (line 19): an alias of RULES.toml is named with letters, digits, `_` and `-` only
        \\#   [cell_aliases] root (line 20): a cell has this name
        \\#   [cell_aliases] lost (line 21): it names no cell of the result, directly or through other aliases
        \\#   [cell_aliases] g (line 22): it names no cell of the result, directly or through other aliases
        \\#   [repository_aliases] a1 (line 27): the alias is named twice
        \\#   [repository_aliases] c1 (line 45): it names no cell of the result, directly or through other aliases
        \\#   [repository_aliases] c2 (line 46): it names no cell of the result, directly or through other aliases
        \\#   [buildfile] name (line 29): the engine reads a build file named RULES or BUCK only
        \\#   [buildfile] includes `cell//x:y.bzl` (line 30): RULES.toml has one globals file, the first include
        \\#   [buildfile] includes `//not_bzl.txt` (line 30): globals is one `.bzl` file, a path or cell//path
        \\#   [buildfile] includes `bad.cell//x.bzl` (line 30): globals is one `.bzl` file, a path or cell//path
        \\#   [buildfile] includes `nocell.bzl` (line 30): globals is one `.bzl` file, a path or cell//path
        \\#   [buildfile] includes `//a/../b.bzl` (line 30): globals is one `.bzl` file, a path or cell//path
        \\#   [buildfile] includes `//./x.bzl` (line 30): globals is one `.bzl` file, a path or cell//path
        \\#   [project] ignore `bad[` (line 33): ignore entry `bad[`: a `[` with no `]`
        \\#   [project] ignore `!` (line 33): `project.ignore` has a `!` entry that names no path
        \\#   [project] ignore `a//b` (line 33): `a//b` is not a path: a path is relative, has `/` between its parts, and has no empty, `.` or `..` part (the root is `.`)
        \\#   [parser] target_platform_detector_spec `host:x->y` (line 36): a spec RULES.toml maps is target:CELL//PATH/...->PLATFORM
        \\#   [parser] target_platform_detector_spec `target:root//...` (line 36): a spec RULES.toml maps is target:CELL//PATH/...->PLATFORM
        \\#   [parser] target_platform_detector_spec `target:root//x->root//p:a` (line 36): a spec RULES.toml maps is target:CELL//PATH/...->PLATFORM
        \\#   [parser] target_platform_detector_spec `target:nocell//...->root//p:a` (line 36): it names no cell of the result
        \\#   [parser] target_platform_detector_spec `target:root//...->nolabel` (line 36): its platform is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [parser] target_platform_detector_spec `target:legacy//sub/x/...->root//p:a` (line 36): an earlier spec matches the same packages, and Buck2 takes the first
        \\#   [parser] target_platform_detector_spec `target:root//a/../b/...->root//p:a` (line 36): a path of RULES.toml is relative, with no empty, `.` or `..` part
        \\#   [parser] target_platform_detector_spec `target:root//q/...->root//p:bad.name` (line 36): its platform is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [parser] target_platform_detector_spec `target:root//w/...->x:p` (line 36): its platform is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [parser] target_platform_detector_spec `target:root//./x/...->root//p:a` (line 36): a path of RULES.toml is relative, with no empty, `.` or `..` part
        \\#   [parser] target_platform_detector_spec `target:root//deep/...->root//p:a` (line 36): an earlier spec matches the same packages, and Buck2 takes the first
        \\#   [parser] target_platform_detector_spec `target:foo->root//p:a` (line 36): a spec RULES.toml maps is target:CELL//PATH/...->PLATFORM
        \\#   [build] execution_platforms `notalabel` (line 42): it is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [build] execution_platforms `root//p:` (line 42): it is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [build] execution_platforms `root//p` (line 42): it is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [build] execution_platforms `a:b//c` (line 42): it is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [build] execution_platforms `bad.cell//q:a` (line 42): it is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [build] execution_platforms `root//r:a` (line 42): it is no label CELL//PACKAGE:NAME whose name names a platform of RULES.toml
        \\#   [buildfile] other (line 31): no key of RULES.toml maps it, and no read_config of the repository reads it
        \\#   [project] watchman (line 34): no key of RULES.toml maps it, and no read_config of the repository reads it
        \\#   [parser] other (line 40): no key of RULES.toml maps it, and no read_config of the repository reads it
        \\#   [build] threads (line 43): no key of RULES.toml maps it, and no read_config of the repository reads it
        \\#
        \\# Mapped with a change to look at:
        \\#   platform_detectors: cell legacy (legacy): its packages that no deeper detector matches get the platform other-a from the detector of ., where Buck2 gave them none
        \\#
        \\# Files whose read_config calls are not known:
        \\#   rules/globals.bzl: cannot be read: `rules/globals.bzl` does not exist in the tree
        \\
        \\execution_platforms = ["a", "root-a", "other-a"]
        \\globals = "rules/globals.bzl"
        \\ignore = ["ok"]
        \\
        \\[cell_aliases]
        \\a1 = "legacy"
        \\a2 = "a1"
        \\a3 = "a2"
        \\
        \\[cells]
        \\legacy = "legacy"
        \\root = "."
        \\
        \\[[platform_detectors]]
        \\path = "legacy/sub/x"
        \\platform = "a"
        \\
        \\[[platform_detectors]]
        \\path = "legacy/al"
        \\platform = "a"
        \\
        \\[[platform_detectors]]
        \\path = "."
        \\platform = "other-a"
        \\
        \\[platforms]
        \\a = "root//p:a"
        \\other-a = "other//p:a"
        \\root-a = "//q:a"
        \\
    , r.out);
}

test "map: a key of another section is declared when a read_config reads it, listed when a read reads it but declares nothing, and listed when nothing reads it; a key of a mapped section a read_config reads is declared, not listed; int, bool and list keys load (defect: a declared key also listed as left out)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig",
        \\[cells]
        \\  root = .
        \\[mine]
        \\  used = on
        \\  clash = 1
        \\  unused = x
        \\[empty]
        \\[build]
        \\  jobs = 4
        \\
    );
    try h.put("BUCK",
        \\x = read_config("mine", "used", "off")
        \\y = read_config("mine", "clash", "a")
        \\z = read_config("mine", "clash", "b")
        \\a = read_config("mine", "flag", False)
        \\b = read_config("mine", "flags", ["a"])
        \\c = read_config("build", "jobs", 1)
        \\d = read_config(*p)
        \\e = read_config("mine", k)
        \\
    );
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings(head ++
        \\#
        \\# Config keys declared from the read_config calls of the repository, each typed as it says:
        \\#   flag: bool false, typed from its default: read_config("mine", "flag") at BUCK:4
        \\#   flags: list ["a"], typed from its default: read_config("mine", "flags") at BUCK:5
        \\#   jobs: int 4, the value .buckconfig sets at line 9, typed from its default: read_config("build", "jobs") at BUCK:6
        \\#   used: string "on", the value .buckconfig sets at line 4, typed from its default: read_config("mine", "used") at BUCK:1
        \\#
        \\# Not mapped, and left out of this file:
        \\#   [mine] clash (line 5): a read_config reads it, but no key is declared for it (see the reads listed above)
        \\#   [mine] unused (line 6): no key of RULES.toml maps it, and no read_config of the repository reads it
        \\#   read_config(...) at BUCK:7: its section or key is not a string literal, so no key can be declared from it: declare the key in [config] by hand if the build reads it
        \\#   read_config(...) at BUCK:8: its section or key is not a string literal, so no key can be declared from it: declare the key in [config] by hand if the build reads it
        \\#   key `clash`, read at BUCK:2, BUCK:3: its reads give it two values, string "a" (read_config("mine", "clash") at BUCK:2) and string "b" (read_config("mine", "clash") at BUCK:3): declare it in [config] by hand
        \\
        \\[cells]
        \\root = "."
        \\
        \\[config]
        \\
        \\[config.flag]
        \\default = false
        \\doc = "Read as [mine] flag at BUCK:4; typed by buildrules convert-config (bool false, typed from its default: read_config(\"mine\", \"flag\") at BUCK:4). Say here what the key does."
        \\type = "bool"
        \\
        \\[config.flags]
        \\default = ["a"]
        \\doc = "Read as [mine] flags at BUCK:5; typed by buildrules convert-config (list [\"a\"], typed from its default: read_config(\"mine\", \"flags\") at BUCK:5). Say here what the key does."
        \\type = "list"
        \\
        \\[config.jobs]
        \\default = 4
        \\doc = "Read as [build] jobs at BUCK:6; typed by buildrules convert-config (int 4, the value .buckconfig sets at line 9, typed from its default: read_config(\"build\", \"jobs\") at BUCK:6). Say here what the key does."
        \\type = "int"
        \\
        \\[config.used]
        \\default = "on"
        \\doc = "Read as [mine] used at BUCK:1; typed by buildrules convert-config (string \"on\", the value .buckconfig sets at line 4, typed from its default: read_config(\"mine\", \"used\") at BUCK:1). Say here what the key does."
        \\type = "string"
        \\
    , r.out);
}

test "map: [buildfile] includes of a cell that also has a prelude is noted, the include wins; a file whose reads are not known is listed; a byte that would end a comment is escaped" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig",
        \\[cells]
        \\  root = .
        \\  prelude = prelude
        \\[buildfile]
        \\  includes = @root//defs:globals.bzl
        \\[parser]
        \\  target_platform_detector_spec = target:root//deep/...->root//p:x
        \\
    );
    try h.put("BUCK", "x = (\n");
    try h.put("odd\nname/BUCK", "x = 1\n");
    try h.put("odd\nname/PACKAGE", "x = 'open\n");
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings(head ++
        \\#
        \\# Mapped with a change to look at:
        \\#   globals: Buck2 gives each build file prelude//prelude.bzl besides [buildfile] includes; RULES.toml gives one globals file, the include
        \\#
        \\# Files whose read_config calls are not known:
        \\#   BUCK: is not Starlark: line 2: Parse error: unexpected new line, expected expression
        \\#   odd\x0aname/PACKAGE: is not Starlark: line 1: Parse error: unfinished string literal
        \\#   defs/globals.bzl: cannot be read: `defs/globals.bzl` does not exist in the tree
        \\
        \\globals = "root//defs/globals.bzl"
        \\
        \\[cells]
        \\prelude = "prelude"
        \\root = "."
        \\
        \\[[platform_detectors]]
        \\path = "deep"
        \\platform = "x"
        \\
        \\[platforms]
        \\x = "root//p:x"
        \\
    , r.out);
}

test "map: a spec of `//...` with no cell at the root is listed" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig", "[cells]\n  a = a\n[parser]\n  target_platform_detector_spec = target://...->a//p:x\n");
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings(head ++
        \\#
        \\# Not mapped, and left out of this file:
        \\#   [parser] target_platform_detector_spec `target://...->a//p:x` (line 4): no cell of the result is at the root
        \\
        \\[cells]
        \\a = "a"
        \\
    , r.out);
}

test "map: normalPath reads a .buckconfig path as a path of RULES.toml" {
    try t.expectEqualStrings(".", map.normalPath(".").?);
    try t.expectEqualStrings(".", map.normalPath("./").?);
    try t.expectEqualStrings(".", map.normalPath("././").?);
    try t.expectEqualStrings("a/b", map.normalPath("./a/b/").?);
    try t.expect(map.normalPath("") == null);
    try t.expect(map.normalPath("/") == null);
    try t.expect(map.normalPath("/a") == null);
    try t.expect(map.normalPath("a//b") == null);
    try t.expect(map.normalPath("a/./b") == null);
    try t.expect(map.normalPath("a/..") == null);
}

test "map: the gone sections' reasons are the ones the engine's reader of RULES.toml gives for the same sections (defect: the two explain a section two ways)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const rules_toml = @import("rules_toml");
    for (map.gone) |g| {
        var refusal: rules_toml.Refusal = .{};
        const src = try std.fmt.allocPrint(a, "[{s}]\n", .{g[0]});
        try t.expectError(error.InvalidRules, rules_toml.load(a, "RULES.toml", src, &refusal));
        try t.expectEqual(rules_toml.Class.gone_section, refusal.class);
        // The engine writes each reason as two sentences; here they are one, joined with `;`, and the farm's says it is never copied.
        var words = std.mem.tokenizeAny(u8, g[1], " ;,.");
        while (words.next()) |w| {
            if (std.mem.eql(u8, w, "so") or std.mem.eql(u8, w, "never") or std.mem.eql(u8, w, "copied") or std.mem.eql(u8, w, "into")) continue;
            try t.expect(kit.contains(refusal.message, w));
        }
    }
}

test "map: loadRefusal gives the engine's refusal of a tree RULES.toml cannot hold, and null for one it can" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const root = try map.newTable(a);
    try t.expect(try map.loadRefusal(a, root) == null);
    _ = try root.put(a, "execution_platforms", .{ .array = blk: {
        const arr = try a.create(@import("toml").Array);
        arr.* = .{};
        try arr.append(a, .{ .string = "nowhere" });
        break :blk arr;
    } });
    const r = (try map.loadRefusal(a, root)).?;
    try t.expectEqualStrings("RULES.toml:1: execution_platforms[0]: `nowhere` is not a platform of [platforms]", r.message);
}
