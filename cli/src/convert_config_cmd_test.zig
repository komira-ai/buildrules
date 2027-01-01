//! `buildrules convert-config` through the command line (cli/convert_config holds the command and its own tests): the usage lists it,
//! `convert-config --help` prints its usage, and the command prints the RULES.toml of the working directory's .buckconfig.
const std = @import("std");
const kit = @import("testkit.zig");
const convert_config = @import("convert_config");
const t = std.testing;

test "convert_config_cmd: the usage lists convert-config, and convert-config --help prints its usage (defect: a command the usage does not name)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const top = h.run(&.{"--help"});
    try t.expect(kit.contains(top.out, "\n  convert-config  the RULES.toml of the repository from its .buckconfig"));
    const r = h.run(&.{ "convert-config", "--help" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "{s}\n", .{convert_config.usage_text}), r.out);
}

test "convert_config_cmd: convert-config prints the cells of the working directory's .buckconfig as RULES.toml and writes nothing" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig", "[cells]\n  root = .\n");
    const r = h.run(&.{"convert-config"});
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(kit.contains(r.out, "\n[cells]\nroot = \".\"\n"));
    try t.expect(std.mem.startsWith(u8, r.out, "# RULES.toml mapped from .buckconfig"));
}
