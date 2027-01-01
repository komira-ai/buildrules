//! `rule()`: its parameters and Buck2's refusals, in Buck2's order; how a rule is named; the attributes every rule has; and a call of a
//! rule, refused as Buck2 refuses it.

const std = @import("std");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const t = std.testing;

/// `rules/r.bzl` is `bzl`, and the build file `pkg/RULES` is `build`.
fn files(bzl: []const u8, build: []const u8) [2][2][]const u8 {
    return .{ .{ "rules/r.bzl", bzl }, .{ "pkg/RULES", build } };
}

fn refused(bzl: []const u8, build: []const u8, message: []const u8) !void {
    const fs = files(bzl, build);
    try kit.expectRefused(&fs, .{}, message);
}

/// Expects the package to fail with a message that holds `part`.
fn refusedWith(bzl: []const u8, build: []const u8, part: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = files(bzl, build);
    const got = try kit.evaluate(arena.allocator(), &fs, .{});
    if (std.mem.startsWith(u8, got, "error: ") and std.mem.indexOf(u8, got, part) != null) return kit.sweep(&fs, .{}, got);
    std.debug.print("got: {s}\nwant a refusal holding: {s}\n", .{ got, part });
    return error.TestExpectedRefusal;
}

const load_r = "load(\"//rules:r.bzl\", \"r\")\n";

test "rule: an argument of the wrong type is refused with starlark-rust's text, naming the parameter" {
    try refused("r = rule(impl = 1, attrs = {})\n", load_r, "Type of parameter `impl` doesn't match, expected `typing.Callable`, actual `int (repr: 1)`");
    try refused("r = rule(impl = len, attrs = [])\n", load_r, "Type of parameter `attrs` doesn't match, expected `dict[str, Attr]`, actual `list (repr: [])`");
    try refused("r = rule(impl = len, attrs = {1: 2})\n", load_r, "Type of parameter `attrs` doesn't match, expected `dict[str, Attr]`, actual `dict (repr: {1: 2})`");
    try refused("r = rule(impl = len, attrs = {\"a\": 2})\n", load_r, "Type of parameter `attrs` doesn't match, expected `dict[str, Attr]`, actual `dict (repr: {\"a\": 2})`");
    try refused("r = rule(impl = len, attrs = {}, supports_incoming_transition = 1)\n", load_r, "Type of parameter `supports_incoming_transition` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try refused("r = rule(impl = len, attrs = {}, doc = 1)\n", load_r, "Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused("r = rule(impl = len, attrs = {}, is_configuration_rule = \"x\")\n", load_r, "Type of parameter `is_configuration_rule` doesn't match, expected `bool`, actual `string (repr: \"x\")`");
    try refused("r = rule(impl = len, attrs = {}, is_toolchain_rule = None)\n", load_r, "Type of parameter `is_toolchain_rule` doesn't match, expected `bool`, actual `NoneType (repr: None)`");
    try refused("r = rule(impl = len, attrs = {}, uses_plugins = 1)\n", load_r, "Type of parameter `uses_plugins` doesn't match, expected `list[PluginKind] | tuple[PluginKind, ...]`, actual `int (repr: 1)`");
    // An item that is not a plugin kind refuses the list.
    try refused("r = rule(impl = len, attrs = {}, uses_plugins = [1])\n", load_r, "Type of parameter `uses_plugins` doesn't match, expected `list[PluginKind] | tuple[PluginKind, ...]`, actual `list (repr: [1])`");
    try refused("r = rule(impl = len, attrs = {}, cfg = 1)\n", load_r, "cfg parameter is not a transition object: 1");
    // No provider exists yet: any item of `providers` is not one.
    try refused("r = rule(impl = len, attrs = {\"d\": attrs.dep(providers = [1])})\n", load_r, "Type of parameter `providers` doesn't match");
}

test "rule: every parameter is named only, impl and attrs are required" {
    try refused("r = rule(len, {})\n", load_r, "rule: got 2 arguments, want at most 0");
    try refused("r = rule(attrs = {})\n", load_r, "rule: missing argument for impl");
    try refused("r = rule(impl = len)\n", load_r, "rule: missing argument for attrs");
}

/// A transition `tr` for a rule's `cfg`.
const tr_bzl = "def _tr(platform, refs):\n    return platform\ntr = transition(impl = _tr, refs = {})\n";

test "rule: Buck2's checks run in its order, a build file first" {
    // In a build file, even with an attribute named `name`.
    try refused("r = 1\n", "rule(impl = len, attrs = {\"name\": attrs.string()})\n", "`rule` can only be declared in bzl files");
    try refused(tr_bzl ++ "r = rule(impl = len, attrs = {\"name\": attrs.string()}, cfg = tr, supports_incoming_transition = True)\n", load_r, "`name` is not a valid attribute name");
    try refused(tr_bzl ++ "r = rule(impl = len, attrs = {}, cfg = tr, supports_incoming_transition = True, is_toolchain_rule = True, is_configuration_rule = True)\n", load_r, "Cannot specify `cfg` and `supports_incoming_transition` at the same time");
    try refused(tr_bzl ++ "r = rule(impl = len, attrs = {}, cfg = tr, is_toolchain_rule = True, is_configuration_rule = True)\n", load_r, "Rule defined with both `is_configuration_rule` and `is_toolchain_rule`, these options are mutually exclusive");
    try refused(tr_bzl ++ "r = rule(impl = len, attrs = {}, cfg = tr, is_configuration_rule = True)\n", load_r, "Configuration rules do not support incoming transitions");
    try refused(tr_bzl ++ "r = rule(impl = len, attrs = {}, cfg = tr, is_toolchain_rule = True)\n", load_r, "Toolchain rules do not support incoming transitions");
    // The attributes are sorted before the implicit ones are checked: `compatible_with` is named, not `visibility`.
    try refused("r = rule(impl = len, attrs = {\"visibility\": attrs.string(), \"compatible_with\": attrs.string()})\n", load_r, "User provided attribute `compatible_with` overrides internal attribute");
    try refused("r = rule(impl = len, attrs = {\"incoming_transition\": attrs.string()}, supports_incoming_transition = False)\n", load_r, "User provided attribute `incoming_transition` overrides internal attribute");
}

test "rule: cfg is a transition object a global names; a label, or a transition no global names, is refused" {
    try refused("r = rule(impl = len, attrs = {}, cfg = \"//tr:t\")\n", load_r, "cfg parameter is not a transition object: \"//tr:t\"");
    try refused("def _tr(platform, refs):\n    return platform\nr = rule(impl = len, attrs = {}, cfg = transition(impl = _tr, refs = {}))\n", load_r, "Transition must be assigned to a variable, e.g. `android_cpus = transition(...)`");
}

test "rule: the kinds of rule and their flags are accepted alone, and impl may be any callable" {
    const bzl = tr_bzl ++
        \\def _impl(ctx):
        \\    return []
        \\a = rule(impl = _impl, attrs = {}, is_configuration_rule = True, doc = "a configuration rule")
        \\b = rule(impl = len, attrs = {}, is_toolchain_rule = True, uses_plugins = ())
        \\c = rule(impl = a, attrs = {}, cfg = tr, uses_plugins = [], is_configuration_rule = False, is_toolchain_rule = False)
        \\d = rule(impl = _impl, attrs = {}, supports_incoming_transition = False)
        \\e = rule(impl = _impl, attrs = {}, supports_incoming_transition = True)
        \\
    ;
    const build =
        \\load("//rules:r.bzl", "a", "b", "c", "d", "e")
        \\a(name = "a")
        \\b(name = "b")
        \\c(name = "c")
        \\d(name = "d")
        \\e(name = "e", incoming_transition = "//tr:x")
        \\
    ;
    const fs = files(bzl, build);
    try kit.expectJson(&fs, .{},
        \\[
        \\  {
        \\    "buck.type":"root//rules/r.bzl:a",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"a",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"]
        \\  },
        \\  {
        \\    "buck.type":"root//rules/r.bzl:b",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"b",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"]
        \\  },
        \\  {
        \\    "buck.type":"root//rules/r.bzl:c",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"c",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"]
        \\  },
        \\  {
        \\    "buck.type":"root//rules/r.bzl:d",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"d",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"]
        \\  },
        \\  {
        \\    "buck.type":"root//rules/r.bzl:e",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"e",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"],
        \\    "incoming_transition":"root//tr:x"
        \\  }
        \\]
        \\
    );
    // Without supports_incoming_transition, the rule has no such attribute.
    try refused(bzl, build ++ "d(name = \"x\", incoming_transition = \"//tr:x\")\n", "Found `incoming_transition` extra named parameter(s) for call to d");
}

test "rule: a rule keeps its kind, its cfg transition, its doc, and whether it takes an incoming transition" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = files(
        \\a = rule(impl = len, attrs = {}, is_configuration_rule = True, doc = "a configuration rule")
        \\b = rule(impl = len, attrs = {}, is_toolchain_rule = True)
        \\def _tr(platform, refs):
        \\    return platform
        \\to_t = transition(impl = _tr, refs = {})
        \\c = rule(impl = len, attrs = {}, cfg = to_t)
        \\d = rule(impl = len, attrs = {}, supports_incoming_transition = True)
        \\
    ,
        \\load("//rules:r.bzl", "a", "b", "c", "d")
        \\a(name = "a")
        \\b(name = "b")
        \\c(name = "c")
        \\d(name = "d")
        \\
    );
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.eval(t.allocator, "root", "pkg", &failure);
    defer p.deinit();
    const a = p.node("a").?.rule;
    try t.expectEqual(rule.spec.Kind.configuration, a.kind);
    try t.expectEqualStrings("a configuration rule", a.doc);
    try t.expect(a.cfg == null);
    const b = p.node("b").?.rule;
    try t.expectEqual(rule.spec.Kind.toolchain, b.kind);
    try t.expectEqualStrings("", b.doc);
    const c = p.node("c").?.rule;
    try t.expectEqual(rule.spec.Kind.normal, c.kind);
    // The transition is named by its global and its file.
    try t.expectEqualStrings("root//rules/r.bzl", c.cfg.?.path);
    try t.expectEqualStrings("to_t", c.cfg.?.name.?);
    try t.expect(!c.supports_incoming_transition);
    const d = p.node("d").?.rule;
    try t.expect(d.supports_incoming_transition);
    try t.expect(d.cfg == null);
}

test "rule: a rule is named by the last global of its file it is assigned to, and keeps that name once its file is loaded" {
    const bzl =
        \\first = rule(impl = len, attrs = {})
        \\local = [first]
        \\second = first
        \\def f():
        \\    inner = second
        \\    return inner
        \\f()
        \\
    ;
    const build =
        \\load("//rules:r.bzl", "first")
        \\third = first
        \\third(name = "t", metadata = {"rule.repr": repr(first), "rule.type": type(first)})
        \\
    ;
    const fs = files(bzl, build);
    try kit.expectJson(&fs, .{},
        \\[
        \\  {
        \\    "buck.type":"root//rules/r.bzl:second",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"t",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"],
        \\    "metadata":{"rule.repr":"second()","rule.type":"Rule"}
        \\  }
        \\]
        \\
    );
}

test "rule: a rule never assigned to a global is refused once its file is loaded, and is written as unbound before" {
    try refused("fail(repr(rule(impl = len, attrs = {})))\n", load_r, "fail: <unbound rule>");
    try refused("r = 1\nrules = [rule(impl = len, attrs = {})]\n", load_r, "Rule defined in `root//rules/r.bzl` must be assigned to a variable, e.g. `my_rule = rule(...)`");
    // Called before the end of the build file, the call is refused first.
    try refused("r = [rule(impl = len, attrs = {})]\n", load_r ++ "r[0](name = \"a\")\n", "Rule defined in `root//rules/r.bzl` must be assigned to a variable, e.g. `my_rule = rule(...)`");
}

test "rule: a rule is called only once its file is loaded, and only in the build file's context" {
    try refused("r = rule(impl = len, attrs = {})\nr(name = \"a\")\n", load_r, "The output of rule() may only be called after the module is loaded");
    const fs = [_][2][]const u8{
        .{ "rules/r.bzl", "r = rule(impl = len, attrs = {})\n" },
        .{ "rules/s.bzl", "load(\":r.bzl\", \"r\")\nr(name = \"a\")\ns = 1\n" },
        .{ "pkg/RULES", "load(\"//rules:s.bzl\", \"s\")\n" },
    };
    try kit.expectRefused(&fs, .{}, "`r()` can only be called from a build file context; current file context is Bzl");
}

test "rule: a call's arguments are bound as starlark-rust binds them: repeated, then missing, then positional, then unknown" {
    const bzl = "r = rule(impl = len, attrs = {\"out\": attrs.string()})\n";
    try refused(bzl, load_r ++ "r(\"p\", name = \"a\", foo = 1, **{\"name\": \"b\"})\n", "Argument `name` occurs more than once");
    try refused(bzl, load_r ++ "r(\"p\", foo = 1, name = \"a\")\n", "Missing named-only parameter `out` for call to `r`");
    try refused(bzl, load_r ++ "r(\"p\", \"q\", foo = 1, name = \"a\", out = \"\")\n", "Found 2 extra positional argument(s) for call to r");
    try refused(bzl, load_r ++ "r(foo = 1, name = \"a\", bar = 2, out = \"\")\n", "Found `foo` `bar` extra named parameter(s) for call to r");
}

test "rule: a target's values are coerced in the order of the rule's attributes, its name checked as a target name" {
    const bzl = "r = rule(impl = len, attrs = {\"b\": attrs.int(), \"a\": attrs.string()})\n";
    // `a` is coerced before `b` (the attributes are sorted), whatever the order of the call.
    try refusedWith(bzl, load_r ++ "r(b = \"x\", a = 1, name = \"n\")\n", "`a`");
    try refusedWith(bzl, load_r ++ "r(b = 1, a = \"x\", name = \"n:m\")\n", "n:m");
    try refusedWith(bzl, load_r ++ "r(b = 1, a = \"x\", name = 1)\n", "`name`");
    // `None` given for an attribute with no default is the attribute not given.
    try refused(bzl, load_r ++ "r(b = 1, a = \"x\", name = None)\n", "Parameter `name` had no value provided, but it is mandatory");
    try refused(bzl, load_r ++ "r(b = None, a = \"x\", name = \"n\")\n", "Parameter `b` had no value provided, but it is mandatory");
    try refused(bzl, load_r ++ "r(b = 1, a = \"x\", name = \"n\")\nr(b = 2, a = \"y\", name = \"n\")\n", "Attempted to register target root//pkg:n twice, re-run the command with `--stack` to obtain a call stack of the first registration");
}

test "rule: visibility and within_view are lists of PUBLIC or target patterns of the package, an empty within_view PUBLIC" {
    const bzl = "r = rule(impl = len, attrs = {})\n";
    const fs = files(bzl, load_r ++
        \\r(name = "a", visibility = ("//x/...", "PUBLIC"), within_view = [":b", "//y:"])
        \\r(name = "b", visibility = ["//x/...", ":a", "other//z:z", "@o//:w"], within_view = [])
        \\
    );
    try kit.expectJson(&fs, .{},
        \\[
        \\  {
        \\    "buck.type":"root//rules/r.bzl:r",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"a",
        \\    "visibility":["PUBLIC"],
        \\    "within_view":["root//pkg:b","root//y:"]
        \\  },
        \\  {
        \\    "buck.type":"root//rules/r.bzl:r",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"b",
        \\    "visibility":["root//x/...","root//pkg:a","other//z:z","other//:w"],
        \\    "within_view":["PUBLIC"]
        \\  }
        \\]
        \\
    );
    try refused(bzl, load_r ++ "r(name = \"a\", visibility = \"PUBLIC\")\n", "Expected `list`, but got `string (repr: \"PUBLIC\")`");
    try refused(bzl, load_r ++ "r(name = \"a\", within_view = [1])\n", "Visibility must be a list of strings or target_name_glob values, got `1`");
    // A pattern after `PUBLIC` is still read, as Buck2 reads it.
    try refused(bzl, load_r ++ "r(name = \"a\", visibility = [\"PUBLIC\", 1])\n", "Visibility must be a list of strings or target_name_glob values, got `1`");
    try refusedWith(bzl, load_r ++ "r(name = \"a\", visibility = [\"nope//x:y\"])\n", "nope");
}

test "rule: metadata is a dict whose keys hold exactly one dot" {
    const bzl = "r = rule(impl = len, attrs = {})\n";
    const fs = files(bzl, load_r ++ "r(name = \"a\", metadata = {\"team.name\": [\"core\", 1]}, tests = None)\n");
    try kit.expectJson(&fs, .{},
        \\[
        \\  {
        \\    "buck.type":"root//rules/r.bzl:r",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"a",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"],
        \\    "metadata":{"team.name":["core",1]}
        \\  }
        \\]
        \\
    );
    try refused(bzl, load_r ++ "r(name = \"a\", metadata = {\"team\": 1})\n", "key must contain exactly one dot: `team`");
    try refused(bzl, load_r ++ "r(name = \"a\", metadata = {\"a.b.c\": 1})\n", "key must contain exactly one dot: `a.b.c`");
    try refusedWith(bzl, load_r ++ "r(name = \"a\", metadata = [])\n", "metadata");
}

test "anon_rule: every parameter is named only; impl, attrs and artifact_promise_mappings are required" {
    try refused("r = anon_rule(len, {}, {})\n", load_r, "anon_rule: got 3 arguments, want at most 0");
    try refused("r = anon_rule(attrs = {}, artifact_promise_mappings = {})\n", load_r, "anon_rule: missing argument for impl");
    try refused("r = anon_rule(impl = len, artifact_promise_mappings = {})\n", load_r, "anon_rule: missing argument for attrs");
    try refused("r = anon_rule(impl = len, attrs = {})\n", load_r, "anon_rule: missing argument for artifact_promise_mappings");
}

test "anon_rule: an argument of the wrong type is refused with starlark-rust's text, naming the parameter" {
    try refused("r = anon_rule(impl = 1, attrs = {}, artifact_promise_mappings = {})\n", load_r, "Type of parameter `impl` doesn't match, expected `typing.Callable`, actual `int (repr: 1)`");
    try refused("r = anon_rule(impl = len, attrs = [], artifact_promise_mappings = {})\n", load_r, "Type of parameter `attrs` doesn't match, expected `dict[str, Attr]`, actual `list (repr: [])`");
    try refused("r = anon_rule(impl = len, attrs = {}, doc = 1, artifact_promise_mappings = {})\n", load_r, "Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)`");
    try refused("r = anon_rule(impl = len, attrs = {}, artifact_promise_mappings = [])\n", load_r, "Type of parameter `artifact_promise_mappings` doesn't match, expected `dict[str, typing.Callable]`, actual `list (repr: [])`");
    try refused("r = anon_rule(impl = len, attrs = {}, artifact_promise_mappings = {1: len})\n", load_r, "Type of parameter `artifact_promise_mappings` doesn't match, expected `dict[str, typing.Callable]`, actual `dict (repr: {1: <built-in function len>})`");
    try refused("r = anon_rule(impl = len, attrs = {}, artifact_promise_mappings = {\"o\": 1})\n", load_r, "Type of parameter `artifact_promise_mappings` doesn't match, expected `dict[str, typing.Callable]`, actual `dict (repr: {\"o\": 1})`");
}

test "anon_rule: Buck2's checks run in its order, a build file first, then the name, then each sorted attribute's type before its name" {
    try refused("r = 1\n", "anon_rule(impl = len, attrs = {\"name\": attrs.query()}, artifact_promise_mappings = {})\n", "`rule` can only be declared in bzl files");
    try refused("r = anon_rule(impl = len, attrs = {\"name\": attrs.string(), \"a\": attrs.query()}, artifact_promise_mappings = {})\n", load_r, "`name` is not a valid attribute name");
    // `labels` is a query and an internal attribute: the type is refused first.
    try refused("r = anon_rule(impl = len, attrs = {\"labels\": attrs.query()}, artifact_promise_mappings = {})\n", load_r, "Attr type `attrs.query()` is not supported for anon rules");
    try refused("r = anon_rule(impl = len, attrs = {\"visibility\": attrs.string(), \"b\": attrs.query()}, artifact_promise_mappings = {})\n", load_r, "Attr type `attrs.query()` is not supported for anon rules");
    try refused("r = anon_rule(impl = len, attrs = {\"visibility\": attrs.string(), \"compatible_with\": attrs.string()}, artifact_promise_mappings = {})\n", load_r, "User provided attribute `compatible_with` overrides internal attribute");
}

test "anon_rule: a configured_dep, alone or in a container, is refused by its type's name, as Buck2 refuses it" {
    try refused("r = anon_rule(impl = len, attrs = {\"d\": attrs.configured_dep()}, artifact_promise_mappings = {})\n", load_r, "Attr type `attrs.configured_dep()` is not supported for anon rules");
    try refused("r = anon_rule(impl = len, attrs = {\"d\": attrs.option(attrs.configured_dep())}, artifact_promise_mappings = {})\n", load_r, "Attr type `attrs.configured_dep()` is not supported for anon rules");
}

test "anon_rule: a transition dep or a query, at any depth, is refused naming the innermost type" {
    try refused(tr_bzl ++ "r = anon_rule(impl = len, attrs = {\"d\": attrs.list(attrs.transition_dep(cfg = tr))}, artifact_promise_mappings = {})\n", load_r, "Attr type `attrs.transition_dep()` is not supported for anon rules");
    try refused("r = anon_rule(impl = len, attrs = {\"d\": attrs.dict(attrs.query(), attrs.int())}, artifact_promise_mappings = {})\n", load_r, "Attr type `attrs.query()` is not supported for anon rules");
    try refused("r = anon_rule(impl = len, attrs = {\"d\": attrs.dict(attrs.string(), attrs.query())}, artifact_promise_mappings = {})\n", load_r, "Attr type `attrs.query()` is not supported for anon rules");
    try refused("r = anon_rule(impl = len, attrs = {\"d\": attrs.tuple(attrs.int(), attrs.one_of(attrs.query()))}, artifact_promise_mappings = {})\n", load_r, "Attr type `attrs.query()` is not supported for anon rules");
}

test "anon_rule: the types an anon rule may have are accepted, and the rule is a rule a build file may call, its defaults not printed" {
    const bzl =
        \\def _impl(ctx):
        \\    return []
        \\r = anon_rule(impl = _impl, doc = "an anon rule", attrs = {
        \\    "a": attrs.any(default = None),
        \\    "b": attrs.dict(attrs.string(), attrs.list(attrs.one_of(attrs.bool(), attrs.int())), default = {}),
        \\    "c": attrs.tuple(attrs.enum(["x"]), attrs.option(attrs.dep()), default = ("x", None)),
        \\    "d": attrs.list(attrs.source(), default = []),
        \\    "e": attrs.option(attrs.arg(), default = None),
        \\    "f": attrs.option(attrs.label(), default = None),
        \\    "g": attrs.list(attrs.exec_dep(), default = []),
        \\    "h": attrs.list(attrs.toolchain_dep(), default = []),
        \\}, artifact_promise_mappings = {"o": len})
        \\
    ;
    const fs = files(bzl, load_r ++ "r(name = \"x\")\n");
    try kit.expectJson(&fs, .{},
        \\[
        \\  {
        \\    "buck.type":"root//rules/r.bzl:r",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"x",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"]
        \\  }
        \\]
        \\
    );
}
