//! `buildrules convert` through the command line (cli/convert holds the command and its own tests): the usage lists it, `convert --help`
//! prints its flags, and the command writes the copies of a tree and checks them.
const std = @import("std");
const kit = @import("testkit.zig");
const convert = @import("convert");
const t = std.testing;

test "convert_cmd: the usage lists convert, and convert --help prints its flags (defect: a command the usage does not name)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const top = h.run(&.{"--help"});
    try t.expect(kit.contains(top.out, "\n  convert  beside each BUCK file a RULES file and beside each PACKAGE file a RULES.defaults file"));
    const r = h.run(&.{ "convert", "--help" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "{s}\n", .{convert.usage_text}), r.out);
}

test "convert_cmd: convert writes RULES beside BUCK with its bytes, then --check finds the pair the same, and a BUCK edited after is a difference" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put("pkg/BUCK", "lib(name = \"a\")\n");
    const w = h.run(&.{"convert"});
    try t.expectEqual(@as(u8, 0), w.code);
    try t.expectEqualStrings("wrote pkg/RULES\nFiles: 1 (written: 1, same: 0)\n", w.out);
    try t.expectEqualStrings("lib(name = \"a\")\n", h.read("pkg/RULES"));
    const c = h.run(&.{ "convert", "--check" });
    try t.expectEqual(@as(u8, 0), c.code);
    try t.expectEqualStrings("Files: 1 (same: 1, differ: 0)\n", c.out);
    try h.put("pkg/BUCK", "lib(name = \"b\")\n");
    const d = h.run(&.{ "convert", "--check" });
    try t.expectEqual(@as(u8, 1), d.code);
    try t.expectEqualStrings("pkg/RULES: differs from pkg/BUCK from line 1\nFiles: 1 (same: 0, differ: 1)\n", d.out);
}
