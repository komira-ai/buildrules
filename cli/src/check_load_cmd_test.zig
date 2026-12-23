//! check_load_cmd: `buildrules check-load` (check_load_cmd.zig) opens `--cell-dir` and hands the rest to the engine's command
//! (engine/check_load/command.zig, whose own tests hold its output); here the command line is run on a repository in a scratch directory.

const std = @import("std");
const kit = @import("testkit.zig");
const t = std.testing;

const rules_toml = "[cells]\nroot = \".\"\n";

fn repository(h: *kit.Harness) !void {
    try h.tmp.dir.writeFile(.{ .sub_path = "RULES.toml", .data = rules_toml });
    try h.tmp.dir.makePath("defs/sub");
    try h.tmp.dir.writeFile(.{ .sub_path = "defs/a.bzl", .data = "def f():\n    return 1\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "defs/sub/b.bzl", .data = "x = 1\ny = (\n" });
}

test "check_load_cmd: each .bzl file of a cell of the repository, ok or its error with its line, then the counts" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try repository(h);
    const r = h.run(&.{ "check-load", "--cell", "root" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(kit.contains(r.out, "root//defs/a.bzl: ok\n"));
    try t.expect(kit.contains(r.out, "root//defs/sub/b.bzl:3:1: "));
    try t.expect(kit.contains(r.out, "loaded 1/2\n"));
    try t.expectEqualStrings("", r.err);
}

test "check_load_cmd: --cell-dir names a directory that holds an external cell's tree, and is refused for any other cell" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try repository(h);
    const r = h.run(&.{ "check-load", "--cell-dir", "defs", "--cell", "root" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: check-load: --cell-dir is given, but `root` is not an external cell of RULES.toml\n", r.err);
}

test "check_load_cmd: a --cell-dir that cannot be opened is refused by name" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try repository(h);
    const r = h.run(&.{ "check-load", "--cell", "root", "--cell-dir", "missing" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: check-load: cannot open the directory missing: FileNotFound\n", r.err);
}

test "check_load_cmd: --cell-dir with no value, or given twice, is a usage error" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try repository(h);
    const none = h.run(&.{ "check-load", "--cell", "root", "--cell-dir" });
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expect(std.mem.startsWith(u8, none.err, "buildrules: check-load: --cell-dir needs a value\nusage: buildrules check-load"));
    const twice = h.run(&.{ "check-load", "--cell-dir", "defs", "--cell-dir", "defs" });
    try t.expectEqual(@as(u8, 2), twice.code);
    try t.expect(std.mem.startsWith(u8, twice.err, "buildrules: check-load: --cell-dir given twice\n"));
}

test "check_load_cmd: --help prints the command's usage" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = h.run(&.{ "check-load", "--help" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(std.mem.startsWith(u8, r.out, "usage: buildrules check-load --cell CELL [--cell-dir DIR]\n"));
}

test "check_load_cmd: host_info() in a loaded file describes the machine the command line was built for" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.tmp.dir.writeFile(.{ .sub_path = "RULES.toml", .data = rules_toml });
    try h.tmp.dir.writeFile(.{ .sub_path = "m.bzl", .data = "h = host_info()\nfail(\" \".join([n for n in dir(h.os) + dir(h.arch) if getattr(h.os, n, False) or getattr(h.arch, n, False)]))\n" });
    const r = h.run(&.{ "check-load", "--cell", "root" });
    const m = @import("check_load_cmd.zig").this_machine;
    const want = try std.fmt.allocPrint(t.allocator, "fail: is_{s} is_{s}", .{ @tagName(m.system), @tagName(m.arch) });
    defer t.allocator.free(want);
    try t.expect(kit.contains(r.out, want));
}
