//! `call_stack()` (call_stack.zig): the text of the calls being run, in Buck2's form, from a `.bzl` file loaded by `evalModules`
//! (modules_test.zig's `World`) and from a build file, compared whole; each file named from the root of the repository, in each kind of
//! cell; frames a builtin made; `strip_frames` and each refusal of it; the line of a call cut, and the blanks at its ends taken off, as
//! Buck2 does; the outermost frame left out when the host made it; every allocation refused in turn; and a writer out of room at each byte.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const kit = @import("modules_test.zig");
const repo_kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const call_stack = rule.call_stack;
const t = std.testing;

/// What the file `root//defs/x.bzl`, holding `src`, printed when loaded beside `files` and the external cell's `ext_files`, or `error:
/// <message>` when it failed.
fn run(a: Allocator, src: []const u8, files: []const [2][]const u8, ext_files: []const [2][]const u8) ![]const u8 {
    const first = [_][2][]const u8{.{ "defs/x.bzl", src }};
    const all = try std.mem.concat(a, [2][]const u8, &.{ &first, files });
    var w: kit.World = undefined;
    try w.init(a, all, ext_files);
    var printed: std.Io.Writer.Allocating = .init(a);
    var failure: rule.package.Failure = .{};
    var m = try w.load(t.allocator, &.{"root//defs/x.bzl"}, &printed.writer, null, &failure);
    defer m.deinit();
    return if (m.loaded[0].failure) |f| try std.fmt.allocPrint(a, "error: {s}", .{f.message}) else printed.written();
}

fn expectRun(want: []const u8, src: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try run(arena.allocator(), src, &.{}, &.{}));
}

const nested =
    \\def inner(*_):
    \\    return call_stack()
    \\
    \\def outer():
    \\    return inner()
    \\
    \\print(outer())
    \\print(call_stack())
    \\
;

test "call_stack: the calls being run, outermost first, each at the file and line of its call and named by its caller, the first by <module>" {
    try expectRun(
        \\Traceback (most recent call last):
        \\  * defs/x.bzl:7, in <module>
        \\      print(outer())
        \\  * defs/x.bzl:5, in outer
        \\      return inner()
        \\  * defs/x.bzl:2, in inner
        \\      return call_stack()
        \\
        \\Traceback (most recent call last):
        \\  * defs/x.bzl:8, in <module>
        \\      print(call_stack())
        \\
        \\
    , nested);
}

test "call_stack: a call a builtin made has no place and is named by the builtin, but a partial's is at the place in starlark-rust Buck2 prints; a lambda is named `lambda`" {
    try expectRun(
        \\Traceback (most recent call last):
        \\  * defs/x.bzl:4, in <module>
        \\      print(partial(inner)())
        \\  * starlark-rust/starlark/src/stdlib/partial.rs:231, in partial
        \\      <native>
        \\  * defs/x.bzl:2, in inner
        \\      return call_stack()
        \\
        \\Traceback (most recent call last):
        \\  * defs/x.bzl:5, in <module>
        \\      print(list(map(inner, [0]))[0])
        \\  File <builtin>, in map
        \\  * defs/x.bzl:2, in inner
        \\      return call_stack()
        \\
        \\Traceback (most recent call last):
        \\  * defs/x.bzl:6, in <module>
        \\      print((lambda: call_stack())())
        \\  * defs/x.bzl:6, in lambda
        \\      print((lambda: call_stack())())
        \\
        \\
    ,
        \\def inner(*_):
        \\    return call_stack()
        \\
        \\print(partial(inner)())
        \\print(list(map(inner, [0]))[0])
        \\print((lambda: call_stack())())
        \\
    );
}

test "call_stack: a file of another cell and of an external cell is named by its path from the root of the repository" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const via = "def via(f):\n    return f()\n";
    try t.expectEqualStrings(
        \\Traceback (most recent call last):
        \\  * defs/x.bzl:3, in <module>
        \\      print(other_via(lambda: ext_via(call_stack)))
        \\  * other/lib.bzl:2, in via
        \\      return f()
        \\  * defs/x.bzl:3, in lambda
        \\      print(other_via(lambda: ext_via(call_stack)))
        \\  * .external/ext/e.bzl:2, in via
        \\      return f()
        \\
        \\
    , try run(arena.allocator(),
        \\load("@other//:lib.bzl", other_via = "via")
        \\load("@ext//:e.bzl", ext_via = "via")
        \\print(other_via(lambda: ext_via(call_stack)))
        \\
    , &.{.{ "other/lib.bzl", via }}, &.{.{ "e.bzl", via }}));
}

test "call_stack: strip_frames takes frames off the innermost end, and taking them all off gives the empty text" {
    try expectRun(
        \\Traceback (most recent call last):
        \\  * defs/x.bzl:4, in <module>
        \\      print(f(1))
        \\
        \\Traceback (most recent call last):
        \\  * defs/x.bzl:5, in <module>
        \\      print(f(0))
        \\  * defs/x.bzl:2, in f
        \\      return call_stack(strip_frames = n)
        \\
        \\""
        \\""
        \\""
        \\
    ,
        \\def f(n):
        \\    return call_stack(strip_frames = n)
        \\
        \\print(f(1))
        \\print(f(0))
        \\print(repr(f(2)))
        \\print(repr(f(3)))
        \\print(repr(f(4294967295)))
        \\
    );
}

test "call_stack: strip_frames must be a named int from 0 to 2^32 - 1, Buck2's u32" {
    try expectRun("error: Type of parameter `strip_frames` doesn't match, expected `int` from 0 to 4294967295, actual `-1`", "call_stack(strip_frames = -1)\n");
    try expectRun("error: Type of parameter `strip_frames` doesn't match, expected `int` from 0 to 4294967295, actual `4294967296`", "call_stack(strip_frames = 4294967296)\n");
    try expectRun("error: Type of parameter `strip_frames` doesn't match, expected `int` from 0 to 4294967295, actual `\"1\"`", "call_stack(strip_frames = \"1\")\n");
    try expectRun("error: Type of parameter `strip_frames` doesn't match, expected `int` from 0 to 4294967295, actual `100000000000000000000`", "call_stack(strip_frames = 100000000000000000000)\n");
    try expectRun("error: call_stack: got 1 arguments, want at most 0", "call_stack(1)\n");
    try expectRun("error: call_stack: unexpected keyword argument \"strip\"", "call_stack(strip = 1)\n");
}

test "call_stack: the line of a call has the blanks at its ends taken off, and past 80 characters is cut to 77 and `...`" {
    // Lines of 80 and 81 characters, in ASCII and with two-byte characters, and blanks of Unicode at their ends.
    const eighty = "f()  # " ++ "a" ** 73;
    const eighty_one = eighty ++ "b";
    const wide = "f()  # " ++ "é" ** 73;
    const wide_one = wide ++ "é";
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try std.mem.concat(a, u8, &.{
        "def f():\n    print(call_stack(strip_frames = 1))\n",
        eighty,              "\n",
        eighty_one,          "\n",
        wide,                "\n",
        wide_one,            "\n",
        "f()  # \u{a0}\u{3000}\n",
    });
    const cut = "f()  # " ++ "a" ** 70 ++ "...";
    const wide_cut = "f()  # " ++ "é" ** 70 ++ "...";
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{
        "Traceback (most recent call last):\n  * defs/x.bzl:3, in <module>\n      ",     eighty,   "\n\n",
        "Traceback (most recent call last):\n  * defs/x.bzl:4, in <module>\n      ",     cut,      "\n\n",
        "Traceback (most recent call last):\n  * defs/x.bzl:5, in <module>\n      ",     wide,     "\n\n",
        "Traceback (most recent call last):\n  * defs/x.bzl:6, in <module>\n      ",     wide_cut, "\n\n",
        "Traceback (most recent call last):\n  * defs/x.bzl:7, in <module>\n      f()  #\n\n",
    }), try run(a, src, &.{}, &.{}));
}

test "call_stack: trim takes off every White_Space character of Unicode at both ends, and nothing else" {
    try t.expectEqualStrings("a \u{200b} b", call_stack.trim("\t\n\x0b\x0c\r \u{85}\u{a0}\u{1680}\u{2000}\u{2005}\u{200a}\u{2028}a \u{200b} b\u{2029}\u{202f}\u{205f}\u{3000}"));
    try t.expectEqualStrings("", call_stack.trim(" \u{3000} "));
    try t.expectEqualStrings("", call_stack.trim(""));
    try t.expectEqualStrings("\u{200b}", call_stack.trim("\u{200b}"));
}

test "call_stack: a build file's own call is named by the build file's path, and a macro's calls by the .bzl file's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{
        .{ "pkg/RULES", "load(\":defs.bzl\", \"macro\")\n\nprint(call_stack())\nmacro()\n" },
        .{ "pkg/defs.bzl", "def macro():\n    print(call_stack())\n" },
    };
    var repo = try repo_kit.Repo.init(a, &files, repo_kit.rules_src);
    var printed: std.Io.Writer.Allocating = .init(a);
    var failure: rule.package.Failure = .{};
    var p = try rule.package.evalPackage(a, .{ .gpa = t.allocator, .resolver = repo.resolver, .rules = repo.rules, .repository = repo.mem.tree(), .package = .{ .cell = "root", .path = "pkg" }, .print = &printed.writer }, &failure);
    defer p.deinit();
    try t.expectEqualStrings(
        \\Traceback (most recent call last):
        \\  * pkg/RULES:3, in <module>
        \\      print(call_stack())
        \\
        \\Traceback (most recent call last):
        \\  * pkg/RULES:4, in <module>
        \\      macro()
        \\  * pkg/defs.bzl:2, in macro
        \\      print(call_stack())
        \\
        \\
    , printed.written());
}

/// A module of the cell `cell` at `path`, named `name` by the interpreter, holding `src`; only what call_stack.zig reads is set.
fn module(name: []const u8, cell: []const u8, path: []const u8, src: []const u8) eval.module.Module {
    return .{ .path = name, .at = .{ .cell = cell, .path = path }, .src = src, .dialect = undefined, .predeclared = undefined, .arena = undefined };
}

test "call_stack: the outermost frame is left out when the host made it, a partial's too; a cell the resolver does not know keeps the interpreter's name; a byte that starts no character counts as one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const repo = try repo_kit.Repo.init(a, &.{}, repo_kit.rules_src);
    // 78 characters after `g()`'s line is cut at: a byte that starts none, and a two-byte character whose second byte is missing.
    const long = "g()  # " ++ "a" ** 70 ++ "\xff" ++ "b" ** 5 ++ "\xc3";
    const m = module("nowhere//lib.bzl", "nowhere", "lib.bzl", "def impl():\n    " ++ long);
    const impl: eval.interp.Call = .{ .callee = .none, .site = &m, .span = null, .parent = null };
    const g: eval.interp.Call = .{ .callee = .none, .site = &m, .span = .{ .begin = 16, .end = 19 }, .parent = &impl };
    const builtin_made: eval.interp.Call = .{ .callee = .none, .site = &m, .span = null, .parent = &g };
    var out: std.Io.Writer.Allocating = .init(a);
    try call_stack.write(a, &out.writer, &builtin_made, 0, repo.resolver);
    try t.expectEqualStrings("Traceback (most recent call last):\n  * nowhere//lib.bzl:2, in <module>\n      g()  # " ++ "a" ** 70 ++ "...\n  File <builtin>, in NoneType\n", out.written());
    // No frame at all, and only the frame the host made: nothing is left.
    var empty: std.Io.Writer.Allocating = .init(a);
    try call_stack.write(a, &empty.writer, null, 0, repo.resolver);
    try t.expectEqualStrings("", empty.written());
    var none: std.Io.Writer.Allocating = .init(a);
    try call_stack.write(a, &none.writer, &impl, 0, repo.resolver);
    try t.expectEqualStrings("", none.written());
    // A partial the host called is left out, and its function's frame is at the place in starlark-rust Buck2 prints.
    const p: eval.interp.Call = .{ .callee = .{ .partial = undefined }, .site = &m, .span = null, .parent = null };
    const by_partial: eval.interp.Call = .{ .callee = .none, .site = &m, .span = null, .parent = &p };
    var partial_text: std.Io.Writer.Allocating = .init(a);
    try call_stack.write(a, &partial_text.writer, &by_partial, 0, repo.resolver);
    try t.expectEqualStrings("Traceback (most recent call last):\n  * starlark-rust/starlark/src/stdlib/partial.rs:231, in <module>\n      <native>\n", partial_text.written());
    // A file of a cell RULES.toml declares is named by its path from the root of the repository.
    const known = module("other//lib.bzl", "other", "lib.bzl", "");
    try t.expectEqualStrings("other/lib.bzl", try call_stack.fileOf(a, &known, repo.resolver));
}

test "call_stack: each allocation refused in turn stops the text with out of memory, and with none refused it is whole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const repo = try repo_kit.Repo.init(arena.allocator(), &.{}, repo_kit.rules_src);
    const m = module("other//lib.bzl", "other", "lib.bzl", "f()\n");
    const f: eval.interp.Call = .{ .callee = .none, .site = &m, .span = .{ .begin = 0, .end = 3 }, .parent = null };
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var out: std.Io.Writer.Allocating = .init(failing.allocator());
        call_stack.write(failing.allocator(), &out.writer, &f, 0, repo.resolver) catch |e| {
            try t.expect(e == error.OutOfMemory or e == error.WriteFailed);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        try t.expectEqualStrings("Traceback (most recent call last):\n  * other/lib.bzl:1, in <module>\n      f()\n", out.written());
        break;
    }
    // The interpreter's allocations refused in turn: the load stops with the interpreter's out of memory, until it prints the text.
    var k: usize = 0;
    while (true) : (k += 1) {
        var run_arena = std.heap.ArenaAllocator.init(t.allocator);
        defer run_arena.deinit();
        var w: kit.World = undefined;
        try w.init(run_arena.allocator(), &.{.{ "defs/x.bzl", nested }}, &.{});
        var printed: std.Io.Writer.Allocating = .init(run_arena.allocator());
        var failure: rule.package.Failure = .{};
        var loaded = w.load(t.allocator, &.{"root//defs/x.bzl"}, &printed.writer, k, &failure) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        defer loaded.deinit();
        if (loaded.loaded[0].failure) |why| {
            try t.expect(std.mem.indexOf(u8, why.rendered, "out of memory") != null);
            continue;
        }
        try t.expect(std.mem.startsWith(u8, printed.written(), "Traceback (most recent call last):\n  * defs/x.bzl:7, in <module>\n"));
        break;
    }
}

test "call_stack: a writer that runs out of room at any byte of the text stops it with its error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const repo = try repo_kit.Repo.init(a, &.{}, repo_kit.rules_src);
    // A frame from code whose line is cut, a partial's call from code, its function's frame, and a frame a builtin made.
    const m = module("other//lib.bzl", "other", "lib.bzl", "g()  # " ++ "a" ** 80 ++ "\n");
    const g: eval.interp.Call = .{ .callee = .none, .site = &m, .span = .{ .begin = 0, .end = 3 }, .parent = null };
    const p: eval.interp.Call = .{ .callee = .{ .partial = undefined }, .site = &m, .span = .{ .begin = 0, .end = 3 }, .parent = &g };
    const by_partial: eval.interp.Call = .{ .callee = .none, .site = &m, .span = null, .parent = &p };
    const by_builtin: eval.interp.Call = .{ .callee = .none, .site = &m, .span = null, .parent = &by_partial };
    var whole: std.Io.Writer.Allocating = .init(a);
    try call_stack.write(a, &whole.writer, &by_builtin, 0, repo.resolver);
    const line = "      g()  # " ++ "a" ** 70 ++ "...\n";
    try t.expectEqualStrings("Traceback (most recent call last):\n  * other/lib.bzl:1, in <module>\n" ++ line ++ "  * other/lib.bzl:1, in NoneType\n" ++ line ++
        "  * starlark-rust/starlark/src/stdlib/partial.rs:231, in partial\n      <native>\n  File <builtin>, in NoneType\n", whole.written());
    const buf = try a.alloc(u8, whole.written().len);
    for (0..buf.len) |n| {
        var short: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, call_stack.write(a, &short, &by_builtin, 0, repo.resolver));
    }
    var room: std.Io.Writer = .fixed(buf);
    try call_stack.write(a, &room, &by_builtin, 0, repo.resolver);
    try t.expectEqualStrings(whole.written(), buf);
}
