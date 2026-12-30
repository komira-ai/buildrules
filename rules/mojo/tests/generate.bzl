"""A library source a generator writes, in a unit graph of format 8 (mopm's spec/unit-graph.md, "Generated sources"), and what the rules make of it (rules/mojo/defs.bzl):
the checks of rules/mojo/tests/BUCK.

The graph is mopm's layout for `example/app`, whose `[generated.protos]` writes `src/app/gen` below the hand-written `src/app/__init__.mojo`: a `lib` unit that names the
`generate` unit in `generated`, the `generate` unit with the generator's text, its `out` and its inputs as `srcs`, and a test. A check takes the way to refuse as an argument
(rules/rust/refusal.bzl) and refuses with what is wrong, so a test target is green only if nothing was.
"""

load("//rules/mojo:defs.bzl", "check_generated", "generated_cov_dirs", "is_generate_unit", "unit_slice")
load("//rules/mojo:system_libs.bzl", "check_graph_format")

LIB = "example/app@1.0.0#mojo1.0.0/lib"
TEST = "example/app@1.0.0#mojo1.0.0/test:tests/test_app.mojo"
GEN = "generate:example/app/protos"
OTHER = "generate:example/app/other"

_SHA = "ab" * 32

def graph8(generated = [GEN]):
    """The format 8 graph of `example/app`: its library compiles the output of `generated` (the generate unit `GEN` is in the graph whatever the list says)."""
    lib = {
        "id": LIB,
        "package": "example/app",
        "import": "app",
        "version": "1.0.0",
        "kind": "lib",
        "root": "src/app",
        "srcs": [{"path": "src/app/__init__.mojo", "sha256": _SHA}],
        "deps": [],
        "natives": [],
        "profile": {"opt": 1, "assert": "all", "debug": False},
        "outputs": ["app.mojoc"],
        "key": _SHA,
    }
    if generated:
        lib["generated"] = generated
    return {
        "unit_graph": 8,
        "package": "example/app@1.0.0",
        "mojo": "1.0.0",
        "toolchain": {"mojo": "1.0.0", "subdir": "linux-64", "closure_sha256": _SHA},
        "units": [
            lib,
            {
                "id": TEST,
                "package": "example/app",
                "import": "app",
                "version": "1.0.0",
                "kind": "test",
                "srcs": [{"path": "tests/test_app.mojo", "sha256": _SHA}],
                "deps": [LIB],
                "natives": [],
                "profile": {"opt": 1, "assert": "all", "debug": False},
                "outputs": ["test_app.pass"],
                "key": _SHA,
            },
            {
                "id": GEN,
                "package": "example/app",
                "import": "app",
                "version": "1.0.0",
                "kind": "generate",
                "generator": "protoc-gen-mojo 0.3.1",
                "out": "src/app/gen",
                "srcs": [{"path": "proto/api.proto", "sha256": _SHA}],
                "deps": [],
                "natives": [],
                "key": _SHA,
            },
        ],
    }

def _units(g):
    return {u["id"]: u for u in g["units"]}

def mopm_graph_of_format_eight_is_read(refuse = fail):
    """A graph with a generate unit is format 8, which these rules read; the generate unit is told by its id, and no other unit is one."""
    g = graph8()
    check_graph_format("the committed unit graph", g["unit_graph"], refuse)
    for uid in _units(g).keys():
        if is_generate_unit(uid) != (uid == GEN):
            refuse("{} is told as {} a generate unit".format(uid, "not" if uid == GEN else ""))

def a_slice_of_the_library_holds_its_generate_unit_and_says_eight(refuse = fail):
    """`mopm unit build` of the library checks each id of `generated` against a generate unit of the graph it is given and stages the output at the unit's `out`: the
    library's slice says 8, keeps `generated`, and holds the generate unit whole but for its `key` (the generator's inputs are no input of the compile; the output is)."""
    g = graph8()
    s = unit_slice(g, _units(g), LIB)
    if s["unit_graph"] != 8:
        refuse("the slice of the library says format {}".format(s["unit_graph"]))
    got = _units(s)
    if got.get(LIB, {}).get("generated") != [GEN]:
        refuse("the slice of the library has `generated` {}".format(got.get(LIB, {}).get("generated")))
    want = {k: v for k, v in _units(g)[GEN].items() if k != "key"}
    if got.get(GEN) != want:
        refuse("the slice of the library holds the generate unit as {}, not {}".format(got.get(GEN), want))
    if sorted(got.keys()) != sorted([LIB, GEN]):
        refuse("the slice of the library holds the units {}".format(sorted(got.keys())))

def a_slice_of_a_test_holds_no_generate_unit(refuse = fail):
    """A test imports the library's `.mojoc` and takes no `--generated`: its slice cuts the library to what a dependency is (no `generated`) and holds no generate unit,
    so `mopm unit build` of the test asks for no generated output."""
    g = graph8()
    got = _units(unit_slice(g, _units(g), TEST))
    if sorted(got.keys()) != sorted([LIB, TEST]):
        refuse("the slice of the test holds the units {}".format(sorted(got.keys())))
    if "generated" in got.get(LIB, {}):
        refuse("the slice of the test gives the library it imports `generated`: {}".format(got[LIB]))

def generated_entries_are_the_outputs_the_library_compiles(refuse = fail):
    """`generated = {"<generate unit id>": "<target>"}` gives the library's compile the target of each generate unit its `generated` names, and nothing else."""
    g = graph8()
    got = check_generated("pkg", _units(g), "example/app", {GEN: "//pkg:protos"}, refuse)
    if got != {GEN: "//pkg:protos"}:
        refuse("the library is given {}".format(got))

def a_package_without_generated_sources_needs_no_entry(refuse = fail):
    """A graph whose library names no generate unit (every graph before format 8) needs no `generated`, and its library is given nothing."""
    g = graph8(generated = [])
    got = check_generated("pkg", _units(g), "example/app", {}, refuse)
    if got != {}:
        refuse("the library is given {}".format(got))

def a_generate_unit_without_an_entry_is_refused(refuse = fail):
    """A generate unit the library compiles with no target in `generated`: the library would be compiled without its generated source (mopm refuses the compile, the
    rules say what to write)."""
    g = graph8()
    check_generated("pkg", _units(g), "example/app", {}, refuse)

def an_entry_for_no_output_of_the_library_is_refused(refuse = fail):
    """An entry of `generated` for a unit the library does not compile (a table removed from mopm.toml, a typo): refused, naming the units the library compiles."""
    g = graph8()
    check_generated("pkg", _units(g), "example/app", {GEN: "//pkg:protos", OTHER: "//pkg:other"}, refuse)

def the_coverage_reads_each_output_at_its_out_below_the_library(refuse = fail):
    """The branch classifier of the coverage is given each generated directory at its `out` below the library's root (`src/app/gen` -> `gen`), the path by which
    the library's debug info names a generated file: without it the classifier cannot read the file and the coverage fails."""
    g = graph8()
    got = generated_cov_dirs(_units(g), "src/app", {GEN: "//pkg:protos"}, refuse)
    if got != {"gen": "//pkg:protos"}:
        refuse("the classifier is given {}".format(got))
    if generated_cov_dirs(_units(g), "src/app", {}, refuse) != {}:
        refuse("a library without generated sources gives the classifier a directory")

def an_out_outside_the_library_is_refused(refuse = fail):
    """A generate unit whose `out` is not below the library's root (a table edited by hand; mopm keeps it below): refused, naming both, as `src/application` is not
    below `src/app` for sharing its first letters."""
    g = graph8()
    for u in g["units"]:
        if u["id"] == GEN:
            u["out"] = "src/application/gen"
    generated_cov_dirs(_units(g), "src/app", {GEN: "//pkg:protos"}, refuse)

def _wholly_generated(out):
    """`graph8` with the library made wholly a generator's output, as mopm writes it: no source of its own, and the generate unit's `out` is `out`."""
    g = graph8()
    for u in g["units"]:
        if u["id"] == LIB:
            u["srcs"] = []
        if u["id"] == GEN:
            u["out"] = out
    return g

def an_out_that_is_the_library_root_is_the_classifiers_root(refuse = fail):
    """A library that is wholly a generator's output (`[targets] lib` and the table's `out` the same directory, as each of a repository's protobuf packages is): the
    `out` equal to the library's root is accepted, the library is given its generate unit, and the classifier is given the directory as its own root (`"."`), never
    an empty name."""
    g = _wholly_generated("src/app")
    given = check_generated("pkg", _units(g), "example/app", {GEN: "//pkg:protos"}, refuse)
    if given != {GEN: "//pkg:protos"}:
        refuse("the library is given {}".format(given))
    got = generated_cov_dirs(_units(g), "src/app", given, refuse)
    if got != {".": "//pkg:protos"}:
        refuse("the classifier is given {}".format(got))

def an_out_above_the_library_is_refused(refuse = fail):
    """A generate unit whose `out` holds the library's root (`src` for `src/app`): refused, as mopm stages a library from its root and the output would be staged above it."""
    g = _wholly_generated("src")
    generated_cov_dirs(_units(g), "src/app", {GEN: "//pkg:protos"}, refuse)

def an_out_beside_the_library_is_refused(refuse = fail):
    """A generate unit whose `out` is in another directory of the package (`proto/gen`), sharing no part of the library's root: refused."""
    g = _wholly_generated("proto/gen")
    generated_cov_dirs(_units(g), "src/app", {GEN: "//pkg:protos"}, refuse)
