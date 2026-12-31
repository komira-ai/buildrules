//! `evalModules` (modules.zig): files of a repository in memory and of an external cell pinned to its tree (`World`, which
//! load_natives_test.zig shares), each loaded in turn in one session; what each gave, its place, the rules they named, and every allocation
//! refused in turn.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

/// A repository in memory (kit's, with its RULES.toml) and the external cell `ext`, whose tree is `ext_files`, pinned in RULES.toml.
pub const World = struct {
    repo: kit.Repo,
    ext: tree.MemTree,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,
    /// The machine `host_info()` describes; unknown unless a test names one.
    machine: rule.load_natives.Machine = .{},

    pub fn init(w: *World, a: Allocator, files: []const [2][]const u8, ext_files: []const [2][]const u8) !void {
        w.ext = try tree.MemTree.init(a);
        const listed = try a.alloc(rules_toml.TreeFile, ext_files.len);
        for (ext_files, listed) |f, *l| {
            try w.ext.addFile(f[0], f[1]);
            l.* = .{ .path = f[0], .sha256 = tree.sha256(f[1]) };
        }
        const digest = std.fmt.bytesToHex(rules_toml.treeDigest(listed), .lower);
        const text = try std.fmt.allocPrint(a, "{s}\n[external_cells.ext]\ngit = \"https://github.com/example/ext.git\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\nsha256 = \"{s}\"\n", .{ kit.rules_src, &digest });
        w.repo = try kit.Repo.init(a, files, text);
        w.external = tree.ExternalTree.init(a, w.ext.tree(), w.repo.rules, &w.repo.rules.external_cells[0]);
        w.mounts = .{.{ .cell = "ext", .tree = w.external.tree() }};
        w.machine = .{};
    }

    /// The files `paths` (`cell//path`) loaded in turn, what `print` printed written to `out`.
    pub fn load(w: *World, gpa: Allocator, paths: []const []const u8, out: ?*std.Io.Writer, fail_after: ?usize, failure: *rule.package.Failure) !rule.modules.Modules {
        const a = w.repo.a;
        const at = try a.alloc(eval.loader.Path, paths.len);
        for (paths, at) |p, *x| {
            const i = std.mem.indexOf(u8, p, "//").?;
            x.* = .{ .cell = p[0..i], .path = p[i + 2 ..] };
        }
        return rule.modules.evalModules(a, .{
            .gpa = gpa,
            .resolver = w.repo.resolver,
            .rules = w.repo.rules,
            .repository = w.repo.mem.tree(),
            .external = &w.mounts,
            .package = .{ .cell = "root", .path = "" },
            .print = out,
            .fail_after = fail_after,
            .machine = w.machine,
        }, at, failure);
    }
};

/// Each file of `paths` as `file: ok` or `file: message [place]`, one line each, and what `print` printed before them.
fn outcome(a: Allocator, files: []const [2][]const u8, ext_files: []const [2][]const u8, paths: []const []const u8) ![]const u8 {
    var w: World = undefined;
    try w.init(a, files, ext_files);
    var printed: std.Io.Writer.Allocating = .init(a);
    var failure: rule.package.Failure = .{};
    var m = try w.load(t.allocator, paths, &printed.writer, null, &failure);
    defer m.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.writeAll(printed.written());
    for (m.loaded) |l| {
        if (l.failure) |f| try out.writer.print("{s}: {s} [{s}]\n", .{ l.file, f.message, l.place }) else try out.writer.print("{s}: ok\n", .{l.file});
    }
    try out.writer.print("ok {d}\n", .{m.ok()});
    return out.written();
}

const ab = [_][2][]const u8{
    .{ "defs/a.bzl", "print(\"a\")\nA = 1\n" },
    .{ "defs/b.bzl", "load(\":a.bzl\", \"A\")\nprint(\"b\")\nB = A\n" },
};

test "modules: each file loads in turn in one session, and a file another loaded is not evaluated again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("a\nb\nroot//defs/a.bzl: ok\nroot//defs/b.bzl: ok\nok 2\n", try outcome(a, &ab, &.{}, &.{ "root//defs/a.bzl", "root//defs/b.bzl" }));
    try t.expectEqualStrings("a\nb\nroot//defs/b.bzl: ok\nroot//defs/a.bzl: ok\nok 2\n", try outcome(a, &ab, &.{}, &.{ "root//defs/b.bzl", "root//defs/a.bzl" }));
}

test "modules: a file that fails gives the interpreter's message and the place it was raised, line and column from 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{
        .{ "defs/syntax.bzl", "x = 1\n\ny = (1 +\n" },
        .{ "defs/runtime.bzl", "x = 1\nfail(\"boom\")\n" },
    };
    const ext = [_][2][]const u8{.{ "e.bzl", "z = 1\n  q = 2\n" }};
    try t.expectEqualStrings(
        \\root//defs/syntax.bzl: Parse error: unexpected new line, expected expression [root//defs/syntax.bzl:4:1]
        \\root//defs/runtime.bzl: fail: boom [root//defs/runtime.bzl:2:1]
        \\ext//e.bzl: Parse error: unexpected new indentation block, expected expression [ext//e.bzl:2:1]
        \\ok 0
        \\
    , try outcome(arena.allocator(), &files, &ext, &.{ "root//defs/syntax.bzl", "root//defs/runtime.bzl", "ext//e.bzl" }));
}

test "modules: a file the tree does not hold fails with the loader's words and no place" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try outcome(arena.allocator(), &ab, &.{}, &.{ "root//defs/missing.bzl", "root//defs/a.bzl" });
    try t.expect(std.mem.startsWith(u8, got, "a\nroot//defs/missing.bzl: "));
    try t.expect(std.mem.endsWith(u8, got, " []\nroot//defs/a.bzl: ok\nok 1\n"));
}

test "modules: a file that failed is evaluated again, and fails again, when a later file loads it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{
        .{ "defs/bad.bzl", "print(\"bad\")\nfail(\"no\")\n" },
        .{ "defs/user.bzl", "load(\":bad.bzl\", \"x\")\n" },
    };
    const got = try outcome(arena.allocator(), &files, &.{}, &.{ "root//defs/bad.bzl", "root//defs/user.bzl" });
    try t.expectEqualStrings("bad\nbad\nroot//defs/bad.bzl: fail: no [root//defs/bad.bzl:2:1]\nroot//defs/user.bzl: fail: no [root//defs/bad.bzl:2:1]\nok 0\n", got);
}

const rules_bzl =
    \\def _impl(ctx):
    \\    return []
    \\
    \\zeta = rule(impl = _impl, attrs = {})
    \\alpha = rule(impl = _impl, attrs = {})
    \\again = alpha
    \\unnamed = [rule(impl = _impl, attrs = {})]
    \\load_symbols({"by_symbol": rule(impl = _impl, attrs = {})})
    \\
;

test "modules: a rule is named by the last global of its module it is assigned to or its load_symbols symbol; sorted, each once; an unnamed rule is not listed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{
        .{ "defs/rules.bzl", rules_bzl },
        .{ "defs/more.bzl", "load(\":rules.bzl\", \"zeta\")\ndef _i(ctx):\n    return []\n\nalpha = rule(impl = _i, attrs = {})\nz2 = zeta\n" },
        // A second rule of the same name: listed once.
        .{ "defs/again.bzl", "def _i(ctx):\n    return []\n\nalpha = rule(impl = _i, attrs = {})\n" },
    };
    var w: World = undefined;
    try w.init(a, &files, &.{});
    var failure: rule.package.Failure = .{};
    var m = try w.load(t.allocator, &.{ "root//defs/rules.bzl", "root//defs/more.bzl", "root//defs/again.bzl" }, null, null, &failure);
    defer m.deinit();
    try t.expectEqual(@as(usize, 3), m.ok());
    try t.expectEqualStrings("again alpha by_symbol zeta", try std.mem.join(a, " ", try m.ruleNames(a)));
}

test "modules: a package of a cell RULES.toml does not declare is refused before any file is read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, &ab, &.{});
    var failure: rule.package.Failure = .{};
    const at = [_]eval.loader.Path{.{ .cell = "root", .path = "defs/a.bzl" }};
    try t.expectError(error.PackageFailed, rule.modules.evalModules(a, .{
        .gpa = t.allocator,
        .resolver = w.repo.resolver,
        .rules = w.repo.rules,
        .repository = w.repo.mem.tree(),
        .package = .{ .cell = "nope", .path = "" },
    }, &at, &failure));
    try t.expect(std.mem.indexOf(u8, failure.message, "nope") != null);
}

test "modules: each allocation of the interpreter refused in turn stops the file it was in with the interpreter's error, or the load" {
    const files = [_][2][]const u8{
        .{ "defs/rules.bzl", rules_bzl },
        .{ "defs/bad.bzl", "fail(\"no\")\n" },
    };
    const paths = [_][]const u8{ "root//defs/rules.bzl", "root//defs/bad.bzl", "root//defs/missing.bzl" };
    var k: usize = 0;
    while (true) : (k += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var w: World = undefined;
        try w.init(arena.allocator(), &files, &.{});
        var failure: rule.package.Failure = .{};
        var m = w.load(t.allocator, &paths, null, k, &failure) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        defer m.deinit();
        const stopped = for (m.loaded) |l| {
            if (l.failure) |f| if (std.mem.indexOf(u8, f.rendered, "out of memory") != null) break true;
        } else false;
        if (stopped) continue;
        try t.expect(m.loaded[0].failure == null);
        try t.expectEqualStrings("fail: no", m.loaded[1].failure.?.message);
        break;
    }
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        var w: World = undefined;
        w.init(failing.allocator(), &files, &.{}) catch continue;
        var failure: rule.package.Failure = .{};
        var m = w.load(failing.allocator(), &paths, null, null, &failure) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        defer m.deinit();
        if (!failing.has_induced_failure) break;
    }
}

test "modules: ruleNames stops with out of memory at each allocation it makes, and lists the same names once none is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{.{ "defs/rules.bzl", rules_bzl }};
    var w: World = undefined;
    try w.init(a, &files, &.{});
    var failure: rule.package.Failure = .{};
    var m = try w.load(t.allocator, &.{"root//defs/rules.bzl"}, null, null, &failure);
    defer m.deinit();
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        const names = m.ruleNames(failing.allocator()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        try t.expectEqualStrings("again by_symbol zeta", try std.mem.join(a, " ", names));
        break;
    }
    try t.expect(i > 0);
}
