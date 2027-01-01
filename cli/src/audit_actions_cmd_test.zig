//! audit_actions_cmd: `buildrules audit-actions` (audit_actions_cmd.zig) opens the directories and reads the files its arguments name and
//! hands them to the engine's command (engine/audit_actions/command.zig, whose own tests hold its report); here the command line is run on
//! a checkout in a scratch directory, and the summary file of `--summary` read back from it.

const std = @import("std");
const kit = @import("testkit.zig");
const audit_actions_cmd = @import("audit_actions_cmd.zig");
const t = std.testing;

/// A checkout of one package whose one target writes a file, Buck2's listing of it, a sample, Buck2's uquery output and a page.
fn checkout(h: *kit.Harness) !void {
    try h.tmp.dir.makePath("repo/pkg");
    try h.tmp.dir.makePath("cell");
    try h.tmp.dir.writeFile(.{ .sub_path = "repo/RULES.toml", .data = "[cells]\nroot = \".\"\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "repo/defs.bzl", .data = "def _w(ctx):\n    return [DefaultInfo(default_outputs = [ctx.actions.write(\"w.txt\", \"w\")])]\n\nw = rule(impl = _w, attrs = {})\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "repo/pkg/BUCK", .data = "load(\"//:defs.bzl\", \"w\")\nw(name = \"w\")\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "l.txt", .data = listing });
    try h.tmp.dir.writeFile(.{ .sub_path = "s.txt", .data = "root//pkg:w\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "k.json", .data = "{\"root//pkg:w\": {\"buck.type\": \"w\"}}\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "p.md", .data = "| field | target | action | reason |\n|---|---|---|---|\n" });
}

const listing =
    \\target "root//pkg:w (<unspecified>)"
    \\action 0
    \\attr "category" "write"
    \\attr "contents" "w"
    \\attr "identifier" "w.txt"
    \\owner "root//pkg:w (<unspecified>)"
    \\output "w.txt"
    \\end
    \\
;

const w_line = "{\"target\":\"root//pkg:w\",\"category\":\"write\",\"identifier\":\"w.txt\",\"argv\":null,\"contents\":\"w\",\"inputs\":[],\"outputs\":[\"$OUT(root//pkg:w)/w.txt\"]}\n";

test "audit_actions_cmd: a TARGET of the checkout prints its canonical lines" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "audit-actions", "--repo", "repo", "root//pkg:w" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(w_line, r.out);
    try t.expectEqual(@as(u8, 0), r.code);
}

test "audit_actions_cmd: --against with its files compares, and --summary appends to its file, naming the repository --name gives" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    try h.tmp.dir.writeFile(.{ .sub_path = "sum.md", .data = "what a step before wrote\n" });
    const r = h.run(&.{ "audit-actions", "--repo", "repo", "--against", "l.txt", "--listed", "p.md", "--sample", "s.txt", "--kinds", "k.json", "--summary", "sum.md", "--name", "owner/repo", "--cell-dir", "root=cell" });
    try t.expectEqualStrings("buildrules: audit-actions: --cell-dir names `root`, which is not an external cell of RULES.toml\n", r.err);
    const ok = h.run(&.{ "audit-actions", "--repo", "repo", "--against", "l.txt", "--listed", "p.md", "--sample", "s.txt", "--kinds", "k.json", "--summary", "sum.md", "--name", "owner/repo" });
    try t.expectEqualStrings("", ok.err);
    try t.expectEqualStrings("targets 1 (failed in both 0), actions 1/1 equal, differences 0 (listed 0, unlisted 0, stale 0)\n", ok.out);
    try t.expectEqual(@as(u8, 0), ok.code);
    const got = try h.tmp.dir.readFileAlloc(t.allocator, "sum.md", 1 << 20);
    defer t.allocator.free(got);
    try t.expectEqualStrings("what a step before wrote\n### The actions of owner/repo: the build engine's against Buck2's\n\ntargets 1 (failed in both 0), actions 1/1 equal, differences 0 (listed 0, unlisted 0, stale 0)\n\n", got);
}

test "audit_actions_cmd: a directory that cannot be opened, a file that cannot be read or a summary that cannot be opened is refused by name" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const p = "buildrules: audit-actions: ";
    const repo = h.run(&.{ "audit-actions", "--repo", "missing", "root//pkg:w" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", repo.err);
    try t.expectEqual(@as(u8, 1), repo.code);
    const cell = h.run(&.{ "audit-actions", "--repo", "repo", "--cell-dir", "ext=missing", "root//pkg:w" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", cell.err);
    const against = h.run(&.{ "audit-actions", "--repo", "repo", "--against", "missing.txt" });
    try t.expectEqualStrings(p ++ "cannot read missing.txt: FileNotFound\n", against.err);
    const summary = h.run(&.{ "audit-actions", "--repo", "repo", "--against", "l.txt", "--summary", "nodir/s.md" });
    try t.expectEqualStrings(p ++ "cannot open nodir/s.md: FileNotFound\n", summary.err);
    try t.expectEqualStrings("", summary.out);
    try t.expectEqual(@as(u8, 1), summary.code);
}

test "audit_actions_cmd: out of memory before anything is opened is said on the error stream, exit 1" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(t.allocator);
    defer err.deinit();
    const code = audit_actions_cmd.run(.{ .gpa = failing.allocator(), .dir = h.tmp.dir, .out = &out.writer, .err = &err.writer }, &.{"--bxl"});
    try t.expectEqualStrings("buildrules: audit-actions: out of memory\n", err.written());
    try t.expectEqual(@as(u8, 1), code);
}

test "audit_actions_cmd: --bxl prints the script over the sample file's targets" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "audit-actions", "--bxl", "--sample", "s.txt" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(std.mem.indexOf(u8, r.out, "TARGETS = [\n    (\"root//pkg:w\", None),\n]\n") != null);
}

test "audit_actions_cmd: an argument the command does not take is a usage error, and exits 2; --help prints the usage" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = h.run(&.{ "audit-actions", "--x" });
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: audit-actions: unknown argument --x\nusage: buildrules audit-actions "));
    const help = h.run(&.{ "audit-actions", "--help" });
    try t.expectEqual(@as(u8, 0), help.code);
    try t.expect(std.mem.startsWith(u8, help.out, "usage: buildrules audit-actions [--repo DIR]"));
}
