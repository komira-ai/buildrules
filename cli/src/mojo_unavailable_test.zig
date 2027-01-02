//! `buildrules mojo sync` and `check` for a package whose mopm.lock records the toolchain of a subdir that mopm still cannot plan, because a dependency is
//! not in the lock for that subdir (mopm exits 4 with "error: <package> is not in mopm.lock for <subdir>", or, for a dependency of a path dependency, with
//! "error: <package> needs <dependency>, which mopm.lock does not lock for <subdir>"). The table holds the graph of every other subdir
//! and records the refused one as unavailable with mopm's reason (`UNAVAILABLE`); any other failure of mopm still stops the sync. The fake mopm answers
//! `plan --subdir <s>` with the fixture graph made the graph of `<s>`, and answers the subdirs of `refusals` with their exit code and standard error.

const std = @import("std");
const contract = @import("contract.zig");
const ctxm = @import("ctx.zig");
const kit = @import("testkit.zig");
const lockm = @import("mojo_lock.zig");
const plan = @import("mojo_plan.zig");
const versions = @import("mojo_versions.zig");
const base = @import("mojo_cmd_test.zig");
const Diag = @import("diag.zig").Diag;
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
    for (refusals) |r| {
        if (!sameSubdir(r.subdir, sd)) continue;
        // Exit 0 is a plan that succeeded with something on standard error.
        if (r.code == 0) return .{ .code = 0, .stdout = if (sd) |x| graphOf(ctx.a, x) catch return .{ .code = 9 } else base.plan_graph, .stderr = r.stderr };
        return .{ .code = r.code, .stderr = r.stderr };
    }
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
    // What mopm said besides the refusal is passed on; the refusal itself is the table's, and the note's.
    try t.expectEqualStrings("warning: something first\n", r.err);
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
    for (cases) |c| try expectStops(c);
}

/// `c` alone makes `mojo sync` fail, saying which run of mopm exited how, after mopm's own words, and write nothing.
fn expectStops(c: Refusal) !void {
    const h = try refusing(&.{c});
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqual(@as(u8, 1), r.code);
    const asked = if (c.subdir) |s| try std.fmt.allocPrint(h.a(), " --subdir {s}` exited {d}", .{ s, c.code }) else try std.fmt.allocPrint(h.a(), "--mojo 1.0.0` exited {d}", .{c.code});
    if (!kit.contains(r.err, asked)) std.debug.panic("sync did not say `{s}`; it said:\n{s}", .{ asked, r.err });
    try t.expect(!h.has(base.lock_path));
    try t.expect(!h.has("pkgs/base/buildrules.mojo.bzl"));
    // mopm's own words are still shown, before buildrules' line, as when its standard error was not captured.
    if (c.stderr.len > 0) {
        const at = std.mem.indexOf(u8, r.err, c.stderr) orelse std.debug.panic("sync did not show mopm's `{s}`; it said:\n{s}", .{ c.stderr, r.err });
        try t.expect(at < std.mem.indexOf(u8, r.err, asked).?);
    }
}

/// mopm's refusal of a subdir whose lock does not lock a registry package a path dependency needs: exit 4, and its message on standard error.
const dep_not_locked_aarch64 = "error: example/objects needs example/crypto, which mopm.lock does not lock for linux-aarch64\n";

test "sync: a subdir mopm refuses because a path dependency needs a registry package the lock does not lock for it is recorded as unavailable with mopm's reason, and the other subdirs get their graphs" {
    const h = try refusing(&.{.{ .subdir = "linux-aarch64", .code = 4, .stderr = "warning: something first\n" ++ dep_not_locked_aarch64 }});
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    // What mopm said besides the refusal is passed on; the refusal itself is the table's, and the note's.
    try t.expectEqualStrings("warning: something first\n", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqual(@as(usize, 1), base.called("--subdir linux-aarch64"));
    try t.expectEqual(@as(usize, 1), base.called("--subdir osx-arm64"));
    const lock = h.read(base.lock_path);
    try t.expect(kit.contains(lock, "GRAPH_JSON = r'''" ++ base.fx.graph ++ "'''\nGRAPH = json.decode(GRAPH_JSON)\nGRAPH_JSON_OSX_ARM64 = r'''{"));
    try t.expect(!kit.contains(lock, "GRAPH_JSON_LINUX_AARCH64"));
    try t.expect(std.mem.endsWith(u8, lock, "'''\nGRAPHS = {\n    \"linux-64\": GRAPH,\n    \"osx-arm64\": json.decode(GRAPH_JSON_OSX_ARM64),\n}\n" ++
        "UNAVAILABLE = {\n    \"linux-aarch64\": \"example/objects needs example/crypto, which mopm.lock does not lock for linux-aarch64\",\n}\n"));
    try t.expectEqualStrings(glue_graphs_unavailable, h.read("pkgs/base/buildrules.mojo.bzl"));
    try t.expect(!kit.contains(h.read("toolchains/mojo_pins.bzl"), "linux-aarch64"));
    try t.expect(kit.contains(r.out, "pkgs/base: mopm cannot plan linux-aarch64: example/objects needs example/crypto, which mopm.lock does not lock for linux-aarch64"));
    try t.expect(kit.contains(r.out, "a build for linux-aarch64 fails at analysis with this reason"));
    const checked = h.run(&.{ "mojo", "check" });
    try t.expectEqualStrings("", checked.err);
    try t.expectEqual(@as(u8, 0), checked.code);
    try t.expectEqual(@as(u8, 0), h.run(&.{ "mojo", "sync", "--check", "--buck2", "./buck2" }).code);
}

test "sync: subdirs refused in each of mopm's words for a dependency the lock does not lock for them are each recorded with their own reason" {
    const h = try refusing(&.{
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = dep_not_locked_aarch64 },
        .{ .subdir = "osx-arm64", .code = 4, .stderr = "error: example/tls is not in mopm.lock for osx-arm64\n" },
    });
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(std.mem.endsWith(u8, h.read(base.lock_path), "'''\nGRAPH = json.decode(GRAPH_JSON)\nUNAVAILABLE = {\n" ++
        "    \"linux-aarch64\": \"example/objects needs example/crypto, which mopm.lock does not lock for linux-aarch64\",\n" ++
        "    \"osx-arm64\": \"example/tls is not in mopm.lock for osx-arm64\",\n}\n"));
}

test "sync: mopm's words for a registry package of a path dependency the lock does not lock, naming another subdir, with another exit code or for linux-64, and other refusals of the graph, still stop the sync" {
    const cases = [_]Refusal{
        // The subdir named is not the one asked for, or only starts with it.
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = "error: example/objects needs example/crypto, which mopm.lock does not lock for osx-arm64\n" },
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = "error: example/objects needs example/crypto, which mopm.lock does not lock for linux-aarch64x\n" },
        // The same words with another exit code.
        .{ .subdir = "linux-aarch64", .code = 3, .stderr = dep_not_locked_aarch64 },
        .{ .subdir = "linux-aarch64", .code = 1, .stderr = dep_not_locked_aarch64 },
        // linux-64 refused that way: its graph is the one every table holds (GRAPH).
        .{ .subdir = null, .code = 4, .stderr = "error: example/objects needs example/crypto, which mopm.lock does not lock for linux-64\n" },
        // Other refusals of the unit graph (exit 4) that name the subdir or say `needs ..., which`: not a dependency the lock does not lock.
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = "error: mopm.lock has no system library libssl for linux-aarch64; run 'mopm lock'\n" },
        .{ .subdir = "linux-aarch64", .code = 4, .stderr = "error: example/objects: native library libcrypto.so.3 of example/crypto needs libz.so.1, which no package in its dependency closure ships\n" },
    };
    for (cases) |c| try expectStops(c);
}

test "sync: mopm's standard error that does not end in a newline is shown on a line of its own before the failure" {
    const h = try refusing(&.{.{ .subdir = "osx-arm64", .code = 1, .stderr = "error: no newline" }});
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "error: no newline\nbuildrules: pkgs/base: `mopm plan --unit-graph --locked --mojo 1.0.0 --subdir osx-arm64` exited 1\n"));
}

test "sync: what mopm writes to standard error on a plan that succeeds is passed on, for linux-64 and for another subdir" {
    const h = try refusing(&.{
        .{ .subdir = null, .code = 0, .stderr = "warning: one\n" },
        .{ .subdir = "osx-arm64", .code = 0, .stderr = "warning: two" },
    });
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("warning: one\nwarning: two\n", r.err);
    try t.expect(kit.contains(h.read(base.lock_path), "GRAPH_JSON_OSX_ARM64 = r"));
}

test "settleUnavailable: a subdir refused by the default and by another version is recorded once, with the default's reason, in the order of the subdirs, and its graphs leave every version" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const a = h.a();
    const tc = try std.json.parseFromSliceLeaky(std.json.Value, a, "{}", .{});
    var extras = std.ArrayList(lockm.SubGraph).empty;
    try extras.append(a, .{ .subdir = "osx-arm64", .graph_json = "{}" });
    var extra_tcs = std.ArrayList(lockm.Tc).empty;
    try extra_tcs.append(a, .{ .mojo = "1.0.0", .toolchain = tc, .subdir = "osx-arm64" });
    var vs = versions.Versions{
        .blocks = &.{ .{ .mojo = "1.2.0", .subdir = "linux-64", .graph_json = "{}" }, .{ .mojo = "1.2.0", .subdir = "osx-arm64", .graph_json = "{}" } },
        .tcs = &.{ .{ .mojo = "1.2.0", .toolchain = tc }, .{ .mojo = "1.2.0", .toolchain = tc, .subdir = "osx-arm64" } },
        .unavailable = &.{ .{ .subdir = "osx-arm64", .why = "Mojo 1.2.0: c" }, .{ .subdir = "linux-aarch64", .why = "Mojo 1.2.0: b" } },
    };
    const got = try versions.settleUnavailable(&h.ctx, "", &.{.{ .subdir = "linux-aarch64", .why = "a" }}, &extras, &extra_tcs, &vs);
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("linux-aarch64", got[0].subdir);
    try t.expectEqualStrings("a", got[0].why);
    try t.expectEqualStrings("osx-arm64", got[1].subdir);
    try t.expectEqualStrings("Mojo 1.2.0: c", got[1].why);
    try t.expectEqual(@as(usize, 0), extras.items.len);
    try t.expectEqual(@as(usize, 0), extra_tcs.items.len);
    try t.expectEqual(@as(usize, 1), vs.blocks.len);
    try t.expectEqualStrings("linux-64", vs.blocks[0].subdir);
    try t.expectEqual(@as(usize, 1), vs.tcs.len);
    try t.expectEqualStrings("linux-64", vs.tcs[0].subdir);
    // The package at the root is shown as `.`.
    try t.expect(kit.contains(h.out.written(), ".: mopm cannot plan linux-aarch64: a."));
}

test "sync: a reason with characters a table line cannot carry (control bytes, bytes above ASCII) is written printable and escaped, and read back as written" {
    const h = try refusing(&.{.{ .subdir = "linux-aarch64", .code = 4, .stderr = "error: ex\\am\"p\x1bl\xc3\xa9/crypto is not in mopm.lock for linux-aarch64\r\n" }});
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    const lock = h.read(base.lock_path);
    try t.expect(kit.contains(lock, "UNAVAILABLE = {\n    \"linux-aarch64\": \"ex\\\\am\\\"p?l??/crypto is not in mopm.lock for linux-aarch64\",\n}\n"));
    var d = Diag.init(h.a());
    const back = try lockm.parse(h.a(), "x", lock, &d);
    try t.expectEqual(@as(usize, 1), back.unavailable.len);
    try t.expectEqualStrings("ex\\am\"p?l??/crypto is not in mopm.lock for linux-aarch64", back.unavailable[0].why);
    try t.expectEqual(@as(u8, 0), h.run(&.{ "mojo", "check" }).code);
}

test "notInLock: mopm's line for a dependency missing from the lock of the subdir asked for, and nothing for any other line" {
    const sd = "linux-aarch64";
    try t.expectEqualStrings("example/crypto is not in mopm.lock for linux-aarch64", plan.notInLock("error: example/crypto is not in mopm.lock for linux-aarch64\n", sd).?);
    // Without mopm's prefix, among other lines, with the spaces and carriage return of a line around it.
    try t.expectEqualStrings("tls is not in mopm.lock for linux-aarch64", plan.notInLock("note: first\n  tls is not in mopm.lock for linux-aarch64 \r\nlast", sd).?);
    for ([_][]const u8{
        "",
        "error: example/crypto is not in mopm.lock for osx-arm64",
        "error: example/crypto is not in mopm.lock for linux-aarch64x",
        "error: example/crypto is not in mopm.lock for xlinux-aarch64",
        "error:  is not in mopm.lock for linux-aarch64",
        "error: two words is not in mopm.lock for linux-aarch64",
        "error: mopm has no pinned toolchain for mojo 1.0.0 on linux-aarch64",
        "linux-aarch64",
    }) |text| {
        if (plan.notInLock(text, sd)) |got| std.debug.panic("`{s}` was read as the refusal `{s}`", .{ text, got });
    }
}

test "notInLock: mopm's line for a path dependency whose registry dependency the lock does not lock for the subdir asked for, and nothing for any other line" {
    const sd = "linux-aarch64";
    try t.expectEqualStrings("example/objects needs example/crypto, which mopm.lock does not lock for linux-aarch64", plan.notInLock(dep_not_locked_aarch64, sd).?);
    // Without mopm's prefix, among other lines, with the spaces and carriage return of a line around it.
    try t.expectEqualStrings("objects needs crypto, which mopm.lock does not lock for linux-aarch64", plan.notInLock("note: first\n  objects needs crypto, which mopm.lock does not lock for linux-aarch64 \r\nlast", sd).?);
    for ([_][]const u8{
        "error: example/objects needs example/crypto, which mopm.lock does not lock for osx-arm64",
        "error: example/objects needs example/crypto, which mopm.lock does not lock for linux-aarch64x",
        "error: example/objects needs example/crypto, which mopm.lock does not lock for xlinux-aarch64",
        "error: example/objects needs example/crypto, which mopm.lock does not lock for ",
        "error:  needs example/crypto, which mopm.lock does not lock for linux-aarch64",
        "error: example/objects needs , which mopm.lock does not lock for linux-aarch64",
        "error: example/objects needs example/crypto which mopm.lock does not lock for linux-aarch64",
        "error: example/objects example/crypto, which mopm.lock does not lock for linux-aarch64",
        "error: , which mopm.lock does not lock for linux-aarch64",
        "error: two words needs example/crypto, which mopm.lock does not lock for linux-aarch64",
        "error: example/objects needs two words, which mopm.lock does not lock for linux-aarch64",
        "error: example/objects needs a needs b, which mopm.lock does not lock for linux-aarch64",
        "error: mopm.lock has no system library libssl for linux-aarch64; run 'mopm lock'",
    }) |text| {
        if (plan.notInLock(text, sd)) |got| std.debug.panic("`{s}` was read as the refusal `{s}`", .{ text, got });
    }
}

test "lock: UNAVAILABLE renders after the graphs, escaped, parses back, and a table without it renders and parses as before" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = lockm.Lock{
        .schema = 1,
        .mopm_version = "0.0.1",
        .mopm_origin = "builtin",
        .mojo = "1.0.0",
        .closure_sha256 = "a" ** 64,
        .manifests = &.{},
        .graph_json = "{\n  \"unit_graph\": 1\n}\n",
        .extra = &.{.{ .subdir = "osx-arm64", .graph_json = "{\"b\": 2}\n" }},
    };
    const text = try lockm.render(a, plain);
    try t.expect(!kit.contains(text, "UNAVAILABLE"));
    var d = Diag.init(a);
    try t.expectEqual(@as(usize, 0), (try lockm.parse(a, "x", text, &d)).unavailable.len);
    var with = plain;
    with.unavailable = &.{.{ .subdir = "linux-aarch64", .why = "a \"quoted\" \\ reason" }};
    const text2 = try lockm.render(a, with);
    // The table without the key is the start of the table with it, byte for byte.
    try t.expect(std.mem.startsWith(u8, text2, text));
    try t.expectEqualStrings("UNAVAILABLE = {\n    \"linux-aarch64\": \"a \\\"quoted\\\" \\\\ reason\",\n}\n", text2[text.len..]);
    const back = try lockm.parse(a, "x", text2, &d);
    try t.expectEqual(@as(usize, 1), back.unavailable.len);
    try t.expectEqualStrings("linux-aarch64", back.unavailable[0].subdir);
    try t.expectEqualStrings("a \"quoted\" \\ reason", back.unavailable[0].why);
    try t.expectEqual(@as(usize, 1), back.extra.len);
    try t.expectEqualStrings(text2, try lockm.render(a, back));
    // With an allocation failing anywhere, the table is read or refused.
    try kit.sweepRefusalLast(lockm.parse, .{ "x", text2 });
}

test "lock: an UNAVAILABLE line that is not what sync writes, and a table that is not closed, are refused naming the line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = try lockm.render(a, .{ .schema = 1, .mopm_version = "0.0.1", .mopm_origin = "builtin", .mojo = "1.0.0", .closure_sha256 = "a" ** 64, .manifests = &.{}, .graph_json = "{}\n" });
    for ([_][]const u8{
        "  \"linux-aarch64\": \"why\",",
        "    \"linux-aarch64\": \"why\"",
        "    \"linux-aarch64\": why,",
        "    \"linux-aarch64\",",
        "    \"linux-aarch64\": \",",
        "    \"linux-aarch64\": \"a \" quote\",",
        "    \"linux-aarch64\": \"a \\n escape\",",
        "    \"linux-aarch64\": \"a trailing \\\",",
    }) |row| {
        var d = Diag.init(a);
        const text = try std.fmt.allocPrint(a, "{s}UNAVAILABLE = {{\n{s}\n}}\n", .{ head, row });
        try t.expectError(error.Invalid, lockm.parse(a, "x", text, &d));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "x: cannot read the UNAVAILABLE line {s}", .{row}), d.msgs.items[0]);
    }
    var d = Diag.init(a);
    try t.expectError(error.Invalid, lockm.parse(a, "x", try std.fmt.allocPrint(a, "{s}UNAVAILABLE = {{\n    \"osx-arm64\": \"why\",\n", .{head}), &d));
    try t.expectEqualStrings("x: the UNAVAILABLE table is not closed", d.msgs.items[0]);
    // The file ends on a row, without a newline.
    var d2 = Diag.init(a);
    try t.expectError(error.Invalid, lockm.parse(a, "x", try std.fmt.allocPrint(a, "{s}UNAVAILABLE = {{\n    \"osx-arm64\": \"why\",", .{head}), &d2));
    try t.expectEqual(@as(usize, 1), d2.msgs.items.len);
    try t.expectEqualStrings("x: the UNAVAILABLE table is not closed", d2.msgs.items[0]);
}

test "check: an UNAVAILABLE entry for a subdir sync does not ask for, twice, without a reason, or for a subdir the table has a graph of, is stale" {
    const cases = [_]struct { from: []const u8, to: []const u8, says: []const u8 }{
        .{ .from = "    \"linux-aarch64\": \"", .to = "    \"win-64\": \"", .says = "UNAVAILABLE names win-64, which is not a subdir sync asks mopm for with --subdir (linux-aarch64, osx-arm64)" },
        .{ .from = "    \"linux-aarch64\": \"", .to = "    \"linux-64\": \"", .says = "UNAVAILABLE names linux-64, which is not a subdir sync asks mopm for with --subdir" },
        .{ .from = "    \"linux-aarch64\": \"example/crypto is not in mopm.lock for linux-aarch64\",\n", .to = "    \"linux-aarch64\": \"x\",\n    \"linux-aarch64\": \"y\",\n", .says = "UNAVAILABLE names linux-aarch64 twice" },
        .{ .from = "\"example/crypto is not in mopm.lock for linux-aarch64\"", .to = "\"\"", .says = "UNAVAILABLE gives no reason for linux-aarch64" },
        .{ .from = "    \"linux-aarch64\": \"", .to = "    \"osx-arm64\": \"", .says = "UNAVAILABLE names osx-arm64, and the table holds a graph of it" },
    };
    for (cases) |c| {
        const h = try refusing(&.{.{ .subdir = "linux-aarch64", .code = 4, .stderr = not_in_lock_aarch64 }});
        defer h.destroy();
        try t.expectEqual(@as(u8, 0), h.run(&.{ "mojo", "sync", "--buck2", "./buck2" }).code);
        const lock = h.read(base.lock_path);
        try t.expect(kit.contains(lock, c.from));
        try h.put(base.lock_path, try std.mem.replaceOwned(u8, h.a(), lock, c.from, c.to));
        const r = h.run(&.{ "mojo", "check" });
        try t.expectEqual(@as(u8, 1), r.code);
        if (!kit.contains(r.err, c.says)) std.debug.panic("check did not say `{s}`; it said:\n{s}", .{ c.says, r.err });
    }
}

test "check: a table with UNAVAILABLE wants the glue that passes it, and a table without it the glue it always had" {
    const h = try refusing(&.{.{ .subdir = "linux-aarch64", .code = 4, .stderr = not_in_lock_aarch64 }});
    defer h.destroy();
    try t.expectEqual(@as(u8, 0), h.run(&.{ "mojo", "sync", "--buck2", "./buck2" }).code);
    try h.put("pkgs/base/buildrules.mojo.bzl", contract.mojo_bzl_text_graphs);
    const r = h.run(&.{ "mojo", "check" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(kit.contains(r.err, "buildrules.mojo.bzl is not what sync writes"));
    // The glue of every table without UNAVAILABLE is the one it was before the key existed.
    try t.expectEqualStrings(contract.mojo_bzl_text, contract.mojoBzlFor(false, false, false));
    try t.expectEqualStrings(contract.mojo_bzl_text_graphs, contract.mojoBzlFor(true, false, false));
    try t.expectEqualStrings(contract.mojo_bzl_text_mojos, contract.mojoBzlFor(false, true, false));
    try t.expectEqualStrings(contract.mojo_bzl_text_graphs_mojos, contract.mojoBzlFor(true, true, false));
    try t.expectEqualStrings(glue_graphs_unavailable, contract.mojoBzlFor(true, false, true));
}
