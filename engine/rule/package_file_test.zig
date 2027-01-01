//! Package files (`RULES.defaults`, or `PACKAGE` beside BUCK build files) and `package()`: the super package a chain of them gives a package, the package values,
//! the validity set the chain is recorded in, and each refusal with Buck2's text.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

/// `files` with `rules/defs.bzl` (kit.defs_bzl) first.
fn withDefs(a: Allocator, files: []const [2][]const u8) ![]const [2][]const u8 {
    var fs: std.ArrayList([2][]const u8) = .empty;
    try fs.append(a, .{ "rules/defs.bzl", kit.defs_bzl });
    try fs.appendSlice(a, files);
    return fs.items;
}

/// The `out` the target `x` of the package `path` records, every allocation of the evaluation refused in turn (`kit.sweep`); owned by
/// `t.allocator`.
fn outIn(files: []const [2][]const u8, path: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = try withDefs(a, files);
    const json = try kit.evaluate(a, fs, .{ .path = path });
    try kit.sweep(fs, .{ .path = path }, json);
    const key = "\"out\":\"";
    const at = std.mem.indexOf(u8, json, key) orelse return t.allocator.dupe(u8, json);
    const rest = json[at + key.len ..];
    return t.allocator.dupe(u8, rest[0..std.mem.indexOfScalar(u8, rest, '"').?]);
}

fn expectOut(want: []const u8, files: []const [2][]const u8, path: []const u8) !void {
    const got = try outIn(files, path);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

/// Expects the package `path` of a repository of `files` (and `rules/defs.bzl`) to be refused with `message`.
fn refused(files: []const [2][]const u8, path: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try kit.expectRefused(try withDefs(arena.allocator(), files), .{ .path = path }, message);
}

/// Expects the package `path` of a repository of `files` (and `rules/defs.bzl`) to print `json`.
fn expectJson(files: []const [2][]const u8, path: []const u8, json: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try kit.expectJson(try withDefs(arena.allocator(), files), .{ .path = path }, json);
}

const load_simple = "load(\"//rules:defs.bzl\", \"simple\")\n";

test "package file: a value a parent package file writes is read in a child package, through each directory between" {
    const fs = [_][2][]const u8{
        .{ "RULES.defaults", "write_package_value(\"team.name\", \"core\")\nwrite_package_value(\"team.size\", 3)\nwrite_package_value(\"dir.root\", package_name())\n" },
        .{ "a/RULES.defaults",
        \\write_package_value("team.name", read_parent_package_value("team.name") + "-a", overwrite = True)
        \\write_package_value("a.list", [1, True, (2, None)])
        \\write_package_value("a.dict", {"k": [1.5, "s"]})
        \\write_package_value("dir.a", package_name() + "|" + str(read_parent_package_value("no.such")))
        \\
        },
        .{ "a/b/RULES", load_simple ++
            \\simple(name = "x", out = " ".join([read_package_value("team.name"), str(read_package_value("team.size")), str(read_package_value("a.list")),
            \\    "[" + read_package_value("dir.root") + "]", read_package_value("dir.a"), str(native.read_package_value("no.such"))]))
            \\
        },
    };
    try expectOut("core-a 3 [1, True, (2, None)] [] a|None None", &fs, "a/b");
    // The values of the package's super package, in the order they were first written, a value written again in its place.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var repo = try kit.Repo.init(arena.allocator(), try withDefs(arena.allocator(), &fs), kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "a/b", &failure);
    defer p.deinit();
    try t.expectEqual(@as(usize, 2), p.package_files.len);
    try t.expectEqualStrings("root//RULES.defaults", p.package_files[0]);
    try t.expectEqualStrings("root//a/RULES.defaults", p.package_files[1]);
    try t.expectEqual(@as(usize, 6), p.super.values.len);
    const keys = [_][]const u8{ "team.name", "team.size", "dir.root", "a.list", "a.dict", "dir.a" };
    for (keys, p.super.values) |k, e| try t.expectEqualStrings(k, e.key);
    try t.expectEqualStrings("core-a", p.super.get("team.name").?.string);
}

test "package file: a macro of a .bzl file a package file calls runs in the package file's context" {
    const fs = [_][2][]const u8{
        .{ "rules/pkg.bzl", "def setv(v):\n    write_package_value(\"m.v\", v)\n    native.package(visibility = [\"//x/...\"])\n" },
        .{ "a/RULES.defaults", "load(\"//rules:pkg.bzl\", \"setv\")\nsetv(package_name())\n" },
        .{ "a/RULES", load_simple ++ "simple(name = \"x\", out = read_package_value(\"m.v\"))\n" },
    };
    try expectJson(&fs, "a",
        \\[
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:simple",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//a",
        \\    "name":"x",
        \\    "visibility":["root//x/..."],
        \\    "within_view":["PUBLIC"],
        \\    "out":"a"
        \\  }
        \\]
        \\
    );
}

test "package file: the parent chain is in the validity set, so editing, adding or removing a package file above a package changes it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = [_][2][]const u8{
        .{ "RULES.defaults", "write_package_value(\"team.name\", \"core\")\n" },
        .{ "a/b/RULES", load_simple ++ "simple(name = \"x\", out = read_package_value(\"team.name\"))\n" },
        .{ "c/RULES.defaults", "fail(\"a sibling's package file is not read\")\n" },
    };
    var repo = try kit.Repo.init(a, try withDefs(a, &before), kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "a/b", &failure);
    defer p.deinit();
    // Each directory of the chain looked for the package file of its build file's name: the files that are there read, the others
    // recorded as not there. Buck2's name, PACKAGE, is not looked for.
    for ([_][]const u8{ "RULES.defaults", "a/RULES.defaults", "a/b/RULES.defaults" }) |path| {
        for (p.validity) |r| {
            if (r.op == .read and std.mem.eql(u8, r.path, path)) break;
        } else return error.TestExpectedRecord;
    }
    for (p.validity) |r| try t.expect(!std.mem.endsWith(u8, r.path, "PACKAGE"));
    for (p.validity) |r| try t.expect(!std.mem.startsWith(u8, r.path, "c/"));
    try t.expect(try rule.holds(a, p.validity, repo.mem.tree()));
    const edits = [_][]const [2][]const u8{
        // The parent's file edited.
        &.{ .{ "RULES.defaults", "write_package_value(\"team.name\", \"other\")\n" }, before[1] },
        // A file added in a directory between.
        &.{ before[0], before[1], .{ "a/RULES.defaults", "package()\n" } },
        // A file added in the package's own directory.
        &.{ before[0], before[1], .{ "a/b/RULES.defaults", "package()\n" } },
        // The parent's file removed.
        &.{before[1]},
    };
    for (edits) |files| {
        var edited = try kit.Repo.init(a, try withDefs(a, files), kit.rules_src);
        try t.expect(!try rule.holds(a, p.validity, edited.mem.tree()));
    }
    // A file of Buck2's name, PACKAGE, added in a directory of the chain is not read with RULES build files.
    var buck2_name = try kit.Repo.init(a, try withDefs(a, &.{ before[0], before[1], .{ "a/PACKAGE", "fail(\"not read\")\n" } }), kit.rules_src);
    try t.expect(try rule.holds(a, p.validity, buck2_name.mem.tree()));
    // A sibling directory's package file is not in the chain.
    var sibling = try kit.Repo.init(a, try withDefs(a, &.{ before[0], before[1], .{ "c/RULES.defaults", "package()\n" } }), kit.rules_src);
    try t.expect(try rule.holds(a, p.validity, sibling.mem.tree()));
}

test "package file: package() twice in one file is refused, in a package file and in a build file" {
    try refused(&.{ .{ "RULES.defaults", "package()\npackage(inherit = True)\n" }, .{ "pkg/RULES", "" } }, "pkg", "`package()` function can be used at most once per `PACKAGE` file");
    try refused(&.{.{ "pkg/RULES", "package()\npackage()\n" }}, "pkg", "`package()` function can be used at most once per `PACKAGE` file");
    // Once in each of two files of the chain is not twice.
    try expectJson(&.{ .{ "RULES.defaults", "package()\n" }, .{ "pkg/RULES.defaults", "package()\n" }, .{ "pkg/RULES", "package()\n" } }, "pkg", "[\n\n]\n");
}

test "package file: package() sets the visibility and within_view of the targets below it, inherit appends to the parent's" {
    const fs = [_][2][]const u8{
        .{ "RULES.defaults", "package(visibility = [\"//a/...\"], within_view = (\"//lib/...\", \"@o//:\"))\n" },
        // inherit: after the parent's; PUBLIC on either side is PUBLIC.
        .{ "a/RULES.defaults", "package(inherit = True, visibility = (\"//c:\",), within_view = [\"PUBLIC\"])\n" },
        // No inherit: the file's own, an omitted visibility none and an empty within_view PUBLIC.
        .{ "b/RULES.defaults", "package(visibility = None, within_view = [])\n" },
        // No package() call: the parent's.
        .{ "a/d/RULES.defaults", "write_package_value(\"x.y\", 1)\n" },
        .{ "a/RULES", load_simple ++
            \\simple(name = "x")
            \\simple(name = "y", visibility = ["//d:d"], within_view = [])
            \\simple(name = "z", visibility = None, within_view = None)
            \\
        },
        .{ "a/d/RULES", load_simple ++ "simple(name = \"x\")\n" },
        .{ "b/RULES", load_simple ++ "simple(name = \"x\")\n" },
        .{ "e/RULES", load_simple ++ "simple(name = \"x\")\n" },
    };
    const target =
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:simple",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//
    ;
    try expectJson(&fs, "a", "[\n" ++ target ++
        \\a",
        \\    "name":"x",
        \\    "visibility":["root//a/...","root//c:"],
        \\    "within_view":["PUBLIC"]
        \\  },
        \\
    ++ target ++
        \\a",
        \\    "name":"y",
        \\    "visibility":["root//d:d"],
        \\    "within_view":["PUBLIC"]
        \\  },
        \\
    ++ target ++
        \\a",
        \\    "name":"z",
        \\    "visibility":["root//a/...","root//c:"],
        \\    "within_view":["PUBLIC"]
        \\  }
        \\]
        \\
    );
    try expectJson(&fs, "a/d", "[\n" ++ target ++
        \\a/d",
        \\    "name":"x",
        \\    "visibility":["root//a/...","root//c:"],
        \\    "within_view":["PUBLIC"]
        \\  }
        \\]
        \\
    );
    try expectJson(&fs, "b", "[\n" ++ target ++
        \\b",
        \\    "name":"x",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"]
        \\  }
        \\]
        \\
    );
    try expectJson(&fs, "e", "[\n" ++ target ++
        \\e",
        \\    "name":"x",
        \\    "visibility":["root//a/..."],
        \\    "within_view":["root//lib/...","other//:"]
        \\  }
        \\]
        \\
    );
}

test "package file: a build file's package() applies to its own targets, after the super package, before any target" {
    const fs = [_][2][]const u8{
        .{ "RULES.defaults", "package(visibility = [\"//a/...\"], within_view = [\"//lib/...\"])\n" },
        .{ "pkg/RULES", "package(inherit = True, visibility = [\"//b:\"], within_view = [\"//pkg/...\"])\n" ++ load_simple ++ "simple(name = \"x\")\n" },
        .{ "pkg/sub/RULES", load_simple ++ "simple(name = \"x\")\n" },
    };
    try expectJson(&fs, "pkg",
        \\[
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:simple",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"x",
        \\    "visibility":["root//a/...","root//b:"],
        \\    "within_view":["root//lib/...","root//pkg/..."]
        \\  }
        \\]
        \\
    );
    // A package below is not given what the build file's package() gave.
    try expectJson(&fs, "pkg/sub",
        \\[
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:simple",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg/sub",
        \\    "name":"x",
        \\    "visibility":["root//a/..."],
        \\    "within_view":["root//lib/..."]
        \\  }
        \\]
        \\
    );
    try refused(&.{.{ "pkg/RULES", load_simple ++ "simple(name = \"x\")\npackage()\n" }}, "pkg", "`package()` must be called before the build file declares a target");
}

test "package file: the package files of another cell are its own, from its root" {
    const fs = [_][2][]const u8{
        .{ "RULES.defaults", "write_package_value(\"c.root\", \"root\")\n" },
        .{ "other/RULES.defaults", "write_package_value(\"c.other\", package_name() + \"other\")\npackage(visibility = [\"//q:\"])\n" },
        .{ "other/p/RULES", "load(\"@root//rules:defs.bzl\", \"simple\")\n" ++ "simple(name = \"x\", out = str(read_package_value(\"c.root\")) + \" \" + read_package_value(\"c.other\"))\n" },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const all = try withDefs(a, &fs);
    const json = try kit.evaluate(a, all, .{ .cell = "other", .path = "p" });
    try t.expect(std.mem.indexOf(u8, json, "\"visibility\":[\"other//q:\"]") != null);
    try t.expect(std.mem.indexOf(u8, json, "\"out\":\"None other\"") != null);
    try kit.sweep(all, .{ .cell = "other", .path = "p" }, json);
}

test "package file: a package file that cannot be read is refused; one of the other build file's name is not read at all" {
    try refused(&.{ .{ "a/RULES.defaults/x", "" }, .{ "a/RULES", "" } }, "a", "cannot read the package file `root//a/RULES.defaults`: `a/RULES.defaults` is a directory, not a file");
    try expectJson(&.{ .{ "a/PACKAGE/x", "" }, .{ "a/RULES", "" } }, "a", "[\n\n]\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const buck = kit.Options{ .rules = buck_rules, .path = "a" };
    try kit.expectRefused(try withDefs(arena.allocator(), &.{ .{ "a/PACKAGE/x", "" }, .{ "a/BUCK", "" } }), buck, "cannot read the package file `root//a/PACKAGE`: `a/PACKAGE` is a directory, not a file");
    try kit.expectJson(try withDefs(arena.allocator(), &.{ .{ "a/RULES.defaults/x", "" }, .{ "a/BUCK", "" } }), buck, "[\n\n]\n");
}

/// RULES.toml with BUCK build files, so PACKAGE package files.
const buck_rules = "build_file_name = \"BUCK\"\n" ++ kit.rules_src;

/// `outIn` with RULES.toml `rules`.
fn outWith(rules_text: []const u8, files: []const [2][]const u8, path: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = try withDefs(a, files);
    const o = kit.Options{ .rules = rules_text, .path = path };
    const json = try kit.evaluate(a, fs, o);
    try kit.sweep(fs, o, json);
    const key = "\"out\":\"";
    const at = std.mem.indexOf(u8, json, key) orelse return t.allocator.dupe(u8, json);
    const rest = json[at + key.len ..];
    return t.allocator.dupe(u8, rest[0..std.mem.indexOfScalar(u8, rest, '"').?]);
}

fn expectOutWith(want: []const u8, rules_text: []const u8, files: []const [2][]const u8, path: []const u8) !void {
    const got = try outWith(rules_text, files, path);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

test "package file: a directory with both RULES.defaults and PACKAGE, the two different, gives the values of the one named for the build file (defect: Buck2's file read by the engine while the two systems run side by side)" {
    const build = load_simple ++ "simple(name = \"x\", out = read_package_value(\"who.am\"))\n";
    const fs = [_][2][]const u8{
        .{ "a/RULES.defaults", "write_package_value(\"who.am\", \"rules\")\n" },
        .{ "a/PACKAGE", "write_package_value(\"who.am\", \"buck\")\n" },
        .{ "a/RULES", build },
        .{ "a/BUCK", build },
    };
    try expectOutWith("rules", kit.rules_src, &fs, "a");
    try expectOutWith("buck", buck_rules, &fs, "a");
}

test "package file: a chain of directories, some with RULES.defaults, some with PACKAGE, some with both, follows the build file's name at every level" {
    const build = load_simple ++ "simple(name = \"x\", out = \" \".join([str(read_package_value(\"top.v\")), str(read_package_value(\"mid.v\")), str(read_package_value(\"low.v\"))]))\n";
    const fs = [_][2][]const u8{
        .{ "RULES.defaults", "write_package_value(\"top.v\", \"r0\")\n" },
        .{ "PACKAGE", "write_package_value(\"top.v\", \"b0\")\n" },
        .{ "a/PACKAGE", "write_package_value(\"mid.v\", \"b1\")\n" },
        .{ "a/b/RULES.defaults", "write_package_value(\"low.v\", \"r2\")\n" },
        .{ "a/b/c/RULES", build },
        .{ "a/b/c/BUCK", build },
    };
    try expectOutWith("r0 None r2", kit.rules_src, &fs, "a/b/c");
    try expectOutWith("b0 b1 None", buck_rules, &fs, "a/b/c");
}

test "package file: an error in a package file refuses every package below it" {
    try refused(&.{ .{ "RULES.defaults", "fail(\"stop\")\n" }, .{ "a/b/RULES", "" } }, "a/b", "fail: stop");
    try refused(&.{ .{ "a/RULES.defaults", "load(\"//rules:none.bzl\", \"x\")\n" }, .{ "a/RULES", "" } }, "a", "cannot load //rules:none.bzl: file root//rules/none.bzl not found");
}

test "package file: write_package_value refuses a key without exactly one dot, a key set twice, a parent's key without overwrite" {
    const child = .{ "a/RULES", "" };
    try refused(&.{ .{ "a/RULES.defaults", "write_package_value(\"nodot\", 1)\n" }, child }, "a", "key must contain exactly one dot: `nodot`");
    try refused(&.{ .{ "a/RULES.defaults", "write_package_value(\"a.b.c\", 1)\n" }, child }, "a", "key must contain exactly one dot: `a.b.c`");
    try refused(&.{ .{ "a/RULES.defaults", "write_package_value(\"a.b\", 1)\nwrite_package_value(\"a.b\", 2, overwrite = True)\n" }, child }, "a", "key already set in this file: `a.b`");
    try refused(&.{ .{ "RULES.defaults", "write_package_value(\"a.b\", 1)\n" }, .{ "a/RULES.defaults", "write_package_value(\"a.b\", 2)\n" }, child }, "a", "key set in parent `PACKAGE` file, and overwrite flag is not set: `a.b`");
    try refused(&.{ .{ "a/RULES.defaults", "write_package_value(1, 2)\n" }, child }, "a", "Type of parameter `key` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused(&.{ .{ "a/RULES.defaults", "write_package_value(\"a.b\", 2, overwrite = 1)\n" }, child }, "a", "Type of parameter `overwrite` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try refused(&.{ .{ "a/RULES.defaults", "write_package_value(\"a.b\")\n" }, child }, "a", "write_package_value: missing argument for value");
    try refused(&.{ .{ "a/RULES.defaults", "write_package_value(key = \"a.b\", value = 1)\n" }, child }, "a", "write_package_value: unexpected keyword argument \"key\"");
}

test "package file: a package value must encode as JSON, when written and once its file is frozen" {
    const child = .{ "a/RULES", "" };
    const f = .{ "rules/f.bzl", "def f():\n    pass\n" };
    try refused(&.{ f, .{ "a/RULES.defaults", "load(\"//rules:f.bzl\", \"f\")\nwrite_package_value(\"a.b\", [f])\n" }, child }, "a", "Value must be serializable to JSON to be stored as package value: Operation `serde::serialize` not supported on type `function`");
    try refused(&.{ f, .{ "a/RULES.defaults", "load(\"//rules:f.bzl\", \"f\")\nx = []\nwrite_package_value(\"a.b\", x)\nx.append(f)\n" }, child }, "a", "Frozen value is not valid JSON: Value must be serializable to JSON to be stored as package value: Operation `serde::serialize` not supported on type `function`");
}

test "package file: each package native is refused outside its context, with the context Buck2 names" {
    const child = .{ "a/RULES", "" };
    // In a build file.
    try refused(&.{.{ "a/RULES", "write_package_value(\"a.b\", 1)\n" }}, "a", "`write_package_value()` can only be called from a package file context; current file context is Build");
    try refused(&.{.{ "a/RULES", "read_parent_package_value(\"a.b\")\n" }}, "a", "`read_parent_package_value()` can only be called from a package file context; current file context is Build");
    // In a package file.
    try refused(&.{ .{ "a/RULES.defaults", "read_package_value(\"a.b\")\n" }, child }, "a", "In a Package context, consider using `read_parent_package_value`: `read_package_value()` can only be called from a build file context; current file context is Package");
    try refused(&.{ .{ "a/RULES.defaults", "glob([\"*\"])\n" }, child }, "a", "`glob()` can only be called from a build file context; current file context is Package");
    try refused(&.{ .{ "a/RULES.defaults", load_simple ++ "simple(name = \"x\")\n" }, child }, "a", "`simple()` can only be called from a build file context; current file context is Package");
    try refused(&.{ .{ "a/RULES.defaults", "rule(impl = len, attrs = {})\n" }, child }, "a", "`rule` can only be declared in bzl files");
    try refused(&.{ .{ "a/RULES.defaults", "implicit_package_symbol(\"x\")\n" }, child }, "a", "`implicit_package_symbol()` can only be called from a build file context; current file context is Package");
    // In a .bzl file being loaded, by a package file or a build file.
    const bzl = "load(\"//rules:b.bzl\", \"b\")\n";
    try refused(&.{ .{ "rules/b.bzl", "write_package_value(\"a.b\", 1)\nb = 1\n" }, .{ "a/RULES.defaults", bzl }, child }, "a", "`write_package_value()` can only be called from a package file context; current file context is Bzl");
    try refused(&.{ .{ "rules/b.bzl", "read_parent_package_value(\"a.b\")\nb = 1\n" }, .{ "a/RULES.defaults", bzl }, child }, "a", "`read_parent_package_value()` can only be called from a package file context; current file context is Bzl");
    try refused(&.{ .{ "rules/b.bzl", "package()\nb = 1\n" }, .{ "a/RULES.defaults", bzl }, child }, "a", "`package()` can only be called from a package file context; current file context is Bzl");
    try refused(&.{ .{ "rules/b.bzl", "package_name()\nb = 1\n" }, .{ "a/RULES.defaults", bzl }, child }, "a", "Base path is only defined for build file or PACKAGE file; current file context is Bzl");
    try refused(&.{ .{ "rules/b.bzl", "read_package_value(\"a.b\")\nb = 1\n" }, .{ "a/RULES", bzl } }, "a", "`read_package_value()` can only be called from a build file context; current file context is Bzl");
}

test "package file: package() refuses arguments of the wrong type and patterns that are not absolute" {
    const child = .{ "a/RULES", "" };
    try refused(&.{ .{ "a/RULES.defaults", "package(inherit = 1)\n" }, child }, "a", "Type of parameter `inherit` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try refused(&.{ .{ "a/RULES.defaults", "package(visibility = \"PUBLIC\")\n" }, child }, "a", "Type of parameter `visibility` doesn't match, expected `None | list[str] | tuple[str, ...]`, actual `string (repr: \"PUBLIC\")`");
    try refused(&.{ .{ "a/RULES.defaults", "package(within_view = [1])\n" }, child }, "a", "Type of parameter `within_view` doesn't match, expected `list[str] | tuple[str, ...]`, actual `list (repr: [1])`");
    try refused(&.{ .{ "a/RULES.defaults", "package([])\n" }, child }, "a", "package: got 1 arguments, want at most 0");
    try refused(&.{ .{ "a/RULES.defaults", "package(visibility = [\":x\"])\n" }, child }, "a", "Target pattern must be absolute (e.g. `//package:target`). Relative patterns like `:target` are not permitted in this context.");
    // Patterns after PUBLIC are still read.
    try refused(&.{ .{ "a/RULES.defaults", "package(within_view = [\"PUBLIC\", \":x\"])\n" }, child }, "a", "Target pattern must be absolute (e.g. `//package:target`). Relative patterns like `:target` are not permitted in this context.");
}

test "package file: read_package_value and read_parent_package_value refuse a key of the wrong shape" {
    try refused(&.{.{ "a/RULES", "read_package_value(\"nodot\")\n" }}, "a", "key must contain exactly one dot: `nodot`");
    try refused(&.{.{ "a/RULES", "read_package_value(1)\n" }}, "a", "Type of parameter `key` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused(&.{ .{ "a/RULES.defaults", "read_parent_package_value(\"x\")\n" }, .{ "a/RULES", "" } }, "a", "key must contain exactly one dot: `x`");
    try refused(&.{.{ "a/RULES", "read_package_value()\n" }}, "a", "read_package_value: missing argument for key");
}

test "package file: a value read from the super package is frozen, and changing it is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = try withDefs(a, &.{
        .{ "RULES.defaults", "write_package_value(\"a.l\", [1])\n" },
        .{ "a/RULES.defaults", "read_parent_package_value(\"a.l\").append(2)\n" },
        .{ "b/RULES", "read_package_value(\"a.l\").append(2)\n" },
    });
    // In a package file of `a` (which has a build file of its own here) and in the build file of `b`.
    for ([_][]const u8{ "a", "b" }) |path| {
        const all = if (std.mem.eql(u8, path, "a")) try std.mem.concat(a, [2][]const u8, &.{ fs, &.{.{ "a/RULES", "" }} }) else fs;
        const got = try kit.evaluate(a, all, .{ .path = path });
        try t.expectEqualStrings("error: cannot append to frozen list", got);
        try kit.sweep(all, .{ .path = path }, got);
    }
}

test "package file: a super package is derived from its parent and what a file gave" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pf = rule.package_file;
    const parent: pf.Super = .{ .values = &.{ .{ .key = "a.a", .value = .{ .string = "1" } }, .{ .key = "a.b", .value = .{ .string = "2" } } } };
    // No file call: the parent's, its values the same slice.
    const same = try pf.derive(a, parent, null, &.{});
    try t.expectEqual(parent.values.ptr, same.values.ptr);
    try t.expect(same.within_view == .public);
    // A value of the parent's key replaces it in its place; a new key comes after.
    const d = try pf.derive(a, parent, null, &.{ .{ .key = "a.c", .value = .{ .string = "3" } }, .{ .key = "a.a", .value = .{ .string = "4" } } });
    try t.expectEqual(@as(usize, 3), d.values.len);
    try t.expectEqualStrings("a.a", d.values[0].key);
    try t.expectEqualStrings("4", d.values[0].value.string);
    try t.expectEqualStrings("a.c", d.values[2].key);
    try t.expect(d.get("a.z") == null);
}

test "package file: set_modifiers sets the modifiers of the directories below it, a parent's replaced, get_parent_modifiers reads the parent's" {
    const fs = [_][2][]const u8{
        .{ "RULES.defaults", "set_modifiers([\"root//os:linux\"])\nwrite_package_value(\"dir.top\", str(get_parent_modifiers()))\n" },
        .{ "a/RULES.defaults", "set_modifiers(get_parent_modifiers() + [\"root//cpu:arm\"])\n" },
        .{ "a/b/RULES", load_simple ++ "simple(name = \"x\", out = \" \".join(read_package_value(\"buck.cfg_modifiers\")) + \" \" + read_package_value(\"dir.top\"))\n" },
    };
    try expectOut("root//os:linux root//cpu:arm None", &fs, "a/b");
}

test "package file: set_modifiers and get_parent_modifiers are refused outside a package file, set_modifiers twice in one file" {
    const child = .{ "a/RULES", "" };
    try refused(&.{.{ "a/RULES", "set_modifiers([])\n" }}, "a", "`set_modifiers()` can only be called from a package file context; current file context is Build");
    try refused(&.{.{ "a/RULES", "get_parent_modifiers()\n" }}, "a", "`get_parent_modifiers()` can only be called from a package file context; current file context is Build");
    try refused(&.{ .{ "a/RULES.defaults", "set_modifiers([])\nset_modifiers([])\n" }, child }, "a", "key already set in this file: `buck.cfg_modifiers`");
    try refused(&.{ .{ "a/RULES.defaults", "write_package_value(\"buck.cfg_modifiers\", [])\nset_modifiers([])\n" }, child }, "a", "key already set in this file: `buck.cfg_modifiers`");
    try refused(&.{ .{ "a/RULES.defaults", "get_parent_modifiers(1)\n" }, child }, "a", "get_parent_modifiers: got 1 arguments, want at most 0");
    try refused(&.{ .{ "a/RULES.defaults", "set_modifiers(value = [])\n" }, child }, "a", "set_modifiers: unexpected keyword argument \"value\"");
}

test "package file: set_cfg_constructor is taken once, in the root package file of the root cell, and frozen with it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = try withDefs(a, &.{
        .{ "rules/cfg.bzl", "def s0(**kwargs):\n    return ([], None)\ndef s1(refs, params):\n    return params\n" },
        .{ "RULES.defaults", "load(\"//rules:cfg.bzl\", \"s0\", \"s1\")\nset_cfg_constructor(stage0 = s0, stage1 = s1, key = \"buck.cfg_modifiers\", aliases = struct(a = \"root//os:linux\"), extra_data = None)\n" },
        .{ "a/RULES", "" },
    });
    var repo = try kit.Repo.init(a, fs, kit.rules_src);
    // The package files only: the root directory has no build file.
    var failure: rule.package.Failure = .{};
    var p = try rule.evalPackage(a, .{ .gpa = t.allocator, .resolver = repo.resolver, .rules = repo.rules, .repository = repo.mem.tree(), .package = .{ .cell = "root", .path = "" }, .package_files_only = true }, &failure);
    defer p.deinit();
    try t.expectEqual(@as(usize, 0), p.nodes.len);
    const c = p.super.cfg_constructor.?;
    try t.expectEqualStrings("buck.cfg_modifiers", c.key);
    try t.expectEqualStrings("s0", c.stage0.function.name);
    try t.expect(c.extra_data == null);
    try t.expect(c.aliases.? == .structure);
    try t.expectEqualStrings("root//RULES.defaults", c.module.path);
    // A package below the root takes it with its super package.
    var q = try repo.eval(t.allocator, "root", "a", &failure);
    defer q.deinit();
    try t.expectEqualStrings("buck.cfg_modifiers", q.super.cfg_constructor.?.key);
    try t.expect(q.super.cfg_constructor.?.aliases != null);
}

test "package file: set_cfg_constructor anywhere but the root package file of the root cell, twice, or with a bad key is refused" {
    // A build file and a package file have no `def`: any callable will do.
    const def = "f = len\n";
    const call = "set_cfg_constructor(stage0 = f, stage1 = f, key = \"buck.cfg_modifiers\")\n";
    const not_root = "`set_cfg_constructor()` can only be called from the repository root `PACKAGE` file";
    try refused(&.{ .{ "a/RULES.defaults", def ++ call }, .{ "a/RULES", "" } }, "a", not_root);
    try refused(&.{.{ "a/RULES", def ++ call }}, "a", not_root);
    try refused(&.{ .{ "RULES.defaults", def ++ call ++ call }, .{ "a/RULES", "" } }, "a", "`set_cfg_constructor()` can only be called at most once");
    try refused(&.{ .{ "RULES.defaults", def ++ "set_cfg_constructor(stage0 = f, stage1 = f, key = 1)\n" }, .{ "a/RULES", "" } }, "a", "Type of parameter `key` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused(&.{ .{ "RULES.defaults", def ++ "set_cfg_constructor(stage0 = f, stage1 = f, key = \"nodot\")\n" }, .{ "a/RULES", "" } }, "a", "key must contain exactly one dot: `nodot`");
    try refused(&.{ .{ "RULES.defaults", def ++ "set_cfg_constructor(stage0 = f, key = \"a.b\")\n" }, .{ "a/RULES", "" } }, "a", "set_cfg_constructor: missing argument for stage1");
    // The root package file of a cell that is not the root cell.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try kit.expectRefused(try withDefs(arena.allocator(), &.{ .{ "other/RULES.defaults", def ++ call }, .{ "other/p/RULES", "" } }), .{ .cell = "other", .path = "p" }, not_root);
}

test "package file: get_base_path is package_name, get_cell_name the cell, in a package file and a build file" {
    const fs = [_][2][]const u8{
        .{ "a/RULES.defaults", "write_package_value(\"dir.base\", get_base_path() + \"@\" + get_cell_name())\n" },
        .{ "a/b/RULES", load_simple ++ "simple(name = \"x\", out = read_package_value(\"dir.base\") + \" \" + get_base_path() + \"@\" + native.get_cell_name())\n" },
    };
    try expectOut("a@root a/b@root", &fs, "a/b");
    try refused(&.{ .{ "rules/b.bzl", "get_base_path()\nb = 1\n" }, .{ "a/RULES", "load(\"//rules:b.bzl\", \"b\")\n" } }, "a", "Base path is only defined for build file or PACKAGE file; current file context is Bzl");
    try refused(&.{.{ "a/RULES", "get_cell_name(1)\n" }}, "a", "get_cell_name: got 1 arguments, want at most 0");
}
