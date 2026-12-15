//! The builtin providers of configuration and `CommandExecutorConfig` (config_info.zig) as an implementation makes them, through the
//! analysis of `//pkg:t`, whose attribute `o` is the label `//pkg:o` (kit `expectOutcome`, each also run with allocations refused).

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");

/// `pkg/defs.bzl` with a rule whose implementation returns `DefaultInfo()` and `OutInfo(out = <expr>)`, read with `ctx`, `t` (the
/// target label of `//pkg:t`), `o` (that of `//pkg:o`), `s` (a constraint setting of `t` with no default), `d` (one of `o` with the
/// default `t`), `v` (a value of `s`, `t`) and `w` (a value of `d`, `o`); and the targets `//pkg:o` and `//pkg:t`.
fn shows(comptime expr: []const u8) [2][2][]const u8 {
    return pt.files(
        \\OutInfo = provider(fields = ["out"])
        \\def _shows(ctx):
        \\    t = ctx.label.raw_target()
        \\    o = ctx.attrs.o.raw_target()
        \\    s = ConstraintSettingInfo(label = t)
        \\    d = ConstraintSettingInfo(label = o, default = ConstraintValueInfo(setting = s, label = t).label)
        \\    v = ConstraintValueInfo(setting = s, label = t)
        \\    w = ConstraintValueInfo(setting = d, label = o)
        \\    return [DefaultInfo(), OutInfo(out =
    ++ " " ++ expr ++ ")]\n" ++
        \\r = rule(impl = _shows, attrs = {"o": attrs.label(default = "//pkg:o")})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "o")
        \\r(name = "t")
        \\
    );
}

fn expectShows(comptime expr: []const u8, comptime want: []const u8) !void {
    const fs = shows(expr);
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=" ++ want ++ ")])");
}

fn expectShowsRefused(comptime expr: []const u8, message: []const u8) !void {
    const fs = shows(expr);
    try kit.expectRefused(&fs, "//pkg:t", message);
}

const s_repr = "ConstraintSettingInfo(label=root//pkg:t, default=None)";
const v_repr = "ConstraintValueInfo(setting=" ++ s_repr ++ ", label=root//pkg:t)";
const d_repr = "ConstraintSettingInfo(label=root//pkg:o, default=root//pkg:t)";
const w_repr = "ConstraintValueInfo(setting=" ++ d_repr ++ ", label=root//pkg:o)";

test "config info: a constraint setting and value hold target labels, the value's label made a ProvidersLabel" {
    try expectShows("[s, v, w]", "[" ++ s_repr ++ ", " ++ v_repr ++ ", " ++ w_repr ++ "]");
    try expectShows("[type(v.label), v.label.sub_target, v.label.name, type(s), type(ConstraintSettingInfo), dir(v.label), repr(v.label.raw_target())]", "[\"ProvidersLabel\", None, \"t\", \"ConstraintSettingInfo\", \"constraint_setting_info_callable\", [\"cell\", \"name\", \"package\", \"path\", \"raw_target\", \"sub_target\"], \"root//pkg:t\"]");
    try expectShows("ConstraintValueInfo(setting = s, label = v.label) == v", "True");
    try expectShowsRefused("ConstraintSettingInfo(label = ctx.label)", "Type of parameter `label` doesn't match, expected `TargetLabel`, actual `Label (repr: root//pkg:t ({L}))`");
    try expectShowsRefused("ConstraintSettingInfo(label = t, default = t)", "Type of parameter `default` doesn't match, expected `None | ProvidersLabel`, actual `TargetLabel (repr: root//pkg:t)`");
    try expectShowsRefused("ConstraintValueInfo(setting = s, label = \"x\")", "Type of parameter `label` doesn't match, expected `ProvidersLabel | TargetLabel`, actual `string (repr: \"x\")`");
    try expectShowsRefused("ConstraintValueInfo(setting = v, label = t)", "Type of parameter `setting` doesn't match, expected `ConstraintSettingInfo`, actual `ConstraintValueInfo (repr: ConstraintValueInfo(setting=Constr<<...>>abel=root//pkg:t))`");
}

test "config info: a configuration copies its constraints, which must match their keys, and keeps its values" {
    try expectShows("ConfigurationInfo(constraints = {t: v}, values = {\"a.b\": \"1\"})", "ConfigurationInfo(constraints={root//pkg:t: " ++ v_repr ++ "}, values={\"a.b\": \"1\"}, root_values={})");
    try expectShows("(lambda k: (lambda c: (k.clear(), len(c.constraints)))(ConfigurationInfo(constraints = k, values = {})))({t: v})", "(None, 1)");
    try expectShows("(lambda vs: (lambda c: (vs.clear(), c.values))(ConfigurationInfo(constraints = {}, values = vs)))({\"a.b\": \"1\"})", "(None, {})");
    try expectShowsRefused("ConfigurationInfo(constraints = {o: v}, values = {})", "key `root//pkg:o` in constraints dict does not match constraint value `" ++ v_repr ++ "`");
    try expectShowsRefused("ConfigurationInfo(constraints = {}, values = {\"a.b\": \"1\"}, root_values = {\"a.b\": \"2\"})", "key `a.b` appears in both `values` and `root_values`; a buckconfig may only be checked in one cell");
    try expectShowsRefused("ConfigurationInfo(constraints = {t: s}, values = {})", "Type of parameter `constraints` doesn't match, expected `dict[TargetLabel, ConstraintValueInfo]`, actual `dict (repr: {root//pkg:t: ConstraintSettingInf<<...>>t, default=None)})`");
    try expectShowsRefused("ConfigurationInfo(constraints = {})", "ConfigurationInfo: missing argument for values");
}

test "config info: a key of values or root_values is section.key, as Buck2 parses a buckconfig pair" {
    try expectShows("ConfigurationInfo(constraints = {}, values = {\" a.b\": \"1\", \"a.b.c\": \"2\"}, root_values = {\"x.y\": \"3\"}).root_values", "{\"x.y\": \"3\"}");
    const cases = .{
        .{ "ab", "Could not find section separator (`.`) in pair `ab`" },
        .{ "a .b", "Contains whitespace in key-value pair `a .b`" },
        .{ "a.b c", "Contains whitespace in key-value pair `a.b c`" },
        .{ ".b", "Expected key-value in format of `section.key=value` but only got `.b`" },
        .{ "a.", "Expected key-value in format of `section.key=value` but only got `a.`" },
    };
    inline for (cases) |c| {
        try expectShowsRefused("ConfigurationInfo(constraints = {}, values = {\"" ++ c[0] ++ "\": \"1\"})", c[1]);
    }
    try expectShowsRefused("ConfigurationInfo(constraints = {}, values = {}, root_values = {\"ab\": \"1\"})", "Could not find section separator (`.`) in pair `ab`");
}

test "config info: get, insert and pop read and change the constraints, falling back to the setting's default; copy copies" {
    try expectShows("(lambda c: [c.get(s), c.get(d), c.insert(w), c.get(d), c.pop(d), c.pop(d), c.pop(s), c.get(s)])(ConfigurationInfo(constraints = {t: v}, values = {}))", "[" ++ v_repr ++ ", ConstraintValueInfo(setting=" ++ d_repr ++ ", label=root//pkg:t), ConstraintValueInfo(setting=" ++ d_repr ++ ", label=root//pkg:t), " ++ w_repr ++ ", " ++ w_repr ++ ", ConstraintValueInfo(setting=" ++ d_repr ++ ", label=root//pkg:t), " ++ v_repr ++ ", None]");
    try expectShows("(lambda c: (lambda k: (c.insert(w), c.constraints == k.constraints, k.values == c.values, len(k.constraints)))(c.copy()))(ConfigurationInfo(constraints = {t: v}, values = {\"a.b\": \"1\"}))", "(ConstraintValueInfo(setting=" ++ d_repr ++ ", label=root//pkg:t), False, True, 1)");
    try expectShows("(lambda c: (c.insert(v), c.insert(v)))(ConfigurationInfo(constraints = {}, values = {}))", "(None, " ++ v_repr ++ ")");
    try expectShows("[dir(ConfigurationInfo(constraints = {}, values = {})), hasattr(ConfigurationInfo(constraints = {}, values = {}), \"nope\")]", "[[\"constraints\", \"copy\", \"get\", \"insert\", \"pop\", \"root_values\", \"values\"], False]");
    try expectShowsRefused("ConfigurationInfo(constraints = {}, values = {}).get(v)", "Type of parameter `key` doesn't match, expected `ConstraintSettingInfo`, actual `ConstraintValueInfo (repr: ConstraintValueInfo(setting=Constr<<...>>abel=root//pkg:t))`");
    try expectShowsRefused("ConfigurationInfo(constraints = {}, values = {}).insert(s)", "Type of parameter `value` doesn't match, expected `ConstraintValueInfo`, actual `ConstraintSettingInfo (repr: ConstraintSettingInfo(label=root//pkg:t, default=None))`");
    try expectShowsRefused("ConfigurationInfo(constraints = {}, values = {}).copy(1)", "copy: got 1 arguments, want at most 0");
    try expectShowsRefused("ConfigurationInfo(constraints = {}, values = {}).get()", "get: missing argument for key");
    try expectShowsRefused("ConfigurationInfo(constraints = {}, values = {}).pop()", "pop: missing argument for key");
    try expectShows("(lambda c: (c.constraints.update({\"x\": 1}), c.get(s), c.pop(s), c.get(s)))(ConfigurationInfo(constraints = {t: v}, values = {}))", "(None, " ++ v_repr ++ ", " ++ v_repr ++ ", None)");
}

/// A configuration in a dependency's provider, frozen: `insert` and `pop` refuse to change it.
const frozen_defs =
    \\OutInfo = provider(fields = ["out"])
    \\def _b(ctx):
    \\    s = ConstraintSettingInfo(label = ctx.label.raw_target())
    \\    return [DefaultInfo(), OutInfo(out = (ConfigurationInfo(constraints = {}, values = {}), s, ConstraintValueInfo(setting = s, label = ctx.label.raw_target())))]
    \\b = rule(impl = _b, attrs = {})
    \\def _t(ctx):
    \\    c, s, v = ctx.attrs.d[OutInfo].out
    \\    if ctx.attrs.pop:
    \\        c.pop(s)
    \\    else:
    \\        c.insert(v)
    \\    return [DefaultInfo()]
    \\t = rule(impl = _t, attrs = {"d": attrs.dep(), "pop": attrs.bool()})
    \\
;

test "config info: a frozen configuration refuses insert and pop as a frozen dict does" {
    const insert = pt.files(frozen_defs,
        \\load("//pkg:defs.bzl", "b", "t")
        \\b(name = "b")
        \\t(name = "t", d = ":b", pop = False)
        \\t(name = "p", d = ":b", pop = True)
        \\
    );
    try kit.expectRefused(&insert, "//pkg:t", "cannot insert into frozen hash table");
    try kit.expectRefused(&insert, "//pkg:p", "cannot delete from frozen hash table");
}

const executor = "CommandExecutorConfig(local_enabled = True, remote_enabled = False)";

test "config info: platforms, execution platforms and their registration, as Buck2 has them" {
    try expectShows("PlatformInfo(label = \"p\", configuration = ConfigurationInfo(constraints = {}, values = {}))", "PlatformInfo(label=\"p\", configuration=ConfigurationInfo(constraints={}, values={}, root_values={}))");
    try expectShows("ExecutionPlatformRegistrationInfo(platforms = [ExecutionPlatformInfo(label = t, configuration = ConfigurationInfo(constraints = {}, values = {}), executor_config = " ++ executor ++ ")], fallback = \"error\")", "ExecutionPlatformRegistrationInfo(platforms=[ExecutionPlatformInfo(label=root//pkg:t, configuration=ConfigurationInfo(constraints={}, values={}, root_values={}), executor_config=CommandExecutorConfig(local_enabled=True, remote_enabled=False))], fallback=\"error\", exec_marker_constraint=None)");
    try expectShows("[ExecutionPlatformRegistrationInfo(platforms = [], fallback = \"use_unspecified\", exec_marker_constraint = \"m\").fallback, ExecutionPlatformRegistrationInfo(platforms = []).fallback]", "[\"use_unspecified\", None]");
    try expectShowsRefused("ExecutionPlatformInfo(label = t, configuration = ConfigurationInfo(constraints = {}, values = {\"a.b\": \"1\"}), executor_config = " ++ executor ++ ")", "`ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform");
    try expectShowsRefused("ExecutionPlatformInfo(label = t, configuration = ConfigurationInfo(constraints = {}, values = {}, root_values = {\"a.b\": \"1\"}), executor_config = " ++ executor ++ ")", "`ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform");
    try expectShowsRefused("ExecutionPlatformRegistrationInfo(platforms = [], fallback = \"foo\")", "expected an ExecutionPlatformInfo or one of the strings \"error\" or \"use_unspecified\", got `\"foo\"` (type `string`)");
    try expectShowsRefused("ExecutionPlatformRegistrationInfo(platforms = [], fallback = 1)", "Type of parameter `fallback` doesn't match, expected `None | str | ExecutionPlatformInfo`, actual `int (repr: 1)`");
    try expectShowsRefused("ExecutionPlatformInfo(label = t, configuration = ConfigurationInfo(constraints = {}, values = {}), executor_config = 1)", "Type of parameter `executor_config` doesn't match, expected `CommandExecutorConfig`, actual `int (repr: 1)`");
}

test "config info: CommandExecutorConfig is a value of its own type, with its arguments as attributes" {
    try expectShows("(lambda e: [type(e), e.local_enabled, e.other, dir(e), getattr(e, \"nope\", 0)])(CommandExecutorConfig(local_enabled = True, remote_enabled = False, other = [1]))", "[\"CommandExecutorConfig\", True, [1], [\"local_enabled\", \"other\", \"remote_enabled\"], 0]");
    try expectShowsRefused("CommandExecutorConfig(local_enabled = True)", "CommandExecutorConfig: missing argument for remote_enabled");
    const fs = shows("CommandExecutorConfig(local_enabled = True, remote_enabled = False, f = len)");
    try kit.expectOutcome(&fs, "//pkg:t", "storable false: Providers([" ++ pt.default_info ++ ", OutInfo(out=CommandExecutorConfig(local_enabled=True, remote_enabled=False, f=<built-in function len>))])");
}

test "config info: a dep-only incompatible info copies its rollouts, each key in lower snake case" {
    const rollout = "DepOnlyIncompatibleRollout(target_patterns = [\"root//foo/...\"], exclusions = [])";
    try expectShows("DepOnlyIncompatibleInfo(custom_soft_errors = {\"soft_error_one\": " ++ rollout ++ "})", "DepOnlyIncompatibleInfo(custom_soft_errors={\"soft_error_one\": DepOnlyIncompatibleRollout(target_patterns=[\"root//foo/...\"], exclusions=[])})");
    inline for (.{ "A", "a__b", "a_", "_a", "a1", "" }) |k| {
        try expectShowsRefused("DepOnlyIncompatibleInfo(custom_soft_errors = {\"" ++ k ++ "\": " ++ rollout ++ "})", "Invalid category, must be lower_snake_case, got `" ++ k ++ "`");
    }
    try expectShowsRefused("DepOnlyIncompatibleRollout(target_patterns = [1], exclusions = [])", "Type of parameter `target_patterns` doesn't match, expected `list[str]`, actual `list (repr: [1])`");
}
