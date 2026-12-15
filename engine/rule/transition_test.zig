//! `transition()`: the object it makes and how a global names it, each refusal in Buck2's order, the check of the signature of `impl`,
//! and the refusal of a transition no global names.

const std = @import("std");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const eval = @import("starlark_eval");
const t = std.testing;

/// `rules/r.bzl` is `bzl`, and the build file `pkg/RULES` is `build`.
fn files(bzl: []const u8, build: []const u8) [2][2][]const u8 {
    return .{ .{ "rules/r.bzl", bzl }, .{ "pkg/RULES", build } };
}

/// The host's `PlatformInfo` in these tests: a string, so that an annotation `str` admits it and `int` does not. It is made in the
/// evaluation's memory, as a host's is, so the sweeps of `kit` refuse its allocation too.
fn platform(ev: *eval.interp.Eval) eval.interp.Error!eval.value.Value {
    return .{ .string = try ev.arena.dupe(u8, "a platform") };
}

const with_platform: kit.Options = .{ .natives = .{ .platform = platform } };

fn refused(bzl: []const u8, message: []const u8) !void {
    const fs = files(bzl, load_r);
    try kit.expectRefused(&fs, with_platform, message);
}

fn accepted(bzl: []const u8) !void {
    const fs = files(bzl, load_r);
    try kit.expectJson(&fs, with_platform, "[\n\n]\n");
}

const load_r = "load(\"//rules:r.bzl\", \"t\")\n";
const impl = "def _i(platform, refs):\n    return platform\n";

test "transition: a global names it, the first one it is assigned to; its type is Transition and its repr transition" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{
        .{ "rules/r.bzl", "def _i(platform, refs, attrs):\n    return {\"x\": platform}\n" ++
            \\t = transition(impl = _i, refs = {"os": "//c:os", "cpu": "other//c:cpu"}, attrs = ("a", "b"), split = True)
            \\u = t
            \\def _check():
            \\    if type(t) != "Transition" or repr(t) != "transition" or str([t]) != "[transition]":
            \\        fail("not a transition")
            \\_check()
            \\r = rule(impl = len, attrs = {}, cfg = u)
            \\
        },
        // A module that loads it names it again: its name stays.
        .{ "rules/s.bzl", "load(\":r.bzl\", \"t\")\nv = t\ns = rule(impl = len, attrs = {}, cfg = v)\n" },
        .{ "pkg/RULES", "load(\"//rules:r.bzl\", \"r\")\nload(\"//rules:s.bzl\", \"s\")\nr(name = \"a\")\ns(name = \"b\")\n" },
    };
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    for ([_][]const u8{ "a", "b" }) |n| {
        const tr = p.node(n).?.rule.cfg.?;
        try t.expectEqualStrings("t", tr.name.?);
        try t.expectEqualStrings("root//rules/r.bzl", tr.path);
        try t.expectEqualStrings("root//rules/r.bzl:t", try std.fmt.allocPrint(arena.allocator(), "{f}", .{tr}));
        try t.expect(tr.split);
        try t.expectEqual(@as(usize, 2), tr.attrs.?.len);
        try t.expectEqualStrings("b", tr.attrs.?[1]);
        // The refs keep their order, each label read in the cell of the file.
        try t.expectEqualStrings("os", tr.refs[0].name);
        try t.expectEqualStrings("root", tr.refs[0].label.cell);
        try t.expectEqualStrings("cpu", tr.refs[1].name);
        try t.expectEqualStrings("other", tr.refs[1].label.cell);
        try t.expectEqualStrings("cpu", tr.refs[1].label.name);
    }
}

test "transition: refs of labels in two cells are accepted, and each allocation refused in turn stops the evaluation cleanly" {
    try accepted(impl ++ "t = transition(impl = _i, refs = {\"os\": \"//c:os\", \"cpu\": \"other//c:cpu\"})\n");
}

test "transition: attrs may be a list or None, and split False" {
    try accepted(impl ++ "t = transition(impl = _i, refs = {}, attrs = None, split = False)\n");
    try accepted("def _i(platform, refs, attrs):\n    return platform\nt = transition(impl = _i, refs = {}, attrs = [\"a\"])\n");
}

test "transition: an argument of the wrong type is refused with starlark-rust's words" {
    try refused("t = transition(impl = 1, refs = {})\n", "Type of parameter `impl` doesn't match, expected `typing.Callable`, actual `int (repr: 1)`");
    try refused(impl ++ "t = transition(impl = _i, refs = [])\n", "Type of parameter `refs` doesn't match, expected `dict[str, str]`, actual `list (repr: [])`");
    try refused(impl ++ "t = transition(impl = _i, refs = {\"a\": 1})\n", "Type of parameter `refs` doesn't match, expected `dict[str, str]`, actual `dict (repr: {\"a\": 1})`");
    try refused(impl ++ "t = transition(impl = _i, refs = {1: \"//c:a\"})\n", "Type of parameter `refs` doesn't match, expected `dict[str, str]`, actual `dict (repr: {1: \"//c:a\"})`");
    try refused(impl ++ "t = transition(impl = _i, refs = {}, attrs = \"a\")\n", "Type of parameter `attrs` doesn't match, expected `list[str] | tuple[str, ...]`, actual `string (repr: \"a\")`");
    try refused(impl ++ "t = transition(impl = _i, refs = {}, attrs = [1])\n", "Type of parameter `attrs` doesn't match, expected `list[str] | tuple[str, ...]`, actual `list (repr: [1])`");
    try refused(impl ++ "t = transition(impl = _i, refs = {}, split = 1)\n", "Type of parameter `split` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try refused(impl ++ "t = transition(_i, {})\n", "transition: got 2 arguments, want at most 0");
    try refused(impl ++ "t = transition(impl = _i)\n", "transition: missing argument for refs");
}

test "transition: Buck2's checks run in its order: the refs, a .bzl file, the attrs, the signature" {
    // A label of refs is read first, even in a build file.
    const fs = files(impl, "t = transition(impl = len, refs = {\"a\": \":x\"})\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.evaluate(arena.allocator(), &fs, .{});
    try t.expect(std.mem.startsWith(u8, got, "error: Error parsing target pattern `:x`"));
    const build = files(impl, "t = transition(impl = len, refs = {})\n");
    try kit.expectRefused(&build, .{}, "`transition` can only be declared in .bzl files");
    try refused("def _i(foo):\n    pass\nt = transition(impl = _i, refs = {}, attrs = [\"a\", \"b\", \"a\"])\n", "Non-unique list of attrs");
    try refused("def _i(foo, bar):\n    pass\nt = transition(impl = _i, refs = {})\n", "`impl` function signature is incorrect: the function takes no parameter `platform`");
}

test "transition: impl takes platform, refs and attrs by name, and needs no other argument" {
    try refused("def _i(platform):\n    pass\nt = transition(impl = _i, refs = {})\n", "`impl` function signature is incorrect: the function takes no parameter `refs`");
    try refused(impl ++ "t = transition(impl = _i, refs = {}, attrs = [])\n", "`impl` function signature is incorrect: the function takes no parameter `attrs`");
    try refused("def _i(platform, refs, attrs):\n    pass\nt = transition(impl = _i, refs = {})\n", "`impl` function signature is incorrect: the parameter `attrs` is given no argument");
    // A positional-only `platform` never reaches the check: the dialect refuses `/` first, as Buck2's does.
    try refused("def _i(platform, /, refs):\n    pass\nt = transition(impl = _i, refs = {})\n", "/ positional-only-arguments is not allowed in this dialect");
    // Named only, a default for another, **kwargs taking any name, *args taking none: each is accepted.
    try accepted("def _i(*, platform, refs, extra = 1):\n    pass\nt = transition(impl = _i, refs = {})\n");
    try accepted("def _i(platform, *args, **kwargs):\n    pass\nt = transition(impl = _i, refs = {}, attrs = [])\n");
    try accepted("def _i(**kwargs):\n    pass\nt = transition(impl = _i, refs = {})\n");
    // A builtin, or a lambda, is taken as it is (a lambda is checked as a function is).
    try accepted("t = transition(impl = len, refs = {})\n");
    try accepted("t = transition(impl = lambda platform, refs: platform, refs = {})\n");
}

test "transition: each annotation of impl must admit what it is given and what it returns" {
    try accepted("def _i(platform: str, refs: struct, attrs: struct | None) -> str:\n    return platform\nt = transition(impl = _i, refs = {}, attrs = [])\n");
    try refused("def _i(platform: int, refs):\n    pass\nt = transition(impl = _i, refs = {})\n", "`impl` function signature is incorrect: the parameter `platform` is annotated `int`, which does not admit the value it is given, of type `string`");
    try refused("def _i(platform, refs: str):\n    pass\nt = transition(impl = _i, refs = {})\n", "`impl` function signature is incorrect: the parameter `refs` is annotated `str`, which does not admit the value it is given, of type `struct`");
    try refused("def _i(platform, refs) -> int:\n    pass\nt = transition(impl = _i, refs = {})\n", "`impl` function signature is incorrect: the return annotation is `int`, and the function must return a `PlatformInfo`");
    // Split: a dict of str to the platform.
    try accepted("def _i(platform, refs) -> dict[str, str]:\n    pass\nt = transition(impl = _i, refs = {}, split = True)\n");
    try refused("def _i(platform, refs) -> str:\n    pass\nt = transition(impl = _i, refs = {}, split = True)\n", "`impl` function signature is incorrect: the return annotation is `str`, and the function must return a dict of `str` to `PlatformInfo`");
    // **kwargs's annotation is the type of each value it takes.
    try refused("def _i(**kwargs: int):\n    pass\nt = transition(impl = _i, refs = {})\n", "`impl` function signature is incorrect: the parameter `platform` is annotated `int`, which does not admit the value it is given, of type `string`");
}

test "transition: with no PlatformInfo from the host, the annotations naming it are not tried" {
    const fs = files("def _i(platform: int, refs) -> int:\n    pass\nt = transition(impl = _i, refs = {})\n", load_r);
    try kit.expectJson(&fs, .{}, "[\n\n]\n");
}

test "transition: one no global names refuses the package once it is evaluated" {
    try refused(impl ++ "t = 1\nts = [transition(impl = _i, refs = {})]\n", "Transition must be assigned to a variable, e.g. `android_cpus = transition(...)`");
}
