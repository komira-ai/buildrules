"""The derived form of `cargo_package`: a member's units found in the build, from units.json, and not read from the committed table
(docs/design/cargo-units.md, sections 3.6 and 4; section 5, task 7).

One configuration key, `cargo_units`, chooses the form from the same build file (`cargo_units_form`): `table`, the default when the key is
not set (Buck2 reads .buckconfig, which does not set it, so Buck2 keeps building from the committed glue), or `dynamic` (RULES.toml's default,
for the engine). With `dynamic`, `cargo_package` (cargo.bzl) ignores the table it is given and calls `cargo_package_derived`, which declares
in the member's package:

    :sources   the package's files, at the paths the table form's filegroup has them, and the arguments of its `cargo_package()` line a
               unit reads (`extra_srcs`, `stamp_env`, `stamp_rustc_env`): a unit of this member that another member needs is asked for with them
    :lib       the library of `cargo build -p <member>` (or its proc macro), in the directory `lib/`
    :bin       its binaries, in `bin/`: always declared, and empty for a member with none (question 5 (a))
    :debug     the library and the binaries, as `cargo build -p <member>`, in `debug/`
    :release   the same under `--release`, in `release/`
    :test      every test binary of `cargo test -p <member>` (the library's, each `tests/*.rs`, each binary's) compiled, and all of them run
               by one command, `rust_tests` (rust_tests.zig), which reports each by name: `<kind>-<target name>`, `lib-hook` or `test-usage`.
               A binary that fails fails the target, and the report names it; when all pass, `test/` holds the report (`report.txt`) and
               what each wrote (`<name>.passed`). Each binary is started as the table form's `test_run` starts it: `check run` with the
               test unit's options and environment, under `pg_run` for a member whose row declares `postgres`, on an execution platform
               of the ISA level it was built for. One target, and no target per test binary (question 5 (a)).
    :coverage  `coverage.txt` (and `[lcov]`) of the member's own sources under its own tests, as the table form's `:coverage` measures it
               (coverage.bzl): each test binary built again with coverage counters (`<unit>_cov__bin`), linked against the instrumented
               twins of the workspace members' libraries and binaries it needs (`<unit>_cov`), run by `cov_run` (test_run.bzl, `<unit>_cov`),
               and their profiles read by one rust_cov action (`coverage_action`). On the execution platform of the tests' ISA level, as
               `:test`. A Rust release without pinned llvm-tools fails it, naming the release.
    :coverage_floor  only with a `coverage_floor.txt` beside the build file: `cov_floor` holds `:coverage` to it, red when a figure fell
               below, the target the table form declares.
    :<action>  one per entry of the line's `actions` (`cargo_package(actions = {"ci": ["test", "coverage_floor"]})`, question 5 (a)): it
               builds the member targets it names and gives their outputs. A name that is not a target of the member, or an action named as
               one, is refused when the build file is read, naming the targets it may name.

and `cargo_workspace(members = [...])` declares `:cargo_members` in the workspace root package (`cargo_members`): every member's `:sources`,
on which each member target depends, so it has every member's files (question 9 (a)) with labels known when the build files are read.

A member target declares its directory and one dynamic step that reads units.json (the workspace's `:units`, units.bzl). The step takes the
roots of the member and verb (`build` for `:lib`, `:bin` and `:debug`, `release` for `:release`, `test` for `:test`), walks their
dependencies, fails naming a unit units.json refuses, asks for one anonymous `cargo_unit` per unit and one `crate_src` per registry crate or
git commit, each unit's attributes made by `cargo_unit_attrs` (unit_attrs.bzl) as the table form makes them, and fills the directory with
the outputs of the roots, each under its own file name (`:test`: its one test command writes the directory; `:coverage` declares its two
files instead of a directory, and its step asks for the coverage twin of each unit `:coverage` instruments and one `cov_run` per test). A
unit is named as the table form names its target (`unit_name`; a test unit's compile `<unit>__bin`, as the `cargo_unit` macro names it; a
twin `<unit>_cov`), so its actions are the table form's; it is found by its key, which holds no name (engine/key, anon_key.zig).

Not in this part: `:lint`, `:typecheck`, `:flycheck` and `:fmt` (section 5, task 8b). Not in the
derived form: a Rust release that only buildrules-pins.toml pins (question 8), and an override's `native_deps`, labels a step cannot add as
dependencies; a target that needs either fails, naming it.
"""

load("//rules:isa.bzl", "isa_satisfies", "required_isa", "rustc_isa_flags", "test_exec_compatible_with")
load("//rules/core:platform.bzl", "LINUX_X86_64")
load("//rules/coverage:zig_cover.bzl", "zig_coverage_floor_rule")
load("//rules/graph:graph.bzl", "GRAPH_ATTRS")
load(":cargo_unit.bzl", "cargo_unit_rule", "crate_src")
load(":coverage.bzl", "check_coverage_toolchain", "coverage_action", "instrumented", "nested_members")
load(":pins.bzl", "RUST_VERSIONS")
load(":providers.bzl", "ExecIsaInfo", "RustCovRunInfo", "RustToolchainInfo", "TestUnitInfo")
load(":select.bzl", "llvm_tools_for", "toolchain_for")
load(":test_run.bzl", "cov_run")
load(":unit_attrs.bzl", "NOT_SOURCES", "cargo_unit_attrs", "join", "member_dir", "run_data_globs", "unit_name")

# The values of `cargo_units`.
FORMS = ["table", "dynamic"]

def cargo_units_form():
    """The form of `cargo_package`: the key `cargo_units`, `table` when the configuration sets none. A value that is not a form is refused,
    naming the forms."""
    v = read_config("buildrules", "cargo_units", "table")
    if v not in FORMS:
        fail("cargo_units = {}: the form of cargo_package is one of {} (docs/design/cargo-units.md, section 4)".format(v, ", ".join(FORMS)))
    return v

# The generated package's path below the workspace root, as buildrules.bzl binds `third_party` (`//<workspace>/third_party/buildrules`).
_THIRD_PARTY = "third_party/buildrules"

def _rel(path):
    """A member path as units.json and `:cargo_members` key it: relative to the workspace root, `.` for the root itself."""
    p = path.rstrip("/")
    p = p[2:] if p.startswith("./") else p
    return p if p not in ("", ".") else "."

def derived_paths(d, third_party):
    """`(workspace, member)`: the package of the workspace root (cell-relative, "" for the cell's root) and the path, relative to it, of the
    member directory `d` (cell-relative). The workspace is the one `third_party` is the generated package of (cargo_package's argument, which
    buildrules.bzl binds to `//<workspace>/third_party/buildrules`): the derived form does not read the table to find it, so a member the
    table does not list yet has its targets. A `third_party` of another shape, or a member outside the workspace, is refused, naming it."""
    tp = third_party[2:] if third_party.startswith("//") else ""
    if tp != _THIRD_PARTY and not tp.endswith("/" + _THIRD_PARTY):
        fail("cargo_package: third_party = {}: the derived form finds the workspace as the package above //<workspace>/{}".format(third_party, _THIRD_PARTY))
    ws = tp[:-len(_THIRD_PARTY)].rstrip("/")
    if ws == "" or d == ws:
        return ws, _rel(d)
    if not d.startswith(ws + "/"):
        fail("cargo_package: the member {} is not in the workspace {} (third_party = {})".format(d, ws, third_party))
    return ws, d[len(ws) + 1:]

# ---- :sources and :cargo_members -------------------------------------------------------------------------------------

# A member's `:sources` in the derived form: its files, and the arguments of its `cargo_package()` line that its units read.
CargoMemberInfo = provider(fields = {
    # The line's `coverage_branches`: whether its coverage twins are built with branch counters.
    "coverage_branches": provider_field(typing.Any),
    # The line's `extra_srcs`, artifacts.
    "extra_srcs": provider_field(typing.Any),
    # Path below the package -> the source artifact, for every file of the package.
    "files": provider_field(typing.Any),
    # The line's `stamp_env`: variable name -> the stamp's target.
    "stamp_env": provider_field(typing.Any),
    # The line's `stamp_rustc_env`: rustc-env name -> the stamp's target.
    "stamp_rustc_env": provider_field(typing.Any),
})

# The workspace's `:cargo_members`.
CargoMembersInfo = provider(fields = {
    # Member path, relative to the workspace root (`.` for the root) -> its `CargoMemberInfo`.
    "members": provider_field(typing.Any),
})

def _extra_target(ctx, x):
    """The one output of a target the line's `extra_srcs` names, as an `attrs.source` given a label is in Buck2."""
    outs = x[DefaultInfo].default_outputs
    if len(outs) != 1:
        fail("{}: extra_srcs names {}, which has {} default outputs; an extra source is one file or directory".format(ctx.label.raw_target(), x.label.raw_target(), len(outs)))
    return outs[0]

def _sources_impl(ctx):
    files = {s.short_path: s for s in ctx.attrs.srcs}
    extra_srcs = list(ctx.attrs.extra_srcs) + [_extra_target(ctx, x) for x in ctx.attrs.extra_targets]
    return [
        # One directory holding the package's files at their paths, as the table form's filegroup gives it (`:cargo_shape` and the sync read it).
        DefaultInfo(default_output = ctx.actions.copied_dir(ctx.label.name, files)),
        CargoMemberInfo(files = files, extra_srcs = extra_srcs, stamp_env = ctx.attrs.stamp_env, stamp_rustc_env = ctx.attrs.stamp_rustc_env, coverage_branches = ctx.attrs.coverage_branches),
    ]

_member_sources = rule(
    impl = _sources_impl,
    attrs = {
        "coverage_branches": attrs.bool(default = True),
        # The entries of the line's `extra_srcs` that are files of the package, then those that name a target (`_is_label`), as dependencies
        # whose one output is the source: the engine does not resolve an `attrs.source` that names a target, and every member target
        # depends on every member's `:sources`.
        "extra_srcs": attrs.list(attrs.source(allow_directory = True), default = []),
        "extra_targets": attrs.list(attrs.dep(), default = []),
        "srcs": attrs.list(attrs.source()),
        "stamp_env": attrs.dict(attrs.string(), attrs.dep(), default = {}),
        "stamp_rustc_env": attrs.dict(attrs.string(), attrs.dep(), default = {}),
    },
)

def _members_impl(ctx):
    return [DefaultInfo(), CargoMembersInfo(members = {p: d[CargoMemberInfo] for p, d in ctx.attrs.members.items()})]

_cargo_members = rule(
    impl = _members_impl,
    attrs = {"members": attrs.dict(attrs.string(), attrs.dep(providers = [CargoMemberInfo]))},
)

def cargo_members(name, ws, members):
    """The target `name` of the workspace root package `ws` (cell-relative): the `:sources` of each of `members` (cargo_workspace's, Cargo.toml's
    [workspace] members, relative to the root), which every member target of the derived form depends on. A workspace that does not list its
    members (`members = None`) is refused: its member targets would depend on a target that is not there."""
    if members == None:
        fail("cargo_workspace: the derived form (cargo_units = dynamic) needs the workspace's members: give `members`, as Cargo.toml's [workspace] lists them")
    _cargo_members(
        name = name,
        members = {_rel(p): "//" + join(ws, _rel(p)) + ":sources" for p in members},
        visibility = ["PUBLIC"],
    )

# ---- the member targets ----------------------------------------------------------------------------------------------

# The verb of units.json whose roots a step takes.
_VERBS = {"bin": "build", "coverage": "test", "debug": "build", "lib": "build", "release": "release", "test": "test"}

def _picks(step, u):
    """Whether the root `u` is one of the step's: `:lib` the library or proc macro, `:bin` the binaries, `:test` and `:coverage` the test
    binaries (not a doctest, which is out of v0, nor a unit only built), `:debug` and `:release` every root."""
    kinds = u["target_kind"]
    if step in ("test", "coverage"):
        return u["mode"] == "test"
    if step == "lib":
        return "lib" in kinds or "proc-macro" in kinds
    if step == "bin":
        return "bin" in kinds
    return True

def _post_order(roots, units, dropped):
    """The units `roots` need, each once, every unit after the units it depends on; a unit of `dropped` (an override's) is left out."""
    order, seen = [], {}
    stack = [(r, False) for r in reversed(roots)]

    # Each unit is pushed once for each edge to it and once more when it is expanded: the loop ends before the bound.
    bound = 1 + len(roots) + 2 * len(units)
    for u in units.values():
        bound += len(u["deps"])
    for _ in range(bound):
        if not stack:
            break
        uid, expanded = stack.pop()
        if expanded:
            order.append(uid)
            continue
        if uid in seen or uid in dropped:
            continue
        seen[uid] = True
        stack.append((uid, True))
        for _ext, d in reversed(units[uid]["deps"]):
            if d not in seen:
                stack.append((d, False))
    return order

def _matches(globs, path):
    """Whether one of `globs` (`**`, `<dir>/**`, or a path) selects `path` (below the package), as `glob(globs)` does."""
    for g in globs:
        if g == "**" or path == g or (g.endswith("/**") and path.startswith(g[:-2])):
            return True
    return False

def _selects(globs, path):
    """Whether a glob of `globs_for` selects `path` (below the package), as `glob(globs, exclude = NOT_SOURCES)` does."""
    return _matches(globs, path) and not _matches(NOT_SOURCES, path)

def _test_name(u):
    """The name `:test` reports the test unit `u` by: its kind and its target's name, `lib-hook`, `test-usage`, `bin-example_hook`. Cargo
    gives no two targets of one kind in a package one name, so no two test binaries of a member have one name."""
    return u["target_kind"][0] + "-" + u["target_name"]

def _run_test(ctx, out, names, results, postgres):
    """The one test command of `:test`: `rust_tests` (rust_tests.zig) runs the test binary of each of `results` (the compiled test units'
    providers), reported as `names` says, as the table form's `test_run` runs it: `check run` with the unit's options and its environment,
    under `pg_run` when the member's row declares `postgres` (rules/postgres/README.md)."""
    a = ctx.attrs
    fixture = []
    if postgres:
        fixture = [a._pg_run[RunInfo], "--prefix", a._pg_prefix[DefaultInfo].default_outputs[0], "--url-env", postgres["url_env"], "--"]
    cmd = cmd_args(a._rust_tests[RunInfo], "--out", out.as_output())
    for i in range(len(results)):
        info = results[i][TestUnitInfo]
        cmd.add("--test", names[i], fixture, a._check[RunInfo], "run", info.start)
        for k in sorted(info.env):
            cmd.add("--env", cmd_args(k, "=", info.env[k], delimiter = ""))
        cmd.add("--", info.exe, cmd_args(hidden = info.hidden))
    ctx.actions.run(cmd, category = "rust_test", identifier = ctx.label.name)

def _measure(ctx, outputs, j, name, members, roots, made):
    """The rest of `:coverage`'s step, once its units are asked for (`made`): one `cov_run` per test of `roots` (named `<unit>_cov`, as the
    table form's run of the test's twin), started as the table form starts it, and one rust_cov action over their profiles (`coverage_action`,
    coverage.bzl) writing `coverage.txt` and `coverage.lcov` (`outputs`), with the member's (`name`, units.json's package) Cargo.toml, its
    nested members, its `extra_srcs` and its `coverage_branches`. The runs are in the order of units.json's roots, as the table form's."""
    a = ctx.attrs
    who = str(ctx.label.raw_target())
    info = members.get(a.path)
    if info == None:
        fail("{}: the member {} is not one the workspace's :cargo_members lists (cargo_workspace's `members`)".format(who, a.path))
    by_name = {o.basename: o for o in outputs.values()}
    postgres = j["packages"][name].get("postgres")

    def measure(results):
        coverage_action(
            ctx,
            by_name["coverage.txt"].as_output(),
            by_name["coverage.lcov"].as_output(),
            a._rust_cov[RunInfo],
            a.llvm_tools.get(j["rustc"]),
            j["rustc"],
            info.files["Cargo.toml"],
            info.coverage_branches,
            nested_members(j["packages"], name),
            info.extra_srcs,
            [p[RustCovRunInfo] for p in results],
        )

    if not roots:
        measure([])
        return
    runs = [
        ctx.actions.anon_target(cov_run, {
            "name": "//:" + unit_name(r) + "_cov",
            "postgres_url_env": postgres["url_env"] if postgres else None,
            "required_isa": a.required_isa,
            "unit": made[r],
            "_check_exe": a._check,
            "_exec_isa": a._exec_isa,
            "_pg_prefix": a._pg_prefix,
            "_pg_run": a._pg_run,
        })
        for r in roots
    ]
    if len(runs) == 1:
        runs[0].promise.map(lambda p: measure([p]))
    else:
        runs[0].promise.join(*[r.promise for r in runs[1:]]).map(measure)

def _git_src_name(repo, rev):
    """The name of a git commit's `crate_src`, as the generator names its target (cli/src/buckgen.zig, `gitSrcName`)."""
    owner, name = repo[len("github.com/"):].split("/")
    return "git-{}_{}-{}".format(owner, name, rev)

def _fill(ctx, artifacts, outputs):
    """The step of a member target (see the module comment)."""
    a = ctx.attrs
    who = str(ctx.label.raw_target())
    j = artifacts[a.units[DefaultInfo].default_outputs[0]].read_json()
    if j.get("schema") != 1:
        fail("{}: units.json has schema {}; this rule reads schema 1 (cli/src/cargo_units.zig)".format(who, j.get("schema")))
    rustc = j["rustc"]
    if rustc not in a.toolchains:
        fail(("{}: units.json was made for rustc {}, which rules/rust/pins.bzl does not pin (it pins {}): the derived form builds with a " +
              "pinned release (a release of buildrules-pins.toml is the table form's; docs/design/cargo-units.md, question 8)").format(who, rustc, ", ".join(sorted(a.toolchains))))
    if a.step == "coverage":
        check_coverage_toolchain(rustc, refuse = lambda why: fail("{}: {}".format(who, why)))
    paths = {_rel(row["path"]): n for n, row in j["packages"].items()}
    if a.path not in paths:
        fail("{}: {} is not a member in units.json (its members: {})".format(who, a.path, ", ".join(sorted(paths))))
    units = j["units"]
    roots = [r for r in j["members"][paths[a.path]][_VERBS[a.step]]["roots"] if _picks(a.step, units[r])]
    if a.step == "test":
        # Run, and reported, in the order of their names.
        roots = sorted(roots, key = lambda r: _test_name(units[r]))
    overrides = j["overrides"]

    # An override's `drop_build_script` (cli/src/buckgen.zig, `droppedScripts`): the build script of the registry crate and its run are not built.
    dropped = [
        uid
        for uid, u in units.items()
        if u["source"] == "registry" and u["target_kind"] == ["custom-build"] and overrides.get(u["crate"] + " " + u["version"], {}).get("drop_build_script")
    ]
    order = _post_order(roots, units, {uid: True for uid in dropped})
    for uid in order:
        if uid in j["refused"]:
            fail("{}: needs the unit {}, which units.json refuses: {}".format(who, uid, j["refused"][uid]))

    members = a.members[CargoMembersInfo].members

    # `:coverage` builds each test, and each unit of a member it links or runs that runs on the target, again with coverage counters
    # (`instrumented`, coverage.bzl): the twin `<unit>_cov`, as the table form names it. Every other unit is the plain build's.
    cov = {uid: True for uid in order if a.step == "coverage" and (units[uid]["mode"] == "test" or instrumented(units[uid]))}
    srcs, made = {}, {}
    for uid in order:
        u = units[uid]
        if u["source"] == "path":
            row = j["packages"][u["crate"]]
            info = members.get(_rel(row["path"]))
            if info == None:
                fail("{}: the unit {} is of the member {}, which the workspace's :cargo_members does not list (cargo_workspace's `members`)".format(who, uid, _rel(row["path"])))
            kw = cargo_unit_attrs(uid, u, units, made.get, row = row, sources = lambda globs: [info.files[p] for p in sorted(info.files) if _selects(globs, p)], rustc = rustc)
            if u["mode"] == "test":
                # What the run of the test reads besides its binary, as the table form's `run_data`: the files of the member's directories
                # that hold its targets (`run_data_globs` of the member's units).
                own = {k: v for k, v in units.items() if v["source"] == "path" and v["crate"] == u["crate"] and v["mode"] != "doctest"}
                globs = run_data_globs(own)
                kw["run_data"] = [info.files[p] for p in sorted(info.files) if _matches(globs, p)]
            if info.extra_srcs:
                kw["extra_srcs"] = list(info.extra_srcs)
            if uid in cov:
                kw["coverage"] = True
                if not info.coverage_branches:
                    kw["coverage_branches"] = False
            if u["mode"] == "run-custom-build":
                if info.stamp_env:
                    kw["stamp_env"] = dict(info.stamp_env)
                if info.stamp_rustc_env:
                    kw["stamp_rustc_env"] = dict(info.stamp_rustc_env)
        else:
            git = u["source"] == "git"
            key = (u["repo"] + "@" + u["rev"]) if git else (u["crate"] + "-" + u["version"])
            override = None if git else overrides.get(u["crate"] + " " + u["version"])
            if key not in srcs:
                s = j["sources"][key]
                src = dict(url = s["url"], sha256 = s["sha256"], _toolchain = a._src_toolchain, _patch_tool = a._patch_tool)
                if git:
                    src.update(name = "//:" + _git_src_name(u["repo"], u["rev"]), pkg = u["repo"].rsplit("/", 1)[1], version = u["rev"], size_bytes = s["size"], top = s["top"])
                else:
                    src.update(name = "//:src-{}-{}".format(u["crate"], u["version"]), pkg = u["crate"], version = u["version"])
                    if override and override.get("patch"):
                        src["patch"] = override["patch"]
                srcs[key] = ctx.actions.anon_target(crate_src, src)
            if override and override.get("native_deps") and u["target_kind"] != ["custom-build"] and u["mode"] == "build":
                fail("{}: the unit {} links the native_deps of its override ({}), labels a step cannot depend on: not in the derived form".format(who, uid, ", ".join(override["native_deps"])))
            kw = cargo_unit_attrs(uid, u, units, made.get, src = srcs[key], rustc = rustc, override = override, dropped = dropped)

        # What the `cargo_unit` macro adds (cargo_unit.bzl), given as values: an anonymous target takes no default of a dependency.
        kw["toolchain"] = a.toolchains[kw.pop("rustc")]
        if kw["side"] == "target" and kw["crate_type"] != "proc-macro":
            kw["isa_flags"] = list(a.isa_flags)
        # A test unit is the compile of the binary, which the `cargo_unit` macro names `<unit>__bin` (its run is the step's, or `:coverage`'s
        # `cov_run`); a coverage twin is `<unit>_cov`, as the table form names it.
        name = "//:" + unit_name(uid) + ("_cov" if uid in cov else "") + ("__bin" if u["mode"] == "test" else "")
        kw.update(name = name, _rustc_diag = a._rustc_diag, _graph_index = a._graph_index, _graph_syntactic = a._graph_syntactic)
        made[uid] = ctx.actions.anon_target(cargo_unit_rule(), kw)

    if a.step == "coverage":
        _measure(ctx, outputs, j, paths[a.path], members, roots, made)
        return None
    out = outputs.values()[0]
    if not roots:
        ctx.actions.copied_dir(out.as_output(), {})
        return None

    def fill(results):
        if a.step == "test":
            _run_test(ctx, out, [_test_name(units[r]) for r in roots], results, j["packages"][paths[a.path]].get("postgres"))
            return
        entries = {}
        for p in results:
            for o in p[DefaultInfo].default_outputs:
                entries[o.basename] = o
        ctx.actions.copied_dir(out.as_output(), {k: entries[k] for k in sorted(entries)})

    if len(roots) == 1:
        made[roots[0]].promise.map(lambda p: fill([p]))
    else:
        made[roots[0]].promise.join(*[made[r].promise for r in roots[1:]]).map(fill)
    return None

def _member_impl(ctx):
    out = ctx.actions.declare_output(ctx.attrs.step, dir = True)
    ctx.actions.dynamic_output(dynamic = [ctx.attrs.units[DefaultInfo].default_outputs[0]], inputs = [], outputs = [out.as_output()], f = _fill)
    return [DefaultInfo(default_output = out)]

_MEMBER_ATTRS = {
    # The flags of the target platform's ISA level (rules/isa.bzl), for the units that run on the target.
    "isa_flags": attrs.list(attrs.string(), default = []),
    "members": attrs.dep(providers = [CargoMembersInfo]),
    # The member's directory, relative to the workspace root (`.` for the root).
    "path": attrs.string(),
    "step": attrs.enum(sorted(_VERBS)),
    # Each Rust release rules/rust/pins.bzl pins -> its toolchain (select.bzl): the step takes units.json's.
    "toolchains": attrs.dict(attrs.string(), attrs.exec_dep(providers = [RustToolchainInfo])),
    # The workspace's `:units`: units.json.
    "units": attrs.dep(),
    "_graph_index": GRAPH_ATTRS["_graph_index"],
    "_graph_syntactic": GRAPH_ATTRS["_graph_syntactic"],
    "_patch_tool": attrs.exec_dep(default = "buildrules//rules/rust:crate_patch"),
    "_rustc_diag": attrs.exec_dep(default = "buildrules//rules/rust:rustc_diag", providers = [RunInfo]),
    "_src_toolchain": attrs.exec_dep(default = "toolchains//:rust", providers = [RustToolchainInfo]),
}

_cargo_member = rule(impl = _member_impl, attrs = _MEMBER_ATTRS)

def _check_run_isa(ctx):
    """A target that runs the member's test binaries (`:test`, and `:coverage`'s runs) is on an execution platform that has the ISA level they
    were built for, as the table form's `test_run` checks it (test_run.bzl): a run elsewhere would die with SIGILL."""
    have = ctx.attrs._exec_isa[ExecIsaInfo].level
    if not isa_satisfies(have, ctx.attrs.required_isa):
        fail(("{}: built for ISA {} but its execution platform reports ISA={}. A test at an ISA level must run on a platform that has it: " +
              "set exec_compatible_with = test_exec_compatible_with() (rules/isa.bzl), as cargo_package_derived does.").format(ctx.label, ctx.attrs.required_isa, have))

def _test_impl(ctx):
    """`:test`: the step of a member target, on an execution platform of its tests' ISA level (`_check_run_isa`)."""
    _check_run_isa(ctx)
    return _member_impl(ctx)

# What a member target that runs the test binaries needs, besides `_MEMBER_ATTRS`.
_RUN_ATTRS = dict(
    _MEMBER_ATTRS,
    # The ISA level of the target platform as its REAPI `ISA` value (rules/isa.bzl `required_isa`), "" for none.
    required_isa = attrs.string(default = ""),
    _check = attrs.exec_dep(default = "buildrules//rules/check:check", providers = [RunInfo]),
    _exec_isa = attrs.exec_dep(default = "buildrules//rules/rust:exec_isa", providers = [ExecIsaInfo]),
    _pg_prefix = attrs.exec_dep(default = "buildrules//rules/postgres:prefix"),
    _pg_run = attrs.exec_dep(default = "buildrules//rules/postgres:pg_run", providers = [RunInfo]),
)

# `:test`: a member target whose step runs the test binaries (`_run_test`), with what the run needs.
_cargo_member_test = rule(impl = _test_impl, attrs = dict(
    _RUN_ATTRS,
    _rust_tests = attrs.exec_dep(default = "buildrules//rules/rust:rust_tests", providers = [RunInfo]),
))

def _coverage_impl(ctx):
    """`:coverage`: the step of a member target (`_measure`), on an execution platform of its tests' ISA level (`_check_run_isa`), which
    writes `coverage.txt`, the default output a `:coverage_floor` reads, and `coverage.lcov`, the sub-target `[lcov]`, as the table form's."""
    _check_run_isa(ctx)
    out = ctx.actions.declare_output("coverage.txt")
    lcov = ctx.actions.declare_output("coverage.lcov")
    ctx.actions.dynamic_output(dynamic = [ctx.attrs.units[DefaultInfo].default_outputs[0]], inputs = [], outputs = [out.as_output(), lcov.as_output()], f = _fill)
    return [DefaultInfo(default_output = out, sub_targets = {"lcov": [DefaultInfo(default_output = lcov)]})]

# `:coverage`: a member target whose step runs the instrumented tests and reads their profiles (`_measure`).
_cargo_member_coverage = rule(impl = _coverage_impl, attrs = dict(
    _RUN_ATTRS,
    # Each Rust release rules/rust/pins.bzl pins -> its llvm-tools, None for a release that pins none (select.bzl `llvm_tools_for`).
    llvm_tools = attrs.dict(attrs.string(), attrs.option(attrs.exec_dep()), default = {}),
    _rust_cov = attrs.exec_dep(default = "buildrules//rules/rust:rust_cov", providers = [RunInfo]),
))

def _action_impl(ctx):
    outs = []
    for d in ctx.attrs.deps:
        outs += d[DefaultInfo].default_outputs
    return [DefaultInfo(default_outputs = outs)]

# A named action of the line: the member targets it names, built, their outputs its own.
_cargo_action = rule(impl = _action_impl, attrs = {"deps": attrs.list(attrs.dep())})

def check_actions(actions, targets):
    """The line's `actions` checked against `targets`, the member targets an action may name: each name an action builds is one of them, and
    no action has the name of one (nor of `:sources`). A refusal names the action, the name and the targets."""
    for act in sorted(actions):
        if act in targets or act == "sources":
            fail("cargo_package: the action {} has the name of a target of the member; an action takes a name of its own (the member's targets: {})".format(act, ", ".join(targets)))
        for step in actions[act]:
            if step not in targets:
                fail("cargo_package: the action {} names {}, which is not a target of the member (an action builds some of: {})".format(act, step, ", ".join(targets)))

def _is_label(s):
    """Whether an entry of `extra_srcs` names a target, as `attrs.source` reads it: it holds `:` or `//`."""
    return ":" in s or "//" in s

def cargo_package_derived(path, third_party, extra_srcs = [], stamp_env = {}, stamp_rustc_env = {}, coverage_branches = True, actions = {}):
    """The targets of one member in the derived form (see the module comment); the arguments are `cargo_package`'s."""
    ws, rel = derived_paths(member_dir(path), third_party)

    # The floor mechanism of every package (rules/coverage/README.md): no file, no target. The targets an action may name are those the
    # member has; they are checked before any is declared, so a refused line declares nothing.
    floor = native.glob(["coverage_floor.txt"])
    check_actions(actions, sorted(_VERBS.keys() + (["coverage_floor"] if floor else [])))
    _member_sources(
        name = "sources",
        srcs = native.glob(["**"], exclude = ["target/**", "BUCK"]) + ["BUCK"],
        extra_srcs = [s for s in extra_srcs if not _is_label(s)],
        extra_targets = [s for s in extra_srcs if _is_label(s)],
        stamp_env = stamp_env,
        stamp_rustc_env = stamp_rustc_env,
        coverage_branches = coverage_branches,
        visibility = ["PUBLIC"],
    )
    root = "//" + ws + ":"
    for step in sorted(_VERBS):
        kw = dict(
            name = step,
            step = step,
            path = rel,
            units = root + "units",
            members = root + "cargo_members",
            toolchains = {v: toolchain_for(v) for v in RUST_VERSIONS},
            isa_flags = rustc_isa_flags(),
            visibility = ["PUBLIC"],
        )
        if step == "test":
            _cargo_member_test(required_isa = required_isa(), exec_compatible_with = test_exec_compatible_with(), **kw)
        elif step == "coverage":
            _cargo_member_coverage(
                required_isa = required_isa(),
                exec_compatible_with = test_exec_compatible_with(),
                llvm_tools = {v: llvm_tools_for(v) for v in RUST_VERSIONS},
                **kw
            )
        else:
            _cargo_member(**kw)
    if floor:
        # As the table form declares it (cargo.bzl, `_coverage`).
        zig_coverage_floor_rule(
            name = "coverage_floor",
            coverage = ":coverage",
            floor = floor[0],
            exec_compatible_with = LINUX_X86_64,
            visibility = ["PUBLIC"],
        )
    for act in sorted(actions):
        _cargo_action(name = act, deps = [":" + s for s in actions[act]], visibility = ["PUBLIC"])
