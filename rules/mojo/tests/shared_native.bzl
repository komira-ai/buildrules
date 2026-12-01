"""A member's provided shared library (`[native.<id>] kind = "shared"`, `provided = true`): how `mojo_package` names it per subdir, what it refuses, how a graph's `mode` is
held, and the name `mojo_conda` packs it under (rules/mojo/defs.bzl, link.bzl, pack.bzl). Each check takes `refuse`, as the checks of link.bzl do; rules/mojo/tests/BUCK has the
targets.

The graphs are the shape mopm prints for a package with one archive (`shim`, compiled from sources), one shared library it links (`sdk`) and one it opens itself (`engine`, `"mode":
"load"`): the shared ones are `lib<id>.so` in the graphs of linux-64 and linux-aarch64 and `lib<id>.dylib` in the graph of osx-arm64, the archive `libshim.a` in all three.
"""

load("//rules/mojo:defs.bzl", "check_member_native_built", "check_provided_native", "is_shared_soname", "native_sonames_by_subdir", "natives_by_subdir")
load("//rules/mojo:link.bzl", "check_link_keys", "is_loaded")
load("//rules/mojo:pack.bzl", "packed_native_name")

_P = "example/sdk"
_LIB = _P + "@0.1.0#mojo1.0.0/lib"
_TEST = _P + "@0.1.0#mojo1.0.0/test:tests/test_sdk.mojo"

def _ext(subdir):
    return "dylib" if subdir == "osx-arm64" else "so"

def graph(subdir, shared = True, engine_extra = {}, shim_extra = {}):
    """The graph of `subdir` (format 6); without `shared`, the package has the archive alone, as every package before shared natives did."""
    natives = [{"id": "shim", "soname": "libshim.a", "package": _P, "kind": "static", "built": "native:example/sdk/shim"}]
    units = [{"id": "native:example/sdk/shim", "kind": "native", "soname": "libshim.a", "deps": [], "natives": []}]
    if shared:
        sdk = "libsdk." + _ext(subdir)
        engine = "libengine." + _ext(subdir)
        natives.append({"id": "sdk", "soname": sdk, "package": _P, "built": "native:example/sdk/sdk"})
        natives.append(dict({"id": "engine", "soname": engine, "package": _P, "mode": "load", "built": "native:example/sdk/engine"}, **engine_extra))
        units.append({"id": "native:example/sdk/sdk", "kind": "native", "soname": sdk, "provided": True, "outputs": [sdk], "deps": [], "natives": []})
        units.append({"id": "native:example/sdk/engine", "kind": "native", "soname": engine, "provided": True, "outputs": [engine], "deps": [], "natives": []})
    natives[0].update(shim_extra)
    units.append({"id": _LIB, "kind": "lib", "deps": [], "natives": natives})
    units.append({"id": _TEST, "kind": "test", "deps": [_LIB], "natives": natives})
    return {"unit_graph": 6, "units": units}

def graphs(subdirs = ["linux-64", "linux-aarch64", "osx-arm64"], shared = True):
    return {sd: graph(sd, shared) for sd in subdirs}

_SONAMES = ["libshim.a", "libsdk.so", "libengine.so"]
_LABELS = {"libshim.a": ":native_shim", "libsdk.so": ":native_sdk", "libengine.so": ":native_engine"}

def a_shared_native_of_linux_is_its_dylib_on_macos(refuse = fail):
    """Each subdir's units are given the libraries under their own graph's names, in the graph's order, with the targets `natives = {...}` keys by the linux-64 name."""
    names = native_sonames_by_subdir(graphs())
    want_names = {
        "linux-64": {"libshim.a": "libshim.a", "libsdk.so": "libsdk.so", "libengine.so": "libengine.so"},
        "linux-aarch64": {"libshim.a": "libshim.a", "libsdk.so": "libsdk.so", "libengine.so": "libengine.so"},
        "osx-arm64": {"libshim.a": "libshim.a", "libsdk.so": "libsdk.dylib", "libengine.so": "libengine.dylib"},
    }
    if names != want_names:
        refuse("the sonames of each subdir are {}, not {}".format(names, want_names))
    got = natives_by_subdir(_SONAMES, _LABELS, names)
    want = {
        "linux-64": (_SONAMES, _LABELS),
        "linux-aarch64": (_SONAMES, _LABELS),
        "osx-arm64": (["libshim.a", "libsdk.dylib", "libengine.dylib"], {"libshim.a": ":native_shim", "libsdk.dylib": ":native_sdk", "libengine.dylib": ":native_engine"}),
    }
    if got != want:
        refuse("the natives of each subdir are {}, not {}".format(got, want))

def a_native_unit_without_a_soname_is_renamed_nowhere(refuse = fail):
    """A native unit with no `soname` (the macro names it `lib<id>.a`) is the same everywhere: it is left out of the names, and nothing fails."""
    gs = graphs()
    for sd in gs.keys():
        gs[sd] = dict(gs[sd], units = [dict(u, soname = None) if u["id"] == "native:example/sdk/shim" else u for u in gs[sd]["units"]])
    names = native_sonames_by_subdir(gs)
    if "libshim.a" in names["osx-arm64"] or names["osx-arm64"].get("libsdk.so") != "libsdk.dylib":
        refuse("a native unit without a soname is named, or the shared one is not renamed: {}".format(names))

def a_package_of_archives_alone_keeps_one_value_for_every_subdir(refuse = fail):
    """No library is named otherwise anywhere: no per-subdir value, so the attributes of every package without a shared native are what they were."""
    for gs in [graphs(shared = False), graphs(["linux-64"], shared = True), graphs(["linux-64", "linux-aarch64"], shared = True)]:
        got = natives_by_subdir(["libshim.a"], {"libshim.a": ":native_shim"}, native_sonames_by_subdir(gs))
        if got != None:
            refuse("a table whose subdirs name every library alike ({}) gets per-subdir natives: {}".format(sorted(gs.keys()), got))

def a_library_no_native_unit_names_keeps_its_name_in_every_subdir(refuse = fail):
    """A registry package's archive or a user's library has no native unit of the graph: its name is the graph's in every subdir, beside a renamed one."""
    got = natives_by_subdir(["libcnative.so.1", "libsdk.so"], {"libcnative.so.1": "//x:cnative", "libsdk.so": ":native_sdk"}, native_sonames_by_subdir(graphs()))
    if got["osx-arm64"] != (["libcnative.so.1", "libsdk.dylib"], {"libcnative.so.1": "//x:cnative", "libsdk.dylib": ":native_sdk"}):
        refuse("a library without a native unit is renamed, or the native unit's is not: {}".format(got["osx-arm64"]))

def shared_sonames_are_every_name_but_an_archive(refuse = fail):
    """A static native is `lib<stem>.a`; every other name, versioned or not, `.so` or `.dylib`, is a shared library."""
    for s in ["libsdk.so", "libsdk.dylib", "libcnative.so.1", "libx.so.1.2"]:
        if not is_shared_soname(s):
            refuse("{} is told a static archive".format(s))
    for s in ["libshim.a", "libprobe_sys.a"]:
        if is_shared_soname(s):
            refuse("{} is told a shared library".format(s))

def a_built_or_provided_native_is_accepted(refuse = fail):
    """An archive from sources, a provided archive and a provided shared library are what a member may declare."""
    check_member_native_built("examples/x", "native:example/sdk/shim", "libshim.a", False, refuse)
    check_member_native_built("examples/x", "native:example/sdk/shim", "libshim.a", True, refuse)
    check_member_native_built("examples/x", "native:example/sdk/sdk", "libsdk.so", True, refuse)
    check_member_native_built("examples/x", "native:example/sdk/sdk", "libsdk.dylib", True, refuse)

def a_shared_native_built_from_sources_is_refused(refuse = fail):
    """A shared native unit that is not `provided` would be compiled by `native_static` into an archive: not mopm's graph, refused."""
    check_member_native_built("examples/x", "native:example/sdk/sdk", "libsdk.so", False, refuse)

def a_loaded_shared_library_is_accepted(refuse = fail):
    """What mopm prints: `mode` `load` on a shared entry, nothing on a linked one or on the archive."""
    for sd in ["linux-64", "osx-arm64"]:
        check_link_keys("g", graph(sd), refuse)
    g = graph("linux-64")
    test = [u for u in g["units"] if u["id"] == _TEST][0]
    loaded = [n["soname"] for n in test["natives"] if is_loaded(n)]
    if loaded != ["libengine.so"]:
        refuse("the loaded libraries of the test are {}, not [\"libengine.so\"]".format(loaded))

def a_mode_other_than_load_is_refused(refuse = fail):
    """mopm leaves `mode` out for a linked library: `link`, or any other word, is not its."""
    check_link_keys("g", graph("linux-64", engine_extra = {"mode": "link"}), refuse)

def a_loaded_archive_is_refused(refuse = fail):
    """An archive is linked into the binary: `load` on one, by its kind or by its name, is not mopm's."""
    check_link_keys("g", graph("linux-64", shim_extra = {"mode": "load"}), refuse)

def a_loaded_archive_named_by_its_soname_alone_is_refused(refuse = fail):
    check_link_keys("g", graph("linux-64", engine_extra = {"soname": "libengine.a"}), refuse)

def packed_names_are_mopms(refuse = fail):
    """`mopm pack --native` takes an archive under its soname (or `lib<id>.a`), a shared library as `lib<id>.so` on Linux and `lib<id>.dylib` on macOS, whatever the target's file is named."""
    cases = [
        (("sdk", "linux-64", None, "libsdk.so"), "libsdk.so"),
        (("sdk", "linux-aarch64", None, "libsdk.so.1"), "libsdk.so"),
        (("sdk", "osx-arm64", None, "libsdk.so"), "libsdk.dylib"),
        (("sdk", "osx-arm64", None, "libsdk.dylib"), "libsdk.dylib"),
        (("shim", "linux-64", "libshim.a", "libshim.a"), "libshim.a"),
        (("shim", "osx-arm64", "libother.a", "whatever"), "libother.a"),
        (("shim", "linux-64", None, "libshim.pic.a"), "libshim.a"),
        (("shim", "linux-64", None, None), "libshim.a"),
    ]
    for args, want in cases:
        got = packed_native_name(*args)
        if got != want:
            refuse("packed_native_name{} is {}, not {}".format(args, got, want))

def provided_shared_native_supplied_by_natives_is_accepted(refuse = fail):
    check_provided_native("examples/x", "sdk", "libsdk.so", {"libsdk.so": "//x:sdk"}, refuse)

def provided_shared_native_without_an_entry_is_refused(refuse = fail):
    check_provided_native("examples/x", "sdk", "libsdk.so", {"libshim.a": "//x:shim"}, refuse)
