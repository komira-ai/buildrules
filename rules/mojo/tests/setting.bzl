"""The build setting of a program in a unit graph of format 7 (rules/mojo/setting.bzl) and what the rules make of it (rules/mojo/defs.bzl): the checks of
rules/mojo/tests/BUCK.

The graph is mopm 0.0.159's real output for examples/mojo/build_setting (graph7.bzl). A check takes the way to refuse as an argument (rules/rust/refusal.bzl) and
refuses with what is wrong, so a test target is green only if nothing was.
"""

load("//rules/mojo:defs.bzl", "unit_slice")
load("//rules/mojo:names.bzl", "check_import_names")
load("//rules/mojo:setting.bzl", "check_setting_keys", "keep_setting", "setting_args")
load("//rules/mojo:system_libs.bzl", "check_graph_format")
load(":graph6.bzl", "GRAPH6_JSON")
load(":graph7.bzl", "GRAPH7_JSON")

GRAPH6 = json.decode(GRAPH6_JSON)
GRAPH7 = json.decode(GRAPH7_JSON)

LIB = "example/build_setting@0.1.0#mojo1.0.0/lib"
BIN = "example/build_setting@0.1.0#mojo1.0.0/bin:where"
TEST = "example/build_setting@0.1.0#mojo1.0.0/test:examples/mojo/build_setting/tests/test_build_setting.mojo"
APP_TEST6 = "example/app@0.1.0#mojo1.0.0/test:pkgs/app/tests/test_app.mojo"

# What mopm.toml of examples/mojo/build_setting says, as the profile writes it.
_SETTING = {"runs_on": "machine", "host": "owned"}

# The profile of a coverage build (rules/mojo/defs.bzl, `_COVERAGE_PROFILE`).
_COVERAGE = {"opt": 0, "assert": "all", "debug": True}

def _units(g):
    return {u["id"]: u for u in g["units"]}

def _setting_of(profile):
    return {k: profile[k] for k in ["runs_on", "host"] if k in profile}

def mopm_graph_of_format_seven_is_read(refuse = fail):
    """mopm 0.0.159's graph of a package with `[build]` is format 7: the format is one these rules read, the setting is in the profile of the program and of the test
    and of no library, and every key of format 6 (`import`) is read in it as before."""
    if GRAPH7["unit_graph"] != 7:
        refuse("the fixture is format {}, not 7".format(GRAPH7["unit_graph"]))
    check_graph_format("the committed unit graph", GRAPH7["unit_graph"], refuse)
    check_setting_keys("g", GRAPH7, refuse)
    check_import_names("g", GRAPH7, refuse)
    us = _units(GRAPH7)
    if sorted(us.keys()) != sorted([BIN, LIB, TEST]):
        refuse("the fixture holds the units {}".format(sorted(us.keys())))
        return
    for uid in [BIN, TEST]:
        if _setting_of(us[uid]["profile"]) != _SETTING:
            refuse("{} has the profile {}: the setting of mopm.toml is not in it".format(uid, us[uid]["profile"]))
    if _setting_of(us[LIB]["profile"]):
        refuse("the library has the profile {}: a library is built the same for every setting".format(us[LIB]["profile"]))

def a_slice_of_a_graph_of_format_seven_says_seven_and_keeps_the_setting(refuse = fail):
    """`mopm unit build` of mopm 0.0.159 reads 6 and 7 and writes the defines from the unit's profile: the slice of the program and of the test says 7 and carries the
    profile whole, the slice of the library has none, and the slice of the test cuts the library it imports to what a dependency is (no profile)."""
    us = _units(GRAPH7)
    for uid in [BIN, TEST]:
        s = unit_slice(GRAPH7, us, uid)
        if s["unit_graph"] != 7:
            refuse("the slice of {} says format {}".format(uid, s["unit_graph"]))
        got = _units(s)
        if got[uid]["profile"] != us[uid]["profile"]:
            refuse("the slice of {} has the profile {}, not the graph's {}".format(uid, got[uid]["profile"], us[uid]["profile"]))
        if "profile" in got.get(LIB, {}):
            refuse("the slice of {} gives the library it imports a profile: {}".format(uid, got[LIB]))
    lib = _units(unit_slice(GRAPH7, us, LIB))[LIB]
    if _setting_of(lib["profile"]):
        refuse("the slice of the library has the setting {}".format(lib["profile"]))

def a_coverage_slice_keeps_the_setting_of_the_test(refuse = fail):
    """The coverage build of a test replaces its profile (-O0, every assertion, debug information) and keeps its setting: the coverage run measures the program the test
    run ran. The bitcode profile of branch coverage is the same case."""
    us = _units(GRAPH7)
    for profile in [_COVERAGE, {"opt": 0, "assert": "all", "debug": False}]:
        got = _units(unit_slice(GRAPH7, us, TEST, profile))[TEST]["profile"]
        if got != dict(profile, **_SETTING):
            refuse("the coverage slice of the test has the profile {}, not {} with the setting {}".format(got, profile, _SETTING))

def a_coverage_slice_of_a_unit_without_a_setting_is_as_it_was(refuse = fail):
    """A unit of a package without `[build]` (format 6) gets the coverage profile exactly as before: nothing is added to it."""
    got = _units(unit_slice(GRAPH6, _units(GRAPH6), APP_TEST6, _COVERAGE))[APP_TEST6]["profile"]
    if got != _COVERAGE:
        refuse("the coverage slice of a format 6 test has the profile {}, not {}".format(got, _COVERAGE))

def keep_setting_takes_only_the_setting(refuse = fail):
    """Of the unit's own profile only `runs_on` and `host` are kept, each when it is there: the optimisation, the assertions and the debug information are the coverage
    build's. A machine's host goes with its place, and a place that has no host keeps none."""
    own = {"opt": 3, "assert": "none", "debug": False, "runs_on": "aws-lambda"}
    if keep_setting(_COVERAGE, own) != dict(_COVERAGE, runs_on = "aws-lambda"):
        refuse("keep_setting of a place without a host is {}".format(keep_setting(_COVERAGE, own)))
    for own in [None, {}, {"opt": 3, "assert": "none", "debug": False}]:
        if keep_setting(_COVERAGE, own) != _COVERAGE:
            refuse("keep_setting of {} adds to the profile: {}".format(own, keep_setting(_COVERAGE, own)))

def the_override_is_given_as_mopms_flags(refuse = fail):
    """A platform that asks for no setting gives no flag (the action is what it was); one that asks for a place, a host or both gives `--runs-on`, `--host` or both,
    in that order, spelled as mopm spells them."""
    cases = [
        (None, None, []),
        ("aws-lambda", None, ["--runs-on", "aws-lambda"]),
        ("cloud-run", None, ["--runs-on", "cloud-run"]),
        (None, "shared", ["--host", "shared"]),
        ("machine", "owned", ["--runs-on", "machine", "--host", "owned"]),
    ]
    for runs_on, host, want in cases:
        if setting_args(runs_on, host) != want:
            refuse("setting_args({}, {}) is {}, not {}".format(repr(runs_on), repr(host), setting_args(runs_on, host), want))

def _with_profile(fmt, **setting):
    g = json.decode(GRAPH7_JSON)
    g["unit_graph"] = fmt
    for u in g["units"]:
        if u["id"] == BIN:
            u["profile"] = dict({"opt": 3, "assert": "none", "debug": False}, **setting)
        elif "profile" in u:
            u["profile"] = {k: v for k, v in u["profile"].items() if k not in ("runs_on", "host")}
    return g

def a_place_in_a_graph_older_than_seven_is_refused(refuse = fail):
    """`runs_on` is a format 7 key: a graph of format 6 that has it was not printed by a mopm that knows it, and an older mopm would build the program for no place."""
    check_setting_keys("g", _with_profile(6, runs_on = "aws-lambda"), refuse)

def a_host_in_a_graph_older_than_seven_is_refused(refuse = fail):
    """`host` is a format 7 key as well, alone or with its place."""
    check_setting_keys("g", _with_profile(5, host = "owned"), refuse)

def a_graph_older_than_seven_without_the_setting_is_accepted(refuse = fail):
    """A graph of format 6 whose profiles have neither key (every graph of a package without `[build]`) is read as before."""
    check_setting_keys("g", _with_profile(6), refuse)
    check_setting_keys("g", GRAPH6, refuse)
