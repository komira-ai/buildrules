//! check_corpus_cmd: `buildrules check-corpus` (check_corpus_cmd.zig) opens the directories and reads the files its arguments name and hands
//! them to the engine's command (engine/check_corpus/command.zig, whose own tests hold its report); here the command line is run on a
//! checkout in a scratch directory.

const std = @import("std");
const kit = @import("testkit.zig");
const t = std.testing;

const page = "| kind | node | attribute | Buck2 | engine | question |\n|---|---|---|---|---|---|\n";

/// A checkout of one package with no target, Buck2's output for it, the page of listed differences and a directory.
fn checkout(h: *kit.Harness) !void {
    try h.tmp.dir.makePath("repo/pkg");
    try h.tmp.dir.makePath("cell");
    try h.tmp.dir.writeFile(.{ .sub_path = "repo/RULES.toml", .data = "[cells]\nroot = \".\"\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "repo/pkg/BUCK", .data = "x = read_config(\"buildrules_re\", \"mode\", \"remote\")\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "q.json", .data = "{}\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "p.md", .data = page });
}

test "check_corpus_cmd: a checkout whose targets equal Buck2's output gives the counts and exits 0" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--listed", "p.md", "--config", "buildrules_re.mode=local" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings("packages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n", r.out);
    try t.expectEqual(@as(u8, 0), r.code);
}

test "check_corpus_cmd: a target of Buck2's output the checkout lacks is an unlisted difference, and exits 1" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    try h.tmp.dir.writeFile(.{ .sub_path = "q.json", .data = "{\"root//pkg:a\": {}}\n" });
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json" });
    try t.expectEqualStrings("unlisted: | missing node | `root//pkg:a` |  | `present` | `absent` |\npackages 1, nodes 1, differences 1 (listed 0, unlisted 1, stale 0)\n", r.out);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "check_corpus_cmd: a --cell-dir is opened and handed to the command, which refuses a cell that is not external" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--cell-dir", "root=cell" });
    try t.expectEqualStrings("buildrules: check-corpus: --cell-dir names `root`, which is not an external cell of RULES.toml\n", r.err);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "check_corpus_cmd: a directory that cannot be opened or a file that cannot be read is refused by name" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const p = "buildrules: check-corpus: ";
    const repo = h.run(&.{ "check-corpus", "--repo", "missing", "--against", "q.json" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", repo.err);
    try t.expectEqual(@as(u8, 1), repo.code);
    const cell = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--cell-dir", "ext=missing" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", cell.err);
    const against = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "missing.json" });
    try t.expectEqualStrings(p ++ "cannot read missing.json: FileNotFound\n", against.err);
    const listed = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--listed", "missing.md" });
    try t.expectEqualStrings(p ++ "cannot read missing.md: FileNotFound\n", listed.err);
    try t.expectEqual(@as(u8, 1), listed.code);
}

test "check_corpus_cmd: an argument the command does not take is a usage error, and exits 2" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "-x" });
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: check-corpus: unknown argument -x\nusage: buildrules check-corpus --repo DIR --against FILE"));
}

test "check_corpus_cmd: --help prints the command's usage" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = h.run(&.{ "check-corpus", "--help" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(std.mem.startsWith(u8, r.out, "usage: buildrules check-corpus --repo DIR --against FILE [--listed FILE]"));
}
