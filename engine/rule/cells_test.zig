//! A package of an external cell, and RULES.toml's `globals` as a file of a cell: the build file, the `glob()` listings and the sources
//! of a package of an external cell are read from the tree mounted for it (engine/tree's `Overlay`) and recorded under the cell's mount
//! point; `globals = "cell//path"` gives every build file, the external cell's own included, the symbols of that file, and the members
//! of its `native` struct.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

/// A repository in memory (kit's, its RULES.toml with `head` before it) and the external cell `ext`, whose tree is `ext_files`, pinned in
/// RULES.toml.
const World = struct {
    repo: kit.Repo,
    ext: tree.MemTree,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,
    fail_after: ?usize = null,

    fn init(w: *World, a: Allocator, head: []const u8, files: []const [2][]const u8, ext_files: []const [2][]const u8) !void {
        w.ext = try tree.MemTree.init(a);
        const listed = try a.alloc(rules_toml.TreeFile, ext_files.len);
        for (ext_files, listed) |f, *l| {
            try w.ext.addFile(f[0], f[1]);
            l.* = .{ .path = f[0], .sha256 = tree.sha256(f[1]) };
        }
        const digest = std.fmt.bytesToHex(rules_toml.treeDigest(listed), .lower);
        const text = try std.fmt.allocPrint(a, "{s}{s}\n[external_cells.ext]\ngit = \"https://github.com/example/ext.git\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\nsha256 = \"{s}\"\n", .{ head, kit.rules_src, &digest });
        w.repo = try kit.Repo.init(a, files, text);
        w.external = tree.ExternalTree.init(a, w.ext.tree(), w.repo.rules, &w.repo.rules.external_cells[0]);
        w.mounts = .{.{ .cell = "ext", .tree = w.external.tree() }};
        w.fail_after = null;
    }

    fn eval(w: *World, cell: []const u8, path: []const u8, mounted: bool, failure: *rule.package.Failure) rule.package.EvalError!rule.Package {
        return rule.evalPackage(w.repo.a, .{
            .gpa = t.allocator,
            .resolver = w.repo.resolver,
            .rules = w.repo.rules,
            .repository = w.repo.mem.tree(),
            .external = if (mounted) &w.mounts else &.{},
            .package = .{ .cell = cell, .path = path },
            .fail_after = w.fail_after,
        }, failure);
    }
};

/// The nodes of the package as `name:out` lines, or `error: <message>`.
fn outcome(a: Allocator, w: *World, cell: []const u8, path: []const u8) ![]const u8 {
    var failure: rule.package.Failure = .{};
    var p = w.eval(cell, path, true, &failure) catch |e| switch (e) {
        error.PackageFailed => return std.fmt.allocPrint(a, "error: {s}", .{failure.message}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer p.deinit();
    var out: std.ArrayList(u8) = .empty;
    for (p.nodes) |n| try out.appendSlice(a, try std.fmt.allocPrint(a, "{s}:{s}\n", .{ n.label.name, if (n.get("out")) |v| v.string else "-" }));
    return out.items;
}

const prelude_bzl =
    \\def _impl(ctx):
    \\    return []
    \\
    \\_hidden = rule(impl = _impl, attrs = {"out": attrs.string(default = "")})
    \\visible = rule(impl = _impl, attrs = {"out": attrs.string(default = "")})
    \\native = struct(member = _hidden, five = "5", visible = _hidden)
    \\
;

const ext_pkg =
    \\load("//lib:defs.bzl", "lib", "simple")
    \\simple(name = "g", out = ",".join(glob(["*.c"])))
    \\lib(name = "l", srcs = ["a.c"])
    \\
;

test "a package of an external cell reads its build file, glob() and sources from the tree mounted for it, recorded at the cell's mount point" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, "", &.{}, &.{
        .{ "lib/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", ext_pkg },
        .{ "pkg/a.c", "a" },
        .{ "pkg/b.c", "b" },
        .{ "pkg/sub/c.c", "c" },
    });
    try t.expectEqualStrings("g:a.c,b.c\nl:-\n", try outcome(a, &w, "ext", "pkg"));

    var failure: rule.package.Failure = .{};
    var p = try w.eval("ext", "pkg", true, &failure);
    defer p.deinit();
    try t.expectEqualStrings("ext//pkg/RULES", p.build_file);
    try t.expectEqual(@as(usize, 1), p.loaded_files.len);
    try t.expectEqualStrings("ext//lib/defs.bzl", p.loaded_files[0]);
    var read_build = false;
    var listed = false;
    var stat_source = false;
    for (p.validity) |r| {
        if (r.op == .read and std.mem.eql(u8, r.path, ".external/ext/pkg/RULES")) {
            read_build = true;
            try t.expectEqualSlices(u8, &tree.sha256(ext_pkg), &r.seen.digest);
        }
        listed = listed or (r.op == .list and std.mem.eql(u8, r.path, ".external/ext/pkg"));
        stat_source = stat_source or (r.op == .stat and std.mem.eql(u8, r.path, ".external/ext/pkg/a.c"));
    }
    try t.expect(read_build);
    try t.expect(listed);
    try t.expect(stat_source);
}

test "a package of an external cell with no tree mounted for it is refused naming the build file at its path in the repository" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, "", &.{}, &.{.{ "pkg/RULES", "" }});
    var failure: rule.package.Failure = .{};
    try t.expectError(error.PackageFailed, w.eval("ext", "pkg", false, &failure));
    try t.expectEqualStrings("cannot read the build file `ext//pkg/RULES`: `.external/ext/pkg/RULES` does not exist in the tree", failure.message);
}

test "globals as cell//path gives the build files of every cell the file's symbols and the members of its native struct" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ext_files = [_][2][]const u8{
        .{ "prelude.bzl", prelude_bzl },
        .{ "pkg/RULES", "member(name = \"m\", out = five)\nvisible(name = \"v\")\n" },
    };
    var w: World = undefined;
    try w.init(a, "globals = \"ext//prelude.bzl\"\n", &.{.{ "app/RULES", "member(name = \"m\", out = five)\nvisible(name = \"v\", out = \"x\")\n" }}, &ext_files);
    // The root cell's build file, and the external cell's own.
    try t.expectEqualStrings("m:5\nv:x\n", try outcome(a, &w, "root", "app"));
    try t.expectEqualStrings("m:5\nv:\n", try outcome(a, &w, "ext", "pkg"));
}

test "a member of native wins over a symbol the globals file exports under its name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ext_files = [_][2][]const u8{.{ "prelude.bzl", prelude_bzl }};
    var w: World = undefined;
    try w.init(a, "globals = \"ext//prelude.bzl\"\n", &.{.{ "app/RULES", "visible(name = \"v\", out = \"x\")\n" }}, &ext_files);
    // `visible` is exported, and also a member of `native` (the rule named `_hidden`): the member is the global.
    var failure: rule.package.Failure = .{};
    var p = try rule.evalPackage(a, .{
        .gpa = t.allocator,
        .resolver = w.repo.resolver,
        .rules = w.repo.rules,
        .repository = w.repo.mem.tree(),
        .external = &w.mounts,
        .package = .{ .cell = "root", .path = "app" },
    }, &failure);
    defer p.deinit();
    try t.expectEqualStrings("_hidden", p.nodes[0].rule.name.?);
}

test "globals as an alias of a cell names a file of that cell; a file of the repository's own cell is read from the repository" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, "globals = \"o//g.bzl\"\n", &.{
        .{ "other/g.bzl", prelude_bzl },
        .{ "app/RULES", "member(name = \"m\", out = five)\n" },
    }, &.{});
    try t.expectEqualStrings("m:5\n", try outcome(a, &w, "root", "app"));
}

test "globals naming a cell RULES.toml does not have, a file that is not there, or a native that is not a struct refuses the package" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, "globals = \"nope//g.bzl\"\n", &.{.{ "app/RULES", "" }}, &.{});
    const unknown = try outcome(a, &w, "root", "app");
    try t.expect(std.mem.startsWith(u8, unknown, "error: cannot load the globals file `nope//g.bzl`: "));

    try w.init(a, "globals = \"ext//missing.bzl\"\n", &.{.{ "app/RULES", "" }}, &.{.{ "other.bzl", "" }});
    const missing = try outcome(a, &w, "root", "app");
    try t.expect(std.mem.startsWith(u8, missing, "error: cannot load the globals file `ext//missing.bzl`: cannot load `ext//missing.bzl`: "));

    try w.init(a, "globals = \"ext//prelude.bzl\"\n", &.{.{ "app/RULES", "" }}, &.{.{ "prelude.bzl", "native = 1\n" }});
    try t.expectEqualStrings("error: `native` in `prelude.bzl` must be a struct", try outcome(a, &w, "root", "app"));

    // A globals file with no `native`, or one that is private, gives its exported symbols only.
    try w.init(a, "globals = \"ext//prelude.bzl\"\n", &.{.{ "app/RULES", "print(five)\n" }}, &.{.{ "prelude.bzl", "five = \"5\"\n" }});
    try t.expectEqualStrings("", try outcome(a, &w, "root", "app"));
}

/// The `outcome` of the package `cell//path` of a world made from `head`, `files` and `ext_files`, with each allocation refused in turn:
/// first each allocation of all its memory, then each of the interpreter's. A run ends in an allocation error or a refusal, until none
/// is refused and the outcome is `want` (its beginning).
fn expectOutcome(head: []const u8, files: []const [2][]const u8, ext_files: []const [2][]const u8, cell: []const u8, path: []const u8, want: []const u8) !void {
    var k: usize = 0;
    while (true) : (k += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var w: World = undefined;
        try w.init(a, head, files, ext_files);
        w.fail_after = k;
        const got = outcome(a, &w, cell, path) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        if (std.mem.startsWith(u8, got, want)) break;
        try t.expect(std.mem.startsWith(u8, got, "error: "));
    }
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        const a = failing.allocator();
        var w: World = undefined;
        w.init(a, head, files, ext_files) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        const got = outcome(a, &w, cell, path) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        if (!failing.has_induced_failure) return t.expect(std.mem.startsWith(u8, got, want));
        if (!std.mem.startsWith(u8, got, want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
    }
}

test "a package of an external cell, and one with globals as cell//path, stop cleanly with each allocation refused" {
    try expectOutcome("", &.{}, &.{
        .{ "lib/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", ext_pkg },
        .{ "pkg/a.c", "a" },
        .{ "pkg/b.c", "b" },
    }, "ext", "pkg", "g:a.c,b.c\nl:-\n");
    try expectOutcome("globals = \"ext//prelude.bzl\"\n", &.{}, &.{
        .{ "prelude.bzl", prelude_bzl },
        .{ "pkg/RULES", "member(name = \"m\", out = five)\nvisible(name = \"v\")\n" },
    }, "ext", "pkg", "m:5\nv:\n");
    try expectOutcome("globals = \"ext//prelude.bzl\"\n", &.{.{ "app/RULES", "" }}, &.{.{ "prelude.bzl", "native = 1\n" }}, "root", "app", "error: `native` in `prelude.bzl` must be a struct");
    try expectOutcome("globals = \"nope//g.bzl\"\n", &.{.{ "app/RULES", "" }}, &.{}, "root", "app", "error: cannot load the globals file `nope//g.bzl`: " );
}

/// As Buck2's native.bzl: every member of `__buck2_builtins__`, then the prelude's rules.
const from_builtins =
    \\def _impl(ctx):
    \\    return []
    \\
    \\_hidden = rule(impl = _impl, attrs = {"out": attrs.string(default = "")})
    \\
    \\def _to_dict(s):
    \\    d = {}
    \\    for name in dir(s):
    \\        d[name] = getattr(s, name)
    \\    return d
    \\
    \\_members = _to_dict(__buck2_builtins__)
    \\_members["member"] = _hidden
    \\native = struct(**_members)
    \\
;

test "a native struct the globals file builds from __buck2_builtins__ is the build file's native, and its rules are called through it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, "globals = \"ext//prelude.bzl\"\n", &.{.{ "app/RULES", "prelude = native\nprelude.member(name = \"m\", out = \"x\")\nmember(name = \"n\", out = \"y\")\n" }}, &.{.{ "prelude.bzl", from_builtins }});
    try t.expectEqualStrings("m:x\nn:y\n", try outcome(a, &w, "root", "app"));
}

test "a .bzl file outside the globals file's cell calls the prelude's rules through its native; one of that cell sees the builtins' native" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    // A macro of the root cell calls a rule of the globals file's `native`, and reads a builtin through it; the cell's own file sees the
    // namespace of the builtins, which has no rule.
    const macro = "def mk(n, o):\n    native.member(name = n, out = o + native.package_name())\n";
    const app = "load(\":defs.bzl\", \"mk\")\nload(\"@ext//:peek.bzl\", \"seen\")\nmk(\"m\", \"x\")\nmember(name = \"p\", out = str(seen))\n";
    try w.init(a, "globals = \"ext//prelude.bzl\"\n", &.{ .{ "app/defs.bzl", macro }, .{ "app/RULES", app } }, &.{
        .{ "peek.bzl", "seen = hasattr(native, \"member\")\n" },
        .{ "prelude.bzl", from_builtins },
    });
    try t.expectEqualStrings("m:xapp\np:False\n", try outcome(a, &w, "root", "app"));
}
