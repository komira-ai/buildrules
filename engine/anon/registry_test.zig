//! `AnonTarget`, `AnonTargets`, this module's `ctx.actions` and the promise artifacts of the mappings of an anon rule: what each gives,
//! what the analysis asserts of them, and the refusals.

const std = @import("std");
const kit = @import("kit_test.zig");

/// An anon rule `a` with a string attribute `v`: it writes `<v>.txt` holding `v` (with no content-based path) and gives `P(x = v)`; its
/// mapping `out` is that output.
const rule_a =
    \\def _a_impl(ctx):
    \\    out = ctx.actions.write(ctx.attrs.v + ".txt", ctx.attrs.v, has_content_based_path = False)
    \\    return [DefaultInfo(default_output = out), P(x = ctx.attrs.v)]
    \\
    \\a = anon_rule(impl = _a_impl, attrs = {"v": attrs.string(default = "a")}, artifact_promise_mappings = {
    \\    "out": lambda p: p[DefaultInfo].default_outputs[0],
    \\})
    \\
;

/// An anon rule `c` that writes `c.txt` with a content-based path; its mapping `cb` is that output.
const rule_c =
    \\def _c_impl(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write("c.txt", "c", has_content_based_path = True))]
    \\
    \\c = anon_rule(impl = _c_impl, attrs = {}, artifact_promise_mappings = {"cb": lambda p: p[DefaultInfo].default_outputs[0]})
    \\
;

/// The record of the analysis of `a` with `v` unset, its key's digits `{#0}`.
const a_record = "\nwrite a.txt [] -> [out/anon/a__{#0}/a.txt]: \"a\"";

test "AnonTarget: its repr, type, attributes and artifacts are Buck2's (defect: a mapping missing from artifacts())" {
    try kit.expectBodyAt(rule_a,
        \\    x = ctx.actions.anon_target(a, {})
        \\    return [DefaultInfo(), OutInfo(out = [repr(x), type(x), dir(x), x.artifacts().keys(), hasattr(x, "nope")])]
    , "[\"<anon target declared at @>\", \"AnonTarget\", [\"artifact\", \"artifacts\", \"promise\"], [\"out\"], False]" ++ a_record, &.{"ctx.actions.anon_target(a, {})"});
}

test "AnonTarget: a rule() has no artifacts, and a name that is no mapping, or no string, is refused (defect: None given)" {
    const plain =
        \\def _p_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\plain = rule(impl = _p_impl, attrs = {})
        \\
    ;
    try kit.expectBody(plain,
        \\    return [DefaultInfo(), OutInfo(out = ctx.actions.anon_target(plain, {}).artifacts())]
    , "{}");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(a, {}).artifact("nope")
        \\    return [DefaultInfo()]
    , "artifact with name `nope` was not found");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(a, {}).artifact(1)
        \\    return [DefaultInfo()]
    , "artifact: for parameter name: got int, want str");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(a, {}).artifacts(1)
        \\    return [DefaultInfo()]
    , "artifacts: got 1 arguments, want at most 0");
}

/// A `rule()` `plain`, which has no artifact promise mappings, analysed with no action.
const rule_plain =
    \\def _p_impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\plain = rule(impl = _p_impl, attrs = {})
    \\
;

test "AnonTarget: artifact() of a rule(), which has no mappings, refuses every name (defect: a missing mapping list taken as an error of its own)" {
    try kit.expectBodyRefused(rule_plain,
        \\    ctx.actions.anon_target(plain, {}).artifact("out")
        \\    return [DefaultInfo()]
    , "artifact with name `out` was not found");
}

test "AnonTarget, AnonTargets: each type matches its own values, in isinstance and an annotation, and no other value (defect: any host value matched)" {
    try kit.expectBody(rule_plain,
        \\    x = ctx.actions.anon_target(plain, {})
        \\    xs = ctx.actions.anon_targets([(plain, {})])
        \\    def typed(t: AnonTarget) -> AnonTarget:
        \\        return t
        \\    out = [isinstance(typed(x), AnonTarget), isinstance(xs, AnonTargets), isinstance(x, AnonTargets), isinstance(xs, AnonTarget), isinstance("s", AnonTarget)]
        \\    return [DefaultInfo(), OutInfo(out = out)]
    , "[True, True, False, False, False]");
}

test "AnonTargets: each pair is an anon target, and the promise the list of their providers (defect: one pair dropped)" {
    try kit.expectBodyAt(rule_a,
        \\    xs = ctx.actions.anon_targets([(a, {"v": "one"}), (a, {"v": "two"})])
        \\    t = [repr(xs), type(xs), dir(xs), len(xs.anon_targets), type(xs.anon_targets[1]), hasattr(xs, "nope")]
        \\    return xs.promise.map(lambda ps: [DefaultInfo(), OutInfo(out = t + [p[P].x for p in ps])])
    ,
        \\["<anon targets declared at @>", "AnonTargets", ["anon_targets", "promise"], 2, "AnonTarget", False, "one", "two"]
        \\write one.txt [] -> [out/anon/a__{#0}/one.txt]: "one"
        \\write two.txt [] -> [out/anon/a__{#1}/two.txt]: "two"
    , &.{"ctx.actions.anon_targets([(a, {\"v\": \"one\"}), (a, {\"v\": \"two\"})])"});
}

test "AnonTargets: rules that are not a list or tuple of (rule, dict) pairs are refused, naming the parameter (defect: taken)" {
    const want = "anon_targets: for parameter rules: got ";
    const types = ", want list[(Rule, dict[str, typing.Any])] | tuple[(Rule, dict[str, typing.Any]), ...]";
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_targets(a)
        \\    return [DefaultInfo()]
    , want ++ "Rule" ++ types);
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_targets([(a, {}, 1)])
        \\    return [DefaultInfo()]
    , want ++ "list" ++ types);
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_targets(((1, {}),))
        \\    return [DefaultInfo()]
    , want ++ "tuple" ++ types);
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_targets([(a, [])])
        \\    return [DefaultInfo()]
    , want ++ "list" ++ types);
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_targets([[a, {}]])
        \\    return [DefaultInfo()]
    , want ++ "list" ++ types);
}

test "anon_target: a rule that is not one, attrs that are no dict of strings, or an execution group, are refused (defect: taken)" {
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(1, {})
        \\    return [DefaultInfo()]
    , "anon_target: for parameter rule: got int, want Rule");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(a, [])
        \\    return [DefaultInfo()]
    , "anon_target: for parameter attrs: got list, want dict[str, typing.Any]");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(a, {1: 2})
        \\    return [DefaultInfo()]
    , "anon_target: for parameter attrs: got dict, want dict[str, typing.Any]");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(a, {}, exec_group = "g")
        \\    return [DefaultInfo()]
    , "anon_target: for parameter exec_group: got string, want None");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_targets([], exec_group = "g")
        \\    return [DefaultInfo()]
    , "anon_targets: for parameter exec_group: got string, want None");
}

test "anon_target: an execution group of None is no group (defect: refused)" {
    try kit.expectBody(rule_a,
        \\    ctx.actions.anon_target(a, {}, exec_group = None)
        \\    ctx.actions.anon_targets([], exec_group = None)
        \\    return [DefaultInfo()]
    , "ok" ++ a_record);
}

test "ctx.actions: it is the ctx.actions it was made over, with this module's methods (defect: a method of either missing)" {
    try kit.expectBody("",
        \\    names = dir(ctx.actions)
        \\    return [DefaultInfo(), OutInfo(out = [repr(ctx.actions), [n for n in ["anon_target", "anon_targets", "assert_has_content_based_path", "assert_short_path", "write", "tset"] if n in names], names == sorted(names), hasattr(ctx.actions, "nope")])]
    , "[\"<ctx.actions>\", [\"anon_target\", \"anon_targets\", \"assert_has_content_based_path\", \"assert_short_path\", \"write\", \"tset\"], True, False]");
}

test "promise artifact: before the analysis of its anon target it has no owner, and its short path is the one asserted (defect: read too early)" {
    try kit.expectBodyAt(rule_a,
        \\    ctx.actions.anon_target(a, {}).artifact("out").owner
        \\    return [DefaultInfo()]
    , "error: cannot access owner on unresolved promise artifact (<promise artifact declared at @>)", &.{"ctx.actions.anon_target(a, {}).artifact(\"out\")"});
    try kit.expectBodyAt(rule_a,
        \\    ctx.actions.anon_target(a, {}).artifact("out").short_path
        \\    return [DefaultInfo()]
    , "error: `short_path` was called on promise artifact (<promise artifact declared at @>), but no short path was promised. To access the short path on an unresolved promise artifact, `short_path` arg needs to be passed into `artifact_promise()`", &.{"ctx.actions.anon_target(a, {}).artifact(\"out\")"});
    try kit.expectBodyAt(rule_a,
        \\    y = ctx.actions.assert_short_path(ctx.actions.anon_target(a, {}).artifact("out"), short_path = "a.txt")
        \\    ctx.actions.write("c.txt", y)
        \\    return [DefaultInfo(), OutInfo(out = [repr(y), y.short_path, y.basename, y.extension, y.is_source, type(y)])]
    ,
        \\["<promise artifact declared at @ with short_path `a.txt`>", "a.txt", "a.txt", ".txt", False, "Artifact"]
        \\write c.txt [] -> [{t}/c.txt]: "out/anon/a__{#0}/a.txt"
    ++ a_record, &.{"ctx.actions.anon_target(a, {}).artifact(\"out\")"});
}

test "promise artifact: once its anon target is analysed it reads as the artifact it resolved to, with no owner (defect: still refused)" {
    try kit.expectBodyAt(rule_a,
        \\    x = ctx.actions.anon_target(a, {}).artifact("out")
        \\    return ctx.actions.anon_target(a, {}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = [x.short_path, x.basename, x.owner, repr(x)])])
    , "[\"a.txt\", \"a.txt\", None, \"<promise artifact declared at @ resolved to <build artifact a.txt bound to anon//:a (anon: {#0}) (<unspecified>)>>\"]" ++ a_record, &.{"ctx.actions.anon_target(a, {}).artifact(\"out\")"});
}

test "promise artifact: it is no output, and cannot be projected or encoded as JSON (defect: taken)" {
    try kit.expectBodyAt(rule_a,
        \\    ctx.actions.write(ctx.actions.anon_target(a, {}).artifact("out").as_output(), "x")
        \\    return [DefaultInfo()]
    , "error: attempted to use promise artifact <promise artifact declared at @> as the output of an action, but only declared artifacts can be used as an output", &.{"ctx.actions.anon_target(a, {}).artifact(\"out\")"});
    try kit.expectBodyAt(rule_a,
        \\    ctx.actions.anon_target(a, {}).artifact("out").project("x")
        \\    return [DefaultInfo()]
    , "error: promise artifact (<promise artifact declared at @>) cannot be projected", &.{"ctx.actions.anon_target(a, {}).artifact(\"out\")"});
    try kit.expectBodyRefused(rule_a,
        \\    json.encode(ctx.actions.anon_target(a, {}).artifact("out"))
        \\    return [DefaultInfo()]
    , "Operation `serde::serialize` not supported on type `Artifact`");
}

test "promise artifact: an action reads it as the artifact it resolved to (defect: the input missing)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {}).artifact("out")
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.run(["cat", x, o.as_output()], category = "c")
        \\    return [DefaultInfo()]
    ,
        \\ok
        \\c - [out out/anon/a__{#0}/a.txt (anon//:a (anon: {#0}) (<unspecified>)) #0] -> [{t}/o]: "cat" "out/anon/a__{#0}/a.txt" "{t}/o"
    ++ a_record);
}

test "promise artifact: given to another anon target as a source, that target reads the artifact (defect: unresolved there)" {
    try kit.expectBody(rule_a ++
        \\def _b_impl(ctx):
        \\    return [DefaultInfo(), P(x = [ctx.attrs.s.short_path, repr(ctx.attrs.s)])]
        \\
        \\b = anon_rule(impl = _b_impl, attrs = {"s": attrs.source()}, artifact_promise_mappings = {})
        \\
    ,
        \\    x = ctx.actions.anon_target(a, {"v": "z"}).artifact("out")
        \\    return ctx.actions.anon_target(b, {"s": x}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    ,
        \\["z.txt", "<promise artifact resolved to <build artifact z.txt bound to anon//:a (anon: {#0}) (<unspecified>)>>"]
        \\write z.txt [] -> [out/anon/a__{#0}/z.txt]: "z"
    );
}

test "promise artifact: a short path asserted before it is given to another anon target is checked there (defect: unchecked)" {
    try kit.expectBodyRefused(rule_a ++
        \\def _b_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\b = anon_rule(impl = _b_impl, attrs = {"s": attrs.source()}, artifact_promise_mappings = {})
        \\
    ,
        \\    x = ctx.actions.assert_short_path(ctx.actions.anon_target(a, {}).artifact("out"), short_path = "y.txt")
        \\    return ctx.actions.anon_target(b, {"s": x}).promise.map(lambda p: [DefaultInfo()])
    , "assert_short_path() was called with `short_path = y.txt`, but it did not match the artifact's actual short path: `a.txt`");
}

test "assert_short_path: the last assertion of a promise is the one checked (defect: the first kept)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {}).artifact("out")
        \\    ctx.actions.assert_short_path(x, short_path = "no.txt")
        \\    ctx.actions.assert_short_path(x, short_path = "a.txt")
        \\    return [DefaultInfo()]
    , "ok" ++ a_record);
}

test "assert_short_path: what is no promise artifact, or a path that is not a relative string, is refused (defect: taken)" {
    try kit.expectBodyAt(rule_a,
        \\    ctx.actions.assert_short_path(ctx.actions.write("w", "x"), short_path = "w")
        \\    return [DefaultInfo()]
    , "error: Only promise artifacts are accepted here, got `<build artifact w declared at @ bound to root//:t ({L})>`", &.{"ctx.actions.write(\"w\", \"x\")"});
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.assert_short_path(ctx.actions.anon_target(a, {}).artifact("out"), short_path = "/w")
        \\    return [DefaultInfo()]
    , "expected a relative path but got an absolute path instead: `/w`");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.assert_short_path(ctx.actions.anon_target(a, {}).artifact("out"), short_path = 1)
        \\    return [DefaultInfo()]
    , "assert_short_path: for parameter short_path: got int, want str");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.assert_has_content_based_path(1)
        \\    return [DefaultInfo()]
    , "assert_has_content_based_path: for parameter artifact: got int, want Artifact");
}

test "assert_short_path: a mismatch is refused (defect: the mismatch passes)" {
    try kit.expectBodyRefused(rule_a,
        \\    x = ctx.actions.anon_target(a, {})
        \\    ctx.actions.assert_short_path(x.artifact("out"), short_path = "b.txt")
        \\    return [DefaultInfo()]
    , "assert_short_path() was called with `short_path = b.txt`, but it did not match the artifact's actual short path: `a.txt`");
}

test "assert_has_content_based_path: an artifact of a content-based path must be asserted to have one, and only such (defect: unchecked)" {
    try kit.expectBodyRefused(rule_c,
        \\    ctx.actions.anon_target(c, {}).artifact("cb")
        \\    return [DefaultInfo()]
    , "Artifact promise resolved to artifact that uses content based paths. Call `actions.assert_has_content_based_path` on the promised artifact to assert that.\n  Promise ID: anon//:c (anon: {#0}) (<unspecified>)#0\n  Artifact: <build artifact c.txt bound to anon//:c (anon: {#0}) (<unspecified>)>");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.assert_has_content_based_path(ctx.actions.anon_target(a, {}).artifact("out"))
        \\    return [DefaultInfo()]
    , "Artifact promise resolved to artifact that does not use content based paths. Remove the `actions.assert_has_content_based_path` on the promised artifact.\n  Promise ID: anon//:a (anon: {#0}) (<unspecified>)#0\n  Artifact: <build artifact a.txt bound to anon//:a (anon: {#0}) (<unspecified>)>");
    try kit.expectBody(rule_c,
        \\    x = ctx.actions.assert_has_content_based_path(ctx.actions.anon_target(c, {}).artifact("cb"))
        \\    return [DefaultInfo(), OutInfo(out = type(x))]
    ,
        \\"Artifact"
        \\write c.txt [] -> [out/anon/c__{#0}/c.txt]: "c"
    );
}

test "artifact_promise_mappings: a mapping whose function gives no artifact fails the analysis (defect: the promise left unresolved)" {
    try kit.expectBodyRefused(
        \\def _m_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\m = anon_rule(impl = _m_impl, attrs = {}, artifact_promise_mappings = {"o": lambda p: "s"})
        \\
    ,
        \\    ctx.actions.anon_target(m, {})
        \\    return [DefaultInfo()]
    , "Resolved promise of the artifact promise was not an artifact (was `\"s\"`)");
}

test "anon_target: an anon target that asks for itself is refused (defect: the analysis never ends)" {
    try kit.expectBodyRefused(
        \\def _s_impl(ctx):
        \\    return ctx.actions.anon_target(s, {}).promise.map(lambda p: [DefaultInfo()])
        \\
        \\s = anon_rule(impl = _s_impl, attrs = {}, artifact_promise_mappings = {})
        \\
    ,
        \\    return ctx.actions.anon_target(s, {}).promise.map(lambda p: [DefaultInfo()])
    , "anon target `anon//:s (anon: {#0}) (<unspecified>)` asks for its own analysis");
}

test "anon_target: a rule() is an anon target's rule too, and an anon target's actions follow the target's own (defect: dropped)" {
    try kit.expectBody(
        \\def _r_impl(ctx):
        \\    ctx.actions.write("r.txt", "r", has_content_based_path = False)
        \\    return [DefaultInfo(), P(x = str(ctx.label))]
        \\
        \\plain = rule(impl = _r_impl, attrs = {})
        \\
    ,
        \\    ctx.actions.write("own.txt", "own")
        \\    return ctx.actions.anon_target(plain, {}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    ,
        \\"anon//:plain (<unspecified>)"
        \\write own.txt [] -> [{t}/own.txt]: "own"
        \\write r.txt [] -> [out/anon/plain__{#0}/r.txt]: "r"
    );
}

test "ctx.actions: anon_target, anon_targets and the assertions refuse a call missing an argument, naming it (defect: taken)" {
    inline for (.{
        .{ "ctx.actions.anon_target()", "anon_target: missing argument for rule" },
        .{ "ctx.actions.anon_targets()", "anon_targets: missing argument for rules" },
        .{ "ctx.actions.assert_short_path()", "assert_short_path: missing argument for artifact" },
        .{ "ctx.actions.assert_has_content_based_path()", "assert_has_content_based_path: missing argument for artifact" },
        .{ "ctx.actions.anon_target(a, {}).artifact()", "artifact: missing argument for name" },
    }) |case| {
        try kit.expectBodyRefused(rule_a, "    " ++ case[0] ++ "\n    return [DefaultInfo()]", case[1]);
    }
}

test "AnonTarget: artifact() finds a mapping after the first, and gives its promise (defect: only the first found)" {
    try kit.expectBody(
        \\def _t_impl(ctx):
        \\    return [DefaultInfo(default_output = ctx.actions.write("t.txt", "t", has_content_based_path = False))]
        \\
        \\t2 = anon_rule(impl = _t_impl, attrs = {}, artifact_promise_mappings = {
        \\    "first": lambda p: p[DefaultInfo].default_outputs[0],
        \\    "second": lambda p: p[DefaultInfo].default_outputs[0],
        \\})
        \\
    ,
        \\    x = ctx.actions.assert_short_path(ctx.actions.anon_target(t2, {}).artifact("second"), short_path = "t.txt")
        \\    return [DefaultInfo(), OutInfo(out = type(x))]
    ,
        \\"Artifact"
        \\write t.txt [] -> [out/anon/t2__{#0}/t.txt]: "t"
    );
}

test "assert_short_path, assert_has_content_based_path: an assertion on one promise is not read for another (defect: the other checked against it)" {
    try kit.expectBody(rule_a ++ rule_c,
        \\    x = ctx.actions.assert_has_content_based_path(ctx.actions.anon_target(c, {}).artifact("cb"))
        \\    y = ctx.actions.assert_short_path(ctx.actions.anon_target(a, {}).artifact("out"), short_path = "a.txt")
        \\    return [DefaultInfo(), OutInfo(out = [type(x), type(y)])]
    ,
        \\["Artifact", "Artifact"]
        \\write c.txt [] -> [out/anon/c__{#0}/c.txt]: "c"
        \\write a.txt [] -> [out/anon/a__{#1}/a.txt]: "a"
    );
}

test "anon_target: exec_group = DefaultExecGroup is no group, a named group is refused by name, a rule with groups is refused" {
    try kit.expectBody(rule_a,
        \\    ctx.actions.anon_target(a, {}, exec_group = DefaultExecGroup)
        \\    ctx.actions.anon_targets([], exec_group = DefaultExecGroup)
        \\    return [DefaultInfo()]
    , "ok" ++ a_record);
    try kit.expectBodyRefused(rule_a ++ "Link = exec_group()\n",
        \\    ctx.actions.anon_target(a, {}, exec_group = Link)
        \\    return [DefaultInfo()]
    , "ctx.actions.anon_target: named execution groups are not supported by the engine yet");
    try kit.expectBodyRefused(rule_a ++ "Link = exec_group()\n",
        \\    ctx.actions.anon_targets([], exec_group = Link)
        \\    return [DefaultInfo()]
    , "ctx.actions.anon_targets: named execution groups are not supported by the engine yet");
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(a, {}, exec_group = exec_group())
        \\    return [DefaultInfo()]
    , "Execution group has not yet been assigned to a global");
    try kit.expectBodyRefused(rule_a ++ "Link = exec_group()\ng = rule(impl = len, attrs = {}, exec_groups = [Link])\n",
        \\    ctx.actions.anon_target(g, {})
        \\    return [DefaultInfo()]
    , "Rule `g` declares execution groups, which anon targets do not have. Use a rule without execution groups, and pass `exec_group` to `anon_target()` to run it on the platform of one of the caller's groups");
}
