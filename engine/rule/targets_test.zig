//! `buildrules targets --json PATTERN...` over a tree: the packages each pattern names, evaluated and printed in Buck2's order, a target
//! printed once however many patterns name it; and the command's refusals with their exit codes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const targets = rule.targets;
const t = std.testing;

const repo_files = [_][2][]const u8{
    .{ "RULES.toml", kit.rules_src },
    .{ "rules/defs.bzl", kit.defs_bzl },
    .{ "RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"top\")\n" },
    .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"b\")\nsimple(name = \"a\")\n" },
    .{ "pkg/sub/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"s\")\n" },
    .{ "pkg/file.txt", "" },
    .{ "ignored/RULES", "fail(\"never evaluated\")\n" },
    .{ "other/RULES", "load(\"@root//rules:defs.bzl\", \"simple\")\nsimple(name = \"o\")\n" },
    .{ "bad/RULES", "fail(\"bad package\")\n" },
    .{ "dicts/RULES", "load(\":defs.bzl\", \"d\")\nd(name = \"d\", m = {1: \"x\"})\n" },
    .{ "dicts/defs.bzl", "d = rule(impl = len, attrs = {\"m\": attrs.dict(attrs.int(), attrs.string())})\n" },
};

const Run = struct { code: u8, out: []const u8, err: []const u8 };

/// Runs the command with `argv` over a tree of `files` (or that tree as `wrap` makes it).
fn runOver(a: Allocator, files: []const [2][]const u8, argv: []const []const u8, wrap: ?*Broken) !Run {
    var mem = try tree.MemTree.init(a);
    for (files) |f| try mem.addFile(f[0], f[1]);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    var tr = mem.tree();
    if (wrap) |w| {
        w.inner = tr;
        tr = w.tree_();
    }
    const code = targets.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = tr }, argv);
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

/// The JSON of one `simple` target of the root cell's `rules/defs.bzl`.
fn simple(comptime cell: []const u8, comptime package: []const u8, comptime name: []const u8) []const u8 {
    const file = comptime if (std.mem.eql(u8, cell, "root")) "root//rules/defs.bzl:simple" else "root//rules/defs.bzl@" ++ cell ++ ":simple";
    return comptime "  {\n    \"buck.type\":\"" ++ file ++ "\",\n    \"buck.deps\":[],\n    \"buck.inputs\":[],\n    \"buck.package\":\"" ++ cell ++ "//" ++ package ++
        "\",\n    \"name\":\"" ++ name ++ "\",\n    \"visibility\":[],\n    \"within_view\":[\"PUBLIC\"]\n  }";
}

fn expectTargets(argv: []const []const u8, comptime want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try runOver(arena.allocator(), &repo_files, argv, null);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(targets.exit_ok, r.code);
    comptime var text: []const u8 = "[\n";
    inline for (want, 0..) |w, i| text = text ++ (if (i == 0) "" else ",\n") ++ w;
    try t.expectEqualStrings(text ++ "\n]\n", r.out);
}

test "targets: a target pattern prints the target, a package pattern every target of the package, sorted by name" {
    try expectTargets(&.{ "--json", "//pkg:a" }, &.{simple("root", "pkg", "a")});
    try expectTargets(&.{ "//pkg:", "--json" }, &.{ simple("root", "pkg", "a"), simple("root", "pkg", "b") });
    try expectTargets(&.{ "--json", "pkg:b", "//pkg:a", "//pkg:b" }, &.{ simple("root", "pkg", "a"), simple("root", "pkg", "b") });
    try expectTargets(&.{ "--json", "//pkg:b", "//pkg:" }, &.{ simple("root", "pkg", "a"), simple("root", "pkg", "b") });
    try expectTargets(&.{ "--json", "//pkg:", "//pkg:b" }, &.{ simple("root", "pkg", "a"), simple("root", "pkg", "b") });
}

test "targets: a recursive pattern prints the packages at and below it in its cell, sorted by cell and path, the ignored left out" {
    try expectTargets(&.{ "--json", "//pkg/..." }, &.{ simple("root", "pkg", "a"), simple("root", "pkg", "b"), simple("root", "pkg/sub", "s") });
    try expectTargets(&.{ "--json", "other//...", "//pkg/sub:" }, &.{ simple("other", "", "o"), simple("root", "pkg/sub", "s") });
    try expectTargets(&.{ "--json", "@o//...", "//:top", "//pkg/sub/..." }, &.{ simple("other", "", "o"), simple("root", "", "top"), simple("root", "pkg/sub", "s") });
    // A directory RULES.toml ignores is a directory: its pattern names no package, and nothing below it is evaluated.
    try expectTargets(&.{ "--json", "//ignored/..." }, &.{});
}

test "targets: a recursive pattern whose directory does not exist, or is a file, is refused with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const missing = try runOver(a, &repo_files, &.{ "--json", "//pkg/sub/...", "//pkg/none/..." }, null);
    try t.expectEqual(targets.exit_fail, missing.code);
    try t.expectEqualStrings("buildrules: targets: Error parsing target pattern `//pkg/none/...`: Directory `root//pkg/none` does not exist\n", missing.err);
    try t.expectEqualStrings("", missing.out);
    const file = try runOver(a, &repo_files, &.{ "--json", "//pkg/file.txt/..." }, null);
    try t.expectEqual(targets.exit_fail, file.code);
    try t.expectEqualStrings("buildrules: targets: Error parsing target pattern `//pkg/file.txt/...`: Path `root//pkg/file.txt` is `file`, not a directory\n", file.err);
}

test "targets: what print() prints while the packages are evaluated goes to the error stream, the targets to the output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{
        .{ "RULES.toml", kit.rules_src },
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "RULES.defaults", "print(\"from the package file\")\n" },
        .{ "RULES", "load(\"//rules:defs.bzl\", \"simple\")\nprint(\"print me\", 1)\nsimple(name = \"top\")\n" },
    };
    const r = try runOver(arena.allocator(), &files, &.{ "--json", "//:" }, null);
    try t.expectEqual(targets.exit_ok, r.code);
    try t.expectEqualStrings("from the package file\nprint me 1\n", r.err);
    try t.expectEqualStrings(comptime "[\n" ++ simple("root", "", "top") ++ "\n]\n", r.out);
}

test "targets: a target the package does not have is refused with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try runOver(arena.allocator(), &repo_files, &.{ "--json", "//pkg:a", "//pkg:zz" }, null);
    try t.expectEqual(targets.exit_fail, r.code);
    try t.expectEqualStrings("buildrules: targets: Unknown target `zz` from package `root//pkg`.\nDid you mean one of the 2 targets in root//pkg/RULES?\n", r.err);
    try t.expectEqualStrings("", r.out);
}

test "targets: a package that fails to evaluate, a pattern that is no pattern, and a dict key that is no string are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = try runOver(a, &repo_files, &.{ "--json", "//bad:" }, null);
    try t.expectEqual(targets.exit_fail, bad.code);
    try t.expect(std.mem.startsWith(u8, bad.err, "buildrules: targets: Error parsing root//bad\n"));
    try t.expect(std.mem.indexOf(u8, bad.err, "fail: bad package") != null);
    const pattern = try runOver(a, &repo_files, &.{ "--json", "nope//x:y" }, null);
    try t.expectEqual(targets.exit_fail, pattern.code);
    try t.expect(std.mem.startsWith(u8, pattern.err, "buildrules: targets: Error parsing target pattern `nope//x:y`: "));
    const dict = try runOver(a, &repo_files, &.{ "--json", "other//:o", "//dicts:" }, null);
    try t.expectEqual(targets.exit_fail, dict.code);
    try t.expectEqualStrings("buildrules: targets: Cannot serialize dict attr with non-string key type\n", dict.err);
    // The targets before the one that cannot be written are not printed either.
    try t.expectEqualStrings("", dict.out);
}

test "targets: no pattern or an unknown flag is a usage error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = try runOver(a, &repo_files, &.{"--json"}, null);
    try t.expectEqual(targets.exit_usage, none.code);
    try t.expectEqualStrings("buildrules: targets: give at least one PATTERN\n" ++ targets.usage_text, none.err);
    const flag = try runOver(a, &repo_files, &.{ "--json", "--cell", "x" }, null);
    try t.expectEqual(targets.exit_usage, flag.code);
    try t.expectEqualStrings("buildrules: targets: unknown flag --cell\n" ++ targets.usage_text, flag.err);
}

test "targets: the command is asked for by --json with no graph store" {
    try t.expect(targets.wants(&.{ "--json", "//..." }));
    try t.expect(!targets.wants(&.{"//..."}));
    try t.expect(!targets.wants(&.{ "--json", "--store", "o", "//..." }));
    try t.expect(!targets.wants(&.{ "--endpoint", "u", "--json" }));
}

test "targets: a RULES.toml that is missing, malformed or names no root cell is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const missing = try runOver(a, &.{}, &.{ "--json", "//..." }, null);
    try t.expectEqual(targets.exit_fail, missing.code);
    try t.expect(std.mem.startsWith(u8, missing.err, "buildrules: targets: cannot read RULES.toml: "));
    const malformed = try runOver(a, &.{.{ "RULES.toml", "[cells\n" }}, &.{ "--json", "//..." }, null);
    try t.expectEqual(targets.exit_fail, malformed.code);
    try t.expect(std.mem.startsWith(u8, malformed.err, "buildrules: targets: RULES.toml:1: "));
    const unresolved = try runOver(a, &.{.{ "RULES.toml", "[cells]\nsub = \"sub\"\n" }}, &.{ "--json", "//..." }, null);
    try t.expectEqual(targets.exit_fail, unresolved.code);
    try t.expectEqualStrings("buildrules: targets: No cell name for the root path, add an entry for `.`\n", unresolved.err);
    try t.expectEqualStrings("", unresolved.out);
}

/// A tree that fails to list the directory `broken`.
const Broken = struct {
    inner: tree.Tree = undefined,
    broken: []const u8,

    fn tree_(b: *Broken) tree.Tree {
        return .{ .ptr = b, .vtable = &.{ .read = read, .list = list, .stat = stat, .digest = digest } };
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        return b.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        if (std.mem.eql(u8, path, b.broken)) return tree.fail(a, failure, .unreadable, path, &.{"the directory cannot be read"});
        return b.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        return b.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        return b.inner.digest(a, path, failure);
    }
};

test "targets: a directory a recursive pattern cannot list is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var broken: Broken = .{ .broken = "pkg/sub" };
    const r = try runOver(arena.allocator(), &repo_files, &.{ "--json", "//pkg/..." }, &broken);
    try t.expectEqual(targets.exit_fail, r.code);
    try t.expectEqualStrings("buildrules: targets: cannot list `pkg/sub`: the directory cannot be read\n", r.err);
}

test "targets: an output that refuses writes, and each allocation refused in turn, fail with a message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    for (repo_files) |f| try mem.addFile(f[0], f[1]);
    var err: std.Io.Writer.Allocating = .init(a);
    var full: [8]u8 = undefined;
    var out = std.Io.Writer.fixed(&full);
    try t.expectEqual(targets.exit_fail, targets.run(.{ .gpa = t.allocator, .out = &out, .err = &err.writer, .tree = mem.tree() }, &.{ "--json", "//pkg:" }));
    try t.expectEqualStrings("buildrules: targets: cannot write the targets: WriteFailed\n", err.written());
    // An error stream that refuses writes leaves the exit code.
    var none: [4]u8 = undefined;
    var short = std.Io.Writer.fixed(&none);
    try t.expectEqual(targets.exit_usage, targets.run(.{ .gpa = t.allocator, .out = &out, .err = &short, .tree = mem.tree() }, &.{"--json"}));
    var tiny = std.Io.Writer.fixed(none[0..0]);
    try t.expectEqual(targets.exit_fail, targets.run(.{ .gpa = t.allocator, .out = &out, .err = &tiny, .tree = mem.tree() }, &.{ "--json", "//pkg:" }));
    var mid: [30]u8 = undefined;
    var part = std.Io.Writer.fixed(&mid);
    try t.expectEqual(targets.exit_fail, targets.run(.{ .gpa = t.allocator, .out = &out, .err = &part, .tree = mem.tree() }, &.{ "--json", "//pkg:" }));

    // Each refusal, with each allocation refused in turn, is still a failure.
    const refusals = [_][]const []const u8{
        &.{ "--json", "//pkg:a", "//pkg:zz" },
        &.{ "--json", "//pkg:", "//bad:" },
        &.{ "--json", "//pkg:a", "//dicts:" },
        &.{ "--json", "nope//x:y" },
    };
    for (refusals) |argv| {
        var k: usize = 0;
        while (true) : (k += 1) {
            var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = k });
            var o: std.Io.Writer.Allocating = .init(a);
            var e: std.Io.Writer.Allocating = .init(a);
            try t.expectEqual(targets.exit_fail, targets.run(.{ .gpa = failing.allocator(), .out = &o.writer, .err = &e.writer, .tree = mem.tree() }, argv));
            if (!failing.has_induced_failure) break;
        }
    }

    var want: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(targets.exit_ok, targets.run(.{ .gpa = t.allocator, .out = &want.writer, .err = &err.writer, .tree = mem.tree() }, &.{ "--json", "//pkg/...", "//:top", "//pkg:a", "other//:o" }));
    // An output that takes any fewer bytes than the targets need.
    const buf = try a.alloc(u8, want.written().len);
    for (0..buf.len) |n| {
        var o = std.Io.Writer.fixed(buf[0..n]);
        try t.expectEqual(targets.exit_fail, targets.run(.{ .gpa = t.allocator, .out = &o, .err = &err.writer, .tree = mem.tree() }, &.{ "--json", "//pkg/...", "//:top", "//pkg:a", "other//:o" }));
    }
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var o: std.Io.Writer.Allocating = .init(a);
        var e: std.Io.Writer.Allocating = .init(a);
        const code = targets.run(.{ .gpa = failing.allocator(), .out = &o.writer, .err = &e.writer, .tree = mem.tree() }, &.{ "--json", "//pkg/...", "//:top", "//pkg:a", "other//:o" });
        if (!failing.has_induced_failure) {
            try t.expectEqual(targets.exit_ok, code);
            try t.expectEqualStrings(want.written(), o.written());
            break;
        }
        try t.expectEqual(targets.exit_fail, code);
    }
}

test "targets: each allocation of the command refused in turn is a failure, and an error stream of any length leaves the exit code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    for (repo_files) |f| try mem.addFile(f[0], f[1]);
    const Case = struct { argv: []const []const u8, code: u8 };
    const cases = [_]Case{
        .{ .argv = &.{ "--json", "//pkg/...", "//:top", "//pkg:a", "pkg:b", "other//:o" }, .code = targets.exit_ok },
        .{ .argv = &.{ "--json", "//pkg:a", "//pkg:b", "//pkg:a" }, .code = targets.exit_ok },
        .{ .argv = &.{ "--json", "//pkg:a", "//pkg:zz" }, .code = targets.exit_fail },
        // Nine names of one package, more than the list of names holds before it grows; `c` to `i` are not targets.
        .{ .argv = &.{ "--json", "//pkg:a", "//pkg:b", "//pkg:c", "//pkg:d", "//pkg:e", "//pkg:f", "//pkg:g", "//pkg:h", "//pkg:i" }, .code = targets.exit_fail },
        // A recursive pattern whose directory is missing, and one that is a file.
        .{ .argv = &.{ "--json", "//pkg/none/..." }, .code = targets.exit_fail },
        .{ .argv = &.{ "--json", "//pkg/file.txt/..." }, .code = targets.exit_fail },
        .{ .argv = &.{ "--json", "//pkg:", "//bad:" }, .code = targets.exit_fail },
        .{ .argv = &.{ "--json", "//pkg:a", "//dicts:" }, .code = targets.exit_fail },
        .{ .argv = &.{ "--json", "nope//x:y" }, .code = targets.exit_fail },
        .{ .argv = &.{"--json"}, .code = targets.exit_usage },
    };
    for (cases) |c| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var backing = std.heap.ArenaAllocator.init(t.allocator);
            defer backing.deinit();
            var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
            var o: std.Io.Writer.Allocating = .init(backing.allocator());
            var e: std.Io.Writer.Allocating = .init(backing.allocator());
            const fa = failing.allocator();
            const code = targets.runIn(fa, .{ .gpa = fa, .out = &o.writer, .err = &e.writer, .tree = mem.tree() }, c.argv) catch |err| {
                try t.expectEqual(error.OutOfMemory, err);
                continue;
            };
            if (!failing.has_induced_failure) {
                try t.expectEqual(c.code, code);
                break;
            }
            if (code != c.code) try t.expectEqual(targets.exit_fail, code);
        }
        // The same run with an error stream cut at each length.
        var full: std.Io.Writer.Allocating = .init(a);
        var sink: std.Io.Writer.Allocating = .init(a);
        try t.expectEqual(c.code, targets.run(.{ .gpa = t.allocator, .out = &sink.writer, .err = &full.writer, .tree = mem.tree() }, c.argv));
        const buf = try a.alloc(u8, full.written().len);
        for (0..buf.len) |n| {
            var cut = std.Io.Writer.fixed(buf[0..n]);
            var out: std.Io.Writer.Allocating = .init(a);
            try t.expectEqual(c.code, targets.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &cut, .tree = mem.tree() }, c.argv));
        }
    }
    // An output whose flush fails, after every target fit in its buffer.
    var big: [1 << 14]u8 = undefined;
    var unflushed = std.Io.Writer.failing;
    unflushed.buffer = &big;
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(targets.exit_fail, targets.run(.{ .gpa = t.allocator, .out = &unflushed, .err = &err.writer, .tree = mem.tree() }, &.{ "--json", "//pkg:" }));
    try t.expectEqualStrings("buildrules: targets: cannot write the targets: WriteFailed\n", err.written());
}
