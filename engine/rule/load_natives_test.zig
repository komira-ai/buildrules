//! The natives every file gets that load_natives.zig and stubs.zig make, `read_root_config` and the default of an undeclared config key
//! in a file of an external cell (package.zig), `__buck2_builtins__`, and `plugins.PluginKind`: each run in a `.bzl` file loaded by
//! `evalModules` (modules_test.zig's `World`), its `print` output compared, and each refusal by its exact message.

const std = @import("std");
const eval = @import("starlark_eval");
const syntax = @import("starlark_syntax");
const kit = @import("modules_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

/// What the `.bzl` file `src` printed when loaded, or `error: <message>` when it failed.
fn run(src: []const u8) ![]const u8 {
    return runOn(.{}, "root//defs/x.bzl", src);
}

/// `run`, the file at `path` (`root//...` or `ext//...`).
fn runIn(path: []const u8, src: []const u8) ![]const u8 {
    return runOn(.{}, path, src);
}

/// `runIn`, `host_info()` describing `machine`.
fn runOn(machine: rule.load_natives.Machine, path: []const u8, src: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const i = std.mem.indexOf(u8, path, "//").?;
    const in_ext = std.mem.eql(u8, path[0..i], "ext");
    const file = [_][2][]const u8{.{ path[i + 2 ..], src }};
    var w: kit.World = undefined;
    try w.init(a, if (in_ext) &.{} else &file, if (in_ext) &file else &.{});
    w.machine = machine;
    var printed: std.Io.Writer.Allocating = .init(a);
    var failure: rule.package.Failure = .{};
    var m = try w.load(t.allocator, &.{path}, &printed.writer, null, &failure);
    defer m.deinit();
    const got = if (m.loaded[0].failure) |f| try std.fmt.allocPrint(a, "error: {s}", .{f.message}) else printed.written();
    return t.allocator.dupe(u8, got);
}

fn expectRun(want: []const u8, src: []const u8) !void {
    const got = try run(src);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

fn expectRunIn(want: []const u8, path: []const u8, src: []const u8) !void {
    const got = try runIn(path, src);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

test "load natives: sha1 and sha256 give the hex digest of the string's bytes, Buck2's documented values" {
    try expectRun("d39e9f9030da819a5be667a409ea979551df6211\nbb99a3f19ecba6c4d2c7cd321b63b669684c713881baae21a6b1d759b3ec6ac9\n", "print(sha1(\"Buck2 is the best build system\"))\nprint(sha256(\"Buck2 is the best build system\"))\n");
    try expectRun("da39a3ee5e6b4b0d3255bfef95601890afd80709\n", "print(sha1(\"\"))\n");
    try expectRun("error: Type of parameter `val` doesn't match, expected `str`, actual `int (repr: 1)`", "sha256(1)\n");
    try expectRun("error: sha1: missing argument for val", "sha1()\n");
}

test "load natives: regex compiles a pattern into a BuckRegex with Buck2's methods" {
    try expectRun(
        \\regex("^a\\.b[\"]\n\t\u{1}")
        \\BuckRegex
        \\True False
        \\True False False
        \\False True
        \\x-y-z
        \\["all_match", "any_match", "match", "replace_all"]
        \\
    ,
        \\r = regex("^a\\.b[\"]\n\t\x01")
        \\print(repr(r))
        \\print(type(r))
        \\d = regex("[0-9]+", fancy = False)
        \\print(d.match("ab12"), d.match("ab"))
        \\print(d.any_match(["a", "1"]), d.any_match(("a", "b")), d.any_match([]))
        \\print(d.all_match(["1", "b"]), d.all_match(["1", "22"]))
        \\print(regex("[0-9]").replace_all("x1y2z", "-"))
        \\print(dir(d))
        \\
    );
    try expectRun("error: regex `(` is refused: unclosed group", "regex(\"(\")\n");
    try expectRun("error: Type of parameter `regex` doesn't match, expected `str`, actual `int (repr: 1)`", "regex(1)\n");
    try expectRun("error: Type of parameter `fancy` doesn't match, expected `bool`, actual `int (repr: 1)`", "regex(\"a\", fancy = 1)\n");
    try expectRun("error: Type of parameter `strs` doesn't match, expected `list[str]`, actual `list (repr: [1])`", "regex(\"a\").any_match([1])\n");
    try expectRun("error: Type of parameter `str` doesn't match, expected `str`, actual `int (repr: 1)`", "regex(\"a\").replace_all(1, \"b\")\n");
    try expectRun("error: Type of parameter `replacement` doesn't match, expected `str`, actual `int (repr: 1)`", "regex(\"a\").replace_all(\"a\", 1)\n");
    try expectRun("error: regex: the text `\u{e9}` is not ASCII, and the pattern uses a Unicode class", "regex(\"\\\\w\").match(\"\u{e9}\")\n");
    try expectRun("error: regex: the text `\u{e9}` is not ASCII, and the pattern uses a Unicode class", "regex(\"\\\\w\").replace_all(\"\u{e9}\", \"x\")\n");
}

test "load natives: regexOf gives the pattern and program of a regex() value, and null for any other value (what cmd_args' replace_regex reads)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = "root//defs/x.bzl";
    const file = [_][2][]const u8{.{ "defs/x.bzl", "r = regex(\"b+\")\ns = \"b+\"\n" }};
    var w: kit.World = undefined;
    try w.init(a, &file, &.{});
    var failure: rule.package.Failure = .{};
    var m = try w.load(t.allocator, &.{path}, null, null, &failure);
    defer m.deinit();
    try t.expect(m.loaded[0].failure == null);
    const module = m.host.session.modules.get(path).?.?;
    const r = rule.load_natives.regexOf(module.symbol("r").exported).?;
    try t.expectEqualStrings("b+", r.pattern);
    try t.expectEqualStrings("a-c", try r.re.replaceAll(a, "abbc", "-"));
    try t.expect(rule.load_natives.regexOf(module.symbol("s").exported) == null);
    try t.expect(rule.load_natives.regexOf(.none) == null);
}

test "load natives: regex_match is whether the pattern matches anywhere in the string" {
    try expectRun("True False\n", "print(regex_match(\"^[a-z]*$\", \"hello\"), regex_match(\"^[a-z]*$\", \"1234\"))\n");
    try expectRun("error: regex `[` is refused: unclosed character class", "regex_match(\"[\", \"a\")\n");
    try expectRun("error: Type of parameter `str` doesn't match, expected `str`, actual `int (repr: 1)`", "regex_match(\"a\", 1)\n");
}

test "load natives: BuckRegex and regex name the type of the values regex makes, and BuckRegex cannot be called" {
    try expectRun("ok\n", "def f(r: BuckRegex, s: list[regex]) -> regex:\n    return r\n\nf(regex(\"a\"), [regex(\"b\")])\nprint(\"ok\")\n");
    try expectRun("error: Value `a` of type `string` does not match the type annotation `BuckRegex` for argument `r`", "def f(r: BuckRegex):\n    pass\n\nf(\"a\")\n");
    try expectRun("error: Operation `call` not supported on type `type`", "BuckRegex()\n");
}

test "load natives: warning prints its message after `warning: ` and gives None" {
    try expectRun("warning: careful\nNone\n", "print(warning(\"careful\"))\n");
    try expectRun("error: Type of parameter `x` doesn't match, expected `str`, actual `int (repr: 1)`", "warning(1)\n");
}

test "load natives: deprecation gives None and prints nothing, with or without the call stack" {
    try expectRun("None\nNone\n", "print(deprecation(\"starlark_going_away\", \"Blah\", owner = \"someone\", started = \"2026-10-26\"))\n" ++
        "print(deprecation(\"starlark_a_b\", \"\", owner = \"x\", started = \"2026-11-02\", stack = False))\n");
    try expectRun("True\n", "print(__buck2_builtins__.deprecation == deprecation)\n");
}

test "load natives: deprecation refuses a category that does not start with starlark_ or is not lower snake case, with Buck2's text" {
    try expectRun("error: Deprecation category must start with `starlark_`, got: `no_starlark_prefix`", "deprecation(\"no_starlark_prefix\", \"m\", owner = \"o\", started = \"2026-11-02\")\n");
    try expectRun("error: Deprecation category must start with `starlark_`, got: ``", "deprecation(\"\", \"m\", owner = \"o\", started = \"2026-11-02\")\n");
    try expectRun("error: Invalid category, must be lower_snake_case, got `starlark_`", "deprecation(\"starlark_\", \"m\", owner = \"o\", started = \"2026-11-02\")\n");
    try expectRun("error: Invalid category, must be lower_snake_case, got `starlark_has__double`", "deprecation(\"starlark_has__double\", \"m\", owner = \"o\", started = \"2026-11-02\")\n");
    try expectRun("error: Invalid category, must be lower_snake_case, got `starlark_has_1number`", "deprecation(\"starlark_has_1number\", \"m\", owner = \"o\", started = \"2026-11-02\")\n");
}

test "load natives: deprecation refuses an empty owner before its category, and a start that is not a YYYY-MM-DD date" {
    try expectRun("error: `owner` must be the unixname of the person driving the removal", "deprecation(\"bad\", \"m\", owner = \"\", started = \"2026-10-26\")\n");
    try expectRun("error: Invalid deprecation start, must be a `YYYY-MM-DD` date, got `yesterday`", "deprecation(\"starlark_a\", \"m\", owner = \"o\", started = \"yesterday\")\n");
    try expectRun("error: Invalid deprecation start, must be a `YYYY-MM-DD` date, got `2026-1-026`", "deprecation(\"starlark_a\", \"m\", owner = \"o\", started = \"2026-1-026\")\n");
    try expectRun("error: Invalid deprecation start, must be a `YYYY-MM-DD` date, got `2026-10-2x`", "deprecation(\"starlark_a\", \"m\", owner = \"o\", started = \"2026-10-2x\")\n");
    try expectRun("error: Invalid deprecation start, must be a `YYYY-MM-DD` date, got `2026-10-260`", "deprecation(\"starlark_a\", \"m\", owner = \"o\", started = \"2026-10-260\")\n");
}

test "load natives: deprecation takes category and message by position, owner, started and stack by name, each of its type" {
    try expectRun("error: deprecation: missing argument for owner", "deprecation(\"starlark_a\", \"m\", started = \"2026-10-26\")\n");
    try expectRun("error: deprecation: missing argument for started", "deprecation(\"starlark_a\", \"m\", owner = \"o\")\n");
    try expectRun("error: deprecation: got 4 arguments, want at most 2", "deprecation(\"starlark_a\", \"m\", \"o\", \"2026-10-26\")\n");
    try expectRun("error: Type of parameter `category` doesn't match, expected `str`, actual `int (repr: 1)`", "deprecation(1, \"m\", owner = \"o\", started = \"2026-10-26\")\n");
    try expectRun("error: Type of parameter `message` doesn't match, expected `str`, actual `int (repr: 1)`", "deprecation(\"starlark_a\", 1, owner = \"o\", started = \"2026-10-26\")\n");
    try expectRun("error: Type of parameter `owner` doesn't match, expected `str`, actual `int (repr: 1)`", "deprecation(\"starlark_a\", \"m\", owner = 1, started = \"2026-10-26\")\n");
    try expectRun("error: Type of parameter `started` doesn't match, expected `str`, actual `int (repr: 1)`", "deprecation(\"starlark_a\", \"m\", owner = \"o\", started = 1)\n");
    try expectRun("error: Type of parameter `stack` doesn't match, expected `bool`, actual `int (repr: 1)`", "deprecation(\"starlark_a\", \"m\", owner = \"o\", started = \"2026-10-26\", stack = 1)\n");
}

test "load natives: host_info gives Buck2's struct, the machine its caller names flagged and every other flag false, and no Xcode" {
    const show =
        \\h = host_info()
        \\def on(s):
        \\    return " ".join([n for n in dir(s) if getattr(s, n)])
        \\print(on(h.os), on(h.arch), h.buck2, h.xcode.version_string, h.xcode.build_number)
        \\
    ;
    try expectRun("is_unknown is_unknown True None None\n", show);
    for ([_]struct { rule.load_natives.Machine, []const u8 }{
        .{ .{ .system = .linux, .arch = .x86_64 }, "is_linux is_x86_64 True None None\n" },
        .{ .{ .system = .macos, .arch = .aarch64 }, "is_macos is_aarch64 True None None\n" },
        .{ .{ .system = .windows, .arch = .ppc64 }, "is_windows is_ppc64 True None None\n" },
    }) |c| {
        const got = try runOn(c[0], "root//defs/x.bzl", show);
        defer t.allocator.free(got);
        try t.expectEqualStrings(c[1], got);
    }
    try expectRun("is_linux is_macos is_windows is_freebsd is_unknown\nis_x86_64 is_aarch64 is_arm is_riscv64 is_armeb is_i386 is_mips is_mips64 is_mipsel is_mipsel64 is_powerpc is_ppc64 is_unknown\n",
        \\h = host_info()
        \\def names(s):
        \\    return " ".join([n for n in ["is_linux", "is_macos", "is_windows", "is_freebsd", "is_x86_64", "is_aarch64", "is_arm", "is_riscv64", "is_armeb", "is_i386", "is_mips", "is_mips64", "is_mipsel", "is_mipsel64", "is_powerpc", "is_ppc64", "is_unknown"] if hasattr(s, n)])
        \\print(names(h.os))
        \\print(names(h.arch))
        \\
    );
    try expectRun("error: host_info: got 1 arguments, want at most 0", "host_info(1)\n");
}

test "load natives: bxl names Buck2's BXL types for annotations, matching no value, and none can be called" {
    try expectRun("ok\n", "def f(ctx: bxl.Context, n: bxl.ConfiguredTargetNode | None = None):\n    pass\n\nprint(\"ok\")\n");
    try expectRun("error: Value `1` of type `int` does not match the type annotation `bxl.Context` for argument `ctx`", "def f(ctx: bxl.Context):\n    pass\n\nf(1)\n");
    try expectRun("error: Operation `call` not supported on type `type`", "bxl.Context()\n");
}

test "load natives: get_path_without_materialization and get_paths_without_materialization resolve in every file, and a call fails" {
    try expectRun("ok\n", "def f(o, ctx):\n    return get_path_without_materialization(o, ctx), get_paths_without_materialization(o, ctx, abs = True)\n\nprint(\"ok\")\n");
    try expectRun("error: `get_path_without_materialization()` needs a `bxl.Context`, and the build engine runs no BXL script", "get_path_without_materialization(1, 2)\n");
    try expectRun("error: `get_paths_without_materialization()` needs a `bxl.Context`, and the build engine runs no BXL script", "get_paths_without_materialization(1, 2)\n");
}

test "load natives: no native is a stub: the list of stubs is empty, and call_stack, the last one the engine implemented, is its own" {
    try t.expectEqual(@as(usize, 0), rule.stubs.all.len);
    try t.expectEqual(rule.stubs.names.len, rule.stubs.all.len);
    try t.expectEqual(@as(usize, 0), rule.stubs.globals.len);
    try expectRun("ok\n", "def f():\n    return call_stack(), __internal__.sub_packages()\n\nprint(\"ok\")\n");
}

test "load natives: a stub, as stubs.zig makes each, has its name and fails when called with that name and the page that lists them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: eval.module.Session = undefined;
    const kind: eval.loader.Kind = .{ .dialect = syntax.dialect.Dialect.bzl, .predeclared = .{ .names = &.{}, .values = &.{} } };
    s.init(a, .{ .kinds = eval.loader.Kinds.all(kind) });
    defer s.deinit();
    const ev = try s.host(try s.run(.{ .path = "stub test", .text = "" }));
    const b = comptime rule.stubs.stub("some_native");
    try t.expectEqualStrings("some_native", b.name);
    try t.expectError(error.Starlark, b.call(ev, null, .{ .positional = &.{} }));
    try t.expectEqualStrings("`some_native()` is not implemented by the build engine yet (docs/prelude-stubs.md)", ev.failure.message);
}

test "load natives: __buck2_builtins__ holds every global but starlark-rust's standard ones" {
    try expectRun("True True True False False\n", "b = __buck2_builtins__\nprint(b.read_config == read_config, b.sha256 == sha256, hasattr(b, \"rule\"), hasattr(b, \"len\"), hasattr(b, \"__buck2_builtins__\"))\n");
}

test "load natives: __buck2_builtins__ has neither native nor __internal__, which Buck2 registers outside it, while the file still sees both" {
    try expectRun("False False True True\n", "b = __buck2_builtins__\nprint(hasattr(b, \"native\"), hasattr(b, \"__internal__\"), hasattr(native, \"glob\"), hasattr(__internal__, \"sub_packages\"))\n");
}

test "load natives: read_root_config reads RULES.toml as read_config does" {
    try expectRun("opt 4\n", "print(read_root_config(\"x\", \"mode\"), read_root_config(\"x\", \"jobs\", 1))\n");
    try expectRun("error: root//defs/x.bzl:1: nope: the key is read, but RULES.toml does not declare it in [config]", "read_root_config(\"x\", \"nope\")\n");
}

test "load natives: a file of an external cell reading a key RULES.toml does not declare gets the default, as Buck2 gives it" {
    try expectRunIn("fallback None opt\n", "ext//e.bzl", "print(read_config(\"s\", \"nope\", \"fallback\"), read_root_config(\"s\", \"nope\"), read_config(\"s\", \"mode\"))\n");
}

test "load natives: plugins.PluginKind names the type of plugin kinds, and cannot be called" {
    try expectRun("ok\n[\"All\", \"PluginKind\", \"kind\"]\n", "K = plugins.kind()\ndef f(k: plugins.PluginKind):\n    pass\n\nf(K)\nprint(\"ok\")\nprint(dir(plugins))\n");
    try expectRun("error: Value `1` of type `int` does not match the type annotation `PluginKind` for argument `k`", "def f(k: plugins.PluginKind):\n    pass\n\nf(1)\n");
    try expectRun("error: Operation `call` not supported on type `type`", "plugins.PluginKind()\n");
}

test "load natives: a BuckRegex is written as Rust writes its pattern, and a writer that runs out fails the write at every length" {
    const want = "regex(\"a\\\"\\\\\\n\\r\\t\\u{1}\\u{1f}\\u{7f}\")";
    const pattern = "a\"\\\n\r\t\x01\x1f\x7f";
    var buf: [want.len]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try rule.load_natives.writePattern(&w, pattern);
    try t.expectEqualStrings(want, w.buffered());
    for (0..want.len) |n| {
        var short: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, rule.load_natives.writePattern(&short, pattern));
    }
}

test "load natives: each native, called by a file a build file loads, stops the package cleanly with every allocation refused" {
    const pkg = @import("kit_test.zig");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{
        .{ "rules/defs.bzl", pkg.defs_bzl },
        .{ "defs/n.bzl",
        \\r = regex("^a\\.b[\"]\n\t\r\x01\x7f", fancy = False)
        \\d = regex("[0-9]+")
        \\h = host_info()
        \\parts = [sha1("a"), sha256("a"), repr(r), str(h.os.is_unknown), str(h.xcode.version_string), str(warning("careful"))]
        \\parts.append(str([regex_match("a", "ba"), d.match("1"), d.any_match(["a", "1"]), d.all_match(["1", "b"])]))
        \\parts.append(d.replace_all("x1", "-"))
        \\out = " ".join(parts)
        \\
        },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nload(\"//defs:n.bzl\", \"out\")\nsimple(name = \"x\", out = out)\n" },
    };
    const json = try pkg.evaluate(a, &files, .{});
    try t.expect(std.mem.indexOf(u8, json, "86f7e437faa5a7fce15d1ddcb9eaeaea377667b8 ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb regex(") != null);
    try t.expect(std.mem.indexOf(u8, json, "True None None [True, True, True, False] x-") != null);
    try pkg.sweep(&files, .{}, json);
}

test "load natives: each regex native and method refuses a call missing an argument, and a BuckRegex has no other attribute" {
    try expectRun("error: regex: missing argument for regex", "regex()\n");
    try expectRun("error: regex_match: missing argument for str", "regex_match(\"a\")\n");
    try expectRun("error: match: missing argument for str", "regex(\"a\").match()\n");
    try expectRun("error: any_match: missing argument for strs", "regex(\"a\").any_match()\n");
    try expectRun("error: replace_all: missing argument for replacement", "regex(\"a\").replace_all(\"a\")\n");
    try expectRun("False\n", "print(hasattr(regex(\"a\"), \"nope\"))\n");
}

test "load natives: warning whose output cannot be written fails the file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const file = [_][2][]const u8{.{ "defs/x.bzl", "warning(\"careful\")\n" }};
    var w: kit.World = undefined;
    try w.init(a, &file, &.{});
    var full: std.Io.Writer = .fixed(&.{});
    var failure: rule.package.Failure = .{};
    var m = try w.load(t.allocator, &.{"root//defs/x.bzl"}, &full, null, &failure);
    defer m.deinit();
    try t.expectEqualStrings("print: cannot write the output", m.loaded[0].failure.?.message);
}
