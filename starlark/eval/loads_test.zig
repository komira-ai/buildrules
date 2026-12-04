//! `load` (module.zig): the host's loader finds a module's source, the session evaluates each module once and keeps it, and `load` binds
//! the names it exports; and each way a load fails.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

const lib =
    \\count = [0]
    \\def bump():
    \\    return 1
    \\_private = 1
    \\exported_value = 42
;

test "load binds the names a module exports, under the same or another name" {
    try kit.expectRunsWith(
        \\load("lib.star", "exported_value", other = "bump")
        \\assert_eq(exported_value, 42)
        \\assert_eq(other(), 1)
    , .{ .modules = &.{.{ "lib.star", lib }} });
}

test "a module is evaluated once however many modules load it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try kit.run(arena.allocator(),
        \\load("a.star", "a")
        \\load("b.star", "b")
        \\assert_eq(a, b)
    , .{ .modules = &.{
        .{ "a.star", "load('shared.star', 'v')\na = v" },
        .{ "b.star", "load('shared.star', 'v')\nb = v" },
        .{ "shared.star", "print('shared runs')\nv = [1]" },
    } });
    try t.expectEqual(@as(?kit.eval.interp.Error, null), r.err);
    try t.expectEqualStrings("shared runs\n", r.out);
}

test "a name the module does not export: not found, with the closest exported name when one is near" {
    const modules: kit.Options = .{ .modules = &.{.{ "lib.star", lib }} };
    try kit.expectErrorWith("load('lib.star', 'bumpp')", "load: name bumpp not found in module lib.star (did you mean bump?)", modules);
    try kit.expectErrorWith("load('lib.star', 'nothing_like_it')", "load: name nothing_like_it not found in module lib.star", modules);
    try kit.expectErrorWith("load('lib.star', '_private')", "load: name _private not found in module lib.star", modules);
}

test "a loaded name is not exported again, unless the dialect re-exports loads" {
    const modules = &[_][2][]const u8{
        .{ "lib.star", lib },
        .{ "middle.star", "load('lib.star', 'exported_value')\nown = 1" },
    };
    try kit.expectErrorWith("load('middle.star', 'exported_value')", "load: name exported_value not found in module middle.star", .{ .modules = modules });
    var d = kit.Dialect.bzl;
    d.enable_load_reexport = true;
    try kit.expectRunsWith("load('middle.star', 'exported_value')\nassert_eq(exported_value, 42)", .{ .modules = modules, .dialect = d });
}

test "a module that is not there, a session with no loader, and a cycle of loads fail" {
    try kit.expectErrorWith("load('missing.star', 'x')", "cannot load missing.star: no such module", .{ .modules = &.{} });
    try kit.expectError("load('lib.star', 'x')", "cannot load lib.star: this evaluation loads no modules");
    try kit.expectErrorWith("load('a.star', 'a')", "cycle in the loads of module a.star", .{ .modules = &.{
        .{ "a.star", "load('b.star', 'b')\na = 1" },
        .{ "b.star", "load('a.star', 'a')\nb = 1" },
    } });
}

test "an error in a loaded module is the error of the load, shown where it is in that module" {
    try kit.expectErrorWith("load('bad.star', 'x')", "floored division by zero", .{ .modules = &.{.{ "bad.star", "x = 1 // 0" }} });
    try kit.expectErrorWith("load('bad.star', 'x')", "Variable `nowhere` not found", .{ .modules = &.{.{ "bad.star", "x = nowhere" }} });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try kit.run(arena.allocator(), "load('bad.star', 'x')", .{ .modules = &.{.{ "bad.star", "x = 1\nx = 1 // 0" }} });
    try t.expectEqualStrings(
        \\error: floored division by zero
        \\ --> bad.star:2:5
        \\  |
        \\2 | x = 1 // 0
        \\  |     ^^^^^^
        \\
    , r.rendered);
}

test "a module whose text is not UTF-8 is refused" {
    try kit.expectErrorWith("load('bin.star', 'x')", "bin.star is not UTF-8", .{ .modules = &.{.{ "bin.star", "x = '\xff'" }} });
}

test "a function loaded from a module reads that module's globals, not the loader's" {
    try kit.expectRunsWith(
        \\load("lib.star", "get")
        \\value = "mine"
        \\assert_eq(get(), "theirs")
    , .{ .modules = &.{.{ "lib.star", "value = 'theirs'\ndef get():\n    return value" }} });
}

test "a module exports no name that is empty or private" {
    var session: kit.eval.module.Session = undefined;
    session.init(t.allocator, .{ .dialect = kit.Dialect.bzl });
    defer session.deinit();
    const m = try session.run(.{ .path = "lib.star", .text = lib, .predeclared = kit.eval.builtins.universe });
    try t.expect(m.exported("") == null);
    try t.expect(m.exported("_private") == null);
    try t.expect(m.exported("exported_value") != null);
}

test "a limit reached while a loaded module runs stops the load" {
    const modules = &[_][2][]const u8{.{ "slow.star", "x = 0\nfor i in range(100):\n    x += i" }};
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try kit.run(arena.allocator(), "load('slow.star', 'x')", .{ .modules = modules, .limits = .{ .max_steps = 10 } });
    try t.expectEqual(@as(?kit.eval.interp.Error, error.StepLimit), r.err);
    try t.expectEqualStrings("error: evaluation stopped: the step limit (10) was exceeded\n", r.rendered);
}
