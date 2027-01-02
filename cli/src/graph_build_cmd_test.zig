//! graph_build_cmd: `buildrules graph build` (graph_build_cmd.zig) opens the directories and reads the file its arguments name, opens the directory
//! store the graph is written to and hands them to the engine's command (engine/graph_use/command.zig, whose own tests hold its report and its
//! refusals); here the command line is run on a checkout in a scratch directory: a base graph, a delta on it, a graph with table `configured`,
//! a package that fails, the store's head, each directory the command cannot open and the usage.

const std = @import("std");
const kit = @import("testkit.zig");
const graph_build_cmd = @import("graph_build_cmd.zig");
const t = std.testing;

const prelude =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\lib = rule(impl = _impl, attrs = {
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\
;

const rules_toml =
    \\globals = "prelude.bzl"
    \\execution_platforms = ["exec"]
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\
;

const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// A checkout of the packages `cfg`, `a` (a target with a source) and `b` (a target that depends on it), and an empty list of edited paths.
fn checkout(h: *kit.Harness) !void {
    try h.put("repo/RULES.toml", rules_toml);
    try h.put("repo/prelude.bzl", prelude);
    try h.put("repo/cfg/BUCK", cfg_build);
    try h.put("repo/a/BUCK", "lib(name = \"x\", srcs = [\"x.c\"], visibility = [\"PUBLIC\"])\n");
    try h.put("repo/a/x.c", "int x;\n");
    try h.put("repo/b/BUCK", "lib(name = \"y\", deps = [\"//a:x\"])\n");
    try h.put("edits.txt", "b/BUCK\n");
}

/// The manifest digest, in hex, that the report `out` names.
fn manifestOf(out: []const u8) []const u8 {
    const prefix = "manifest ";
    std.debug.assert(std.mem.startsWith(u8, out, prefix));
    return out[prefix.len..][0..64];
}

test "graph_build_cmd: a checkout is evaluated, its tables are written to the store, the head names the manifest and the command exits 0" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "o" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(std.mem.startsWith(u8, r.out, "manifest "));
    try t.expect(kit.contains(r.out, "\ntrunk 1\npackages 3 (evaluated 3, reused 0, failed 0)\ngraph: 7 targets, 5 edges, 1 files\n"));
    try t.expect(kit.contains(r.out, "\ntable attrs: "));
    try t.expect(kit.contains(r.out, "\ntable loads: "));
    try t.expect(kit.contains(r.out, "\ntable validity: 3 rows, 0 tombstones\n"));
    try t.expect(!kit.contains(r.out, "table configured"));
    try t.expect(kit.contains(h.read("o/graph/main/head"), manifestOf(r.out)));
}

test "graph_build_cmd: --space names the space the graph is written to" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "4", "--out", "o", "--space", "engine" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(kit.contains(h.read("o/graph/engine/head"), manifestOf(r.out)));
    try t.expect(!h.has("o/graph/main/head"));
}

test "graph_build_cmd: --base and --edited make a delta that evaluates again only the package of the edited build file" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const first = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "o" });
    try t.expectEqual(@as(u8, 0), first.code);
    const digest = try h.a().dupe(u8, manifestOf(first.out));
    try h.put("repo/b/BUCK", "lib(name = \"y\", deps = [\"//a:x\"])\nlib(name = \"z\", deps = [\":y\"])\n");
    const second = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "2", "--out", "o", "--base", digest, "--edited", "edits.txt" });
    try t.expectEqualStrings("", second.err);
    try t.expectEqual(@as(u8, 0), second.code);
    try t.expect(kit.contains(second.out, "\ntrunk 2\npackages 3 (evaluated 1, reused 2, failed 0)\ngraph: 8 targets, 6 edges, 1 files\n"));
    try t.expect(kit.contains(h.read("o/graph/main/head"), manifestOf(second.out)));

    // The delta reports the counts of the same checkout made in full (engine/graph_use holds the rows equal).
    const full = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "2", "--out", "o", "--space", "full" });
    const counts = "packages 3 (evaluated 3, reused 0, failed 0)\ngraph: 8 targets, 6 edges, 1 files\n";
    try t.expect(kit.contains(full.out, counts));
    const graph_line = std.mem.indexOf(u8, second.out, "graph: ").?;
    const full_line = std.mem.indexOf(u8, full.out, "graph: ").?;
    const end = std.mem.indexOfScalarPos(u8, second.out, graph_line, '\n').?;
    try t.expectEqualStrings(second.out[graph_line..end], full.out[full_line..][0 .. end - graph_line]);
}

test "graph_build_cmd: --configure adds table configured, for the platform --target-platform names" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "o", "--configure", "--target-platform", "//cfg:linux" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(kit.contains(r.out, "\ntable configured: "));
    try t.expect(!kit.contains(r.out, "\ntable configured: 0 rows"));
    const own = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "o", "--space", "own", "--configure" });
    try t.expectEqual(@as(u8, 0), own.code);
    try t.expect(kit.contains(own.out, "\ntable configured: 0 rows, 0 tombstones\n"));
    const refused = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "o", "--space", "bad", "--configure", "--target-platform", "//cfg:nowhere" });
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expect(std.mem.startsWith(u8, refused.err, "buildrules: graph build: "));
}

test "graph_build_cmd: a package that fails to evaluate is named on the error stream and the run goes on, exit 0" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    try h.put("repo/c/BUCK", "fail(\"boom\")\n");
    const r = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "o" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("buildrules: graph build: package root//c failed: Error evaluating build file: `root//c/BUCK`\n", r.err);
    try t.expect(kit.contains(r.out, "\ntrunk 1\npackages 4 (evaluated 4, reused 0, failed 1)\n"));
}

test "graph_build_cmd: a --cell-dir is opened and handed to the command, which refuses a cell that is not external" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    try h.tmp.dir.makePath("cell");
    const r = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "o", "--cell-dir", "root=cell" });
    try t.expectEqualStrings("buildrules: graph build: --cell-dir names `root`, which is not an external cell of RULES.toml\n", r.err);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "graph_build_cmd: a directory that cannot be opened or a file that cannot be read is refused by name" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const p = "buildrules: graph build: ";
    const tree = h.run(&.{ "graph", "build", "--tree", "missing", "--trunk", "1", "--out", "o" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", tree.err);
    try t.expectEqual(@as(u8, 1), tree.code);
    const cell = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "o", "--cell-dir", "ext=missing" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", cell.err);
    try t.expectEqual(@as(u8, 1), cell.code);
    const digest = "00" ** 32;
    const edited = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "2", "--out", "o", "--base", digest, "--edited", "missing.txt" });
    try t.expectEqualStrings(p ++ "cannot read missing.txt: FileNotFound\n", edited.err);
    try t.expectEqual(@as(u8, 1), edited.code);
    const out = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "1", "--out", "edits.txt" });
    try t.expectEqualStrings(p ++ "cannot open the directory edits.txt: NotDir\n", out.err);
    try t.expectEqual(@as(u8, 1), out.code);
}

test "graph_build_cmd: a base manifest the store does not hold is refused by the command, and exits 1" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "graph", "build", "--tree", "repo", "--trunk", "2", "--out", "o", "--base", "00" ** 32, "--edited", "edits.txt" });
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: graph build: cannot read the base graph: "));
    try t.expectEqualStrings("", r.out);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "graph_build_cmd: an argument the command does not take is a usage error, and exits 2" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = h.run(&.{ "graph", "build", "--tree", "repo", "-x" });
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: graph build: unknown argument -x\nusage: buildrules graph build --tree DIR --trunk N --out DIR"));
    const none = h.run(&.{ "graph", "build" });
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expect(std.mem.startsWith(u8, none.err, "buildrules: graph build: give the trunk: --trunk N\nusage: "));
}

test "graph_build_cmd: --help and -h print the command's usage, and `graph --help` still prints the other subcommands'" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const long = h.run(&.{ "graph", "build", "--help" });
    try t.expectEqual(@as(u8, 0), long.code);
    try t.expectEqualStrings(graph_build_cmd.usage_text ++ "\n", long.out);
    const short = h.run(&.{ "graph", "build", "-h" });
    try t.expectEqual(@as(u8, 0), short.code);
    try t.expectEqualStrings(long.out, short.out);
    const graph = h.run(&.{ "graph", "--help" });
    try t.expect(!kit.contains(graph.out, "usage: buildrules graph build"));
    const top = h.run(&.{"--help"});
    try t.expect(kit.contains(top.out, "`graph build`: the same tables made by the build engine's own evaluation"));
}

test "graph_build_cmd: the packages are evaluated over an allocator that frees, the program's by default" {
    // The program's context gives an arena, which would keep every package's evaluation to the end.
    const io: graph_build_cmd.Io = .{ .gpa = t.allocator, .dir = std.fs.cwd(), .out = undefined, .err = undefined };
    try t.expectEqual(std.heap.smp_allocator.vtable, io.sessions.vtable);
}
