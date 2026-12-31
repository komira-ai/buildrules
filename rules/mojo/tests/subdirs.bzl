"""Checks of the graphs per subdir (rules/mojo/subdirs.bzl, rules/mojo/toolchain.bzl) that need no action. Each takes `refuse`, as the checks of siblings.bzl do."""

load("//rules/mojo:subdirs.bzl", "SUBDIR_SETTINGS", "by_subdir", "check_same_units", "table_graphs", "table_unavailable", "unsupported_branches")
load("//rules/mojo:toolchain.bzl", "split_toolchain_table")

def _graph(subdir, extra_unit = None):
    units = [
        {"id": "p@1.0.0#mojo1.0.0/lib", "deps": []},
        {"id": "p@1.0.0#mojo1.0.0/test:t", "deps": ["p@1.0.0#mojo1.0.0/lib"]},
    ]
    if extra_unit:
        units.append(extra_unit)
    return {"unit_graph": 2, "toolchain": {"subdir": subdir}, "units": units}

LINUX_64 = _graph("linux-64")
LINUX_AARCH64 = _graph("linux-aarch64")
OSX_ARM64 = _graph("osx-arm64")

def a_table_without_graphs_per_subdir_has_the_linux_64_graph_alone(refuse = fail):
    """A table made before graphs per subdir existed has `GRAPH` only, and that is the graph of linux-64."""
    got = table_graphs({"GRAPH": LINUX_64}, refuse)
    if got != {"linux-64": LINUX_64}:
        refuse("a table with GRAPH alone is not the linux-64 graph alone: {}".format(got))

def a_table_with_graphs_per_subdir_is_read_as_it_is(refuse = fail):
    """`GRAPHS` names a graph for each subdir, the linux-64 one included, and nothing is added or dropped."""
    graphs = {"linux-64": LINUX_64, "linux-aarch64": LINUX_AARCH64, "osx-arm64": OSX_ARM64}
    got = table_graphs({"GRAPH": LINUX_64, "GRAPHS": graphs}, refuse)
    if got != graphs:
        refuse("the graphs of the table are not the table's GRAPHS: {}".format(got))

def the_graph_of_a_single_subdir_gives_the_value_itself(refuse = fail):
    """A table with the graph of linux-64 alone has plain values, not selects, for every attribute."""
    graphs = {"linux-64": LINUX_64}
    got = by_subdir(graphs, {"linux-64": "toolchains//:mojo_1_0_0"})
    if got != "toolchains//:mojo_1_0_0":
        refuse("a table with one graph is given a select or another value: {}".format(got))

def _settings(*subdirs):
    """Every config setting (this package's constraint values, the prelude's, both) of the subdirs."""
    return sorted([key for sd in subdirs for key in SUBDIR_SETTINGS[sd]])

def a_table_with_the_linux_64_graph_alone_is_refused_on_arm_only(refuse = fail):
    """linux x86_64 (and every platform that is not Arm) is built as it was: the empty refusal is the default and no x86_64 key exists. Both Arm platforms, stated in
    either vocabulary, get a refusal that says the table has linux-64 only and that `buildrules mojo sync` with a mopm that records the platform is the fix."""
    got = unsupported_branches({"linux-64": LINUX_64}, "//p:check")
    if got.get("DEFAULT") != "":
        refuse("a platform that is not Arm is refused: {}".format(got.get("DEFAULT")))
    arm = _settings("linux-aarch64", "osx-arm64")
    if sorted(got.keys()) != sorted(["DEFAULT"] + arm):
        refuse("the refusals are keyed by {}, not by DEFAULT and the two Arm platforms in every vocabulary".format(sorted(got.keys())))
    for key in arm:
        msg = got[key]
        for want in ["//p:check", "linux-64 only", "Arm", "buildrules mojo sync", "mopm that records"]:
            if want not in msg:
                refuse("the refusal for {} does not say `{}`: {}".format(key, want, msg))

def a_table_with_graphs_per_subdir_refuses_the_platforms_it_has_none_for(refuse = fail):
    """Unchanged: a table with several graphs is built for the platforms of its subdirs, in either vocabulary, and the others are refused naming the graphs it holds."""
    got = unsupported_branches({"linux-64": LINUX_64, "osx-arm64": OSX_ARM64}, "//p:check")
    for key in _settings("linux-64", "osx-arm64"):
        if got.get(key) != "":
            refuse("a platform with a graph is refused ({}): {}".format(key, got))
    if "linux-64, osx-arm64" not in got["DEFAULT"]:
        refuse("the refusal does not name the graphs the table holds: {}".format(got["DEFAULT"]))
    for key in _settings("linux-aarch64"):
        if key in got:
            refuse("linux aarch64 has a branch ({}) but the table has no graph for it".format(key))

# mopm's reason for a subdir it cannot plan, as `buildrules mojo sync` records it in UNAVAILABLE.
NOT_IN_LOCK = "example/crypto is not in mopm.lock for linux-aarch64"

# What `:check` says on a platform of linux-aarch64 when the table holds graphs for linux-64 and osx-arm64 and records linux-aarch64 as unavailable.
UNAVAILABLE_REFUSAL = ("//p:check: example/p cannot be built for linux-aarch64: mopm cannot plan this subdir from the package's mopm.lock, and `buildrules mojo sync` " +
                       "recorded its reason in buildrules.mojo.lock.bzl: example/crypto is not in mopm.lock for linux-aarch64. Builds for linux-64, osx-arm64 are not " +
                       "affected. Once the missing package is published for linux-aarch64, run `mopm lock`, then `buildrules mojo sync`.")

def a_subdir_recorded_as_unavailable_is_refused_with_mopms_reason_and_the_package(refuse = fail):
    """A platform of a subdir the table records as unavailable, in every vocabulary, gets the refusal that names the package and gives mopm's reason; the platforms
    of the subdirs with a graph are built, and a platform of no subdir is refused as before."""
    graphs = {"linux-64": LINUX_64, "osx-arm64": OSX_ARM64}
    got = unsupported_branches(graphs, "//p:check", {"linux-aarch64": NOT_IN_LOCK}, "example/p")
    for key in _settings("linux-aarch64"):
        if got.get(key) != UNAVAILABLE_REFUSAL:
            refuse("the refusal for {} is not the one naming the package and mopm's reason: {}".format(key, got.get(key)))
    for key in _settings("linux-64", "osx-arm64"):
        if got.get(key) != "":
            refuse("a platform with a graph is refused ({}): {}".format(key, got.get(key)))
    if got["DEFAULT"] != unsupported_branches(graphs, "//p:check")["DEFAULT"]:
        refuse("a platform of no subdir is not refused as it is without UNAVAILABLE: {}".format(got["DEFAULT"]))

def unavailable_subdirs_of_a_table_with_the_linux_64_graph_alone_give_mopms_reason(refuse = fail):
    """A table whose other subdirs mopm could not plan has GRAPH alone: linux x86_64 is built as it was, the unavailable subdir is refused with mopm's reason, and
    an Arm subdir the lock does not record is refused as a table of linux-64 alone refuses it."""
    got = unsupported_branches({"linux-64": LINUX_64}, "//p:check", {"linux-aarch64": NOT_IN_LOCK}, "example/p")
    if got.get("DEFAULT") != "":
        refuse("linux x86_64 is refused: {}".format(got.get("DEFAULT")))
    for key in _settings("linux-aarch64"):
        msg = got.get(key, "")
        for want in ["//p:check: example/p cannot be built for linux-aarch64", NOT_IN_LOCK, "Builds for linux-64 are not affected"]:
            if want not in msg:
                refuse("the refusal for {} does not say `{}`: {}".format(key, want, msg))
    for key in _settings("osx-arm64"):
        if "linux-64 only" not in got.get(key, ""):
            refuse("osx-arm64 ({}) is not refused as a table of linux-64 alone refuses it: {}".format(key, got.get(key)))

def a_table_without_unavailable_records_none(refuse = fail):
    """A table without UNAVAILABLE, and one that records a subdir without a graph, are read as they are."""
    if table_unavailable({"GRAPH": LINUX_64}, {"linux-64": LINUX_64}, refuse) != {}:
        refuse("a table without UNAVAILABLE records a subdir as unavailable")
    got = table_unavailable({"UNAVAILABLE": {"linux-aarch64": NOT_IN_LOCK}}, {"linux-64": LINUX_64, "osx-arm64": OSX_ARM64}, refuse)
    if got != {"linux-aarch64": NOT_IN_LOCK}:
        refuse("UNAVAILABLE is not read as it is: {}".format(got))

def every_vocabulary_of_a_subdir_chooses_its_value(refuse = fail):
    """The graph of a subdir is chosen by a platform that states the OS and the CPU in this package's values, in the prelude's, or in both: each subdir has the three
    config settings, each of the three is distinct, and no setting is shared by two subdirs."""
    seen = {}
    for sd, keys in SUBDIR_SETTINGS.items():
        if len(keys) != 3 or len(set(keys)) != 3:
            refuse("{} has {} config settings, not three distinct ones".format(sd, keys))
        for key in keys:
            if key in seen:
                refuse("{} is a setting of {} and of {}".format(key, sd, seen[key]))
            seen[key] = sd
    for want in ["buildrules//platforms:is_linux_x86_64", "buildrules//platforms:is_prelude_linux_x86_64", "buildrules//platforms:is_both_linux_x86_64"]:
        if want not in SUBDIR_SETTINGS["linux-64"]:
            refuse("linux-64 has no setting {}: {}".format(want, SUBDIR_SETTINGS["linux-64"]))

def toolchain_rows_are_told_by_their_key(refuse = fail):
    """`1.0.0` is a linux-64 row; `1.0.0@osx-arm64` is the osx-arm64 row of Mojo 1.0.0."""
    base, others = split_toolchain_table({"1.0.0": "a", "1.0.0@linux-aarch64": "b", "1.0.0@osx-arm64": "c", "1.1.0@osx-arm64": "d"})
    if base != {"1.0.0": "a"}:
        refuse("the linux-64 rows are not the keys without a subdir: {}".format(base))
    if others != {"linux-aarch64": {"1.0.0": "b"}, "osx-arm64": {"1.0.0": "c", "1.1.0": "d"}}:
        refuse("the other rows are not keyed by subdir and version: {}".format(others))

def same_units_in_every_graph(refuse = fail):
    """Graphs that differ only in their toolchain are accepted."""
    check_same_units({"linux-64": LINUX_64, "linux-aarch64": LINUX_AARCH64, "osx-arm64": OSX_ARM64}, refuse)

def graph_with_a_unit_more(refuse = fail):
    """The osx-arm64 graph has a unit the linux-64 one lacks."""
    check_same_units({"linux-64": LINUX_64, "osx-arm64": _graph("osx-arm64", {"id": "extra", "deps": []})}, refuse)

def graph_with_other_dependencies(refuse = fail):
    """The linux-aarch64 graph has the test depend on nothing."""
    other = _graph("linux-aarch64")
    other["units"][1]["deps"] = []
    check_same_units({"linux-64": LINUX_64, "linux-aarch64": other}, refuse)
