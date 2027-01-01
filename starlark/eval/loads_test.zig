//! `load` (module.zig, loader.zig): the host's loader reads each file the module strings name, and nothing else; the session evaluates
//! each module once and freezes it; `load` binds the names it exports; each way a load fails, with upstream's message; the edges the
//! session writes down for the loads that ran (`Session.loads`); and the injected globals of each type of file.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const eval = kit.eval;

const lib =
    \\count = [0]
    \\def bump():
    \\    return 1
    \\_private = 1
    \\exported_value = 42
;

fn ran(src: []const u8, o: kit.Options) !struct { arena: std.heap.ArenaAllocator, r: kit.Ran } {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    errdefer arena.deinit();
    const r = try kit.run(arena.allocator(), src, o);
    return .{ .arena = arena, .r = r };
}

test "load binds the names a module exports, under the same name or an alias" {
    try kit.expectRunsWith(
        \\load("lib.star", "exported_value", other = "bump")
        \\assert_eq(exported_value, 42)
        \\assert_eq(other(), 1)
    , .{ .modules = &.{.{ "lib.star", lib }} });
    try kit.expectErrorWith(
        \\load("lib.star", other = "bump")
        \\bump()
    , "Variable `bump` not found", .{ .modules = &.{.{ "lib.star", lib }} });
}

test "diamond: a module two modules load is read and evaluated once, and both get the same value" {
    var x = try ran(
        \\load("a.star", "a")
        \\load("b.star", "b")
        \\assert_eq(a, b)
        \\assert_eq(a, ["shared"])
    , .{ .modules = &.{
        .{ "a.star", "load('shared.star', 'v')\na = v" },
        .{ "b.star", "load('shared.star', 'v')\nb = v" },
        .{ "shared.star", "print('shared runs')\nv = ['shared']" },
    } });
    defer x.arena.deinit();
    try t.expectEqual(@as(?kit.eval.interp.Error, null), x.r.err);
    try t.expectEqualStrings("shared runs\n", x.r.out);
    try expectRead(&.{ "a.star", "shared.star", "b.star" }, x.r.read);
}

fn expectRead(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "the loader is asked for exactly the files the module strings name, resolved against the loading file, and for no other" {
    var x = try ran(
        \\load("pkg/a.bzl", "a")
        \\load("@other//lib:b.bzl", "b")
        \\assert_eq(a + b, "abcd")
    , .{ .modules = &.{
        .{ "pkg/a.bzl", "load(':c.bzl', 'c')\na = 'a' + c" },
        .{ "pkg/c.bzl", "c = 'b'" },
        .{ "other//lib/b.bzl", "load('//:d.bzl', 'd')\nb = 'c' + d" },
        .{ "other//d.bzl", "d = 'd'" },
        .{ "unasked.bzl", "fail('never read')" },
    } });
    defer x.arena.deinit();
    try t.expectEqual(@as(?kit.eval.interp.Error, null), x.r.err);
    try expectRead(&.{ "pkg/a.bzl", "pkg/c.bzl", "other//lib/b.bzl", "other//d.bzl" }, x.r.read);
}

test "a value loaded from a module is frozen: the loading module cannot change it" {
    try kit.expectErrorWith("load('lib.star', 'count')\ncount.append(1)", "cannot append to frozen list", .{ .modules = &.{.{ "lib.star", lib }} });
    try kit.expectErrorWith("load('lib.star', 'count')\ncount[0] = 1", "cannot assign to element of frozen list", .{ .modules = &.{.{ "lib.star", lib }} });
}

test "a name starting with an underscore is not loadable, under any alias" {
    const modules: kit.Options = .{ .modules = &.{.{ "lib.star", lib }} };
    try kit.expectErrorWith("load('lib.star', '_private')", "Cannot import private symbol `_private`", modules);
    try kit.expectErrorWith("load('lib.star', public = '_private')", "Cannot import private symbol `_private`", modules);
    try kit.expectErrorWith("load('lib.star', '_nowhere')", "Cannot import private symbol `_nowhere`", modules);
}

test "a cycle of loads is refused, the cycle written in the order of the loads and shown at the load that closes it" {
    var x = try ran("load('a.star', 'a')", .{ .modules = &.{
        .{ "a.star", "load('b.star', 'b')\na = 1" },
        .{ "b.star", "load('a.star', 'a')\nb = 1" },
    } });
    defer x.arena.deinit();
    try t.expectEqualStrings("load cycle: a.star -> b.star -> a.star", x.r.message);
    try t.expectEqualStrings(
        \\error: load cycle: a.star -> b.star -> a.star
        \\ --> b.star:1:1
        \\  |
        \\1 | load('a.star', 'a')
        \\  | ^^^^^^^^^^^^^^^^^^^
        \\
    , x.r.rendered);
    try kit.expectErrorWith("load('main.star', 'x')", "load cycle: main.star -> main.star", .{ .modules = &.{} });
    try kit.expectErrorWith("load('a.star', 'a')", "load cycle: main.star -> a.star -> main.star", .{ .modules = &.{.{ "a.star", "load('main.star', 'x')" }} });
}

test "a name the module does not define is not found, naming the module and the name, with the closest exported name when one is near" {
    const modules: kit.Options = .{ .modules = &.{.{ "lib.star", lib }} };
    try kit.expectErrorWith("load('lib.star', 'bumpp')", "load: name bumpp not found in module lib.star (did you mean bump?)", modules);
    try kit.expectErrorWith("load('lib.star', 'nothing_like_it')", "load: name nothing_like_it not found in module lib.star", modules);
    try kit.expectErrorWith("load('lib.star', 'never')", "load: name never not found in module lib.star", .{ .modules = &.{.{ "lib.star", "if False:\n    never = 1" }} });
}

fn expectRendered(src: []const u8, modules: []const [2][]const u8, want: []const u8) !void {
    var x = try ran(src, .{ .modules = modules });
    defer x.arena.deinit();
    try t.expectEqualStrings(want, x.r.rendered);
}

test "an error of a name is shown at the name, alias and all, in the loading file" {
    const modules = &[_][2][]const u8{ .{ "lib.star", "x = 1\n_p = 2" }, .{ "re.star", "load('lib.star', 'x')" } };
    try expectRendered("x = 1\nload('lib.star', 'x', y = 'zzz')", modules,
        \\error: load: name zzz not found in module lib.star
        \\ --> main.star:2:23
        \\  |
        \\2 | load('lib.star', 'x', y = 'zzz')
        \\  |                       ^^^^^^^^^
        \\
    );
    try expectRendered("load('lib.star', 'zz')", modules,
        \\error: load: name zz not found in module lib.star
        \\ --> main.star:1:18
        \\  |
        \\1 | load('lib.star', 'zz')
        \\  |                  ^^^^
        \\
    );
    try expectRendered("load('lib.star', '_p')", modules,
        \\error: Cannot import private symbol `_p`
        \\ --> main.star:1:18
        \\  |
        \\1 | load('lib.star', '_p')
        \\  |                  ^^^^
        \\
    );
    try expectRendered("load('re.star', 'x')", modules,
        \\error: Module symbol `x` is not exported
        \\ --> main.star:1:17
        \\  |
        \\1 | load('re.star', 'x')
        \\  |                 ^^^
        \\
    );
}

test "a name a module only loaded is not exported unless the dialect re-exports loads; one it also assigns is" {
    const modules = &[_][2][]const u8{
        .{ "lib.star", lib },
        .{ "middle.star", "load('lib.star', 'exported_value', 'bump')\nown = 1\nbump = 2" },
    };
    try kit.expectErrorWith("load('middle.star', 'exported_value')", "Module symbol `exported_value` is not exported", .{ .modules = modules });
    try kit.expectRunsWith("load('middle.star', 'bump', 'own')\nassert_eq(bump, 2)", .{ .modules = modules });
    var d = kit.Dialect.bzl;
    d.enable_load_reexport = true;
    try kit.expectRunsWith("load('middle.star', 'exported_value')\nassert_eq(exported_value, 42)", .{ .modules = modules, .dialect = d });
}

test "a name loaded twice, or loaded and assigned, is bound by the later statement, as upstream allows" {
    const modules = &[_][2][]const u8{ .{ "one.star", "v = 1" }, .{ "two.star", "v = 2" } };
    try kit.expectRunsWith("load('one.star', 'v')\nload('two.star', 'v')\nassert_eq(v, 2)", .{ .modules = modules });
    try kit.expectRunsWith("load('one.star', 'v', 'v')\nassert_eq(v, 1)", .{ .modules = modules });
    try kit.expectRunsWith("load('one.star', 'v')\nv = 3\nassert_eq(v, 3)", .{ .modules = modules });
}

test "load is a top-level statement, and a name it binds is unbound before it runs" {
    const modules: kit.Options = .{ .modules = &.{.{ "lib.star", lib }} };
    try kit.expectErrorWith("def f():\n    load('lib.star', 'bump')", "`load` must only occur at the top of a module", modules);
    try kit.expectErrorWith("if True:\n    load('lib.star', 'bump')", "`load` must only occur at the top of a module", modules);
    try kit.expectErrorWith("bump()\nload('lib.star', 'bump')", "global variable bump referenced before assignment", modules);
}

test "a module string Buck2 refuses is refused with its message" {
    const modules: kit.Options = .{ .modules = &.{} };
    try kit.expectErrorWith("load('//pkg:', 'x')", "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`, but got an empty filename. Got `//pkg:`", modules);
    try kit.expectErrorWith("load('cell//pkg:a.bzl', 'x')", "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`. Got `cell//pkg:a.bzl`", modules);
    try kit.expectErrorWith("load('../a.bzl', 'x')", "Invalid path `../a.bzl` for file relative import path. Should be a forward relative path.", modules);
}

test "a module that is not there, and a session with no loader, fail" {
    try kit.expectErrorWith("load('missing.star', 'x')", "cannot load missing.star: file missing.star not found", .{ .modules = &.{} });
    try kit.expectErrorWith("load('//pkg:missing.bzl', 'x')", "cannot load //pkg:missing.bzl: file pkg/missing.bzl not found", .{ .modules = &.{} });
    try kit.expectError("load('lib.star', 'x')", "cannot load lib.star: this evaluation loads no modules");
}

test "an error in a loaded module is the error of the load, shown where it is in that module" {
    try kit.expectErrorWith("load('bad.star', 'x')", "floored division by zero", .{ .modules = &.{.{ "bad.star", "x = 1 // 0" }} });
    try kit.expectErrorWith("load('bad.star', 'x')", "Variable `nowhere` not found", .{ .modules = &.{.{ "bad.star", "x = nowhere" }} });
    var x = try ran("load('bad.star', 'x')", .{ .modules = &.{.{ "bad.star", "x = 1\nx = 1 // 0" }} });
    defer x.arena.deinit();
    try t.expectEqualStrings(
        \\error: floored division by zero
        \\ --> bad.star:2:5
        \\  |
        \\2 | x = 1 // 0
        \\  |     ^^^^^^
        \\
    , x.r.rendered);
}

test "a module whose evaluation failed is not kept: a later run that loads it evaluates it again" {
    var modules: Table = .{ .files = &.{.{ "bad.star", "print('runs')\nx = 1 // 0" }} };
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .kinds = kit.bzlKinds(eval.builtins.universe), .loader = modules.loader(), .out = &out.writer });
    defer session.deinit();
    try t.expectError(error.Starlark, session.run(.{ .path = "one.star", .text = "load('bad.star', 'x')" }));
    try t.expectError(error.Starlark, session.run(.{ .path = "two.star", .text = "load('bad.star', 'x')" }));
    try t.expectEqualStrings("floored division by zero", session.failure().message);
    try t.expectEqualStrings("runs\nruns\n", out.written());
}

/// A loader over a table, for a session made here.
const Table = struct {
    files: []const [2][]const u8,

    fn loader(self: *Table) eval.loader.Loader {
        return .{ .ctx = self, .read = read };
    }

    fn read(ctx: *anyopaque, arena: std.mem.Allocator, path: eval.loader.Path) std.mem.Allocator.Error!?eval.loader.File {
        const self: *Table = @ptrCast(@alignCast(ctx));
        const key = try std.fmt.allocPrint(arena, "{f}", .{path});
        for (self.files) |f| if (std.mem.eql(u8, f[0], key)) return .{ .text = f[1] };
        return null;
    }
};

test "a module the session ran is the module a later load of its place gets" {
    var modules: Table = .{ .files = &.{} };
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .kinds = kit.bzlKinds(eval.builtins.universe), .loader = modules.loader() });
    defer session.deinit();
    _ = try session.run(.{ .path = "lib.bzl", .at = .{ .cell = "c", .path = "lib.bzl" }, .text = "v = 7" });
    const m = try session.run(.{ .path = "main.bzl", .at = .{ .cell = "c", .path = "main.bzl" }, .text = "load(':lib.bzl', 'v')\nw = v" });
    try t.expectEqual(@as(i64, 7), m.symbol("w").exported.int.small);
}

test "a run of a place the session holds gets the module it holds, and does not evaluate it again" {
    var modules: Table = .{ .files = &.{} };
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .kinds = kit.bzlKinds(eval.builtins.universe), .loader = modules.loader(), .out = &out.writer });
    defer session.deinit();
    const first = try session.run(.{ .path = "lib.bzl", .text = "print('once')\nv = 1" });
    const again = try session.run(.{ .path = "lib.bzl", .text = "v = 1 // 0" });
    try t.expectEqual(first, again);
    const m = try session.run(.{ .path = "main.bzl", .text = "load('lib.bzl', 'v')\nw = v" });
    try t.expectEqual(@as(i64, 1), m.symbol("w").exported.int.small);
    try t.expectEqualStrings("once\n", out.written());
}

test "a chain of loads nested deeper than the depth limit is refused at the load past it" {
    const modules = &[_][2][]const u8{ .{ "a.star", "load('b.star', 'b')\na = b" }, .{ "b.star", "load('c.star', 'c')\nb = c" }, .{ "c.star", "c = 1" } };
    try kit.expectRunsWith("load('a.star', 'a')", .{ .modules = modules, .limits = .{ .max_depth = 3 } });
    var x = try ran("load('a.star', 'a')", .{ .modules = modules, .limits = .{ .max_depth = 2 } });
    defer x.arena.deinit();
    try t.expectEqualStrings(
        \\error: load: more than 2 nested loads
        \\ --> b.star:1:1
        \\  |
        \\1 | load('c.star', 'c')
        \\  | ^^^^^^^^^^^^^^^^^^^
        \\
    , x.r.rendered);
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

test "what a module has under a name: exported, private (an underscore, or only loaded) or missing" {
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .kinds = kit.bzlKinds(eval.builtins.universe) });
    defer session.deinit();
    const m = try session.run(.{ .path = "lib.star", .text = lib });
    try t.expect(m.symbol("") == .missing);
    try t.expect(m.symbol("nowhere") == .missing);
    try t.expect(m.symbol("_private") == .private);
    try t.expectEqual(@as(i64, 42), m.symbol("exported_value").exported.int.small);
}

test "a step limit set before a load counts the loaded module's top-level statements too" {
    const modules = &[_][2][]const u8{.{ "m.star", "a = 1\nb = 2\nc = 3" }};
    var whole = try ran("load('m.star', 'a')", .{ .modules = modules });
    defer whole.arena.deinit();
    try t.expectEqual(@as(?kit.eval.interp.Error, null), whole.r.err);
    try t.expectEqual(@as(u64, 4), whole.r.steps);
    try kit.expectRunsWith("load('m.star', 'a')", .{ .modules = modules, .limits = .{ .max_steps = 4 } });
    var x = try ran("load('m.star', 'a')", .{ .modules = modules, .limits = .{ .max_steps = 3 } });
    defer x.arena.deinit();
    try t.expectEqual(@as(?kit.eval.interp.Error, error.StepLimit), x.r.err);
    try t.expectEqualStrings("error: evaluation stopped: the step limit (3) was exceeded\n", x.r.rendered);
}

const injected: eval.value.Builtin = .{ .name = "injected", .call = injectedFn };

fn injectedFn(_: *eval.interp.Eval, _: ?eval.value.Value, _: eval.value.Args) eval.interp.Error!eval.value.Value {
    return eval.value.Value.of(7);
}

/// The kinds of the injection tests: `injected` and `package_name` in `.bzl` files, `package_name` alone in `BUCK` and `PACKAGE` files.
fn injectedKinds(a: std.mem.Allocator) !eval.loader.Kinds {
    const package_name: eval.resolve.Predeclared = .{ .names = &.{"package_name"}, .values = &.{eval.value.Value.of(1)} };
    const both: eval.resolve.Predeclared = .{ .names = &.{ "injected", "package_name" }, .values = &.{ .{ .builtin = &injected }, eval.value.Value.of(1) } };
    const bzl = try kit.predeclared(a, both);
    const buck = try kit.predeclared(a, package_name);
    return .{
        .bzl = .{ .dialect = kit.Dialect.bzl, .predeclared = bzl },
        .buck = .{ .dialect = kit.Dialect.buck, .predeclared = buck },
        .package = .{ .dialect = kit.Dialect.buck, .predeclared = buck },
    };
}

test "the host's injected globals: visible in each type of file its table gives them to, absent from the others" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const kinds = try injectedKinds(arena.allocator());
    const modules = &[_][2][]const u8{.{ "defs.bzl", "seven = injected()\none = package_name" }};
    try kit.expectRunsWith("assert_eq(injected(), 7)", .{ .kinds = kinds });
    try kit.expectRunsWith("load('defs.bzl', 'seven', 'one')\nassert_eq(seven + one, 8)\nassert_eq(package_name, 1)", .{ .kinds = kinds, .modules = modules, .file_type = .buck });
    try kit.expectErrorWith("injected()", "Variable `injected` not found", .{ .kinds = kinds, .file_type = .buck });
    try kit.expectErrorWith("injected()", "Variable `injected` not found", .{ .kinds = kinds, .file_type = .package });
    // A BUCK file is in the buck dialect: no `def`.
    try kit.expectErrorWith("def f():\n    pass", "`def` is not allowed in this dialect", .{ .kinds = kinds, .file_type = .buck });
}

test "a name a file defines or loads shadows an injected global of the same name, silently, as upstream resolves it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const kinds = try injectedKinds(arena.allocator());
    try kit.expectRunsWith("injected = 'mine'\nassert_eq(injected, 'mine')", .{ .kinds = kinds });
    try kit.expectRunsWith("load('lib.star', injected = 'exported_value')\nassert_eq(injected, 42)", .{ .kinds = kinds, .modules = &.{.{ "lib.star", lib }} });
    try kit.expectErrorWith("x = injected\ninjected = 1", "global variable injected referenced before assignment", .{ .kinds = kinds });
}

fn expectLoads(want: []const [2][]const u8, got: []const [2][]const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqualStrings(w[0], g[0]);
        try t.expectEqualStrings(w[1], g[1]);
    }
}

test "loads: a module two modules load gives each of them its edge, and a load of a module held before is recorded too" {
    var x = try ran(
        \\load("a.star", "a")
        \\load("b.star", "b")
        \\load("shared.star", "v")
        \\load("a.star", again = "a")
    , .{ .modules = &.{
        .{ "a.star", "load('shared.star', 'v')\na = v" },
        .{ "b.star", "load('shared.star', 'v')\nb = v" },
        .{ "shared.star", "v = 1" },
    } });
    defer x.arena.deinit();
    try t.expectEqual(@as(?kit.eval.interp.Error, null), x.r.err);
    try expectLoads(&.{
        .{ "main.star", "a.star" },
        .{ "a.star", "shared.star" },
        .{ "main.star", "b.star" },
        .{ "b.star", "shared.star" },
        .{ "main.star", "shared.star" },
        .{ "main.star", "a.star" },
    }, x.r.loads);
    // Only the loader's files were read: a hit of the table of modules asks it for nothing.
    try expectRead(&.{ "a.star", "shared.star", "b.star" }, x.r.read);
}

test "loads: nested loads are written in the order the load statements ran, a module's own loads after the edge that names it" {
    var x = try ran(
        \\load("pkg/a.bzl", "a")
        \\load("@other//lib:d.bzl", "d")
    , .{ .modules = &.{
        .{ "pkg/a.bzl", "load(':b.bzl', 'b')\nload('//top:c.bzl', 'c')\na = 1" },
        .{ "pkg/b.bzl", "load('//top:c.bzl', 'c')\nb = 1" },
        .{ "top/c.bzl", "c = 1" },
        .{ "other//lib/d.bzl", "d = 1" },
    } });
    defer x.arena.deinit();
    try t.expectEqual(@as(?kit.eval.interp.Error, null), x.r.err);
    try expectLoads(&.{
        .{ "main.star", "pkg/a.bzl" },
        .{ "pkg/a.bzl", "pkg/b.bzl" },
        .{ "pkg/b.bzl", "top/c.bzl" },
        .{ "pkg/a.bzl", "top/c.bzl" },
        .{ "main.star", "other//lib/d.bzl" },
    }, x.r.loads);
}

test "loads: a load that fails leaves no edge, and the edges of the loads before it stay" {
    const ok: [2][]const u8 = .{ "ok.star", "x = 1" };
    // The file is not there.
    var missing = try ran("load('ok.star', 'x')\nload('missing.star', 'y')", .{ .modules = &.{ok} });
    defer missing.arena.deinit();
    try t.expectEqualStrings("cannot load missing.star: file missing.star not found", missing.r.message);
    try expectLoads(&.{.{ "main.star", "ok.star" }}, missing.r.loads);
    // The module string is refused.
    var refused = try ran("load('ok.star', 'x')\nload('../a.bzl', 'y')", .{ .modules = &.{ok} });
    defer refused.arena.deinit();
    try expectLoads(&.{.{ "main.star", "ok.star" }}, refused.r.loads);
    // The session loads no modules.
    var none = try ran("load('ok.star', 'x')", .{});
    defer none.arena.deinit();
    try expectLoads(&.{}, none.r.loads);
    // The module's evaluation fails: its edge and the edges of the loads it made are taken back.
    var failing = try ran("load('ok.star', 'x')\nload('bad.star', 'y')", .{ .modules = &.{ ok, .{ "bad.star", "load('ok.star', 'x')\ny = 1 // 0" } } });
    defer failing.arena.deinit();
    try t.expectEqualStrings("floored division by zero", failing.r.message);
    try expectLoads(&.{.{ "main.star", "ok.star" }}, failing.r.loads);
    // A load of a module whose evaluation has not ended is a cycle.
    var cycle = try ran("load('a.star', 'a')", .{ .modules = &.{
        .{ "a.star", "load('b.star', 'b')\na = 1" },
        .{ "b.star", "load('a.star', 'a')\nb = 1" },
    } });
    defer cycle.arena.deinit();
    try expectLoads(&.{}, cycle.r.loads);
    // A load nested deeper than the limit.
    var deep = try ran("load('a.star', 'a')", .{ .limits = .{ .max_depth = 1 }, .modules = &.{
        .{ "a.star", "load('b.star', 'b')\na = 1" },
        .{ "b.star", "load('c.star', 'c')\nb = 1" },
        .{ "c.star", "c = 1" },
    } });
    defer deep.arena.deinit();
    try t.expectEqualStrings("load: more than 1 nested loads", deep.r.message);
    try expectLoads(&.{}, deep.r.loads);
}

test "loads: a name a load does not find leaves the edge, the module having loaded" {
    var x = try ran("load('lib.star', 'nothing_like_it')", .{ .modules = &.{.{ "lib.star", lib }} });
    defer x.arena.deinit();
    try t.expectEqualStrings("load: name nothing_like_it not found in module lib.star", x.r.message);
    try expectLoads(&.{.{ "main.star", "lib.star" }}, x.r.loads);
}

test "loads: a failed module is not kept, so a later run that loads it again records the edges of that run" {
    var modules: Table = .{ .files = &.{.{ "bad.star", "x = 1 // 0" }} };
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .kinds = kit.bzlKinds(eval.builtins.universe), .loader = modules.loader() });
    defer session.deinit();
    try t.expectError(error.Starlark, session.run(.{ .path = "one.star", .text = "load('bad.star', 'x')" }));
    try t.expectEqual(@as(usize, 0), session.loads.items.len);
    modules.files = &.{.{ "bad.star", "x = 1" }};
    _ = try session.run(.{ .path = "two.star", .text = "load('bad.star', 'x')" });
    try t.expectEqual(@as(usize, 1), session.loads.items.len);
    try t.expectEqualStrings("two.star", session.loads.items[0].from);
    try t.expectEqualStrings("bad.star", session.loads.items[0].to);
}

test "loads: a module the host names at another place is recorded under that place, whichever place the load named" {
    var x = try ran(
        \\load("@o//lib.star", x = "x")
        \\load("@o//lib.star", y = "x")
        \\load("@c//lib.star", z = "x")
    , .{ .places = &.{.{ "o//lib.star", "c//lib.star" }}, .modules = &.{.{ "c//lib.star", "x = 1" }} });
    defer x.arena.deinit();
    try t.expectEqual(@as(?kit.eval.interp.Error, null), x.r.err);
    try expectLoads(&.{
        .{ "main.star", "c//lib.star" },
        .{ "main.star", "c//lib.star" },
        .{ "main.star", "c//lib.star" },
    }, x.r.loads);
}

test "loads: a file the host runs in a place gives its loads from that place" {
    var modules: Table = .{ .files = &.{.{ "c//lib.bzl", "v = 7" }} };
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .kinds = kit.bzlKinds(eval.builtins.universe), .loader = modules.loader() });
    defer session.deinit();
    _ = try session.run(.{ .path = "main.bzl", .at = .{ .cell = "c", .path = "main.bzl" }, .text = "load(':lib.bzl', 'v')" });
    try t.expectEqual(@as(usize, 1), session.loads.items.len);
    try t.expectEqualStrings("c//main.bzl", session.loads.items[0].from);
    try t.expectEqualStrings("c//lib.bzl", session.loads.items[0].to);
}
