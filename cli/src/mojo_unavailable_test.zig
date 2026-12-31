//! `buildrules mojo sync` and `check` for a package whose mopm.lock records the toolchain of a subdir that mopm still cannot plan, because a dependency is
//! not in the lock for that subdir (mopm exits 4 with "error: <package> is not in mopm.lock for <subdir>"). The table holds the graph of every other subdir
//! and records the refused one as unavailable with mopm's reason (`UNAVAILABLE`); any other failure of mopm still stops the sync. The fake mopm answers
//! `plan --subdir <s>` with the fixture graph made the graph of `<s>`, and answers the subdirs of `refusals` with their exit code and standard error.

const std = @import("std");
const ctxm = @import("ctx.zig");
const kit = @import("testkit.zig");
const base = @import("mojo_cmd_test.zig");
const t = std.testing;

/// What the fake mopm answers for one subdir (null: linux-64, asked without `--subdir`) instead of its graph.
const Refusal = struct { subdir: ?[]const u8, code: u8, stderr: []const u8 };
var refusals: []const Refusal = &.{};

fn subdirOf(spec: ctxm.Exec) ?[]const u8 {
    for (spec.argv, 0..) |x, i| {
        if (std.mem.eql(u8, x, "--subdir") and i + 1 < spec.argv.len) return spec.argv[i + 1];
    }
    return null;
}

fn isPlan(spec: ctxm.Exec) bool {
    return spec.argv.len > 1 and std.mem.eql(u8, spec.argv[1], "plan");
}

fn sameSubdir(x: ?[]const u8, y: ?[]const u8) bool {
    if (x == null or y == null) return x == null and y == null;
    return std.mem.eql(u8, x.?, y.?);
}

/// The fixture graph as the graph of `subdir`: its toolchain section names it, and its closure hash and compiler differ.
fn graphOf(a: std.mem.Allocator, subdir: []const u8) ![]const u8 {
    const closure = if (std.mem.eql(u8, subdir, "linux-aarch64")) "11111111" else "22222222";
    const arch = try std.mem.replaceOwned(u8, a, base.plan_graph, "\"subdir\": \"linux-64\"", try std.fmt.allocPrint(a, "\"subdir\": \"{s}\"", .{subdir}));
    const cc = try std.mem.replaceOwned(u8, a, arch, "x86_64-linux-gnu.2.34", try std.fmt.allocPrint(a, "cc-{s}", .{subdir}));
    return std.mem.replaceOwned(u8, a, cc, "fd654c41", closure);
}

fn answer(ctx: *ctxm.Ctx, spec: ctxm.Exec) ?ctxm.ExecResult {
    if (!isPlan(spec)) return null;
    const sd = subdirOf(spec);
    for (refusals) |r| if (sameSubdir(r.subdir, sd)) return .{ .code = r.code, .stderr = r.stderr };
    const s = sd orelse return null;
    return .{ .code = 0, .stdout = graphOf(ctx.a, s) catch return .{ .code = 9 } };
}

/// A mopm.lock that records the toolchain closure of every subdir, as `mopm lock` writes it.
const lock_all = "{\n  \"lock_version\": 2,\n  \"mojo\": [\"1.0.0\"],\n  \"toolchain\": {\"1.0.0\": {\"linux-64\": \"" ++ "a" ** 64 ++ "\", \"linux-aarch64\": \"" ++ "b" ** 64 ++ "\", \"osx-arm64\": \"" ++ "c" ** 64 ++ "\"}},\n  \"channels\": [\"https://conda.mopm.dev/\"],\n  \"packages\": []\n}\n";

/// mopm's refusal of a subdir whose lock lacks a dependency: exit 4, and its message on standard error.
const not_in_lock_aarch64 = "error: example/crypto is not in mopm.lock for linux-aarch64\n";

/// The package of `fresh`, whose mopm.lock records every subdir, and a mopm that refuses the subdirs of `with`.
fn refusing(with: []const Refusal) !*kit.Harness {
    const h = try base.fresh();
    try h.put("pkgs/base/mopm.lock", lock_all);
    refusals = with;
    base.plan_hook = &answer;
    return h;
}

const glue_graphs_unavailable =
    "# Written by `buildrules mojo sync`. Do not edit: `buildrules check` fails when this differs from what sync writes.\n" ++
    "# Binds the generated table (buildrules.mojo.lock.bzl) to the macro of @buildrules//rules/mojo:defs.bzl.\n" ++
    "load(\"@buildrules//rules/mojo:defs.bzl\", _mojo_package = \"mojo_package\")\n" ++
    "load(\":buildrules.mojo.lock.bzl\", \"CLOSURE_SHA256\", \"GRAPH\", \"GRAPHS\", \"MANIFEST_SHA256\", \"MOJO\", \"MOPM\", \"SCHEMA\", \"UNAVAILABLE\")\n\n" ++
    "TABLE = {\n" ++
    "    \"CLOSURE_SHA256\": CLOSURE_SHA256,\n" ++
    "    \"GRAPH\": GRAPH,\n" ++
    "    \"GRAPHS\": GRAPHS,\n" ++
    "    \"MANIFEST_SHA256\": MANIFEST_SHA256,\n" ++
    "    \"MOJO\": MOJO,\n" ++
    "    \"MOPM\": MOPM,\n" ++
    "    \"SCHEMA\": SCHEMA,\n" ++
    "    \"UNAVAILABLE\": UNAVAILABLE,\n" ++
    "}\n\n" ++
    "def mojo_package(path = \".\", **kwargs):\n" ++
    "    _mojo_package(path = path, table = TABLE, **kwargs)\n";

test "sync: a subdir mopm refuses because a dependency is not in mopm.lock for it is recorded as unavailable with mopm's reason, and the other subdirs get their graphs" {
    const h = try refusing(&.{.{ .subdir = "linux-aarch64", .code = 4, .stderr = not_in_lock_aarch64 }});
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    // Every subdir the lock records was asked for, the refused one too.
    try t.expectEqual(@as(usize, 1), base.called("--subdir linux-aarch64"));
    try t.expectEqual(@as(usize, 1), base.called("--subdir osx-arm64"));
    const lock = h.read(base.lock_path);
    // The graphs of linux-64 and osx-arm64 are as they always were; linux-aarch64 has no graph, and its entry says why, in mopm's words.
    try t.expect(kit.contains(lock, "GRAPH_JSON = r'''" ++ base.fx.graph ++ "'''\nGRAPH = json.decode(GRAPH_JSON)\nGRAPH_JSON_OSX_ARM64 = r'''{"));
    try t.expect(!kit.contains(lock, "GRAPH_JSON_LINUX_AARCH64"));
    try t.expect(std.mem.endsWith(u8, lock, "'''\nGRAPHS = {\n    \"linux-64\": GRAPH,\n    \"osx-arm64\": json.decode(GRAPH_JSON_OSX_ARM64),\n}\n" ++
        "UNAVAILABLE = {\n    \"linux-aarch64\": \"example/crypto is not in mopm.lock for linux-aarch64\",\n}\n"));
    try t.expectEqualStrings(glue_graphs_unavailable, h.read("pkgs/base/buildrules.mojo.bzl"));
    // No toolchain row for the subdir that has no graph.
    const pins = h.read("toolchains/mojo_pins.bzl");
    try t.expect(kit.contains(pins, "\"1.0.0@osx-arm64\""));
    try t.expect(!kit.contains(pins, "linux-aarch64"));
    // The run says what it recorded, and that builds for the subdir will be refused.
    try t.expect(kit.contains(r.out, "pkgs/base: mopm cannot plan linux-aarch64: example/crypto is not in mopm.lock for linux-aarch64"));
    try t.expect(kit.contains(r.out, "a build for linux-aarch64 fails at analysis with this reason"));
    // The table is what `check` and `sync --check` want.
    const checked = h.run(&.{ "mojo", "check" });
    try t.expectEqualStrings("", checked.err);
    try t.expectEqual(@as(u8, 0), checked.code);
    try t.expectEqual(@as(u8, 0), h.run(&.{ "mojo", "sync", "--check", "--buck2", "./buck2" }).code);
}

test "sync: when mopm refuses every subdir but linux-64 that way, the table has GRAPH alone and both refusals, and the glue passes UNAVAILABLE without GRAPHS" {
    const h = try refusing(&.{
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = not_in_lock_aarch64 },
        .{ .subdir = "osx-arm64", .code = 4, .stderr = "warning: something first\nerror: example/tls is not in mopm.lock for osx-arm64\n" },
    });
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    const lock = h.read(base.lock_path);
    try t.expect(!kit.contains(lock, "GRAPHS"));
    try t.expect(!kit.contains(lock, "GRAPH_JSON_"));
    // Only the line that is the refusal is mopm's reason; what mopm printed before it is not.
    try t.expect(std.mem.endsWith(u8, lock, "'''\nGRAPH = json.decode(GRAPH_JSON)\n" ++
        "UNAVAILABLE = {\n    \"linux-aarch64\": \"example/crypto is not in mopm.lock for linux-aarch64\",\n    \"osx-arm64\": \"example/tls is not in mopm.lock for osx-arm64\",\n}\n"));
    const glue = h.read("pkgs/base/buildrules.mojo.bzl");
    try t.expect(kit.contains(glue, "\"MOPM\", \"SCHEMA\", \"UNAVAILABLE\")\n"));
    try t.expect(!kit.contains(glue, "GRAPHS"));
    try t.expect(kit.contains(glue, "    \"UNAVAILABLE\": UNAVAILABLE,\n"));
    try t.expect(!kit.contains(h.read("toolchains/mojo_pins.bzl"), "@"));
    const checked = h.run(&.{ "mojo", "check" });
    try t.expectEqualStrings("", checked.err);
    try t.expectEqual(@as(u8, 0), checked.code);
}

test "sync: any other failure of mopm for a subdir still stops the sync and writes nothing" {
    const cases = [_]Refusal{
        // Another refusal of the graph (exit 4): not a dependency missing from the lock.
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = "error: mopm has no pinned toolchain for mojo 1.0.0 on linux-aarch64 (it pins linux-64)\n" },
        // Exit 4 with nothing said, and exit 4 naming another subdir than the one asked for.
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = "" },
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = "error: example/crypto is not in mopm.lock for osx-arm64\n" },
        // A subdir whose name only starts with the one asked for.
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = "error: example/crypto is not in mopm.lock for linux-aarch64x\n" },
        // The words of the refusal with another exit code: a lock that is out of date or unreadable (3), a flag mopm does not know (2), anything else (1).
        .{ .subdir = "linux-aarch64", .code = 3, .stderr = not_in_lock_aarch64 },
        .{ .subdir = "linux-aarch64", .code = 2, .stderr = "usage: mopm plan --unit-graph [--subdir <subdir>]\n" },
        .{ .subdir = "linux-aarch64", .code = 1, .stderr = not_in_lock_aarch64 },
        // linux-64 refused that way: its graph is the one every table holds (GRAPH).
        .{ .subdir = null, .code = 4, .stderr = "error: example/crypto is not in mopm.lock for linux-64\n" },
    };
    for (cases) |c| {
        const h = try refusing(&.{c});
        defer h.destroy();
        const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
        try t.expectEqual(@as(u8, 1), r.code);
        const asked = if (c.subdir) |s| try std.fmt.allocPrint(h.a(), " --subdir {s}` exited {d}", .{ s, c.code }) else try std.fmt.allocPrint(h.a(), "--mojo 1.0.0` exited {d}", .{c.code});
        if (!kit.contains(r.err, asked)) std.debug.panic("sync did not say `{s}`; it said:\n{s}", .{ asked, r.err });
        try t.expect(!h.has(base.lock_path));
        try t.expect(!h.has("pkgs/base/buildrules.mojo.bzl"));
    }
}
