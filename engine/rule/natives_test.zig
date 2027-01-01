//! The natives a build file and a `.bzl` file see, each with its parameters and Buck2's refusals, the `native` namespace, and the symbols
//! of RULES.toml's `globals` file.

const std = @import("std");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

/// The value `simple` records as `out` for the expression `expr` in the build file `pkg/RULES`, the files `more` beside.
fn outOf(expr: []const u8, more: []const [2][]const u8, o: kit.Options) ![]const u8 {
    return outAfter("", expr, more, o);
}

/// `outOf`, the build file starting with `prefix`.
fn outAfter(prefix: []const u8, expr: []const u8, more: []const [2][]const u8, o: kit.Options) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build = try std.fmt.allocPrint(a, "{s}load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"x\", out = {s})\n", .{ prefix, expr });
    var fs: std.ArrayList([2][]const u8) = .empty;
    try fs.append(a, .{ "rules/defs.bzl", kit.defs_bzl });
    try fs.append(a, .{ "pkg/RULES", build });
    try fs.appendSlice(a, more);
    const json = try kit.evaluate(a, fs.items, o);
    try kit.sweep(fs.items, o, json);
    const key = "\"out\":\"";
    const at = std.mem.indexOf(u8, json, key) orelse return t.allocator.dupe(u8, json);
    const rest = json[at + key.len ..];
    return t.allocator.dupe(u8, rest[0..std.mem.indexOfScalar(u8, rest, '"').?]);
}

fn expectOutAfter(prefix: []const u8, want: []const u8, expr: []const u8, more: []const [2][]const u8, o: kit.Options) !void {
    const got = try outAfter(prefix, expr, more, o);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

fn expectOut(want: []const u8, expr: []const u8, more: []const [2][]const u8, o: kit.Options) !void {
    const got = try outOf(expr, more, o);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

/// Expects the build file `build` (with `rules/defs.bzl` and the files `more`) to be refused with `message`.
fn refused(build: []const u8, more: []const [2][]const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fs: std.ArrayList([2][]const u8) = .empty;
    try fs.append(a, .{ "rules/defs.bzl", kit.defs_bzl });
    try fs.append(a, .{ "pkg/RULES", build });
    try fs.appendSlice(a, more);
    try kit.expectRefused(fs.items, .{}, message);
}

/// Expects the build file `build` to be refused with a message that holds `part`.
fn refusedWith(build: []const u8, part: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{.{ "pkg/RULES", build }};
    const got = try kit.evaluate(arena.allocator(), &fs, .{});
    if (std.mem.startsWith(u8, got, "error: ") and std.mem.indexOf(u8, got, part) != null) return kit.sweep(&fs, .{}, got);
    std.debug.print("got: {s}\nwant a refusal holding: {s}\n", .{ got, part });
    return error.TestExpectedRefusal;
}

/// A `.bzl` file `rules/b.bzl` that runs `stmt` at its top level, loaded by the build file.
fn inBzl(stmt: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bzl = try std.fmt.allocPrint(arena.allocator(), "{s}\nb = 1\n", .{stmt});
    try refused("load(\"//rules:b.bzl\", \"b\")\n", &.{.{ "rules/b.bzl", bzl }}, message);
}

test "natives: glob gives the files of the package that match, sorted, and is a build file's only" {
    const more = [_][2][]const u8{
        .{ "pkg/b.c", "" },
        .{ "pkg/a.c", "" },
        .{ "pkg/d/c.c", "" },
        .{ "pkg/a.h", "" },
        .{ "pkg/sub/RULES", "" },
        .{ "pkg/sub/s.c", "" },
    };
    try expectOut("a.c b.c d/c.c", "\" \".join(glob([\"**/*.c\"]))", &more, .{});
    try expectOut("a.c a.h", "\" \".join(glob((\"*\",), exclude = (\"b*\", \"RULES\")))", &more, .{});
    try expectOut("a.c", "\" \".join(native.glob([\"*.c\"], exclude = [\"b.c\"]))", &more, .{});
    try refused("glob()\n", &.{}, "glob: missing argument for include");
    try refused("glob([\"*\"], [])\n", &.{}, "glob: got 2 arguments, want at most 1");
    try refused("glob(\"*\")\n", &.{}, "Type of parameter `include` doesn't match, expected `list[str] | tuple[str, ...]`, actual `string (repr: \"*\")`");
    try refused("glob([\"*\"], exclude = [1])\n", &.{}, "Type of parameter `exclude` doesn't match, expected `list[str] | tuple[str, ...]`, actual `list (repr: [1])`");
    try refusedWith("glob([\"../*\"])\n", "..");
    try inBzl("glob([\"*\"])", "`glob()` can only be called from a build file context; current file context is Bzl");
}

test "natives: a macro of a .bzl file the build file calls runs in the build file's context" {
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"macro\")\nmacro(\"m\")\n" },
    };
    try kit.expectJson(&fs, .{},
        \\[
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:simple",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"m",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"],
        \\    "out":"pkg"
        \\  }
        \\]
        \\
    );
}

test "natives: package_name is the package's path, in a build file only; repository_name is @ and its cell anywhere" {
    try expectOut("pkg @root", "package_name() + \" \" + native.repository_name()", &.{}, .{});
    try refused("package_name(1)\n", &.{}, "package_name: got 1 arguments, want at most 0");
    try refused("repository_name(x = 1)\n", &.{}, "repository_name: unexpected keyword argument \"x\"");
    try inBzl("package_name()", "Base path is only defined for build file or PACKAGE file; current file context is Bzl");
    try inBzl("fail(repository_name())", "fail: @root");
}

test "natives: rule_exists is whether the package has a target of the name so far" {
    try expectOut("False", "str(rule_exists(\"x\"))", &.{}, .{});
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"a\")\nsimple(name = \"b\", out = str(rule_exists(\"a\")) + str(native.rule_exists(\"c\")) + str(rule_exists(\"a/b\")))\n" },
    };
    const json = try kit.evaluate(arena.allocator(), &fs, .{});
    try t.expect(std.mem.indexOf(u8, json, "\"out\":\"TrueFalseFalse\"") != null);
    try refused("rule_exists(1)\n", &.{}, "Type of parameter `name` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused("rule_exists()\n", &.{}, "rule_exists: missing argument for name");
    try inBzl("rule_exists(\"a\")", "`rule_exists()` can only be called from a build file context; current file context is Bzl");
}

test "natives: read_config reads a key RULES.toml declares, of its type, in any file" {
    try expectOut("opt 4 True -O2,-g", "\" \".join([read_config(\"x\", \"mode\"), str(read_config(\"x\", \"jobs\")), str(read_config(section = \"x\", key = \"strict\", default = False)), \",\".join(native.read_config(\"x\", \"flags\"))])", &.{}, .{});
    try inBzl("fail(read_config(\"x\", \"mode\"))", "fail: opt");
}

test "natives: read_config keeps each key it read, in order, the package's reads counted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "rules/b.bzl", "MODE = read_config(\"x\", \"mode\")\n" },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nload(\"//rules:b.bzl\", \"MODE\")\nsimple(name = \"x\", out = MODE + str(read_config(\"x\", \"jobs\")) + read_config(\"x\", \"mode\"))\n" },
    };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var failure: @import("rule.zig").package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    const h = p.nodes[0].rule.host;
    try t.expectEqual(@as(usize, 3), h.config_reads.items.len);
    for ([_][]const u8{ "mode", "jobs", "mode" }, h.config_reads.items) |want, got| try t.expectEqualStrings(want, got);
    try t.expectEqual(@as(usize, 3), h.package_config_reads);
}

test "natives: with Buck2's configuration given, read_config and read_root_config answer its value for the section and key, else the default, and keep no read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `x.mode` is set (RULES.toml's `opt` is not read), `y.mode` is not (its default), `x.jobs` is not and has no default (None), `x.late`
    // is set twice (the last wins); `x.nope` is no key of RULES.toml, and is not refused.
    const out = "\" \".join([read_config(\"x\", \"mode\"), read_root_config(\"y\", \"mode\", \"dflt\"), str(read_config(\"x\", \"jobs\")), native.read_config(\"x\", \"late\"), read_config(\"x\", \"nope\", \"n\")])";
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"x\", out = " ++ out ++ ")\n" },
    };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    const settings = [_]rule.buck2_config.Setting{
        .{ .section = "x", .key = "mode", .value = "local" },
        .{ .section = "x", .key = "late", .value = "first" },
        .{ .section = "x", .key = "late", .value = "second" },
    };
    var failure: rule.package.Failure = .{};
    var p = try rule.evalPackage(a, .{ .gpa = t.allocator, .resolver = repo.resolver, .rules = repo.rules, .repository = repo.mem.tree(), .package = .{ .cell = "root", .path = "pkg" }, .buck2_config = &settings }, &failure);
    defer p.deinit();
    const json = try kit.targetsJson(a, &p);
    try t.expect(std.mem.indexOf(u8, json, "\"out\":\"local dflt None second n\"") != null);
    try t.expectEqual(@as(usize, 0), p.nodes[0].rule.host.config_reads.items.len);
}

test "natives: read_config of an undeclared key is refused with the file and line of the read" {
    try refused("x = 1\ny = read_config(\"build\", \"missing\", \"fallback\")\n", &.{}, "root//pkg/RULES:2: missing: the key is read, but RULES.toml does not declare it in [config]");
    try inBzl("x = 1\n\nread_config(\"build\", \"nope\")", "root//rules/b.bzl:3: nope: the key is read, but RULES.toml does not declare it in [config]");
    try refused("read_config(1, \"mode\")\n", &.{}, "Type of parameter `section` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused("read_config(\"x\", None)\n", &.{}, "Type of parameter `key` doesn't match, expected `str`, actual `NoneType (repr: None)`");
    try refused("read_config(\"x\")\n", &.{}, "read_config: missing argument for key");
}

test "natives: load_symbols sets symbols of the file being evaluated, which a load of it finds" {
    const more = [_][2][]const u8{
        .{ "rules/sym.bzl", "load(\":set.bzl\", \"set\")\nset({\"a\": \"one\", \"b\": 2})\n" },
        .{ "rules/set.bzl", "def set(d):\n    native.load_symbols(d)\n" },
    };
    const got = try outAfter("load(\"//rules:sym.bzl\", \"a\", \"b\")\n", "a + str(b)", &more, .{});
    defer t.allocator.free(got);
    try t.expectEqualStrings("one2", got);
    try refused("load_symbols([])\n", &.{}, "Type of parameter `symbols` doesn't match, expected `dict[str, typing.Any]`, actual `list (repr: [])`");
    try refused("load_symbols({1: 2})\n", &.{}, "Type of parameter `symbols` doesn't match, expected `dict[str, typing.Any]`, actual `dict (repr: {1: 2})`");
    try refused("load_symbols()\n", &.{}, "load_symbols: missing argument for symbols");
    try expectOut("x", "\"x\" if load_symbols({\"z\": 1}) == None else \"y\"", &.{}, .{});
}

test "natives: the globals file's symbols are globals of the build file, over the natives, and implicit_package_symbol reads them" {
    const rules_globals = "globals = \"rules/globals.bzl\"\n" ++ kit.rules_src;
    const more = [_][2][]const u8{.{ "rules/globals.bzl", "G = \"g\"\n_private = 1\ndef package_name():\n    return \"over\"\n" }};
    const o: kit.Options = .{ .rules = rules_globals };
    try expectOut("g over pkg g d None", "\" \".join([G, package_name(), native.package_name(), implicit_package_symbol(\"G\"), implicit_package_symbol(\"_private\", \"d\"), str(implicit_package_symbol(name = \"H\"))])", &more, o);
    try expectOut("None", "str(implicit_package_symbol(\"G\"))", &.{}, .{});
    try refused("implicit_package_symbol()\n", &.{}, "implicit_package_symbol: missing argument for name");
    try refused("implicit_package_symbol(1)\n", &.{}, "Type of parameter `name` doesn't match, expected `str`, actual `int (repr: 1)`");
    try inBzl("implicit_package_symbol(\"G\")", "`implicit_package_symbol()` can only be called from a build file context; current file context is Bzl");
}

test "natives: a .bzl file outside the globals file's directory sees its symbols, its native among them, and one inside it does not (defect: native held only the natives)" {
    const o: kit.Options = .{ .rules = "globals = \"lib/globals.bzl\"\n" ++ kit.rules_src };
    const globals = .{ "lib/globals.bzl", "G = \"g\"\nnative = struct(extra = \"e\")\n" };
    const f = "def f():\n    return G + native.extra\n";
    // Beside the directory, in a directory whose name starts with its name, and in another cell.
    try expectOutAfter("load(\"//rules:b.bzl\", \"f\")\n", "ge", "f()", &.{ globals, .{ "rules/b.bzl", f } }, o);
    try expectOutAfter("load(\"//lib2:b.bzl\", \"f\")\n", "ge", "f()", &.{ globals, .{ "lib2/b.bzl", f } }, o);
    const another = [_][2][]const u8{ .{ "rules/defs.bzl", kit.defs_bzl }, globals, .{ "other/b.bzl", f }, .{ "pkg/RULES", "load(\"@other//:b.bzl\", \"f\")\nfail(f())\n" } };
    try kit.expectRefused(&another, o, "fail: ge");
    // Below the directory: every file's globals, whose `native` has no `extra`.
    const inside = [_][2][]const u8{ globals, .{ "lib/sub/inner.bzl", "def h():\n    return native.extra\n" }, .{ "pkg/RULES", "load(\"//lib/sub:inner.bzl\", \"h\")\nh()\n" } };
    try kit.expectRefused(&inside, o, "Object of type `namespace` has no attribute `extra`");
    // A globals file at the root of its cell: every file of that cell is below it.
    const root = [_][2][]const u8{ .{ "globals.bzl", "G = 1\n" }, .{ "rules/b.bzl", "def read():\n    return G\n" }, .{ "pkg/RULES", "load(\"//rules:b.bzl\", \"read\")\nread()\n" } };
    try kit.expectRefused(&root, .{ .rules = "globals = \"globals.bzl\"\n" ++ kit.rules_src }, "Variable `G` not found");
}

test "natives: a globals file that cannot be read or evaluated refuses the package" {
    const rules_globals = "globals = \"rules/globals.bzl\"\n" ++ kit.rules_src;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const empty = [_][2][]const u8{.{ "pkg/RULES", "" }};
    const missing = try kit.evaluate(arena.allocator(), &empty, .{ .rules = rules_globals });
    try t.expect(std.mem.startsWith(u8, missing, "error: cannot load the globals file `rules/globals.bzl`: cannot load `root//rules/globals.bzl`: "));
    try kit.sweep(&empty, .{ .rules = rules_globals }, missing);
    // The globals file is not the build file: the natives of a build file are refused there.
    try kit.expectRefused(&.{ .{ "pkg/RULES", "" }, .{ "rules/globals.bzl", "glob([\"*\"])\n" } }, .{ .rules = rules_globals }, "`glob()` can only be called from a build file context; current file context is Bzl");
    try kit.expectRefused(&.{ .{ "pkg/RULES", "" }, .{ "rules/globals.bzl", "fail(\"in globals\")\n" } }, .{ .rules = rules_globals }, "fail: in globals");
}

test "natives: native holds the natives and fail, and a build file sees each native as a global" {
    try refused("native.fail(\"a\", \"b\")\n", &.{}, "fail: a b");
    // The natives are methods of the package being evaluated.
    try refused("fail(repr(native.glob))\n", &.{}, "fail: <built-in method glob of package value>");
    try expectOut("fail get_base_path get_cell_name get_parent_modifiers glob implicit_package_symbol load_symbols npm_lock npm_platforms npm_script oncall package package_name read_config read_oncall read_package_value read_parent_package_value read_root_config repository_name rule_exists set_cfg_constructor set_modifiers write_package_value", "\" \".join(dir(native))", &.{}, .{});
}

test "natives: oncall gives the package its contact, read_oncall reads it, None when none was given" {
    const got = try outOf("str(oncall(\"team-a\")) + read_oncall()", &.{}, .{});
    defer t.allocator.free(got);
    try t.expectEqualStrings("Noneteam-a", got);
    try expectOut("None", "str(read_oncall())", &.{}, .{});
    try expectOut("None", "str(native.read_oncall())", &.{}, .{});

    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = [_][2][]const u8{ .{ "rules/defs.bzl", kit.defs_bzl }, .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nnative.oncall(\"team-b\")\nsimple(name = \"a\")\n" }, .{ "none/RULES", "" } };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expectEqualStrings("team-b", p.oncall.?);
    var plain = try repo.eval(t.allocator, "root", "none", &failure);
    defer plain.deinit();
    try t.expectEqual(@as(?[]const u8, null), plain.oncall);
}

test "natives: oncall is refused twice, after a target, after rule_exists or read_oncall, outside a build file, and with a bad argument" {
    const defs = "load(\"//rules:defs.bzl\", \"simple\")\n";
    try refused("oncall(\"a\")\noncall(\"b\")\n", &.{}, "Called `oncall` more than once in the file.");
    try refused(defs ++ "simple(name = \"a\")\noncall(\"x\")\n", &.{}, "Called `oncall` after one or more targets were declared, `oncall` must be first.");
    try refused("rule_exists(\"a\")\noncall(\"x\")\n", &.{}, "Called `oncall` after one or more targets were declared, `oncall` must be first.");
    try refused("read_oncall()\noncall(\"x\")\n", &.{}, "Called `oncall` after calling `read_oncall`, `oncall` must be first.");
    try refused("oncall(1)\n", &.{}, "Type of parameter `name` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused("oncall()\n", &.{}, "oncall: missing argument for name");
    try refused("oncall(name = \"x\")\n", &.{}, "oncall: unexpected keyword argument \"name\"");
    try refused("oncall(\"a\", \"b\")\n", &.{}, "oncall: got 2 arguments, want at most 1");
    try refused("read_oncall(1)\n", &.{}, "read_oncall: got 1 arguments, want at most 0");
    try inBzl("oncall(\"x\")", "`oncall()` can only be called from a build file context; current file context is Bzl");
    try inBzl("read_oncall()", "`read_oncall()` can only be called from a build file context; current file context is Bzl");
    try refused("", &.{.{ "pkg/RULES.defaults", "oncall(\"x\")\n" }}, "`oncall()` can only be called from a build file context; current file context is Package");
}

test "natives: __internal__.sub_packages gives the packages below the package, sorted, none below another one" {
    const more = [_][2][]const u8{
        .{ "pkg/b/RULES", "" },
        .{ "pkg/a/z/RULES", "" },
        .{ "pkg/a/z/deep/RULES", "" },
        .{ "pkg/a/f.txt", "" },
        .{ "pkg/c/f.txt", "" },
        .{ "pkg/c/d/RULES", "" },
    };
    try expectOut("a/z,b,c/d", "\",\".join(__internal__.sub_packages())", &more, .{});
    try expectOut("", "\",\".join(__internal__.sub_packages())", &.{}, .{});
    try expectOut("sub_packages", "\",\".join(dir(__internal__))", &.{}, .{});
    try refused("__internal__.sub_packages(1)\n", &.{}, "sub_packages: got 1 arguments, want at most 0");
    try inBzl("__internal__.sub_packages()", "`sub_packages()` can only be called from a build file context; current file context is Bzl");
}
