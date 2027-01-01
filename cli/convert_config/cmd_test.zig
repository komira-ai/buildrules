//! The command (convert_config.zig): its command line, a `.buckconfig` that is missing or malformed, a key the scan finds that no
//! `.buckconfig` sets, and a run over a real directory. Each command line runs through the harness (kit_test.zig).
const std = @import("std");
const cc = @import("convert_config.zig");
const kit = @import("kit_test.zig");
const rules_toml = @import("rules_toml");
const t = std.testing;

const head = "# RULES.toml mapped from .buckconfig by `buildrules convert-config` (docs/rules-toml.md). Review the lines below.\n";

test "cmd: an argument is a usage error, exit 2, with the usage on standard error" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = try h.run(&.{"--out"});
    try t.expectEqual(cc.exit_usage, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("buildrules: convert-config: convert-config takes no argument; `--out` is one\n" ++ cc.usage_text, r.err);
}

test "cmd: a .buckconfig that is missing or cannot be read fails, exit 1, printing nothing (defect: an empty RULES.toml printed)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const missing = try h.run(&.{});
    try t.expectEqual(cc.exit_fail, missing.code);
    try t.expectEqualStrings("", missing.out);
    try t.expectEqualStrings("buildrules: convert-config: .buckconfig: cannot be read: `.buckconfig` does not exist in the tree\n", missing.err);
    try h.put(".buckconfig", "[cells]\n  root = .\n");
    h.fail.fail_read = &.{".buckconfig"};
    const locked = try h.run(&.{});
    try t.expectEqual(cc.exit_fail, locked.code);
    try t.expectEqualStrings("", locked.out);
    try t.expectEqualStrings("buildrules: convert-config: .buckconfig: cannot be read: `.buckconfig`: AccessDenied\n", locked.err);
}

test "cmd: a malformed .buckconfig fails with its line, exit 1, printing nothing" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig", "[cells]\n  root = .\nnot a line\n");
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_fail, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("buildrules: convert-config: .buckconfig:3: `not a line` is not a section header, a comment, an include or `key = value`\n", r.err);
}

test "cmd: a read_config key no .buckconfig sets, found by the scan, is declared with the type of its default and listed for review (defect: an undeclared key dropped, and the engine refuses its read)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig", "[cells]\n  root = .\n");
    try h.put("pkg/BUCK", "load(\"//rules:defs.bzl\", \"x\")\n");
    try h.put("rules/defs.bzl", "x = 1\ndef f():\n    return read_config(\"buildrules\", \"url_map\", \"\")\n");
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings(head ++
        \\#
        \\# Config keys declared from the read_config calls of the repository, each typed as it says:
        \\#   url_map: string "", typed from its default: read_config("buildrules", "url_map") at rules/defs.bzl:3
        \\
        \\[cells]
        \\root = "."
        \\
        \\[config]
        \\
        \\[config.url_map]
        \\default = ""
        \\doc = "Read as [buildrules] url_map at rules/defs.bzl:3; typed by buildrules convert-config (string \"\", typed from its default: read_config(\"buildrules\", \"url_map\") at rules/defs.bzl:3). Say here what the key does."
        \\type = "string"
        \\
    , r.out);
    var refusal: rules_toml.Refusal = .{};
    const rules = try rules_toml.load(h.a(), "RULES.toml", r.out, &refusal);
    try t.expect(rules.declares("url_map"));
}

test "cmd: a [buildrules_re] key is dropped with a note naming the key, and its value is not in the output (defect: a worker property copied into RULES.toml)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put(".buckconfig", "[cells]\n  root = .\n[buildrules_re]\n  linux_x86_64_properties = OSFamily=Linux,ISA=x86-64\n");
    try h.put("BUCK", "p = read_root_config(\"buildrules_re\", \"linux_x86_64_properties\", \"\")\n");
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings(head ++
        \\#
        \\# Not mapped, and left out of this file:
        \\#   [buildrules_re] linux_x86_64_properties (line 4): it says where a build runs (worker properties, endpoints): the client that runs a build chooses that, so it is never copied into RULES.toml
        \\#   read_root_config("buildrules_re", "linux_x86_64_properties") at BUCK:1: it says where a build runs (worker properties, endpoints): the client that runs a build chooses that, so it is never copied into RULES.toml
        \\
        \\[cells]
        \\root = "."
        \\
    , r.out);
    try t.expect(!kit.contains(r.out, "OSFamily"));
    try t.expect(!kit.contains(r.out, "[config"));
}

test "cmd: with no tree given, the working directory is read" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = ".buckconfig", .data = "[cells]\n  root = .\n" });
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var out = std.Io.Writer.Allocating.init(ar.allocator());
    var err = std.Io.Writer.Allocating.init(ar.allocator());
    const code = cc.run(.{ .arena = ar.allocator(), .dir = tmp.dir, .out = &out.writer, .err = &err.writer }, &.{});
    try t.expectEqual(cc.exit_ok, code);
    try t.expectEqualStrings(head ++ "\n[cells]\nroot = \".\"\n", out.written());
    try t.expectEqualStrings("", err.written());
}
