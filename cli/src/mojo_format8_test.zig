//! `buildrules mojo sync` and `check` of a unit graph of format 8, which has a `generate` unit for each library source a generator writes, and names
//! the units on the library that compiles their output (`generated`; mopm's spec/unit-graph.md, "Generated sources"). The fixtures are the graphs of
//! `mojo6.graph.json` (the package `example/base`, its lock `mojo6.mopm.lock`) for the manifest `mojo8.mopm.toml`, which adds `[generated.messages]`
//! (inputs `proto/*.proto`, the file `mojo8.base.proto`; out `src/base/messages`), one graph for each subdir. Their keys, key order and unit order are those mopm
//! 0.0.173 prints (examples/mojo/generator/buildrules.mojo.lock.bzl is its output); the `key` digests are made up, which the reader does not check. Every test is
//! named for the defect it catches.

const std = @import("std");
const ctxm = @import("ctx.zig");
const kit = @import("testkit.zig");
const lockm = @import("mojo_lock.zig");
const Diag = @import("diag.zig").Diag;
const base = @import("mojo_cmd_test.zig");
const t = std.testing;

const graph8 = @embedFile("fixture/mojo8.graph.json");
const graph8_aarch64 = @embedFile("fixture/mojo8.linux-aarch64.graph.json");
const graph8_osx = @embedFile("fixture/mojo8.osx-arm64.graph.json");
const manifest8 = @embedFile("fixture/mojo8.mopm.toml");
const proto8 = @embedFile("fixture/mojo8.base.proto");
const lock3 = @embedFile("fixture/mojo6.mopm.lock");

const lib_id = "example/base@0.1.0#mojo1.0.0/lib";
const test_id = "example/base@0.1.0#mojo1.0.0/test:tests/test_base.mojo";
const gen_id = "generate:example/base/messages";

const Env = struct {
    arena: std.heap.ArenaAllocator,
    fn init() Env {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
    }
    fn deinit(self: *Env) void {
        self.arena.deinit();
    }
    fn a(self: *Env) std.mem.Allocator {
        return self.arena.allocator();
    }
};

fn unitById(g: lockm.Graph, id: []const u8) !lockm.Unit {
    for (g.units) |u| if (std.mem.eql(u8, u.id, id)) return u;
    return error.TestNoSuchUnit;
}

fn expectMsg(d: *Diag, needle: []const u8) !void {
    for (d.msgs.items) |m| if (std.mem.indexOf(u8, m, needle) != null) return;
    std.debug.print("no message contains {s}; messages:\n", .{needle});
    for (d.msgs.items) |m| std.debug.print("  {s}\n", .{m});
    return error.TestExpectedMessage;
}

/// Each text is refused, the message holding the needle, and out of memory at any allocation is still a refusal.
fn expectRefused(a: std.mem.Allocator, text: []const u8, needle: []const u8) !void {
    var d = Diag.init(a);
    try t.expectError(error.Invalid, lockm.parseGraph(a, "g", text, &d));
    try expectMsg(&d, needle);
    const Call = struct {
        text: []const u8,
        pub fn call(self: @This(), x: std.mem.Allocator) !bool {
            var dd = Diag.init(x);
            _ = lockm.parseGraph(x, "g", self.text, &dd) catch return false;
            return true;
        }
    };
    try kit.sweepOomRefusal(Call{ .text = text });
}

// ---- the reader --------------------------------------------------------------------------------------------------------------

// Defect caught: a graph of format 8 refused as a format this buildrules does not read ("update buildrules"), so no package with a generated source syncs.
test "parseGraph: a graph of format 8 with a generate unit is read with no diagnostic, in every subdir" {
    var e = Env.init();
    defer e.deinit();
    const a = e.a();
    for ([_][]const u8{ graph8, graph8_aarch64, graph8_osx }) |text| {
        var d = Diag.init(a);
        const g = try lockm.parseGraph(a, "g", text, &d);
        try t.expectEqual(@as(usize, 0), d.count());
        try t.expect(kit.contains(text, "\"unit_graph\": 8,"));
        try t.expectEqual(@as(usize, 3), g.units.len);
        const gen = try unitById(g, gen_id);
        try t.expectEqualStrings("generate", gen.kind);
        try t.expectEqual(@as(usize, 1), gen.srcs.len);
        try t.expectEqualStrings("proto/base.proto", gen.srcs[0].path);
        const lib = try unitById(g, lib_id);
        try t.expectEqualStrings("lib", lib.kind);
        try t.expectEqual(@as(usize, 1), lib.generated.len);
        try t.expectEqualStrings(gen_id, lib.generated[0]);
        try t.expectEqual(@as(usize, 0), gen.generated.len);
        try t.expectEqual(@as(usize, 0), (try unitById(g, test_id)).generated.len);
    }
}

const head7 = "{\"unit_graph\": 7, \"toolchain\": {}, \"units\": [";
const head8 = "{\"unit_graph\": 8, \"toolchain\": {}, \"units\": [";
const lib_head = "{\"id\": \"" ++ lib_id ++ "\", \"package\": \"example/base\", \"import\": \"base\", \"kind\": \"lib\", \"root\": \"src/base\"";
const test_head = "{\"id\": \"" ++ test_id ++ "\", \"package\": \"example/base\", \"import\": \"base\", \"kind\": \"test\"";
const gen_unit = "{\"id\": \"" ++ gen_id ++ "\", \"package\": \"example/base\", \"import\": \"base\", \"kind\": \"generate\", \"generator\": \"g 1\", \"out\": \"src/base/messages\"}";

// Defect caught: a `generated` mopm would not print accepted, so the table holds a library whose compile names an output the rules are never asked for: in a graph
// older than format 8 (a buildrules that does not know the key would build the library without its generated source), as something other than a list of unit ids, or on
// a unit that is not a library (a test or program imports the library's .mojoc and compiles no generated source).
test "parseGraph: a `generated` mopm would not print is refused, one reason each" {
    var e = Env.init();
    defer e.deinit();
    const a = e.a();
    try expectRefused(a, head7 ++ lib_head ++ ", \"generated\": [\"" ++ gen_id ++ "\"]}, " ++ gen_unit ++ "]}", "g: " ++ lib_id ++ ": has `generated` in a graph of format 7; it is a format 8 key: run `buildrules mojo sync`");
    try expectRefused(a, head8 ++ lib_head ++ ", \"generated\": \"" ++ gen_id ++ "\"}, " ++ gen_unit ++ "]}", "g: " ++ lib_id ++ ": `generated` is not a list of unit ids");
    try expectRefused(a, head8 ++ lib_head ++ ", \"generated\": [5]}, " ++ gen_unit ++ "]}", "g: " ++ lib_id ++ ": `generated` is not a list of unit ids");
    try expectRefused(a, head8 ++ lib_head ++ "}, " ++ test_head ++ ", \"generated\": [\"" ++ gen_id ++ "\"]}, " ++ gen_unit ++ "]}", "g: " ++ test_id ++ ": `generated` is a key of a lib unit");
}

// Defect caught: a library whose `generated` names a unit the graph does not have, or a unit that is not a `generate` unit, accepted: the rules would pass the compile no
// output for it (or the output of no generator), and the build would only fail when `mopm unit build` refuses the library.
test "parseGraph: a `generated` naming a unit the graph does not have, or one that is not a generate unit, is refused, naming both" {
    var e = Env.init();
    defer e.deinit();
    const a = e.a();
    try expectRefused(a, head8 ++ lib_head ++ ", \"generated\": [\"generate:example/base/gone\"]}, " ++ gen_unit ++ "]}", "g: " ++ lib_id ++ " compiles the output of generate:example/base/gone, but the graph has no such generate unit");
    try expectRefused(a, head8 ++ lib_head ++ ", \"generated\": [\"" ++ test_id ++ "\"]}, " ++ test_head ++ "}]}", "g: " ++ lib_id ++ " compiles the output of " ++ test_id ++ ", which is a test unit, not a generate unit");
}

// Defect caught: a library with an empty `generated` (what a graph without the key says) refused, or a graph whose generate unit no library names refused.
test "parseGraph: an empty `generated` is what a graph without it says, in any format" {
    var e = Env.init();
    defer e.deinit();
    const a = e.a();
    for ([_][]const u8{ head7, head8 }) |head| {
        var d = Diag.init(a);
        const g = try lockm.parseGraph(a, "g", try std.mem.concat(a, u8, &.{ head, lib_head, ", \"generated\": []}]}" }), &d);
        try t.expectEqual(@as(usize, 0), d.count());
        try t.expectEqual(@as(usize, 1), g.units.len);
        try t.expectEqual(@as(usize, 0), g.units[0].generated.len);
    }
}

// ---- sync and check ------------------------------------------------------------------------------------------------------------

/// The package of `fresh` named `example/base` with `[generated.messages]` and its input, its lock made by mopm 0.0.113 (lock_version 3, the closure of every
/// subdir), and a mopm that prints the format 8 graph of the subdir it is asked for. The generated directory is not in the tree: it is no committed file.
fn withGenerated() !*kit.Harness {
    const h = try base.fresh();
    try h.put("pkgs/base/mopm.toml", manifest8);
    try h.put("pkgs/base/mopm.lock", lock3);
    try h.put("pkgs/base/proto/base.proto", proto8);
    base.plan_graph = graph8;
    base.plan_hook = &bySubdir;
    return h;
}

fn bySubdir(_: *ctxm.Ctx, spec: ctxm.Exec) ?ctxm.ExecResult {
    for (spec.argv, 0..) |x, i| {
        if (!std.mem.eql(u8, x, "--subdir") or i + 1 >= spec.argv.len) continue;
        const sd = spec.argv[i + 1];
        if (std.mem.eql(u8, sd, "linux-aarch64")) return .{ .code = 0, .stdout = graph8_aarch64 };
        if (std.mem.eql(u8, sd, "osx-arm64")) return .{ .code = 0, .stdout = graph8_osx };
        return .{ .code = 9 };
    }
    return null;
}

// Defect caught: a format 8 graph not written into the table verbatim (the generate unit or the library's `generated` dropped, or the format number rewritten), so
// the rules build the library without its generated source; or `check` refusing the table it wrote because the generated directory is not on disk.
test "sync: a package whose mopm prints format 8 gets the graph verbatim, the generate unit in it, and check passes with no generated file on disk" {
    const h = try withGenerated();
    defer h.destroy();
    const r = h.run(&.{ "mojo", "sync", "--buck2", "./buck2" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    const lock = h.read(base.lock_path);
    try t.expect(kit.contains(lock, "GRAPH_JSON = r'''" ++ graph8 ++ "'''\nGRAPH = json.decode(GRAPH_JSON)\n"));
    try t.expect(kit.contains(lock, "GRAPH_JSON_LINUX_AARCH64 = r'''" ++ graph8_aarch64 ++ "'''\n"));
    try t.expect(kit.contains(lock, "GRAPH_JSON_OSX_ARM64 = r'''" ++ graph8_osx ++ "'''\n"));
    try t.expect(kit.contains(lock, "      \"generated\": [\"" ++ gen_id ++ "\"],\n"));
    try t.expect(kit.contains(lock, "      \"kind\": \"generate\",\n"));
    const c = h.run(&.{ "mojo", "check" });
    try t.expectEqualStrings("", c.err);
    try t.expectEqual(@as(u8, 0), c.code);
}

// Defect caught: an input of a generator edited after the sync and `check` green, so the committed table names inputs the tree no longer has and the library's key
// is stale; or an input that is gone not reported.
test "check: an input of a generate unit edited or deleted since the sync is stale, naming the file and the unit" {
    const h = try withGenerated();
    defer h.destroy();
    try t.expectEqual(@as(u8, 0), h.run(&.{ "mojo", "sync", "--buck2", "./buck2" }).code);
    try h.put("pkgs/base/proto/base.proto", "syntax = \"proto3\";\nmessage Base { int32 n = 1; }\n");
    const edited = h.run(&.{ "mojo", "check" });
    try t.expectEqual(@as(u8, 1), edited.code);
    try t.expect(kit.contains(edited.err, "pkgs/base/proto/base.proto changed since `buildrules mojo sync` (the table has sha256 b9314f97a4a5fd69672bd37d2fadd8088b0ff68b94ebff3f16e0ce603523cc0e"));
    try h.tmp.dir.deleteFile("pkgs/base/proto/base.proto");
    const gone = h.run(&.{ "mojo", "check" });
    try t.expectEqual(@as(u8, 1), gone.code);
    try t.expect(kit.contains(gone.err, "pkgs/base/proto/base.proto (a source of " ++ gen_id ++ ") is gone"));
}
