//! A package evaluated: its nodes and their values, the files it loaded, its validity set and whether it holds at another tree, its
//! refusals, its JSON, and every allocation it makes refused in turn.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const attrs = @import("attrs");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

const lib_files = [_][2][]const u8{
    .{ "rules/defs.bzl", kit.defs_bzl },
    .{ "pkg/a.c", "a" },
    .{ "pkg/sub/b.c", "b" },
    .{
        "pkg/RULES",
        \\load("//rules:defs.bzl", "lib", "simple")
        \\simple(name = "dep")
        \\lib(
        \\    name = "lib",
        \\    srcs = ["a.c", "sub/b.c", ":dep"],
        \\    deps = [":dep", "//other_pkg:x", ":dep"],
        \\    exec = "//tools:sh",
        \\    tr = ["//t:one"],
        \\    src_label = ":dep[out]",
        \\    label = "//x:y",
        \\    labels = ["z", "a"],
        \\    flags = {"b": "2", "a": "1"},
        \\    visibility = ["//foo/...", "//bar:baz"],
        \\    metadata = {"team.name": "core"},
        \\)
        \\
    },
};

const lib_json =
    \\[
    \\  {
    \\    "buck.type":"root//rules/defs.bzl:simple",
    \\    "buck.deps":[],
    \\    "buck.inputs":[],
    \\    "buck.package":"root//pkg",
    \\    "name":"dep",
    \\    "visibility":[],
    \\    "within_view":["PUBLIC"]
    \\  },
    \\  {
    \\    "buck.type":"root//rules/defs.bzl:lib",
    \\    "buck.deps":["root//pkg:dep","root//other_pkg:x","root//t:one","root//tools:sh","root//tools:cc"],
    \\    "buck.inputs":["root//pkg/a.c","root//pkg/sub/b.c"],
    \\    "buck.package":"root//pkg",
    \\    "name":"lib",
    \\    "visibility":["root//foo/...","root//bar:baz"],
    \\    "within_view":["PUBLIC"],
    \\    "metadata":{"team.name":"core"},
    \\    "deps":["root//pkg:dep","root//other_pkg:x","root//pkg:dep"],
    \\    "exec":"root//tools:sh",
    \\    "flags":{"a":"1","b":"2"},
    \\    "label":"root//x:y",
    \\    "labels":["z","a"],
    \\    "src_label":"root//pkg:dep[out]",
    \\    "srcs":["root//pkg/a.c","root//pkg/sub/b.c","root//pkg:dep"],
    \\    "tr":["root//t:one"]
    \\  }
    \\]
    \\
;

test "package: a package of every kind of attribute prints the JSON of buck2 targets --json --output-all-attributes" {
    try kit.expectJson(&lib_files, .{}, lib_json);
}

test "package: evaluating twice gives byte-identical JSON" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try kit.evaluate(a, &lib_files, .{});
    const second = try kit.evaluate(a, &lib_files, .{});
    try t.expectEqualStrings(first, second);
    try t.expectEqualStrings(lib_json, second);
}

test "package: two targets with one name are refused" {
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\", \"lib\")\nsimple(name = \"a\")\nlib(name = \"a\")\n" },
    };
    try kit.expectRefused(&fs, .{}, "Attempted to register target root//pkg:a twice, re-run the command with `--stack` to obtain a call stack of the first registration");
}

test "package: implicit visibility and labels default" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"lib\")\nlib(name = \"a\")\n" },
    };
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    const n = p.node("a").?;
    // visibility and within_view are held though the target gave neither; labels is the rule's default, not held.
    try t.expectEqual(@as(usize, 0), n.get("visibility").?.list.len);
    try t.expectEqualStrings("PUBLIC", n.get("within_view").?.list[0].string);
    try t.expectEqual(@as(usize, 0), n.get("labels").?.list.len);
    try t.expect(n.given[n.rule.index("visibility").?] != null);
    try t.expect(n.given[n.rule.index("labels").?] == null);
    try t.expect(n.get("contacts") == null);
    try t.expect(p.node("b") == null);
    try t.expectEqualStrings("root//pkg:a", n.text);
}

test "package: node attribute order equals declaration order" {
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(out = \"x\", deps = [\":b\"], name = \"a\")\nsimple(name = \"b\", out = None)\n" },
    };
    try kit.expectJson(&fs, .{},
        \\[
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:simple",
        \\    "buck.deps":["root//pkg:b"],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"a",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"],
        \\    "deps":["root//pkg:b"],
        \\    "out":"x"
        \\  },
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:simple",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"b",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"]
        \\  }
        \\]
        \\
    );
}

/// Whether the package's validity set has a record of `op` on `path`.
fn recorded(p: *const rule.Package, op: tree.Recording.Op, path: []const u8) bool {
    for (p.validity) |r| if (r.op == op and std.mem.eql(u8, r.path, path)) return true;
    return false;
}

test "package: a package that loads a .bzl records it in loaded_files, once, in the order of the first reads" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{
        .{ "rules/a.bzl", "load(\":b.bzl\", \"b\")\na = b\n" },
        .{ "rules/b.bzl", "b = 1\n" },
        .{ "other/c.bzl", "c = 2\n" },
        .{ "pkg/RULES", "load(\"//rules:a.bzl\", \"a\")\nload(\"@other//:c.bzl\", \"c\")\nload(\"@o//:c.bzl\", c2 = \"c\")\nload(\"//rules:b.bzl\", \"b\")\n" },
    };
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expectEqual(@as(usize, 3), p.loaded_files.len);
    try t.expectEqualStrings("root//rules/a.bzl", p.loaded_files[0]);
    try t.expectEqualStrings("root//rules/b.bzl", p.loaded_files[1]);
    try t.expectEqualStrings("other//c.bzl", p.loaded_files[2]);
    try t.expectEqualStrings("root//pkg/RULES", p.build_file);
    try t.expect(p.nodes.len == 0);
}

test "package: a module a load reads is read through the repository's tree and appears in the package's recording" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\n" },
    };
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expect(recorded(&p, .read, "pkg/RULES"));
    try t.expect(recorded(&p, .read, "rules/defs.bzl"));
    try t.expect(try rule.holds(arena.allocator(), p.validity, repo.mem.tree()));
    // A change to the module is a change of the package.
    const changed = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl ++ "# changed\n" },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\n" },
    };
    var other = try kit.Repo.init(arena.allocator(), &changed, kit.rules_src);
    try t.expect(!try rule.holds(arena.allocator(), p.validity, other.mem.tree()));
}

test "package: a glob later invalidated by a new file shows in the validity set" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/x.c", "x" },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"a\", out = \" \".join(glob([\"*.c\"])))\n" },
    };
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    try t.expectEqualStrings("x.c", p.node("a").?.get("out").?.string);
    try t.expect(recorded(&p, .list, "pkg"));
    try t.expect(try rule.holds(arena.allocator(), p.validity, repo.mem.tree()));
    // A file outside what the package read leaves it holding; a file the glob matches does not.
    try repo.mem.addFile("elsewhere/y.c", "y");
    try t.expect(try rule.holds(arena.allocator(), p.validity, repo.mem.tree()));
    try repo.mem.addFile("pkg/y.c", "y");
    try t.expect(!try rule.holds(arena.allocator(), p.validity, repo.mem.tree()));
}

/// A tree over a memory tree that answers `digest` with null and fails each call on the path `broken`.
const Odd = struct {
    inner: tree.Tree,
    broken: []const u8 = "",

    fn tree_(o: *Odd) tree.Tree {
        return .{ .ptr = o, .vtable = &.{ .read = read, .list = list, .stat = stat, .digest = digest } };
    }

    fn check(o: *Odd, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!void {
        if (std.mem.eql(u8, path, o.broken)) return tree.fail(a, failure, .unreadable, path, &.{ "cannot read `", path, "`" });
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const o: *Odd = @ptrCast(@alignCast(ptr));
        try o.check(a, path, failure);
        return o.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const o: *Odd = @ptrCast(@alignCast(ptr));
        try o.check(a, path, failure);
        return o.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const o: *Odd = @ptrCast(@alignCast(ptr));
        try o.check(a, path, failure);
        return o.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const o: *Odd = @ptrCast(@alignCast(ptr));
        try o.check(a, path, failure);
        return null;
    }
};

test "package: a validity set holds where each call sees what it saw, a failure of the same class included" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    try mem.addFile("d/f", "f");
    var odd: Odd = .{ .inner = mem.tree() };
    var rec = tree.Recording.init(a, odd.tree_());
    const r = rec.tree();
    var tf: tree.Failure = .{};
    _ = try r.read(a, "d/f", &tf);
    _ = try r.list(a, "d", &tf);
    _ = try r.stat(a, "d/f", &tf);
    _ = try r.digest(a, "d/f", &tf);
    try t.expectError(error.TreeFailed, r.read(a, "d/missing", &tf));
    try t.expectEqual(@as(usize, 5), rec.records.items.len);
    try t.expect(try rule.holds(a, rec.records.items, odd.tree_()));
    // The missing file now exists: the failure the set recorded is not seen.
    try mem.addFile("d/missing", "m");
    try t.expect(!try rule.holds(a, rec.records.items[4..], odd.tree_()));
    // The digest is known where it was not, and the stat and listing change with the new file.
    try t.expect(!try rule.holds(a, rec.records.items[3..4], mem.tree()));
    try t.expect(!try rule.holds(a, rec.records.items[1..2], odd.tree_()));
    try t.expect(try rule.holds(a, rec.records.items[2..3], odd.tree_()));
    odd.broken = "d/f";
    try t.expect(!try rule.holds(a, rec.records.items[0..1], odd.tree_()));
    try t.expect(!try rule.holds(a, rec.records.items[2..3], odd.tree_()));
    try t.expect(!try rule.holds(a, rec.records.items[3..4], odd.tree_()));
}

test "package: __internal__.sub_packages() over a directory below the package that cannot be listed refuses the package with the tree's reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = [_][2][]const u8{ .{ "pkg/RULES", "x = __internal__.sub_packages()\n" }, .{ "pkg/sub/f.txt", "f" } };
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    // The build file reads; the walk lists `pkg`, then fails on `pkg/sub` (package.zig's subPackagesFn, its `error.TreeFailed` arm).
    var odd: Odd = .{ .inner = repo.mem.tree(), .broken = "pkg/sub" };
    var failure: rule.package.Failure = .{};
    const got = rule.evalPackage(a, .{ .gpa = t.allocator, .resolver = repo.resolver, .rules = repo.rules, .repository = odd.tree_(), .package = .{ .cell = "root", .path = "pkg" } }, &failure);
    try t.expectError(error.PackageFailed, got);
    try t.expect(std.mem.indexOf(u8, failure.rendered, "cannot read `pkg/sub`") != null);
    // With the directory readable, the same build file loads.
    odd.broken = "";
    var p = try rule.evalPackage(a, .{ .gpa = t.allocator, .resolver = repo.resolver, .rules = repo.rules, .repository = odd.tree_(), .package = .{ .cell = "root", .path = "pkg" } }, &failure);
    p.deinit();
}

test "package: a package of an unknown cell, or with no build file, is refused" {
    try kit.expectRefused(&.{}, .{ .cell = "nope" }, "unknown cell name: `nope`. known cell names are `other, root`");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.evaluate(arena.allocator(), &.{}, .{ .path = "none" });
    try t.expect(std.mem.startsWith(u8, got, "error: cannot read the build file `root//none/RULES`: "));
    try kit.sweep(&.{}, .{ .path = "none" }, got);
}

test "package: a failed load is rendered with the tree's reason, and a failure at a line with the line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{.{ "pkg/RULES", "x = 1\nload(\"//rules:missing.bzl\", \"m\")\n" }};
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    try t.expectError(error.PackageFailed, repo.eval(t.allocator, "root", "pkg", &failure));
    try t.expectEqualStrings("cannot load //rules:missing.bzl: file root//rules/missing.bzl not found", failure.message);
    try t.expect(std.mem.indexOf(u8, failure.rendered, "root//pkg/RULES:2:") != null);
    try t.expect(std.mem.indexOf(u8, failure.rendered, "caused by: cannot load `root//rules/missing.bzl`: ") != null);
    try kit.sweep(&fs, .{}, "error: cannot load //rules:missing.bzl: file root//rules/missing.bzl not found");
    const syntax_error = try kit.evaluate(arena.allocator(), &.{.{ "pkg/RULES", "x = (\n" }}, .{});
    try t.expect(std.mem.startsWith(u8, syntax_error, "error: "));
}

test "package: a package of another cell, with BUCK files, names the rule's file with the package's cell" {
    const rules_buck = "build_file_name = \"BUCK\"\n" ++ kit.rules_src;
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "other/a.c", "a" },
        .{ "other/BUCK", "load(\"@root//rules:defs.bzl\", \"lib\")\nlib(name = \"a\", srcs = [\"a.c\"], tool = \"//:cc\")\n" },
    };
    try kit.expectJson(&fs, .{ .rules = rules_buck, .cell = "other", .path = "" },
        \\[
        \\  {
        \\    "buck.type":"root//rules/defs.bzl@other:lib",
        \\    "buck.deps":["other//:cc"],
        \\    "buck.inputs":["other//a.c"],
        \\    "buck.package":"other//",
        \\    "name":"a",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"],
        \\    "srcs":["other///a.c"],
        \\    "tool":"other//:cc"
        \\  }
        \\]
        \\
    );
}

test "package: a package with no targets prints an empty array" {
    try kit.expectJson(&.{.{ "pkg/RULES", "" }}, .{}, "[\n\n]\n");
}

// The package of `lib_files` with a `globals` file, evaluated with each allocation, in turn, refused: each run fails cleanly
// (`error.OutOfMemory`, or the package refused with the evaluation's out-of-memory error) or prints what the run with no refusal
// prints.
test "package: every allocation of an evaluation and of its JSON, refused in turn, stops it cleanly" {
    const rules_globals = "globals = \"rules/globals.bzl\"\n" ++ kit.rules_src;
    const fs = lib_files ++ [_][2][]const u8{
        .{ "rules/globals.bzl", "G = 1\ndef package_name():\n    return \"over\"\n" },
        .{ "pkg/x.c", "x" },
        .{ "other/RULES", "" },
        .{
            "pkg/more/RULES",
            \\load("//rules:defs.bzl", "simple")
            \\load_symbols({"s": 1})
            \\simple(name = "g", out = " ".join(glob(["**/*.c"], exclude = ["sub/**"])) + package_name() + repository_name(), visibility = ("PUBLIC",))
            \\simple(name = "c", out = read_config("x", "mode") + str(read_config("x", "jobs")) + str(read_config("x", "strict")) + ",".join(read_config("x", "flags")))
            \\simple(name = "e", out = str(rule_exists("g")) + str(implicit_package_symbol("G")) + str(G), within_view = ["//a/...", ":g"])
            \\
        },
        .{ "pkg/more/x.c", "x" },
    };
    var first = std.heap.ArenaAllocator.init(t.allocator);
    defer first.deinit();
    const want = try run(first.allocator(), &fs, rules_globals);
    try t.expect(std.mem.startsWith(u8, want, "[\n  {"));
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        const got = run(failing.allocator(), &fs, rules_globals) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        if (!failing.has_induced_failure) {
            try t.expectEqualStrings(want, got);
            break;
        }
        if (!std.mem.eql(u8, got, want)) try t.expectEqualStrings("error: out of memory\n", got);
    }
}

/// The JSON of `pkg/more`, or the rendered refusal.
fn run(a: Allocator, fs: []const [2][]const u8, rules_text: []const u8) ![]const u8 {
    var repo = try kit.Repo.init(a, fs, rules_text);
    var failure: rule.package.Failure = .{};
    var p = repo.eval(a, "root", "pkg/more", &failure) catch |e| switch (e) {
        error.PackageFailed => return failure.rendered,
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer p.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    rule.json.writeTargets(a, &out.writer, try rule.json.sortedByName(a, p.nodes)) catch |e| switch (e) {
        error.WriteFailed, error.OutOfMemory => return error.OutOfMemory,
        error.NonStringKey => return error.NonStringKey,
    };
    _ = try rule.holds(a, p.validity, repo.mem.tree());
    return out.written();
}

test "package: the receiver of the natives is written as the package" {
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try rule.package.Host.receiver_kind.repr(undefined, &out.writer, 0);
    try t.expectEqualStrings("package", out.written());
}

test "package: the node of a target holds its values, read by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var repo = try kit.Repo.init(arena.allocator(), &lib_files, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    const n = p.node("lib").?;
    try t.expectEqualStrings("root//tools:cc", n.get("tool").?.dep.target.text);
    try t.expectEqual(attrs.types.DepKind.toolchain_dep, n.get("tool").?.dep.kind);
    try t.expectEqualStrings("lib", n.rule.name.?);
    try t.expectEqualStrings("root", n.rule.cell());
    try t.expect(n.rule.kind == .normal);
    try t.expect(n.rule.cfg == null);
}
