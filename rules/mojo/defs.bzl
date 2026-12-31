"""`mojo_package`: the front door of the Mojo rules (docs/contract.md, section 12).

    load(":buildrules.mojo.bzl", "mojo_package")      # written by `buildrules mojo sync`, next to mopm.toml
    mojo_package(path = ".")

One line per package. The targets come from the package's unit graph, which `buildrules mojo sync` committed as
`buildrules.mojo.lock.bzl` (mopm's own output, verbatim): nothing here parses mopm.toml or decides what "build Mojo" means.

    :lib        the package's `.mojoc` (mode `lib`), behind the run of every test: it exists only if they all pass (below)
    :lib_ungated  the same `.mojoc` as compiled, which the package's own tests import (what `:lib` waits for)
    :lib[graph] the index of the library's `.mojo` sources and its `public.syms` (rules/graph/README.md): made by `:lib_ungated`, so it does not wait for the tests; `:lib` hands it on
                and so does `:prebuilt_<import>` (a registry package: no sources, only what it imports)
    :test       every test file, built once and run: `:<stem>` (the run) behind `:<stem>__bin` (the compile)
    :build      the library and the binaries of `[targets] bins`
    :coverage   every test again as a debug build run under kcov, one Cobertura report per test file, and as LLVM bitcode instrumented for branch counts
                (`<stem>__bc`, `__pgo`, `__profdata`, `__ir`, `__info`: rules/coverage/branch/README.md); `coverage.txt` is the per-file count of lines, then of
                branch arms, with the lines and decision words of every function no test compiled counted as found and not hit (rules/coverage/tools/mojo_src.zig);
                `:coverage[reports]` is the per-line records of every test (kcov's Cobertura XML in repository paths) and one more file for the code no test compiled,
                `:coverage[branches]` the branch records (lcov `BRDA` lines in repository paths) and one more for it (`[reports_of_tests]`, `[reports_uncompiled]`,
                `[branches_of_tests]` and `[branches_uncompiled]` are the parts); `:coverage[excluded_uncompiled]` lists what the call evidence and the
                platform gate left out of those lines (rules/coverage/tools/mojo_calls.zig, mojo_gate.zig). The instrumented link of a test gets the test's native libraries as its ordinary link does.
                A package whose tests run in the installed layout (`test_layout = "installed"`) has them too: the instrumented binary is run from the installed tree, as the kcov run is.
                A source of the library that kcov cannot record (every function of it `@always_inline("nodebug")`; any other source is refused) is named with its reason in `coverage_unmeasured.txt` beside the
                BUCK file: it is printed as `unmeasured: <path>: <reason>`, left out of the line and branch totals and the floor, and refused when a report names it
                (rules/coverage/README.md, "Unmeasured sources")

    :coverage_floor  only if the package has a `coverage_floor.txt` beside its BUCK file: green while `:coverage` is at least that floor (`lines NN.NN`, and
                `branches NN.NN` when `coverage.txt` has branch rows; below it: "coverage fell"; at or above it passes, and above it prints "you may raise the
                floor to X"), the check of every other package's floor (rules/coverage/README.md, "The floor")
    :ci        `:build` and `:test`
    :table      the committed graph is, byte for byte, what the pinned mopm prints now (a check of its own; `:workspace` holds the files it reads)

A workspace member (a path dependency) is a package of its own with its own BUCK file; this package's graph names it, and
its `:lib` is what the units here import. A registry dependency is a sha256-pinned `.conda`, matched to the graph's Mojo version
by mopm, fetched and unpacked here. Native libraries are declared inputs and mopm checks each against the sha256 in the graph before it compiles
anything. The static libraries (`lib<stem>.a`) of a registry package come from the lock: the `.conda` that holds the `.mojoc` holds them too,
`prebuilt_unpack` takes each out after hashing it against the lock's value, and a unit links them in the graph's order (a library before every
library it needs) with nothing written in the BUCK file. A workspace member's own `[native.<id>] kind = "static"` is a native unit of the graph
(`native:<package>/<id>`): its package builds it from its C sources, `:native_<id>_cxx` (a `cxx_library`) and `:native_<id>` (its `native_archive`, rules/cxx/native.bzl),
and every unit that links it has an entry with `built` that this macro maps to that target, again with nothing written in the BUCK file. A package that builds natives
also gets `:conda`, with the archives packed as `lib<id>.a`; `conda = True` gives any package one (a package whose dependencies are workspace members, children or siblings, is packed with each as a versioned dependency: its `mopm.toml` writes `{ path = "../b", version = "0.1" }`). The names `:native_<id>` and `:native_<id>_cxx` are stable: a repository that lists libraries by target can name
them. Any other native library (a shared one) is an entry of `natives = {"<soname>": "<target>"}`; one the lock or the graph provides may not also be named there. A member's
`[native.<id>] kind = "shared"`, `provided = true` is such an entry under its linux-64 name (`lib<id>.so`): the units of macOS get the same target as `lib<id>.dylib`, and `:conda`
packs it under the name of its subdir.
A library source that a generator writes and nothing commits (`[generated.<id>]` of mopm.toml) is a generate unit of the graph (`generate:<package>/<id>`, format 8), whose
`srcs` are the generator's inputs. `generated = {"<generate unit id>": "<target>"}` names the target whose default output is the directory the generator writes, and
`:lib_ungated` is compiled with `--generated <id>=<dir>`, which `mopm unit build` stages below the library at the unit's `out`; every generate unit the library compiles
has an entry and every entry names one, or `:check` fails. The tests import the compiled library and are given no generated output (docs/contract.md, section 12.15).
`:conda` stages the files of the generate units' `srcs` at their paths below the package, because `mopm pack` puts the inputs into the package's source digest.
Every library target carries `MojoNativeArchiveInfo` (its natives in link order, and their files), which a label that adopts the package hands to a dependent
that links through other rules, and `:lib` carries `MojoSystemLibsInfo` (the directories of the system libraries the graph pins, rules/mojo/system_libs.bzl), which the
label hands to a dependent whose tests run through other rules.

Test data and variables. A test that reads files (goldens, fixtures, a pinned third-party file, a program it starts) names them in
`test_data = {"<test source or *>": {"<staged path>": "<file or target>"}}`, and one that reads variables in `test_env = {"NAME": "value"}`
(rules/mojo/test_data.bzl, docs/contract.md section 12.9). The files are copied to a directory per test, which is the test's working directory in
its run and in its coverage run and is named by `BUILDRULES_TEST_DATA`; the files and the variables are inputs of both actions, so a change to
either runs the test again.

Hang limit. Every test run is stopped as hung when it has not finished within 1800 seconds (`test_hang_limit_s`, rules/core/hang_limit.bzl; docs/contract.md section 12.8):
the whole process group is killed, the status is 125, one line says `hang limit: <test> did not finish within <N> s and was stopped; a test never waits on time, so
this means it hung (an event that never came)`, and the run is red (no marker, so `:lib` is unbuildable). `test_hang_limit_s = {"<test source or *>": seconds}` raises it for the tests it names: raise
it for a test that is genuinely long; never lower it to make a test pass.

Test defines. A test whose behaviour is chosen at compile time (a build flag read by `is_defined` or `get_defined_int` in the code under test) names the
defines in `test_defines = {"NAME": value}` (a string, a bool or an int; rules/mojo/test_data.bzl, docs/contract.md section 12.9): each becomes `-D NAME=value` on the
build of every test of the package, in its run, its coverage run and the bitcode of its branch run, so all of them measure the program that passed. They are not
applied to the library (`:lib` and `:lib_ungated` are the `.mojoc` that a dependent imports and are built as mopm's graph says, with no defines), to a binary or to a
dependent; the library's code still reads them in a test build, because the build that imports a `.mojoc` compiles its declarations again (a module-level `comptime` gate included); mopm's unit graph has no defines, so they are arguments of the action and not part of the committed table. `ASSERT` is the profile's and is refused.

Test scratch and layout. Every test run and every coverage run gets a fresh, empty, private `TMPDIR` and `TEST_TMPDIR` and `HOME` (absolute, one set per
test, removed after it); the names are the runner's, and `test_env` refuses them. `test_layout = "installed"` runs each test from a fresh root of its own
instead: the binary at `<root>/bin/<exe>` (a copy, so `/proc/self/exe` is there), the `test_data` under `<root>/share` (keys stay relative to `share/`) and
`<root>` as the working directory; `BUILDRULES_TEST_DATA` then names `<root>/share`. The coverage run uses the same layout. `"default"` (the default) is
unchanged. Any other value is refused.

The gate. `:lib` is a copy of `:lib_ungated` made by an action that takes the marker of every test run as an input, and a test run writes
its marker only when the test passed. A failing test therefore leaves `:lib` unbuildable, and so every target that imports it (a
member's units, a binary, `:build`, a conda package made from it). Build `:lib_ungated` to work on a library whose tests are red.

Unix sockets on a Mac. `access = ["loopback"]` places the package's macOS test runs and its gated library on a Mac job that may bind and connect Unix sockets below
its own directory (rules/mojo/access.bzl, docs/contract.md section 12.16); Linux is unchanged. Any other name, a name twice or a value that is not a list is refused.

The ISA level of the target platform reaches the test and binary builds as compiler flags (rules/isa.bzl, one table for every
toolchain) and the test runs as the platform's `exec_compatible_with`, so the farm schedules it on a worker that has the level. A platform
with no level gives those builds the fixed CPU of its OS and CPU, never the worker's: on linux x86_64 the CPU of `DEFAULT_X86_64_LEVEL` (rules/isa.bzl), the level
the Rust, Zig and C rules compile for there too, and apple-m1 on macOS arm64.

The Mojo version of the target platform (`buildrules//platforms:mojo_<v>`; none: the default, `MOJO`) chooses the graph, the toolchain and the unit ids of every target
of a package whose table holds graphs for several versions (`MOJOS`), and its dependencies are configured with it: rules/mojo/versions.bzl.
"""

load("//rules:isa.bzl", "required_isa", "test_exec_compatible_with")
load(":target_cpu.bzl", "mojo_cpu_args")
load(":access.bzl", "package_placement_here")
load(":exec.bzl", "gated", "unit_exec")
load("//rules/core:pinned_file.bzl", "pinned_file")
load("//rules/core:platform.bzl", "LINUX_X86_64", "TOOL_EXEC", "by_os_cpu")
load("//rules/core:url_map.bzl", "mapped_url")
load("//rules/cxx:native.bzl", "native_static")
load(":pack.bzl", "mojo_conda")
load(":system_libs.bzl", _check_graph_format = "check_graph_format", _compile_format = "compile_format", _mojo_system_lib = "mojo_system_lib_rule", _system_libs_of = "system_libs_of")
load(":link.bzl", _is_loaded = "is_loaded", _is_provided = "is_provided", _slice_has_provided = "slice_has_provided", _unit_link = "unit_link")
load(":names.bzl", _import_name = "import_name")
load(":setting.bzl", "host_of_platform", "keep_setting", "runs_on_of_platform")
load(":subdirs.bzl", "BASE_SUBDIR", "by_subdir", "subdir_suffix", "table_unavailable", "unsupported_platform")
load(":versions.bzl", "by_mojo", "check_mojos", "check_toolchain_file_present", "check_toolchain_file_recorded", "ids_by_slot", "unit_slot", "unsupported_mojo")
load("//rules/coverage:zig_cover.bzl", "zig_coverage_floor_rule")
load("//rules/mopm:pins.bzl", "vname")
load(":check.bzl", _check = "mojo_check_rule", _table = "mojo_table_rule", _workspace = "mojo_workspace_rule")
load("//rules/core:hang_limit.bzl", "check_hang_limits", "hang_limit_of")
load(":test_data.bzl", "LAYOUT_INSTALLED", "check_installed_tree", "check_test_defines", "check_test_env", "check_test_layout", "stage_test_data")
load(
    ":unit.bzl",
    _cov_branch_annotate = "mojo_cov_branch_annotate_rule",
    _cov_branch_classify = "mojo_cov_branch_classify_rule",
    _cov_branch_run = "mojo_cov_branch_run_rule",
    _cov_pgo = "mojo_cov_pgo_rule",
    _cov_run = "mojo_cov_run_rule",
    _cov_summary = "mojo_cov_summary_rule",
    _gated_lib = "mojo_gated_lib_rule",
    _group = "mojo_group",
    _prebuilt = "mojo_prebuilt_rule",
    _test_run = "mojo_test_run_rule",
    _unit = "mojo_unit_rule",
)

# Every target a package declares is gated by the linux arm64 switch (rules/platforms.bzl, `linux_arm64_gate`): incompatible on linux aarch64 while it is off.
mojo_check_rule = gated(_check)
mojo_table_rule = gated(_table)
mojo_workspace_rule = gated(_workspace)
mojo_cov_branch_annotate_rule = gated(_cov_branch_annotate)
mojo_cov_branch_classify_rule = gated(_cov_branch_classify)
mojo_cov_branch_run_rule = gated(_cov_branch_run)
mojo_cov_pgo_rule = gated(_cov_pgo)
mojo_cov_run_rule = gated(_cov_run)
mojo_cov_summary_rule = gated(_cov_summary)
mojo_gated_lib_rule = gated(_gated_lib)
mojo_group = gated(_group)
mojo_prebuilt_rule = gated(_prebuilt)
mojo_test_run_rule = gated(_test_run)
mojo_unit_rule = gated(_unit)
mojo_system_lib_rule = gated(_mojo_system_lib)

SCHEMA = 1

# What `mopm unit build` reads of a unit it only imports (spec/unit-graph.md, "Running a unit"): the ids, the closure, the .mojoc name (and, in a graph of format 6,
# the import name, which a unit of that format always has).
_DEP_FIELDS = ["id", "package", "import", "version", "kind", "root", "deps", "outputs", "mojoc"]

# The profile of a coverage build: no optimisation, every assertion, debug information (`mopm unit build` passes -g).
_COVERAGE_PROFILE = {"opt": 0, "assert": "all", "debug": True}

# The profile of a test's bitcode for branch coverage: the same program as the coverage build (-O0, every assertion), with line tables instead of
# `-g` (the build arguments below ask for `--debug-level line-tables` and for the bitcode in place of the executable).
_BITCODE_PROFILE = {"opt": 0, "assert": "all", "debug": False}
_BITCODE_ARGS = ["--emit", "llvm-bitcode", "--debug-level", "line-tables"]

def _closure(units, uid):
    """Every unit `uid` imports, directly or not (not itself), as sorted ids."""
    seen = {}
    todo = list(units[uid]["deps"])
    for _ in range(len(units) * len(units) + 1):
        if not todo:
            break
        d = todo.pop()
        if d in seen:
            continue
        seen[d] = True
        todo.extend(units[d]["deps"])
    if todo:
        fail("{}: the dependency graph has a cycle".format(uid))
    return sorted(seen.keys())

def unit_slice(g, us, uid, profile = None):
    """What `mopm unit build` is given for the unit `uid` of the graph `g` (`us`: its units by id): the unit's own entry, whole but for its `key`; every unit it
    imports reduced to what `mopm unit build` reads of a dependency (its identity, its place in the graph and the name of its .mojoc). A dependency's sources, key
    and profile are not inputs of this unit: they change when the dependency changes, and what this unit is built from is the dependency's `.mojoc`, an input of the
    action by its digest. mopm's `key` hashes every dependency's key, so it moves with any edit below the unit; Buck2's own action key replaces it, and a rebuild that
    leaves a dependency's `.mojoc` as it was stops there (docs/contract.md, section 12). The native units a `built` entry of the unit names stay whole (but for their
    `key`): the archive is the unit's input, and the entry has to name a unit of the graph it is given. So do the generate units a library's `generated` names (format 8):
    `mopm unit build` checks each id against a generate unit of the slice and stages the output given with `--generated` at its `out`. `profile`, when given, replaces the unit's own, but for the unit's
    build setting (`runs_on`, `host` of a graph of format 7), which it keeps: the setting chooses the program, and a coverage build measures the program the test ran
    (rules/mojo/setting.bzl).

    The slice says the format the pinned mopm reads (`compile_format`): a graph of format 6, 7 or 8 comes from a mopm that reads 6 and newer alone, an older one from a mopm
    that reads the format of what a compile needs."""
    cut = []
    wanted = {n["built"]: True for n in us[uid]["natives"] if n.get("built")}
    generates = [gid for gid in us[uid].get("generated", []) if gid in us]
    for i in sorted(_closure(us, uid) + [uid] + [b for b in wanted.keys() if b in us] + generates):
        u = us[i]
        if i == uid or is_native_unit(i) or is_generate_unit(i):
            # `loads` is for the test run, not for the compile: `mopm unit build` is given the unit without it (and the compile's own bytes do not move with a pin).
            # `link` is not given either: the system libraries end the link line with the archives the listed libraries bring, which only the unit rule knows
            # (rules/native/link.bzl), so the unit rule writes them (toolchain.cfg) and mopm adds none.
            u = {k: v for k, v in u.items() if k not in ("key", "loads", "link")}
            if profile and i == uid:
                u["profile"] = keep_setting(profile, u.get("profile"))
        else:
            u = {k: v for k, v in u.items() if k in _DEP_FIELDS}
        cut.append(u)
    return {
        "unit_graph": _compile_format(g["unit_graph"], _slice_has_provided(cut)),
        "package": g["package"],
        "mojo": g["mojo"],
        "toolchain": g["toolchain"],
        "units": cut,
    }

def _join(*parts):
    return "/".join([p for p in parts if p and p != "."])

def _norm(path):
    """`a/b/../c` -> `a/c`; a path that leaves the repository is a mistake."""
    out = []
    for p in path.split("/"):
        if p in ("", "."):
            continue
        if p == "..":
            if not out:
                fail("{}: leaves the repository".format(path))
            out.pop()
        else:
            out.append(p)
    return "/".join(out)

def _within(path):
    """`a/b/../c` -> `a/c`; None when the path leaves the repository root."""
    out = []
    for p in path.split("/"):
        if p in ("", "."):
            continue
        if p == "..":
            if not out:
                return None
            out.pop()
        else:
            out.append(p)
    return "/".join(out)

def member_label(here, uid, name, root, base, refuse = fail, manifest_dirs = None):
    """The target of a path dependency's library, `//<its directory>:lib`, from the `root` of its unit (the graph's, relative to `base`, the directory
    its paths start at: the package's own for a mopm without --workspace-root, the repository root with it). The directory is derived from the
    repository path of the root, so a package next to this one (a sibling) is named like one below it. `name` is the package's import name (`import_name`: a full
    name's `<namespace>/` is no directory). A root outside the repository root has no
    target, a library that is not at `<dir>/src/<name>` is not a package's library, and one whose directory is `here`, the package that imports it, would
    be that package's own `:lib` (a cycle through its tests): all refused (`refuse` is `fail` in a build; a test passes a recorder,
    rules/rust/refusal.bzl), with None as the answer.

    A library that is not at `<dir>/src/<name>` (a package whose `mopm.toml` says `[targets] lib = { path = "generated/<name>" }`) is named by its
    manifest: `manifest_dirs` are the repository paths of the directories whose `mopm.toml` the table records (`manifest_directories`), and the
    package's directory is the longest of them that holds the root. The `src/<name>` form, when the root has it, is read as before."""
    repo_root = _within(_join(base, root)) if not root.startswith("/") else None
    if repo_root == None:
        refuse("{}: {} lives in {}, which is outside the repository root: a path dependency must be a directory below the root that holds .buckconfig".format(here, uid, root))
        return None
    suffix = "src/" + name
    directory = None
    if repo_root == suffix or repo_root.endswith("/" + suffix):
        directory = repo_root[:-len(suffix)].rstrip("/")
    else:
        for d in (manifest_dirs or []):
            if (d == "" or repo_root == d or repo_root.startswith(d + "/")) and (directory == None or len(d) > len(directory)):
                directory = d
    if directory == None:
        refuse("{}: {} lives in {}, not <dir>/{} and below no directory whose mopm.toml the table records: a workspace member's library must be its package directory's src/<name>, or below the directory of its own mopm.toml (`[targets] lib = {{ path = ... }}`)".format(here, uid, repo_root, suffix))
        return None
    if directory == here:
        refuse("{}: {} lives in {}, the directory of the package that imports it: its library would be this package's own :lib, which waits for the tests that import it. A path dependency must be a package of its own (a directory with its own BUCK file and mopm.toml), not the importing package itself".format(here, uid, repo_root))
        return None
    return "//" + directory + ":lib"

def manifest_directories(table, pkg_dir):
    """The repository paths of the directories that hold a `mopm.toml` the table records (`MANIFEST_SHA256`, whose keys are relative to the package's
    directory `pkg_dir`): the package directories of the path dependencies, and this package's own."""
    return sorted({_norm(_join(pkg_dir, k)).rpartition("/")[0]: True for k in table["MANIFEST_SHA256"].keys() if k.split("/")[-1] == "mopm.toml"}.keys())

def _relative(frm, to):
    """The path to the directory `to` from the directory `frm`, both repository paths without a leading slash (`..` for each part of `frm` that `to` does not share)."""
    a = [p for p in frm.split("/") if p]
    b = [p for p in to.split("/") if p]
    i = 0
    for _ in range(min(len(a), len(b))):
        if a[i] != b[i]:
            break
        i += 1
    return "/".join([".."] * (len(a) - i) + b[i:])

def graph_path_in_package(path, pkg_dir, rooted, refuse = fail):
    """A path of the graph as a path below the package's directory. The graph's paths start at the package, or at the repository root when mopm was given
    --workspace-root (`rooted`): then the package's own directory is the first part of every path of its own units."""
    if not rooted or not pkg_dir:
        return path
    if not path.startswith(pkg_dir + "/"):
        refuse("{}: the graph names {}, which is not below the package's directory".format(pkg_dir, path))
        return path
    return path[len(pkg_dir) + 1:]

def program_sources(units, root, pkg_dir, project, rooted, refuse = fail):
    """The programs of `[targets] bins` of the package `root`, for `mojo_conda`: `{"<source path below the package's directory>": "<that file, relative to the BUCK file>"}`.
    Each is a `bin` unit of the package itself (a member's programs are not its own); the graph's source path is cut to the package's directory as `graph_path_in_package`
    does, and the file is under `project`, the directory of the package from the BUCK file ("" when they are one)."""
    out = {}
    for u in units:
        if u["kind"] == "bin" and u["package"] == root:
            for src in u.get("srcs", []):
                if rooted and pkg_dir and not src["path"].startswith(pkg_dir + "/"):
                    # Refused (a program of this package outside its directory) and left out, so a recorder sees no entry for it.
                    graph_path_in_package(src["path"], pkg_dir, rooted, refuse)
                    continue
                rel = graph_path_in_package(src["path"], pkg_dir, rooted, refuse)
                out[rel] = _join(project, rel)
    return out

def generated_input_sources(units, root, pkg_dir, project, rooted, refuse = fail):
    """The input files of the `[generated.<id>]` tables of the package `root`, for `mojo_conda`: `{"<path below the package's directory>": "<that file, relative
    to the BUCK file>"}`. They are the `srcs` of the package's own generate units (format 8), which mopm prints from `native_files.expand` of each table's
    `inputs` against the package's directory, the expansion `mopm pack` makes for the source digest, globs included. A path dependency's generate unit is
    not the package's own (and is held by identity, with no `srcs`). Each path is cut to the package's directory as `graph_path_in_package` does; one that
    is not below it is refused and left out."""
    out = {}
    for u in units:
        if is_generate_unit(u["id"]) and u["package"] == root:
            for src in u.get("srcs", []):
                if rooted and pkg_dir and not src["path"].startswith(pkg_dir + "/"):
                    graph_path_in_package(src["path"], pkg_dir, rooted, refuse)
                    continue
                rel = graph_path_in_package(src["path"], pkg_dir, rooted, refuse)
                out[rel] = _join(project, rel)
    return out

def native_include_dirs(u, pkg_dir, rooted, refuse = fail):
    """The include directories of a native unit, below the package's directory. mopm prints a unit's `includes` as the manifest wrote them (directories below
    the member) in both graph bases, and when the manifest names none (or an empty list, `len > 0`) it prints the directories of the headers relative to the member (`addNatives` in
    mopm v0.0.48 `src/core/unit_graph.zig`, the `includes` binding: `n.includes` if given, else `dirsOf` of each header's path with `member_rel` cut off).
    So `includes` is used as printed, never rooted again; only the headers of the default carry the repository root when the graph is rooted, and are cut
    to the package first."""
    if len(u.get("includes") or []) > 0:
        return u["includes"]
    hdrs = [graph_path_in_package(h["path"], pkg_dir, rooted, refuse) for h in u.get("hdrs", [])]
    # A header at the member's directory is `.`, as `dirsOf` prints it.
    return sorted({(h.rpartition("/")[0] or "."): True for h in hdrs}.keys())

def stage_package_test_data(where, test_graph_of, lib_names, test_data, installed, refuse = fail):
    """The staged data of each test of a package, `{test source as the package names it: {staged path: label or file}}`. `test_graph_of` maps a test as the
    package names it (`tests/test_x.mojo`) to the path the graph gives it (the same, or below the repository root for a rooted graph); the tree of a
    coverage run holds the test at the graph's name, so that is the name a staged path may not collide with. `lib_names` are the library sources of that
    tree. The installed layout stages the data apart from the sources, so nothing can collide there."""
    tests = sorted(test_graph_of.keys())
    held = {t: ([] if installed else [test_graph_of[t]] + sorted(lib_names)) for t in tests}
    return stage_test_data(where, tests, test_data, held, refuse)

def _check_table(t):
    """The table's checks (rules/mojo/subdirs.bzl, rules/mojo/versions.bzl); returns its graphs by Mojo version and subdir (`table_mojos`)."""
    check_toolchain_file_recorded(t)
    if t.get("SCHEMA") != SCHEMA:
        fail("buildrules.mojo.lock.bzl has SCHEMA {} but these rules read {}: run `buildrules mojo sync` with a matching buildrules".format(t.get("SCHEMA"), SCHEMA))
    g = t["GRAPH"]
    _check_graph_format("the committed unit graph", g["unit_graph"])
    if g["mojo"] != t["MOJO"] or g["toolchain"]["mojo"] != t["MOJO"]:
        fail("the table says Mojo {} but its unit graph is for Mojo {}: run `buildrules mojo sync`".format(t["MOJO"], g["mojo"]))
    if g["toolchain"]["closure_sha256"] != t["CLOSURE_SHA256"]:
        fail("the table records toolchain closure {} but its unit graph pins {}: the file was edited by hand; run `buildrules mojo sync`".format(t["CLOSURE_SHA256"], g["toolchain"]["closure_sha256"]))
    return check_mojos(t)

def own_static_natives(unit):
    """The static native libraries a registry package ships, `{soname: sha256}`, in the order of the unit's `natives` (mopm's link order). The
    unit of a prebuilt package lists its whole closure's natives; these are the ones of `unit["package"]` itself, which come out of its `.conda`."""
    return {n["soname"]: n["sha256"] for n in unit["natives"] if n.get("kind") == "static" and n["package"] == unit["package"]}

def is_native_unit(uid):
    """A native unit of the graph (`native:<package>/<id>`, the package a full name `<namespace>/<name>` in a graph of format 6): a static library a workspace member
    builds from its own C sources, or a library a rule of the build supplies (`provided`: an archive, or a shared library)."""
    return uid.startswith("native:")

def is_generate_unit(uid):
    """A generate unit of the graph (`generate:<package>/<id>`, format 8): a library source a generator writes and nothing commits. Its `srcs` are the generator's inputs and
    its `out` the directory the output becomes; no target is made for it here: the target `generated = {...}` gives runs the generator, and the library that names the unit
    in `generated` is compiled with its output (`check_generated`)."""
    return uid.startswith("generate:")

def check_generated(here, units, root, generated, refuse = fail):
    """`{generate unit id: target}`: the target of `generated` for each generate unit the package's own library compiles (its `generated`, format 8), the directory
    `mopm unit build` of the library is given as `--generated <id>=<dir>`. Both ways: a unit the library compiles without an entry (the library would be compiled
    without its generated source), and an entry for a unit the library does not compile (a table removed from mopm.toml, a typo), are refused. A path dependency's
    generate unit needs no entry: its library is built by its own package, whose `generated` gives it. `refuse` is `fail` in a build; `mojo_package` passes a
    recorder whose messages `:check` fails with, so a package whose table is behind its `generated` still loads."""
    compiled = []
    lib = None
    for uid in sorted(units.keys()):
        u = units[uid]
        if u["kind"] == "lib" and u["package"] == root and not is_native_unit(uid):
            lib = uid
            compiled = list(u.get("generated", []))
    given = {}
    for gid in compiled:
        if gid not in generated:
            refuse("{}: the library {} compiles the output of {}, which `generated` does not give: add `generated = {{\"{}\": \"<target>\"}}` to mojo_package, the target whose output is the directory the generator writes".format(here, lib, gid, gid))
            continue
        given[gid] = generated[gid]
    for gid in sorted(generated.keys()):
        if gid not in compiled:
            refuse("{}: `generated` gives {}, whose output the library does not compile (it compiles the output of {}): remove the entry, or add the table to mopm.toml and run `buildrules mojo sync`".format(here, gid, compiled))
    return given

def generated_cov_dirs(units, lib_root, given, refuse = fail):
    """Where the output of each generate unit in `given` (`check_generated`'s answer) sits in the library, as `{directory relative to the library's root: target}`:
    the library's compiled debug info names a generated file by that path, so the branch classifier of the coverage reads it there. A unit whose `out` is the
    library's root itself (a library that is wholly a generator's output, `[targets] lib` and `out` the same directory) is `"."`, the classifier's own root;
    mopm refuses a source below an `out` and two `out` that overlap, so such a library has no other source and no other generated directory. A unit whose
    `out` is neither the root nor below it is refused (mopm stages the output at `out`, which its graph keeps at or below the library's root)."""
    dirs = {}
    for gid in sorted(given.keys()):
        out = units[gid]["out"] if gid in units else ""
        if out == lib_root:
            dirs["."] = given[gid]
        elif out.startswith(lib_root + "/"):
            dirs[out[len(lib_root) + 1:]] = given[gid]
        else:
            refuse("{}: its out {} is neither the library's root {} nor below it: run `buildrules mojo sync`".format(gid, out, lib_root))
    return dirs

def native_unit_id(uid, package, refuse = fail):
    """The id of the native in its member's manifest (`[native.<id>]`) out of the unit id `native:<package>/<id>`, `package` being the unit's: what follows the
    package, which in a graph of format 6 is a full name with a `/` of its own (`native:example/app/shim`). A unit id that does not start with its package's is
    refused (`refuse` is `fail` in a build; a test passes a recorder, rules/rust/refusal.bzl), with None as the answer."""
    prefix = "native:" + package + "/"
    if not uid.startswith(prefix):
        refuse("the native unit {} is not named for its package {}: run `buildrules mojo sync`".format(uid, package))
        return None
    return uid[len(prefix):]

def native_wiring(unit, prebuilt_packages, user_natives, here, refuse = fail, built = {}):
    """Where each native library of `unit` comes from: `(sonames, labels)`, `sonames` in the order mopm's graph lists them (a library before every
    library it needs: the order of the link line) and `labels` the target for each. A static library of a registry package of the graph is the
    sub-target `:prebuilt_<import name>[<soname>]` of the unpacked `.conda` (`prebuilt_packages` are the full names), so the lock alone gives it; a library a workspace member builds (an entry
    with `built`, the id of a native unit) is `built[<that id>]`, the target of the member's `native_static`, or the target `natives = {...}` gives a provided one (an archive or a shared library); every other native (a shared library)
    is a user's `natives = {soname: target}` entry. A library the lock or the graph provides that `user_natives` also names is refused: two sources
    for one file. `refuse` is `fail` in a build; a test passes a recorder (rules/rust/refusal.bzl)."""
    sonames = []
    labels = {}
    for n in unit["natives"]:
        soname = n["soname"]
        sonames.append(soname)
        owner = n["package"]
        if n.get("built"):
            if n["built"] not in built:
                refuse("{}: {} links the native library {}, built by {}, and the graph has no such native unit".format(here, unit["id"], soname, n["built"]))
            elif soname in user_natives:
                refuse("{}: the native library {} is built by the member {} ({}); remove it from mojo_package(natives = {{...}})".format(here, soname, owner, n["built"]))
            else:
                labels[soname] = built[n["built"]]
        elif n.get("kind") == "static" and owner in prebuilt_packages:
            if soname in user_natives:
                refuse("{}: the native library {} comes from the lock (the registry package {}); remove it from mojo_package(natives = {{...}})".format(here, soname, owner))
            labels[soname] = ":prebuilt_{}[{}]".format(_import_name(owner), soname)
        elif soname in user_natives:
            labels[soname] = user_natives[soname]
        else:
            refuse("{}: {} links the native library {}; add it to mojo_package(natives = {{...}})".format(here, unit["id"], soname))
    return sonames, labels

def is_shared_soname(soname):
    """Whether a native library named `soname` is a shared library: a static one is `lib<stem>.a` (docs/contract.md, section 12.4), anything else is loaded."""
    return not soname.endswith(".a")

def check_provided_native(here, nid, soname, user_natives, refuse = fail):
    """A `provided = true` native (graph format 4) has its library supplied by `natives = {...}`: the graph has no sources for it, and a library that nothing supplies
    would be an empty one. A static one is an archive (a `native_library`); a shared one (`lib<id>.so`, mopm 0.0.151 and later) is the file of any target whose output is
    the shared library of the target platform. `refuse` is `fail` in a build; a test passes a recorder (rules/rust/refusal.bzl)."""
    if soname in user_natives:
        return
    if is_shared_soname(soname):
        refuse(("{}: [native.{}] is `provided = true` and shared, so its library is built by a rule and not compiled from sources: add `natives = {{\"{}\": \"<target>\"}}` to mojo_package " +
                "(a target whose output is the shared library: lib{}.so on Linux, lib{}.dylib on macOS, which the same entry supplies)").format(here, nid, soname, nid, nid))
        return
    refuse(("{}: [native.{}] is `provided = true`, so its archive is built by a rule and not compiled from sources: add `natives = {{\"{}\": \"<native_library target>\"}}` to mojo_package " +
            "(a target with NativeArchiveInfo, rules/native/defs.bzl)").format(here, nid, soname))

def check_member_native_built(here, uid, soname, provided, refuse = fail):
    """A native unit the package compiles from its sources (`native_static`) is an archive: a shared one is refused, naming the fix. mopm prints a shared member native only
    when it is `provided = true` (the library is a target of `natives = {...}`), so a graph with another is not mopm's."""
    if is_shared_soname(soname) and not provided:
        refuse("{}: {} is the shared library {} and is not `provided`: a member's native built from sources is a static archive; a shared one is `provided = true` in mopm.toml and supplied by natives = {{...}}".format(here, uid, soname))

def native_sonames_by_subdir(graphs):
    """`{subdir: {linux-64 soname: the soname in that subdir's graph}}` for every native unit. An archive has one name everywhere; a provided shared library is
    `lib<id>.so` in a Linux graph and `lib<id>.dylib` in the osx-arm64 one (mopm's spec/unit-graph.md, "Provided natives"). `natives = {...}` keys a library by its
    linux-64 soname, and the units of each subdir are given it under their own graph's name. Every graph names the same native units (`check_same_units`)."""
    # A native unit without a `soname` is `lib<id>.a` in every graph (the default the macro gives it): nothing to rename.
    base = {u["id"]: u["soname"] for u in graphs[BASE_SUBDIR]["units"] if is_native_unit(u["id"]) and u.get("soname")}
    out = {}
    for sd in sorted(graphs.keys()):
        out[sd] = {base[u["id"]]: u["soname"] for u in graphs[sd]["units"] if u["id"] in base and u.get("soname")}
    return out

def natives_by_subdir(sonames, labels, names):
    """The `native_sonames` and `natives` of a unit for each subdir, `{subdir: (sonames, {soname: label})}`: the unit's list and targets (`native_wiring`, by linux-64
    soname) under the names `names` (`native_sonames_by_subdir`) gives them. None when every subdir names every library as linux-64 does, so the attributes stay plain
    values and a package without a provided shared native is configured as before."""
    if not [s for sd in names.keys() for s, got in names[sd].items() if got != s]:
        return None
    return {sd: ([names[sd].get(s, s) for s in sonames], {names[sd].get(s, s): l for s, l in labels.items()}) for sd in sorted(names.keys())}

def check_natives_used(here, user_natives, linked_sonames, refuse = fail):
    """Every entry of `mojo_package(natives = {...})` names a library the package's graph links or builds: `linked_sonames` are the sonames of every unit's natives and of the
    package's own `[native.<id>]`. An entry of another name would be a library nothing links, silently."""
    for soname in sorted(user_natives.keys()):
        if soname not in linked_sonames:
            refuse("{}: natives names {}, which no unit of the package's graph links and no [native.<id>] of its manifest builds ({}): remove the entry, or fix the soname".format(
                here,
                soname,
                ", ".join(sorted(linked_sonames.keys())) or "the graph links none",
            ))

COVERAGE_FLOOR_FILE = "coverage_floor.txt"

# The sources of the package that kcov cannot record, one per line with the reason (rules/coverage/tools/cov_unmeasured.zig); an input of `:coverage`.
COVERAGE_UNMEASURED_FILE = "coverage_unmeasured.txt"

def mojo_coverage_floor(name, coverage, floor, visibility = ["PUBLIC"]):
    """Green only while the `coverage.txt` of `coverage` (a mojo_package's `:coverage`) is at least the figures of the file `floor` (`lines NN.NN`):
    lower fails with "coverage fell", at or above passes, and above prints "you may raise the floor to NN.NN" (rules/coverage/tools/cov_floor.zig). `mojo_package` makes
    `:coverage_floor` itself when `coverage_floor.txt` is beside the BUCK file; this is for a check of the same coverage against another file."""
    zig_coverage_floor_rule(
        name = name,
        coverage = coverage,
        floor = floor,
        exec_compatible_with = LINUX_X86_64,
        visibility = visibility,
    )

def mojo_package(path = ".", table = None, natives = {}, generated = {}, test_data = {}, test_env = {}, test_defines = {}, test_layout = "default", test_hang_limit_s = {}, conda = False, visibility = ["PUBLIC"], access = []):
    if table == None:
        fail("mojo_package needs its table: load mojo_package from the buildrules.mojo.bzl next to mopm.toml (`buildrules mojo sync` writes it)")
    placement = package_placement_here("//" + native.package_name(), access, native.package_name() + ":check")
    mojos = _check_table(table)
    graph = table["GRAPH"]
    # The default Mojo version: the one mopm-toolchain.toml names, built on a platform that asks for none (rules/mojo/versions.bzl).
    mojo = table["MOJO"]
    project = "" if path == "." else path
    here = native.package_name()

    # Where the graph's paths start. A mopm that was given --workspace-root (the table says so: `MOPM.workspace_root`) printed them relative to the
    # repository root; an older one relative to the package's directory.
    pkg_dir = _join(here, project)
    rooted = table["MOPM"].get("workspace_root", False)
    graph_from = "" if rooted else pkg_dir
    units = {u["id"]: u for u in graph["units"]}
    root = graph["package"].split("@")[0]
    # The name the package's own library is imported by, staged under and measured as (`<import>/<file>`): the root's name in a graph before format 6.
    root_import = _import_name(root)
    prebuilt_packages = {u["package"]: True for u in graph["units"] if u["kind"] == "prebuilt"}
    graphs = mojos[mojo]["graphs"]
    subdirs = sorted(graphs.keys())

    # The units of every graph by id, and the id of each unit of the default graph in the graph of every version (the same unit has another id there:
    # rules/mojo/versions.bzl, `unit_slot`). Every version has graphs for the same subdirs (`check_mojos`).
    units_at = {v: {sd: {u["id"]: u for u in g["units"]} for sd, g in mojos[v]["graphs"].items()} for v in mojos.keys()}
    slot_ids = {v: ids_by_slot(mojos[v]["graphs"][BASE_SUBDIR]) for v in mojos.keys()}

    def id_at(v, uid):
        return slot_ids[v][unit_slot(uid)]

    def by_version(value):
        return by_mojo(mojos, mojo, value)

    def by_cell(value):
        # `value(version, subdir)`, chosen by the Mojo version of the target platform and then by its OS and CPU: a plain value for a table of one version and one graph.
        return by_version(lambda v: by_subdir(mojos[v]["graphs"], {sd: value(v, sd) for sd in subdirs}))

    def toolchain_of(v, sd):
        return "toolchains//:mojo_" + vname(v) + ("" if sd == BASE_SUBDIR else "_" + subdir_suffix(sd))

    # The graph, the toolchain and the `.conda` directory of a unit follow the target platform (rules/mojo/subdirs.bzl, rules/mojo/versions.bzl). A coverage build is a
    # linux-64 build: it runs where kcov and the instrumented link are (rules/coverage), so what it is built from and run with names the linux-64 ones.
    toolchain_base = by_version(lambda v: toolchain_of(v, BASE_SUBDIR))
    toolchain = by_cell(toolchain_of)
    mopm = "toolchains//:mopm_" + vname(table["MOPM"]["version"])
    # The CPU every program and test compile is given (machine code, or the bitcode the instrumented link compiles): the ISA level's, or the fixed one of the
    # platform's OS and CPU when it has none. Never the worker's (rules/mojo/target_cpu.bzl).
    build_args = mojo_cpu_args()
    taken = {}

    def name_once(n):
        if n in taken:
            fail("{}: two units want the target name {}".format(here, n))
        taken[n] = True
        return n

    # :check, the validation of every step: the files the table was made from, as targets (this package exports its own mopm.toml and
    # mopm.lock, which a package that imports it as a member refers to; the toolchain file is exported by the BUCK file of its directory,
    # which `buildrules mojo sync` writes), compared with the table's hashes, and the toolchain pins with the table's graph.
    native.export_file(name = name_once("mopm.toml"), src = _join(project, "mopm.toml"), visibility = ["PUBLIC"])
    native.export_file(name = name_once("mopm.lock"), src = _join(project, "mopm.lock"), visibility = ["PUBLIC"])
    check_files, check_hashes, check_names = [], [], []
    for key, h in sorted(table["MANIFEST_SHA256"].items()):
        full = _norm(_join(pkg_dir, key))
        d, _, base = full.rpartition("/")
        if base in ("mopm.toml", "mopm.lock") and d == pkg_dir:
            label = ":" + base
        elif d == here:
            label = ":" + base
            if base != "mopm-toolchain.toml":
                fail("{}: the table names {}, which this package does not export".format(here, key))
            own = full[len(here) + 1:] if here else full
            check_toolchain_file_present(here, glob([own]))
            native.export_file(name = name_once(base), src = own, visibility = ["PUBLIC"])
        else:
            label = "//" + d + ":" + base
        check_files.append(label)
        check_hashes.append(h)
        check_names.append(full)
    # The generated sources of the package's library (format 8): the target of `generated` for each generate unit it compiles. What is wrong with the attribute is
    # a validation of every step (`:check` fails with it), not a failure of the load, so a package whose `generated` is ahead of its table still loads to be synced.
    generated_refused = []
    lib_generated = check_generated(here, units, root, generated, generated_refused.append)
    lib_roots = [u["root"] for u in units.values() if u["kind"] == "lib" and u["package"] == root and u.get("generated")]
    lib_generated_dirs = generated_cov_dirs(units, lib_roots[0], lib_generated, generated_refused.append) if lib_roots else {}
    mojo_check_rule(
        name = name_once("check"),
        generated_refused = generated_refused,
        expect_toolchain = by_cell(lambda v, sd: {k: x for k, x in mojos[v]["graphs"][sd]["toolchain"].items() if k != "mojo"}),
        files = check_files,
        hashes = check_hashes,
        mojo = by_version(lambda v: v),
        names = check_names,
        toolchain = toolchain,
        unsupported = unsupported_platform(graphs, here + ":check", table_unavailable(table, graphs), root),
        unsupported_mojo = unsupported_mojo(mojos, mojo, here + ":check"),
        exec_missing = by_os_cpu(placement.check),
        exec_compatible_with = TOOL_EXEC,
        visibility = visibility,
    )

    # The path dependencies of the graph (libraries of other packages that mopm read from a directory): the target of each one's library. A dependency
    # may be below this package or next to it; the directory comes from its root, a path from the repository root (`graph_from` is where the graph's paths
    # start: the root when mopm was given --workspace-root, else the package).
    manifest_dirs = manifest_directories(table, pkg_dir)
    member_libs = {}
    for mu in graph["units"]:
        if mu["kind"] == "lib" and mu["package"] != root and not is_native_unit(mu["id"]):
            member_libs[mu["id"]] = member_label(here, mu["id"], _import_name(mu["package"]), mu["root"], graph_from, manifest_dirs = manifest_dirs)

    # :table, the check that the committed graph is what the pinned mopm prints now (rules/mojo/check.bzl). mopm reads the whole workspace, so `:workspace`
    # lays out this package's files with the workspace of every path dependency, flat, each file at its path from the repository root.
    mojo_workspace_rule(
        name = name_once("workspace"),
        files = glob([_join(project, "**/*")], exclude = [_join(project, n) for n in ["BUCK", "buildrules.mojo.bzl", "buildrules.mojo.lock.bzl", COVERAGE_FLOOR_FILE, COVERAGE_UNMEASURED_FILE]]),
        members = sorted({l[:-len(":lib")] + ":workspace": True for l in member_libs.values() if l != None}.keys()),
        visibility = ["PUBLIC"],
    )
    mojo_table_rule(
        name = name_once("table"),
        mojo = mojo,
        mopm = mopm,
        package_dir = pkg_dir,
        subdirs = [sd for sd in subdirs if sd != BASE_SUBDIR],
        also = [v + ("" if sd == BASE_SUBDIR else "@" + sd) for v in sorted(mojos.keys()) if v != mojo for sd in subdirs],
        table = _join(project, "buildrules.mojo.lock.bzl"),
        workspace = ":workspace",
        workspace_root = rooted,
        exec_compatible_with = TOOL_EXEC,
        visibility = visibility,
    )

    def label_of(uid, own = ":lib"):
        # `own` is the target of this package's own library: `:lib`, the one behind the tests, for everything but the tests, which
        # import the compiled `:lib_ungated` (they are what `:lib` waits for).
        u = units[uid]
        if u["kind"] == "prebuilt":
            return ":prebuilt_" + _import_name(u["package"])
        if u["package"] == root:
            return own
        return member_libs[uid]

    def in_package(path):
        # A path of the graph below this package's directory (what the BUCK file's labels are relative to).
        return graph_path_in_package(path, pkg_dir, rooted)

    def slice_of(v, uid, profile = None, sd = BASE_SUBDIR):
        # The slice of the unit `uid` (its id in the default graph) of the graph of Mojo `v` and subdir `sd`.
        return json.encode(unit_slice(mojos[v]["graphs"][sd], units_at[v][sd], id_at(v, uid), profile))

    def member_package_label(package):
        # The package (`//<dir>`) of the workspace member `package`, from the target of its library (`member_label` has refused a root it cannot name).
        for mid in sorted(member_libs.keys()):
            if units[mid]["package"] == package and member_libs[mid] != None:
                return member_libs[mid][:-len(":lib")]
        fail("{}: the graph has no library of the package {}".format(here, package))

    def native_label(uid):
        # The archive target of a native unit: this package's own (`:native_<id>`), or the member's (its `native_static`, in the member's package).
        # The names are the contract with a repository that lists a library by its target (docs/contract.md, section 12).
        u = units[uid]
        nid = native_unit_id(uid, u["package"])
        if u["package"] == root:
            return ":native_" + nid
        return member_package_label(u["package"]) + ":native_" + nid

    native_units = [uid for uid in sorted(units.keys()) if is_native_unit(uid)]
    built_labels = {uid: native_label(uid) for uid in native_units}

    def target_of_soname(soname):
        # The target that provides `soname` to a native unit that needs it: a member's archive, a registry package's, or a library of `natives = {...}`.
        for uid in sorted(units.keys()):
            for n in units[uid].get("natives", []):
                if n["soname"] != soname:
                    continue
                if n.get("built"):
                    return built_labels.get(n["built"])
                if n.get("kind") == "static" and n["package"] in prebuilt_packages:
                    return ":prebuilt_{}[{}]".format(_import_name(n["package"]), soname)
                if soname in natives:
                    return natives[soname]
        return None

    # The libraries of the package's own `[native.<id>]` that `natives = {...}` supplies (an archive as a `native_library` target, or a provided shared library), by
    # soname: they are built where they are declared and not from the package's sources (the entry in the manifest names a source until mopm has `provided = true`; it is not compiled).
    provided_natives = {}

    # The soname of each native in the graph of each subdir: a provided shared library is `lib<id>.dylib` on macOS where linux-64's is `lib<id>.so`.
    soname_in = native_sonames_by_subdir(graphs)

    def common(uid, kind, product, profile = None):
        u = units[uid]
        cl = _closure(units, uid)
        sonames, native_labels = native_wiring(u, prebuilt_packages, {k: v for k, v in natives.items() if k not in provided_natives}, here, built = built_labels)
        # A unit of another subdir is given each library under its own graph's name, which is what its slice tells `mopm unit build` to find. A coverage build
        # (`profile`) is a linux-64 build and keeps linux-64's names.
        per_subdir = None if profile else natives_by_subdir(sonames, native_labels, soname_in)
        if per_subdir:
            sonames = by_subdir(graphs, {sd: per_subdir[sd][0] for sd in subdirs})
            native_labels = by_subdir(graphs, {sd: per_subdir[sd][1] for sd in subdirs})
        return dict(
            deps = [label_of(d, ":lib_ungated" if kind == "test" else ":lib") for d in u["deps"]],
            graph = by_version(lambda v: slice_of(v, uid, profile)) if profile else by_cell(lambda v, sd: slice_of(v, uid, None, sd)),
            kind = kind,
            mojo = by_version(lambda v: v),
            mopm = mopm,
            native_sonames = sonames,
            natives = native_labels,
            link = _unit_link(u),
            # Keyed and named by the import name: the `.mojoc` of a library is `<import>.mojoc`, which is what `mopm unit build` looks for among the dependencies.
            closure_ids = by_version(lambda v: {_import_name(units[c]["package"]): id_at(v, c) for c in cl}),
            graph_base = graph_from,
            package = _import_name(u["package"]),
            product = product,
            check = ":check",
            # A library that is all generated output has no `srcs` (format 8).
            src_paths = [s["path"] for s in u.get("srcs", [])],
            srcs = [_join(project, in_package(s["path"])) for s in u.get("srcs", [])],
            toolchain = toolchain_base if profile else toolchain,
            unit_id = by_version(lambda v: id_at(v, uid)),
            # A coverage build (`profile`) is compiled with the linux x86_64 toolchain: it stays on linux x86_64 (coverage runs there only).
            exec_compatible_with = LINUX_X86_64 if profile else unit_exec(),
            # The per-build override of where a program runs (rules/mojo/setting.bzl): the target platform's `runs_on` and `host`, given to the units of programs and
            # tests (`--runs-on`, `--host`). A library is built the same for every setting, so it is given none.
            host = host_of_platform() if kind != "lib" else None,
            runs_on = runs_on_of_platform() if kind != "lib" else None,
            visibility = visibility,
        )

    # The package's own native libraries (`[native.<id>]` of its manifest, a native unit of the graph): the sources compiled by the pinned zig at the
    # platform baseline into `:native_<id>_cxx`, and the archive of it, `:native_<id>`, behind the checks of rules/cxx/archive. Every unit that links the
    # library (this package's, and every dependent member's) lists it in `natives` with `built`, and `native_wiring` maps that to the target.
    own_native_ids = {}
    here_repo = _join(here, project)
    for uid in native_units:
        u = units[uid]
        if u["package"] != root:
            continue
        nid = native_unit_id(uid, u["package"])
        check_member_native_built(here, uid, u.get("soname") or "lib{}.a".format(nid), _is_provided(u))
        # The files of the native unit are named as the graph names every file: from the repository root when it is rooted, so below the package like the
        # Mojo sources. Its `includes` are directories below the package whichever base the graph prints (`native_include_dirs`: mopm prints them
        # package-relative, so they are not rooted again).
        srcs = [in_package(s["path"]) for s in u.get("srcs", [])]
        if _is_provided(u):
            # `provided = true` (graph format 4): the archive, or the shared library (`lib<id>.so`), is the product of a rule of the build, so a target of `natives = {...}` must
            # supply it. The graph has no sources for it, and a library that nothing supplies is an empty one: refused, naming the library, rather than built from nothing. A
            # shared one is keyed by its linux-64 name; the units of macOS get the same target as `lib<id>.dylib` (`native_sonames_by_subdir`), and `:conda` packs it under
            # the name of its subdir (rules/mojo/pack.bzl).
            soname = u.get("soname") or "lib{}.a".format(nid)
            check_provided_native(here, nid, soname, natives)
            own_native_ids[nid] = soname
            provided_natives[soname] = True
            native.alias(name = name_once("native_" + nid), actual = natives[soname], visibility = visibility)
            continue
        if not srcs:
            fail("{}: the native unit {} has no source".format(here, uid))
        hdrs = [in_package(h["path"]) for h in u.get("hdrs", [])]
        dirs = native_include_dirs(u, pkg_dir, rooted)
        needs = []
        for s in u.get("needs", []):
            t = target_of_soname(s)
            if t == None:
                fail("{}: {} needs the library {}, which no unit of the graph and no entry of natives = {{...}} provides".format(here, uid, s))
            needs.append(t)
        soname = u.get("soname") or "lib{}.a".format(nid)
        own_native_ids[nid] = soname
        if soname in natives:
            # Supplied by a `native_library` (or any target with `NativeArchiveInfo`): `:native_<id>` is that target, so the graph's `built` entries, the unit tests and
            # `:conda` take it where they take a library built here, and its file name is the soname the graph names.
            provided_natives[soname] = True
            native.alias(name = name_once("native_" + nid), actual = natives[soname], visibility = visibility)
            continue
        name_once("native_" + nid + "_cxx")
        native_static(
            name = name_once("native_" + nid),
            srcs = [_join(project, p) for p in srcs],
            hdrs = [_join(project, p) for p in hdrs],
            includes = [_join(here_repo, d) or "." for d in dirs],
            cflags = u.get("cflags", []),
            cflags_by_os = u.get("cflags_by_os", {}),
            soname = soname,
            needs = needs,
            file_prefix = here_repo,
            visibility = visibility,
        )

    linked_sonames = {s: True for s in own_native_ids.values()}
    for uid in units.keys():
        for n in units[uid].get("natives", []):
            linked_sonames[n["soname"]] = True
    check_natives_used(here, natives, linked_sonames)

    libs = []
    builds = []
    tests = []
    covs = []
    # The package's own library: the sources kcov measures, at the names the line tables of a test give them (`<import>/<file>`).
    own_lib = None
    for uid in sorted(units.keys()):
        if units[uid]["kind"] == "lib" and units[uid]["package"] == root and not is_native_unit(uid):
            own_lib = units[uid]
    branches = []
    branch_tc = by_version(lambda v: "toolchains//:mojo_{}_cov_branch".format(vname(v)))
    # Branch coverage of the package's tests (rules/coverage/branch/README.md): bitcode, an instrumented binary, its run, the annotated IR and
    # the classified records, five actions after the compile. A test that links native libraries is instrumented too: its instrumented link is given
    # the same libraries in the same order (`__pgo`), and its run finds the shared ones through the library path. A package with `test_layout = "installed"`
    # runs the instrumented binary in the installed layout too (`__profdata` is given the layout), so it has branch rows like any other.
    branches_on = own_lib != None and bool([x for x in units.values() if x["kind"] == "test"])

    # The library's sources: in the coverage tree at the names its `.mojoc` gives them (`<import>/<file>`, `root_import`), and for the classifier by the name relative
    # to the library root.
    lib_share = {}
    lib_srcs = {}
    if own_lib:
        prefix = own_lib["root"] + "/"
        for s in own_lib.get("srcs", []):
            if not s["path"].startswith(prefix):
                fail("{}: source {} is not under the library root {}".format(here, s["path"], own_lib["root"]))
            lib_share[root_import + "/" + s["path"][len(prefix):]] = _join(project, in_package(s["path"]))
            lib_srcs[s["path"][len(prefix):]] = _join(project, in_package(s["path"]))

    # What the tests are given besides their binaries (rules/mojo/test_data.bzl): `test_data` per test file, `test_env` for all. The coverage run's
    # working directory holds the test's source and the library's sources, so a staged path may not be one of those.
    # `test_data` names a test as the package does (below its directory, `tests/test_x.mojo`), whatever base the graph prints; the tree of a run holds the
    # test at the name the graph gives it (`test_graph_of`), which is what a staged path may not collide with.
    test_graph_of = {in_package(units[u]["srcs"][0]["path"]): units[u]["srcs"][0]["path"] for u in sorted(units.keys()) if units[u]["kind"] == "test"}
    test_sources = sorted(test_graph_of.keys())
    check_test_env(here, test_env)
    check_test_layout(here, test_layout)
    check_hang_limits(here, test_hang_limit_s, test_sources)

    # The compile-time defines of the tests (`-D NAME=value`), given to the three builds of each test (the run, the kcov run and the bitcode of the branch run) so
    # that all of them are the program the run is, and to nothing else: the library, a binary and a dependent member are built without them (a library's
    # `.mojoc` is the same bytes for every dependent, whatever its tests were built with). mopm's unit graph has no defines (its profile is `opt`, `assert`
    # and `debug`), so they are arguments of the unit action like the ISA flags, and not part of the graph or of its keys.
    define_args = check_test_defines(here, test_defines)
    installed = test_layout == LAYOUT_INSTALLED

    # In the installed layout the data is staged under `<root>/share`, apart from the sources the coverage run's root holds beside it, so no staged path can
    # collide with one of them; but those sources may not be in `bin/` or `share/`.
    if installed:
        check_installed_tree(here, sorted(test_graph_of.values()) + sorted(lib_share.keys()))
    staged_by_test = stage_package_test_data(here, test_graph_of, lib_share.keys(), test_data, installed)

    # What the rules below look a test's data up by: the path the graph gives the test.
    staged = {test_graph_of[t]: staged_by_test[t] for t in test_sources}

    # The system libraries the graphs pin for the tests to load (rules/mojo/system_libs.bzl): one pinned `.conda` per subdir and entry, and `:syslib_<name>`, its shared
    # libraries unpacked. A test is given the targets of its `loads`; the coverage runs, which are linux-64 builds, are given the linux-64 file whatever the target platform.
    system_libs = {sd: _system_libs_of(here, graphs[sd]) for sd in subdirs}
    syslib_label = {}
    syslib_cov_label = {}
    for n in sorted(system_libs[BASE_SUBDIR].keys()):
        archives = {}
        for sd in subdirs:
            e = system_libs[sd][n]
            fname = "syslib_" + n + ".conda" + ("" if sd == BASE_SUBDIR else "_" + subdir_suffix(sd))
            pinned_file(name = name_once(fname), url = mapped_url(e["url"]), sha256 = e["sha256"], size_bytes = e["size"])
            archives[sd] = ":" + fname
        mojo_system_lib_rule(
            name = name_once("syslib_" + n),
            archive = by_subdir(graphs, archives),
            package = n,
            exec_compatible_with = TOOL_EXEC,
            visibility = visibility,
        )
        syslib_label[n] = ":syslib_" + n
        syslib_cov_label[n] = syslib_label[n]
        if len(subdirs) > 1:
            mojo_system_lib_rule(
                name = name_once("syslib_" + n + "__" + subdir_suffix(BASE_SUBDIR)),
                archive = archives[BASE_SUBDIR],
                package = n,
                exec_compatible_with = LINUX_X86_64,
                visibility = visibility,
            )
            syslib_cov_label[n] = ":syslib_" + n + "__" + subdir_suffix(BASE_SUBDIR)

    for uid in sorted(units.keys()):
        u = units[uid]
        kind = u["kind"]
        if is_native_unit(uid) or is_generate_unit(uid):
            # A native unit is built above; a generate unit is the target of `generated` that runs its generator, whose output the library's compile is given.
            continue
        if kind == "prebuilt":
            if u["package"] == root:
                fail("{}: the graph holds a prebuilt unit for the root package itself".format(uid))
            # The `.conda` of a registry package is the one of the subdir and the Mojo version: `prebuilt_<import>.conda` is the linux-64 one of the default
            # version, `..._<subdir>` the others; another version's are `..._mojo_<v>` and `..._mojo_<v>_<subdir>`.
            archives = {}
            for v in sorted(mojos.keys()):
                for sd in subdirs:
                    a = units_at[v][sd][id_at(v, uid)]["artifact"]
                    fname = "prebuilt_" + _import_name(u["package"]) + ".conda" + ("" if v == mojo else "_mojo_" + vname(v)) + ("" if sd == BASE_SUBDIR else "_" + subdir_suffix(sd))
                    pinned_file(name = name_once(fname), url = mapped_url(a["url"]), sha256 = a["sha256"], size_bytes = a["size"])
                    archives[(v, sd)] = ":" + fname
            mojo_prebuilt_rule(
                name = name_once("prebuilt_" + _import_name(u["package"])),
                archive = by_cell(lambda v, sd: archives[(v, sd)]),
                deps = [label_of(d) for d in u["deps"]],
                natives = by_cell(lambda v, sd: own_static_natives(units_at[v][sd][id_at(v, uid)])),
                package = _import_name(u["package"]),
                unit_id = by_version(lambda v: id_at(v, uid)),
                visibility = visibility,
                exec_compatible_with = unit_exec(),
            )
        elif kind == "lib" and u["package"] == root:
            mojo_unit_rule(name = name_once("lib_ungated"), generated = lib_generated, **common(uid, "lib", u["outputs"][0]))
            libs.append(":lib")
            builds.append(":lib")
        elif kind == "bin":
            n = u["outputs"][0]
            mojo_unit_rule(name = name_once("bin_" + n), build_args = build_args, **common(uid, "bin", n))
            builds.append(":bin_" + n)
        elif kind == "test":
            out0 = u["outputs"][0]
            stem = out0[:-len(".pass")] if out0.endswith(".pass") else out0
            mojo_unit_rule(name = name_once(stem + "__bin"), build_args = build_args + define_args, **common(uid, "test", stem))
            mojo_test_run_rule(
                name = name_once(stem),
                bin = ":" + stem + "__bin",
                check = ":check",
                data = staged[units[uid]["srcs"][0]["path"]],
                test_env = test_env,
                test_layout = test_layout,
                test_hang_limit_s = hang_limit_of(test_hang_limit_s, in_package(units[uid]["srcs"][0]["path"])),
                required_isa = required_isa(),
                system_libs = [syslib_label[n] for n in u.get("loads", [])],
                toolchain = toolchain,
                exec_compatible_with = select(placement.test),
                visibility = visibility,
            )
            tests.append(":" + stem)
            # The coverage build of the same test: the unit's profile replaced by a debug build (-O0, line tables), so
            # kcov can map what ran to source lines. Its own graph slice, so its own key; the library under test stays
            # the release unit (docs/contract.md, section 12).
            mojo_unit_rule(
                name = name_once(stem + "__cov_bin"),
                build_args = build_args + define_args,
                zig_override = by_version(lambda v: "toolchains//:mojo_{}_cov_link".format(vname(v))),
                **common(uid, "test", stem, _COVERAGE_PROFILE)
            )
            # The test file is compiled under the path the graph names (from the package, or from the repository root when the table is rooted), and
            # that is the name in the line tables: the tree kcov runs in, what it measures and the first half of the map use it; the repository path
            # (below the package, then from the repository root) is the other half.
            test_graph = u["srcs"][0]["path"]
            graph_dir = test_graph.rpartition("/")[0]
            test_src = in_package(test_graph)
            test_dir = test_src.rpartition("/")[0]
            share = {test_graph: _join(project, test_src)}
            maps = [(graph_dir + "/=" + _join(here_repo, test_dir) + "/") if graph_dir else "=" + here_repo + "/"]
            includes = [test_graph]
            if own_lib:
                share.update(lib_share)
                maps.append(root_import + "/=" + _join(here_repo, in_package(own_lib["root"])) + "/")
                includes.append(root_import)
            mojo_cov_run_rule(
                name = name_once(stem + "__cov"),
                bin = ":" + stem + "__cov_bin",
                check = ":check",
                data = staged[test_graph],
                test_env = test_env,
                test_layout = test_layout,
                includes = includes,
                maps = maps,
                must_contain = _join(here_repo, test_src),
                required_isa = required_isa(),
                share = share,
                system_libs = [syslib_cov_label[n] for n in u.get("loads", [])],
                toolchain = toolchain_base,
                exec_compatible_with = test_exec_compatible_with(),
                visibility = visibility,
            )
            covs.append(":" + stem + "__cov")
            if branches_on:
                # The test as bitcode (`mojo build --emit llvm-bitcode`), compiled as the coverage build is; then the five actions.
                mojo_unit_rule(
                    name = name_once(stem + "__bc"),
                    build_args = build_args + define_args + _BITCODE_ARGS,
                    **common(uid, "test", stem, _BITCODE_PROFILE)
                )
                # The instrumented link gets the test's native libraries as its ordinary link does (the graph's order and the same targets).
                pgo_sonames, pgo_natives = native_wiring(u, prebuilt_packages, {k: v for k, v in natives.items() if k not in provided_natives}, here, built = built_labels)
                mojo_cov_pgo_rule(
                    name = name_once(stem + "__pgo"),
                    bc = ":" + stem + "__bc",
                    branch = branch_tc,
                    check = ":check",
                    native_needs = {n["soname"]: n["needs"] for n in u["natives"] if n.get("needs")},
                    # A library the test opens itself (`"mode": "load"`) is not on its link line (`mopm unit build` copies it beside the binary and links it not): the
                    # instrumented binary finds it in `[libs]` and links it not either.
                    native_loads = [n["soname"] for n in u["natives"] if _is_loaded(n)],
                    native_sonames = pgo_sonames,
                    natives = pgo_natives,
                    link = _unit_link(u),
                    toolchain = toolchain_base,
                    exec_compatible_with = LINUX_X86_64,
                    visibility = visibility,
                )
                mojo_cov_branch_run_rule(
                    name = name_once(stem + "__profdata"),
                    branch = branch_tc,
                    check = ":check",
                    # The test's staged data and variables, as in its run and its kcov run: it must find the same files here.
                    data = staged[test_graph],
                    pgo = ":" + stem + "__pgo",
                    required_isa = required_isa(),
                    share = share,
                    system_libs = [syslib_cov_label[n] for n in u.get("loads", [])],
                    test_env = test_env,
                    test_layout = test_layout,
                    toolchain = toolchain_base,
                    exec_compatible_with = test_exec_compatible_with(),
                    visibility = visibility,
                )
                mojo_cov_branch_annotate_rule(
                    name = name_once(stem + "__ir"),
                    bc = ":" + stem + "__bc",
                    branch = branch_tc,
                    check = ":check",
                    pgo = ":" + stem + "__pgo",
                    profdata = ":" + stem + "__profdata",
                    exec_compatible_with = LINUX_X86_64,
                    visibility = visibility,
                )
                mojo_cov_branch_classify_rule(
                    name = name_once(stem + "__info"),
                    check = ":check",
                    # The packages the test imports other than the library are named in the IR by their import names and are not measured.
                    excludes = [_import_name(units[c]["package"]) + "/" for c in _closure(units, uid) if units[c]["package"] != root],
                    exclude_files = [test_graph],
                    ir = ":" + stem + "__ir",
                    map = root_import + "/=" + _join(here_repo, in_package(own_lib["root"])) + "/",
                    srcs = lib_srcs,
                    generated = lib_generated_dirs,
                    exec_compatible_with = LINUX_X86_64,
                    visibility = visibility,
                )
                branches.append(":" + stem + "__info")
    # `:lib`, the library as every other target sees it, exists only if every test of the package passed: its `.mojoc` is made by an
    # action that takes each test run's marker as an input (mojo_gated_lib_rule). The package's own tests import `:lib_ungated`.
    if libs:
        mojo_gated_lib_rule(
            name = name_once("lib"),
            lib = ":lib_ungated",
            test_runs = tests,
            package = _import_name(own_lib["package"]),
            # Every library the graph pins, for a label that adopts the package: a dependent's tests load what this package's tests load.
            system_libs = [syslib_label[n] for n in sorted(syslib_label.keys())],
            check = ":check",
            exec_compatible_with = by_os_cpu(placement.gate),
            visibility = visibility,
        )

    # Line coverage of the package from its tests' reports. Fails when a source of the library is in no report. The summary reads the library's sources,
    # and the tests' as well: a line of a test that a test hit and that calls a library function is the evidence that the function was reached, however
    # little of it the compiler left (rules/coverage/tools/mojo_calls.zig). The tests are not `expect`ed, so nothing of them is counted.
    cov_srcs = {}
    if own_lib and covs:
        for s in own_lib.get("srcs", []):
            cov_srcs[_join(here_repo, in_package(own_lib["root"]), s["path"][len(own_lib["root"]) + 1:])] = _join(project, in_package(s["path"]))
        for ts in test_sources:
            cov_srcs[_join(here_repo, ts)] = _join(project, ts)
    unmeasured = _join(project, COVERAGE_UNMEASURED_FILE)
    # The file is passed whenever it exists: a package with no library or no test makes a `:coverage` that fails analysis naming it, so the file is never ignored silently.
    has_unmeasured = bool(glob([unmeasured]))
    mojo_cov_summary_rule(
        name = name_once("coverage"),
        unmeasured = unmeasured if has_unmeasured else None,
        unmeasured_root = here_repo,
        branches = branches,
        check = ":check",
        expect = [_join(here_repo, in_package(own_lib["root"]), s["path"][len(own_lib["root"]) + 1:]) for s in own_lib.get("srcs", [])] if own_lib and covs else [],
        # A library with no source of its own (format 8: wholly a generator's output, `out` its root) counts nothing; its generated files are not measured.
        expect_none = bool(own_lib and covs and not own_lib.get("srcs")),
        reports = covs,
        srcs = cov_srcs,
        visibility = visibility,
    )
    # `:conda`, the package as a registry would serve it, for a package that builds native libraries of its own: `mopm pack` of the gated `:lib`, with each
    # archive packed as `lib<id>.a` beside the `.mojoc` (rules/mojo/pack.bzl). Its sha256 goes into the lock of a consumer, which gets the archive as a
    # prebuilt: the archive that was tested is the archive that ships.
    if own_native_ids or conda:
        # The programs of `[targets] bins`: the graph lists each as a unit of this package with the path of its source, which is the path the manifest writes. `mopm pack`
        # reads each file, so `:conda` is given them.
        bin_sources = program_sources(graph["units"], root, pkg_dir, project, rooted)
        mojo_conda(
            name = name_once("conda"),
            lib = ":lib",
            bins = bin_sources,
            # The inputs of the package's `[generated.<id>]` tables, which `mopm pack` digests: the graph's generate units name each file.
            generated_inputs = generated_input_sources(graph["units"], root, pkg_dir, project, rooted),
            dir = pkg_dir,
            manifest = ":mopm.toml",
            members = {_relative(pkg_dir, l[2:-len(":lib")]): l[:-len(":lib")] + ":mopm.toml" for l in member_libs.values() if l != None},
            mojo = by_version(lambda v: v),
            mopm = mopm,
            natives = {nid: ":native_" + nid for nid in own_native_ids.keys()},
            link = _unit_link(own_lib) if own_lib else [],
            subdir = by_subdir(graphs, {sd: sd for sd in subdirs}),
            package = root,
            version = graph["package"].partition("@")[2],
            visibility = visibility,
        )
    # The floor, if the package has one: `coverage_floor.txt` beside the BUCK file (the file every other package's floor is, rules/coverage/README.md).
    # No file, no target: a package without one is as it was.
    floor = _join(project, COVERAGE_FLOOR_FILE)
    if glob([floor]):
        mojo_coverage_floor(name = name_once("coverage_floor"), coverage = ":coverage", floor = floor, visibility = visibility)
    mojo_group(name = name_once("build"), deps = builds, check = ":check", visibility = visibility)
    mojo_group(name = name_once("test"), deps = tests, check = ":check", visibility = visibility)
    mojo_group(name = name_once("ci"), deps = [":build", ":test"], check = ":check", visibility = visibility)
