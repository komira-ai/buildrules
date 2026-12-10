//! `buildrules mojo sync` and `check` of a unit graph of format 7, whose `bin` and `test` units say in their profile where the package's programs run (mopm's
//! spec/unit-graph.md, "Build setting"). The fixture is mopm 0.0.159's real output: `mojo7.graph.json` is `plan --unit-graph --locked` of the package of
//! `mojo6.graph.json` (`example/base`, its lock `mojo6.mopm.lock`) with `[build] runs-on = "aws-lambda"` and the program `serve_base` (`mojo7.mopm.toml`,
//! `mojo7.bin.mojo`), and the `.linux-aarch64` and `.osx-arm64` graphs are the same with `--subdir`. Every test is named for the defect it catches.

const std = @import("std");
const ctxm = @import("ctx.zig");
const kit = @import("testkit.zig");
const lockm = @import("mojo_lock.zig");
const Diag = @import("diag.zig").Diag;
const base = @import("mojo_cmd_test.zig");
const t = std.testing;

const graph7 = @embedFile("fixture/mojo7.graph.json");
const graph7_aarch64 = @embedFile("fixture/mojo7.linux-aarch64.graph.json");
const graph7_osx = @embedFile("fixture/mojo7.osx-arm64.graph.json");
const manifest7 = @embedFile("fixture/mojo7.mopm.toml");
const bin7 = @embedFile("fixture/mojo7.bin.mojo");
const lock3 = @embedFile("fixture/mojo6.mopm.lock");

// Defect caught: mopm 0.0.159's graph of a package with `[build]` refused as a format this buildrules does not read ("update buildrules"), so no package that says
// where its programs run syncs. The first two checks hold the fixture to what it is said to be (format 7, the setting in a profile); the reader keeps no profile, and the
// rules read the setting from the table (rules/mojo/tests/setting.bzl).
test "parseGraph: mopm 0.0.159's graph of format 7, whose program has a setting, is read with no diagnostic, every unit with its import name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = Diag.init(a);
    const g = try lockm.parseGraph(a, "g", graph7, &d);
    try t.expectEqual(@as(usize, 0), d.count());
    try t.expect(kit.contains(graph7, "\"unit_graph\": 7,"));
    try t.expect(kit.contains(graph7, "\"profile\": {\"opt\": 3, \"assert\": \"none\", \"debug\": false, \"runs_on\": \"aws-lambda\"}"));
    try t.expectEqualStrings("example/base@0.1.0", g.package);
    try t.expectEqual(@as(usize, 3), g.units.len);
    for (g.units) |u| try t.expectEqualStrings("base", u.import);
}

/// The package of `fresh` named `example/base` with `[build]` and a program, its lock made by mopm 0.0.113 (lock_version 3), and a mopm that prints 0.0.159's graph of it.
fn withSetting() !*kit.Harness {
    const h = try base.fresh();
    try h.put("pkgs/base/mopm.toml", manifest7);
    try h.put("pkgs/base/mopm.lock", lock3);
    try h.put("pkgs/base/src/serve_base.mojo", bin7);
    base.plan_graph = graph7;
    base.plan_hook = &bySubdir;
    return h;
}

fn bySubdir(_: *ctxm.Ctx, spec: ctxm.Exec) ?ctxm.ExecResult {
    for (spec.argv, 0..) |x, i| {
        if (!std.mem.eql(u8, x, "--subdir") or i + 1 >= spec.argv.len) continue;
        const sd = spec.argv[i + 1];
        if (std.mem.eql(u8, sd, "linux-aarch64")) return .{ .code = 0, .stdout = graph7_aarch64 };
        if (std.mem.eql(u8, sd, "osx-arm64")) return .{ .code = 0, .stdout = graph7_osx };
        return .{ .code = 9 };
    }
    return null;
}

// Defect caught: a format 7 graph not written into the table verbatim (the setting of the profile dropped, or the format number rewritten), so `mopm unit build`
// compiles the program for no place; or `check` refusing the table it wrote.
test "sync: a package whose mopm prints format 7 gets the graph verbatim, the setting in its profiles, and check passes" {
    const h = try withSetting();
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    const lock = h.read(base.lock_path);
    try t.expect(kit.contains(lock, "GRAPH_JSON = r'''" ++ graph7 ++ "'''\nGRAPH = json.decode(GRAPH_JSON)\n"));
    try t.expect(kit.contains(lock, "GRAPH_JSON_LINUX_AARCH64 = r'''" ++ graph7_aarch64 ++ "'''\n"));
    try t.expect(kit.contains(lock, "GRAPH_JSON_OSX_ARM64 = r'''" ++ graph7_osx ++ "'''\n"));
    const c = h.run(&.{ "mojo", "check" });
    try t.expectEqualStrings("", c.err);
    try t.expectEqual(@as(u8, 0), c.code);
}
