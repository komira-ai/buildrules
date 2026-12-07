"""The build setting of a program: where it runs (mopm's spec/unit-graph.md, "Build setting"; docs/contract.md, section 12.14).

A unit graph of format 7 (mopm 0.0.159) has `runs_on` and, on a machine, `host` in the profile of each `bin` and `test` unit of a package whose mopm.toml has `[build]`:

    "profile": {"opt": 3, "assert": "none", "debug": false, "runs_on": "machine", "host": "owned"}

That is the manifest's setting. It is part of the unit's slice, and `mopm unit build` reads it there and writes the defines (`-D MOPM_RUNS_ON=<place>`, and on a machine
`-D MOPM_HOST=<host>`), so these rules pass nothing for it. A `lib` unit never has it, and a graph in which no unit has it is format 6, byte for byte as before.

The per-build override is the target platform's, as the ISA level is (rules/isa.bzl): the constraint `buildrules//platforms:runs_on` (`runs_on_aws_lambda`,
`runs_on_cloud_run`, `runs_on_machine`) and `buildrules//platforms:host` (`host_shared`, `host_owned`). A `bin` or `test` unit configured for a platform with either is
given `--runs-on <place>`, `--host <host>` or both, which `mopm unit build` merges over the profile (`--runs-on` replaces the profile's whole setting, `--host` alone keeps
its `runs_on`) and checks; a platform with neither gives no flag, so every action is what it was. The flags are on the action's command line, so its key moves with them,
and a platform with another value is another configuration, so the unit's output is at another path: outputs are named by the configured target (the action), never by
the unit's `key`, and two overrides of one unit are two outputs.
"""

# The first unit graph format whose profiles may say where a program runs.
SETTING_FORMAT = 7

# The keys of a profile that are the setting.
SETTING_KEYS = ["runs_on", "host"]

# The places and hosts mopm knows, as `--runs-on` and `--host` spell them; the constraint values are named `runs_on_<place>` and `host_<host>` with `_` for `-`.
RUNS_ON = ["aws-lambda", "cloud-run", "machine"]
HOSTS = ["shared", "owned"]

def value_name(value):
    """The part of a constraint value's name that spells `value`: `aws-lambda` -> `aws_lambda`."""
    return value.replace("-", "_")

def check_setting_keys(who, graph, refuse = fail):
    """`runs_on` and `host` of a unit's profile are format 7 keys: a graph of an older format that has them was not printed by a mopm that knows what they mean, and the
    pinned mopm would build the program for no place. `refuse` is `fail` in a build; a test passes a recorder (rules/rust/refusal.bzl)."""
    fmt = graph["unit_graph"]
    if fmt >= SETTING_FORMAT:
        return
    for u in graph["units"]:
        profile = u.get("profile")
        if type(profile) != "dict":
            continue
        for k in SETTING_KEYS:
            if k in profile:
                refuse("{}: {} has `{}` in its profile in a graph of format {}; it is a format {} key: run `buildrules mojo sync`".format(who, u["id"], k, fmt, SETTING_FORMAT))

def keep_setting(profile, own):
    """`profile` (the profile a coverage build gives a test in place of its own) with the setting of the unit's own profile `own`: the setting chooses the program that
    is compiled (the entry a test of a program's code builds), so the coverage build measures the program the test run ran. A unit without a setting gets `profile` as it is."""
    out = dict(profile)
    for k in SETTING_KEYS:
        if type(own) == "dict" and k in own:
            out[k] = own[k]
    return out

def setting_args(runs_on, host):
    """The flags of `mopm unit build` for the per-build override: `--runs-on <place>` and `--host <host>` for each that is set, in that order; none for neither."""
    args = []
    if runs_on:
        args += ["--runs-on", runs_on]
    if host:
        args += ["--host", host]
    return args

def runs_on_of_platform():
    """The place the target platform asks for (its `buildrules//platforms:runs_on` value), or None for a platform that asks for none."""
    branches = {"buildrules//platforms:runs_on_is_" + value_name(v): v for v in RUNS_ON}
    branches["DEFAULT"] = None
    return select(branches)

def host_of_platform():
    """The host the target platform asks for (its `buildrules//platforms:host` value), or None for a platform that asks for none."""
    branches = {"buildrules//platforms:host_is_" + h: h for h in HOSTS}
    branches["DEFAULT"] = None
    return select(branches)
