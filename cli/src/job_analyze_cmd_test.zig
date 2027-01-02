//! job_analyze_cmd: `buildrules job-analyze` (job_analyze_cmd.zig) opens the directories its arguments name and the file the analysis is
//! written to, and hands them to the engine's command (engine/graph_use/job.zig, whose own tests hold its analysis and its refusals); here
//! the command line is run on a checkout in a scratch directory: an analysis written, a refusal that leaves no file, each directory or file
//! the command cannot open, and the usage.

const std = @import("std");
const graph_use = @import("graph_use");
const kit = @import("testkit.zig");
const job_analyze_cmd = @import("job_analyze_cmd.zig");
const t = std.testing;

const prelude =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\lib = rule(impl = _impl, attrs = {
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\
;

const rules_toml =
    \\globals = "prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
;

/// A checkout of the packages `a` (a target with a source) and `b` (a target that depends on it).
fn checkout(h: *kit.Harness) !void {
    try h.put("repo/RULES.toml", rules_toml);
    try h.put("repo/prelude.bzl", prelude);
    try h.put("repo/a/BUCK", "lib(name = \"x\", srcs = [\"x.c\"], visibility = [\"PUBLIC\"])\n");
    try h.put("repo/a/x.c", "int x;\n");
    try h.put("repo/b/BUCK", "lib(name = \"y\", deps = [\"//a:x\"])\n");
}

test "job_analyze_cmd: the analysis of a package is written to the file --out names, and the report names its targets, exit 0" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "job-analyze", "--tree", "repo", "--out", "b.analysis", "//b" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("root//b: 1 targets\n", r.out);
    var why: []const u8 = "";
    const e = try graph_use.analysis.decode(h.a(), h.read("b.analysis"), &why);
    try t.expectEqualStrings("root//b", e.package);
    try t.expectEqualStrings("root//b:y", e.nodes[0].target.label);
    try t.expectEqualStrings("root//a:x", e.nodes[0].target.deps[0]);
}

test "job_analyze_cmd: a refused package is exit 1 with its reason, and leaves no file behind" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "job-analyze", "--tree", "repo", "--out", "c.analysis", "//c" });
    try t.expectEqualStrings("buildrules: job-analyze: //c is no package of the tree: its directory holds no BUCK file, or RULES.toml ignores it\n", r.err);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(!h.has("c.analysis"));
}

test "job_analyze_cmd: a directory that cannot be opened, a file that cannot be made, and a cell that is not external are refused by name" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    try h.tmp.dir.makePath("cell");
    const p = "buildrules: job-analyze: ";
    const tree = h.run(&.{ "job-analyze", "--tree", "missing", "--out", "o", "//b" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", tree.err);
    try t.expectEqual(@as(u8, 1), tree.code);
    const cell = h.run(&.{ "job-analyze", "--tree", "repo", "--out", "o", "--cell-dir", "ext=missing", "//b" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", cell.err);
    const out = h.run(&.{ "job-analyze", "--tree", "repo", "--out", "nowhere/o", "//b" });
    try t.expectEqualStrings(p ++ "cannot write nowhere/o: FileNotFound\n", out.err);
    try t.expectEqual(@as(u8, 1), out.code);
    const pin = h.run(&.{ "job-analyze", "--tree", "repo", "--out", "o", "--cell-dir", "root=cell", "//b" });
    try t.expectEqualStrings(p ++ "--cell-dir names `root`, which is not an external cell of RULES.toml\n", pin.err);
    try t.expect(!h.has("o"));
}

test "job_analyze_cmd: --help prints the usage, and arguments that are not the command's are a usage error, exit 2" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const help = h.run(&.{ "job-analyze", "--help" });
    try t.expectEqual(@as(u8, 0), help.code);
    try t.expect(kit.contains(help.out, "usage: buildrules job-analyze --tree DIR --out FILE"));
    const r = h.run(&.{ "job-analyze", "--tree", "repo" });
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-analyze: give the file the analysis is written to: --out FILE\n"));
}

test "job_analyze_cmd: a run with no memory says so, exit 1" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    const code = job_analyze_cmd.run(.{ .gpa = failing.allocator(), .dir = h.tmp.dir, .out = &h.out.writer, .err = &h.err.writer }, &.{ "--tree", "repo", "--out", "o", "//b" });
    try t.expectEqual(@as(u8, 1), code);
    try t.expectEqualStrings("buildrules: job-analyze: out of memory\n", h.err.written());
}
