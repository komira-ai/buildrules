"""The derived form of `cargo_package`: a member's units found in the build, from units.json, and not read from the committed table
(docs/design/cargo-units.md, sections 3.6 and 4; section 5, tasks 7, 8b and 8c).

One configuration key, `cargo_units`, chooses the form from the same build file (`cargo_units_form`): `table`, the default when the key is
not set (Buck2 reads .buckconfig, which does not set it, so Buck2 keeps building from the committed glue), or `dynamic` (RULES.toml's default,
for the engine). With `dynamic`, `cargo_package` (cargo.bzl) ignores the table it is given and calls `cargo_package_derived`, which declares
in the member's package:

    :sources   the package's files, at the paths the table form's filegroup has them, and the arguments of its `cargo_package()` line a
               unit reads (`extra_srcs`, `stamp_env`, `stamp_rustc_env`, `build_script_files`): a unit of this member that another member needs is asked for with them
    :lib       the library of `cargo build -p <member>` (or its proc macro), in the directory `lib/`
    :bin       its binaries, in `bin/`: always declared, and empty for a member with none (question 5 (a))
    :debug     the library and the binaries, as `cargo build -p <member>`, in `debug/`
    :release   the same under `--release`, in `release/`
    :test      every test binary of `cargo test -p <member>` (the library's, each `tests/*.rs`, each binary's) compiled, and all of them run
               by one command, `rust_tests` (rust_tests.zig), which reports each by name: `<kind>-<target name>`, `lib-hook` or `test-usage`.
               A binary that fails fails the target, and the report names it; when all pass, `test/` holds the report (`report.txt`) and
               what each wrote (`<name>.passed`). Each binary is started as the table form's `test_run` starts it: `check run` with the
               test unit's options and environment, under `pg_run` for a member whose row declares `postgres`, on an execution platform
               of the ISA level it was built for. One target, and no target per test binary (question 5 (a)). The one command runs the
               binaries in turn, so when the member's row names a time limit for each of their targets (`test_timeouts`), its action's
               `timeout_seconds` is the sum of those limits, at most 4294967295; with none named it has none. A row that names some of
               them and not the others fails `:test`, naming the targets without one: the one action would cut those at the others' sum.
    :lint      clippy over every unit of the member `cargo clippy -p <member> --all-targets` checks, in `lint/`
    :typecheck the pinned rustc over the same units to metadata only, as `cargo check -p <member> --all-targets`, in `typecheck/`
    :flycheck  the runs of `:lint` as diagnostics, one `<unit>_flycheck.json` each, in `flycheck/`
    :fmt       the pinned `rustfmt --check` over the files `cargo fmt --check -p <member>` reads, one marker per edition, in `fmt/`
    :coverage  `coverage.txt` (and `[lcov]`) of the member's own sources under its own tests, as the table form's `:coverage` measures it
               (coverage.bzl): each test binary built again with coverage counters (`<unit>_cov__bin`), linked against the instrumented
               twins of the workspace members' libraries and binaries it needs (`<unit>_cov`), run by `cov_run` (test_run.bzl, `<unit>_cov`),
               and their profiles read by one rust_cov action (`coverage_action`). On the execution platform of the tests' ISA level, as
               `:test`. A Rust release without pinned llvm-tools fails it, naming the release.
    :coverage_floor  only with a `coverage_floor.txt` beside the build file: `cov_floor` holds `:coverage` to it, red when a figure fell
               below, the target the table form declares.
    :<action>  one per entry of the line's `actions` (`cargo_package(actions = {"ci": ["fmt", "test"]})`, question 5 (a)): it builds the
               member targets it names and gives their outputs. A name that is not a target of the member, or an action named as one, is
               refused when the build file is read, naming the targets it may name.

and `cargo_workspace(members = [...])` declares `:cargo_members` in the workspace root package (`cargo_members`): every member's `:sources`,
on which each member target depends, so it has every member's files (question 9 (a)) with labels known when the build files are read, and
the root's clippy.toml.

A member target declares its directory and one dynamic step that reads units.json (the workspace's `:units`, units.bzl). The step takes the
roots of the member and verb (`build` for `:lib`, `:bin` and `:debug`, `release` for `:release`, `test` for `:test`), walks their
dependencies, fails naming a unit units.json refuses, asks for one anonymous `cargo_unit` per unit and one `crate_src` per registry crate or
git commit, each unit's attributes made by `cargo_unit_attrs` (unit_attrs.bzl) as the table form makes them, and fills the directory with
the outputs of the roots, each under its own file name (`:test`: its one test command writes the directory; `:coverage` declares its two
files instead of a directory, and its step asks for the coverage twin of each unit `:coverage` instruments and one `cov_run` per test). A
unit is named as the table form names its target (`unit_name`; a test unit's compile `<unit>__bin`, as the `cargo_unit` macro names it; a
coverage twin `<unit>_cov`), so its actions are the table form's; it is found by its key, which holds no name (engine/key, anon_key.zig).

`:lint`, `:typecheck` and `:flycheck` take the member's own units among those its `build` and `test` roots need, but its build scripts, and
ask for a twin of each in the mode of the step (cargo_unit.bzl: mode `lint` with the row's clippy flags, its `deny_warnings` and the root's
clippy.toml; mode `typecheck` with none of them; `:flycheck` the lint twin with `diag`), named `<unit>_<step>` as the table form names
them, whose dependencies are the plain units the other steps ask for. `:fmt` asks for one anonymous `rustfmt_check` (fmt.bzl) over the
roots `fmt_plan` gives for the member's units in units.json and the files of the member at cargo's own target paths, with the member
directory's rustfmt config or else the workspace's `:rustfmt_config`; a member it cannot check as `cargo fmt` does is refused, naming why.

Not in the derived form: a Rust release that only buildrules-pins.toml pins (question 8), and an override's `native_deps`, labels a step cannot add as
dependencies; a target that needs either fails, naming it.
"""

load("//rules:isa.bzl", "isa_satisfies", "required_isa", "rustc_isa_flags", "test_exec_compatible_with")
load("//rules/core:platform.bzl", "LINUX_X86_64")
load("//rules/coverage:zig_cover.bzl", "zig_coverage_floor_rule")
load("//rules/graph:graph.bzl", "GRAPH_ATTRS")
load(":cargo_unit.bzl", "cargo_unit_rule", "crate_src")
load(":coverage.bzl", "check_coverage_toolchain", "coverage_action", "instrumented", "nested_members")
load(":fmt.bzl", "AUTO_ROOTS", "CONFIG_NAMES", "fmt_plan", "rustfmt_check")
load(":pins.bzl", "RUST_VERSIONS")
load(":providers.bzl", "ExecIsaInfo", "RustCovRunInfo", "RustToolchainInfo", "TestUnitInfo")
load(":refusal.bzl", "recording")
load(":select.bzl", "llvm_tools_for", "toolchain_for")
load(":test_run.bzl", "cov_run")
load(":unit_attrs.bzl", "NOT_SOURCES", "cargo_unit_attrs", "join", "member_dir", "run_data_globs", "test_timeout", "unit_name")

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
    # The line's `build_script_files`: variable name -> the target whose output the build script reads.
    "build_script_files": provider_field(typing.Any, default = {}),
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
    # The workspace root's clippy.toml, which clippy reads (`:lint`'s `conf_dir`), or None when it has none.
    "clippy_conf": provider_field(typing.Any),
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
        CargoMemberInfo(files = files, extra_srcs = extra_srcs, build_script_files = ctx.attrs.build_script_files, stamp_env = ctx.attrs.stamp_env, stamp_rustc_env = ctx.attrs.stamp_rustc_env, coverage_branches = ctx.attrs.coverage_branches),
    ]

_member_sources = rule(
    impl = _sources_impl,
    attrs = {
        "build_script_files": attrs.dict(attrs.string(), attrs.dep(), default = {}),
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
    return [DefaultInfo(), CargoMembersInfo(members = {p: d[CargoMemberInfo] for p, d in ctx.attrs.members.items()}, clippy_conf = ctx.attrs.clippy_conf)]

_cargo_members = rule(
    impl = _members_impl,
    attrs = {
        "clippy_conf": attrs.option(attrs.source(), default = None),
        "members": attrs.dict(attrs.string(), attrs.dep(providers = [CargoMemberInfo])),
    },
)

def cargo_members(name, ws, members, clippy_conf = None):
    """The target `name` of the workspace root package `ws` (cell-relative): the `:sources` of each of `members` (cargo_workspace's, Cargo.toml's
    [workspace] members, relative to the root), which every member target of the derived form depends on, and `clippy_conf`, the root's
    clippy.toml (a path below the package), or None when the root has none. A workspace that does not list its members (`members = None`) is
    refused: its member targets would depend on a target that is not there."""
    if members == None:
        fail("cargo_workspace: the derived form (cargo_units = dynamic) needs the workspace's members: give `members`, as Cargo.toml's [workspace] lists them")
    _cargo_members(
        name = name,
        members = {_rel(p): "//" + join(ws, _rel(p)) + ":sources" for p in members},
        clippy_conf = clippy_conf,
        visibility = ["PUBLIC"],
    )

# ---- the member targets ----------------------------------------------------------------------------------------------

# The verb of units.json whose roots a step takes.
_VERBS = {"bin": "build", "coverage": "test", "debug": "build", "lib": "build", "release": "release", "test": "test"}

# The steps that check the member's own units, each with the mode of the twins it asks for (cargo_unit.bzl): `:flycheck` is `:lint` as
# diagnostics runs.
_TWINS = {"flycheck": "lint", "lint": "lint", "typecheck": "typecheck"}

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

def _run_test(ctx, out, names, results, postgres, timeout_seconds):
    """The one test command of `:test`: `rust_tests` (rust_tests.zig) runs the test binary of each of `results` (the compiled test units'
    providers), reported as `names` says, as the table form's `test_run` runs it: `check run` with the unit's options and its environment,
    under `pg_run` when the member's row declares `postgres` (rules/postgres/README.md), its action's time limit `timeout_seconds` (None:
    none)."""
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
    ctx.actions.run(cmd, category = "rust_test", identifier = ctx.label.name, timeout_seconds = timeout_seconds)

# The most seconds an action's `timeout_seconds` holds (a u32); `buildrules sync` refuses a larger limit for one test.
_MAX_TIMEOUT_S = 4294967295

def _limit_of_all(ctx, member, targets, limits):
    """The time limit of one action that runs, in turn, the tests of the targets `targets` of `member`, whose limits are `limits` (None:
    not named): their sum, at most _MAX_TIMEOUT_S, the most an action's `timeout_seconds` holds, or None when none is named. Some named and
    some not fails: the one action would cut a test without a limit at the others' sum."""
    total = None
    unnamed = {}
    for i in range(len(targets)):
        if limits[i] == None:
            unnamed[targets[i]] = True
        else:
            total = limits[i] if total == None else total + limits[i]
    if total == None:
        return None
    if unnamed:
        fail("{}: the derived form runs every test of {} in one action: name a limit for each in test-timeouts (unnamed: {}) or name none".format(
            ctx.label.raw_target(),
            member,
            ", ".join(sorted(unnamed.keys())),
        ))
    return min(total, _MAX_TIMEOUT_S)

def _measure(ctx, outputs, j, name, roots, made):
    """The rest of `:coverage`'s step, once its units are asked for (`made`): one `cov_run` per test of `roots` (named `<unit>_cov`, as the
    table form's run of the test's twin), started as the table form starts it, and one rust_cov action over their profiles (`coverage_action`,
    coverage.bzl) writing `coverage.txt` and `coverage.lcov` (`outputs`), with the member's (`name`, units.json's package) Cargo.toml, its
    nested members, its `extra_srcs` and its `coverage_branches`. The runs are in the order of units.json's roots, as the table form's."""
    a = ctx.attrs
    who = str(ctx.label.raw_target())
    info = a.members[CargoMembersInfo].members.get(a.path)
    if info == None:
        fail("{}: the member {} is not one the workspace's :cargo_members lists (cargo_workspace's `members`)".format(who, a.path))
    by_name = {o.basename: o for o in outputs.values()}
    postgres = j["packages"][name].get("postgres")

    def measure(results):
        coverage_action(
            ctx,
            by_name["coverage.txt"],
            by_name["coverage.lcov"],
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
            "timeout_seconds": test_timeout(j["packages"][name], j["units"][r]),
            "unit": made[r],
            "_check_exe": a._check,
            "_exec_isa": a._exec_isa,
            "_pg_prefix": a._pg_prefix,
            "_pg_run": a._pg_run,
        })
        for r in roots
    ]
    _when_built(runs, measure)


def _git_src_name(repo, rev):
    """The name of a git commit's `crate_src`, as the generator names its target (cli/src/buckgen.zig, `gitSrcName`)."""
    owner, name = repo[len("github.com/"):].split("/")
    return "git-{}_{}-{}".format(owner, name, rev)

def _read(ctx, artifacts):
    """`(units.json, the member's package name)` of a step, after what every step refuses by name: another schema, a Rust release
    rules/rust/pins.bzl does not pin, a member directory units.json does not have."""
    a = ctx.attrs
    who = str(ctx.label.raw_target())
    j = artifacts[a.units[DefaultInfo].default_outputs[0]].read_json()
    if j.get("schema") != 1:
        fail("{}: units.json has schema {}; this rule reads schema 1 (cli/src/cargo_units.zig)".format(who, j.get("schema")))
    rustc = j["rustc"]
    if rustc not in a.toolchains:
        fail(("{}: units.json was made for rustc {}, which rules/rust/pins.bzl does not pin (it pins {}): the derived form builds with a " +
              "pinned release (a release of buildrules-pins.toml is the table form's; docs/design/cargo-units.md, question 8)").format(who, rustc, ", ".join(sorted(a.toolchains))))
    paths = {_rel(row["path"]): n for n, row in j["packages"].items()}
    if a.path not in paths:
        fail("{}: {} is not a member in units.json (its members: {})".format(who, a.path, ", ".join(sorted(paths))))
    return j, paths[a.path]

def _dropped(j):
    """The ids of the units an override's `drop_build_script` leaves out (cli/src/buckgen.zig, `droppedScripts`): the build script of the
    registry crate and its run are not built."""
    units, overrides = j["units"], j["overrides"]
    return [
        uid
        for uid, u in units.items()
        if u["source"] == "registry" and u["target_kind"] == ["custom-build"] and overrides.get(u["crate"] + " " + u["version"], {}).get("drop_build_script")
    ]

def _needs(ctx, j, ids):
    """Fails, naming it and its refusal, at the first of `ids` that units.json refuses."""
    for uid in ids:
        if uid in j["refused"]:
            fail("{}: needs the unit {}, which units.json refuses: {}".format(ctx.label.raw_target(), uid, j["refused"][uid]))

def _member_unit_attrs(ctx, j, uid, made, twin = None, conf_dir = None, coverage = False):
    """The attributes of a member's unit `uid` (a path unit), with what its member's line adds; `twin` and `conf_dir` as `cargo_unit_attrs`
    takes them; with `coverage`, its coverage twin, branch counters as its member's line says (`coverage_branches`)."""
    u = j["units"][uid]
    row = j["packages"][u["crate"]]
    info = ctx.attrs.members[CargoMembersInfo].members.get(_rel(row["path"]))
    if info == None:
        fail("{}: the unit {} is of the member {}, which the workspace's :cargo_members does not list (cargo_workspace's `members`)".format(ctx.label.raw_target(), uid, _rel(row["path"])))
    kw = cargo_unit_attrs(uid, u, j["units"], made.get, row = row, sources = lambda globs: [info.files[p] for p in sorted(info.files) if _selects(globs, p)], rustc = j["rustc"], twin = twin, conf_dir = conf_dir)
    if u["mode"] == "test" and twin == None:
        # What the run of the test reads besides its binary, as the table form's `run_data`: the files of the member's directories that
        # hold its targets (`run_data_globs` of the member's units).
        own = {k: v for k, v in j["units"].items() if v["source"] == "path" and v["crate"] == u["crate"] and v["mode"] != "doctest"}
        globs = run_data_globs(own)
        kw["run_data"] = [info.files[p] for p in sorted(info.files) if _matches(globs, p)]
    if info.extra_srcs:
        kw["extra_srcs"] = list(info.extra_srcs)
    if coverage:
        kw["coverage"] = True
        if not info.coverage_branches:
            kw["coverage_branches"] = False
    if u["mode"] == "run-custom-build":
        if info.stamp_env:
            kw["stamp_env"] = dict(info.stamp_env)
        if info.stamp_rustc_env:
            kw["stamp_rustc_env"] = dict(info.stamp_rustc_env)
        if info.build_script_files:
            kw["build_script_files"] = dict(info.build_script_files)
    return kw

def _unit(ctx, kw, name):
    """The request of an anonymous `cargo_unit` named `name` with the attributes `kw`, and what the `cargo_unit` macro adds (cargo_unit.bzl),
    given as values: an anonymous target takes no default of a dependency."""
    a = ctx.attrs
    kw["toolchain"] = a.toolchains[kw.pop("rustc")]
    if kw["side"] == "target" and kw["crate_type"] != "proc-macro":
        kw["isa_flags"] = list(a.isa_flags)
    kw.update(name = "//:" + name, _rustc_diag = a._rustc_diag, _graph_index = a._graph_index, _graph_syntactic = a._graph_syntactic)
    return ctx.actions.anon_target(cargo_unit_rule(), kw)

def _request(ctx, j, order, dropped, cov = {}):
    """Unit id -> the request of its anonymous `cargo_unit`, for each unit of `order` (every unit after those it depends on), and one
    `crate_src` per registry crate or git commit they need; a member's unit of `cov` is asked for as its coverage twin."""
    a = ctx.attrs
    who = str(ctx.label.raw_target())
    units, overrides = j["units"], j["overrides"]
    srcs, made = {}, {}
    for uid in order:
        u = units[uid]
        if u["source"] == "path":
            kw = _member_unit_attrs(ctx, j, uid, made, coverage = uid in cov)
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
            kw = cargo_unit_attrs(uid, u, units, made.get, src = srcs[key], rustc = j["rustc"], override = override, dropped = dropped)
        # A test unit is the compile of the binary, which the `cargo_unit` macro names `<unit>__bin` (its run is `:test`'s step, or
        # `:coverage`'s `cov_run`); a coverage twin is `<unit>_cov`, as the table form names it.
        made[uid] = _unit(ctx, kw, unit_name(uid) + ("_cov" if uid in cov else "") + ("__bin" if u["mode"] == "test" else ""))
    return made

def _fill_dir(ctx, out, requests, entry):
    """Fills the directory `out` with the default outputs of `requests` (`(request, name)` pairs), each output `o` of the one named `n` at
    `entry(n, o)`; `out` is empty when there is no request."""
    if not requests:
        ctx.actions.copied_dir(out.as_output(), {})
        return

    def fill(results):
        entries = {}
        for i, p in enumerate(results):
            for o in p[DefaultInfo].default_outputs:
                entries[entry(requests[i][1], o)] = o
        ctx.actions.copied_dir(out.as_output(), {k: entries[k] for k in sorted(entries)})

    _when_built([r for r, _n in requests], fill)

def _when_built(requests, f):
    """Calls `f` with the providers of each of `requests`, in order, once all are analysed."""
    promises = [r.promise for r in requests]
    if len(promises) == 1:
        promises[0].map(lambda p: f([p]))
    else:
        promises[0].join(*promises[1:]).map(f)

def _build(ctx, artifacts, outputs):
    """The step of `:lib`, `:bin`, `:debug` and `:release`: the roots of the member and verb, each output under its file name; of
    `:test`: its test binaries, run by one command (`_run_test`); and of `:coverage`: its test binaries and the units it instruments as
    coverage twins, measured by `_measure`."""
    a = ctx.attrs
    j, name = _read(ctx, artifacts)
    if a.step == "coverage":
        check_coverage_toolchain(j["rustc"], refuse = lambda why: fail("{}: {}".format(ctx.label.raw_target(), why)))
    units = j["units"]
    roots = [r for r in j["members"][name][_VERBS[a.step]]["roots"] if _picks(a.step, units[r])]
    if a.step == "test":
        # Run, and reported, in the order of their names.
        roots = sorted(roots, key = lambda r: _test_name(units[r]))
    dropped = _dropped(j)
    order = _post_order(roots, units, {uid: True for uid in dropped})
    _needs(ctx, j, order)
    if a.step == "coverage":
        # `:coverage` builds each test, and each unit of a member it links or runs that runs on the target, again with coverage counters
        # (`instrumented`, coverage.bzl): the twin `<unit>_cov`, as the table form names it. Every other unit is the plain build's.
        cov = {uid: True for uid in order if units[uid]["mode"] == "test" or instrumented(units[uid])}
        _measure(ctx, outputs, j, name, roots, _request(ctx, j, order, dropped, cov))
        return None
    made = _request(ctx, j, order, dropped)
    out = outputs.values()[0]
    if a.step == "test" and roots:
        postgres = j["packages"][name].get("postgres")
        limit = _limit_of_all(ctx, name, [units[r]["target_name"] for r in roots], [test_timeout(j["packages"][name], units[r]) for r in roots])
        _when_built([made[r] for r in roots], lambda results: _run_test(ctx, out, [_test_name(units[r]) for r in roots], results, postgres, limit))
    else:
        _fill_dir(ctx, out, [(made[r], None) for r in roots], lambda _n, o: o.basename)
    return None

def _check(ctx, artifacts, outputs):
    """The step of `:lint`, `:typecheck` and `:flycheck`: a twin of each of the member's own units that `cargo clippy -p <member>
    --all-targets` (and `cargo check`) checks, its library, binaries and test targets but not its build scripts, among the units of its
    build and test roots; each twin's dependencies the plain units, as the table form makes them (cargo.bzl). `:lint` and `:typecheck` put
    a twin's output at `<twin>/<file>`, `:flycheck` its diagnostics at `<twin>.json`, as the table form's `:flycheck` does."""
    a = ctx.attrs
    j, name = _read(ctx, artifacts)
    units = j["units"]
    m = j["members"][name]
    dropped = _dropped(j)
    no = {uid: True for uid in dropped}
    reach = _post_order(m["build"]["roots"] + m["test"]["roots"], units, no)
    ids = sorted([
        k
        for k in reach
        if units[k]["source"] == "path" and units[k]["crate"] == name and units[k]["target_kind"] != ["custom-build"] and units[k]["mode"] in ("build", "test")
    ])
    order = _post_order([d for k in ids for _ext, d in units[k]["deps"]], units, no)
    _needs(ctx, j, order + ids)
    made = _request(ctx, j, order, dropped)
    conf = a.members[CargoMembersInfo].clippy_conf
    twins = []
    for uid in ids:
        kw = _member_unit_attrs(ctx, j, uid, made, twin = _TWINS[a.step], conf_dir = conf)
        if a.step == "flycheck":
            # The run of `:lint` as diagnostics, for an editor (cargo_unit.bzl, `diag`).
            kw["diag"] = True
        n = unit_name(uid) + "_" + a.step
        twins.append((_unit(ctx, kw, n), n))
    if a.step == "flycheck":
        _fill_dir(ctx, outputs.values()[0], twins, lambda n, _o: n + ".json")
    else:
        _fill_dir(ctx, outputs.values()[0], twins, lambda n, o: n + "/" + o.basename)
    return None

def _member_impl(ctx):
    out = ctx.actions.declare_output(ctx.attrs.step, dir = True)
    f = _build if ctx.attrs.step in _VERBS else _check
    ctx.actions.dynamic_output(dynamic = [ctx.attrs.units[DefaultInfo].default_outputs[0]], inputs = [], outputs = [out.as_output()], f = f)
    return [DefaultInfo(default_output = out)]

_MEMBER_ATTRS = {
    # The flags of the target platform's ISA level (rules/isa.bzl), for the units that run on the target.
    "isa_flags": attrs.list(attrs.string(), default = []),
    "members": attrs.dep(providers = [CargoMembersInfo]),
    # The member's directory, relative to the workspace root (`.` for the root).
    "path": attrs.string(),
    "step": attrs.enum(sorted(_VERBS) + sorted(_TWINS)),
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
    ctx.actions.dynamic_output(dynamic = [ctx.attrs.units[DefaultInfo].default_outputs[0]], inputs = [], outputs = [out.as_output(), lcov.as_output()], f = _build)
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

def _fmt(ctx, artifacts, outputs):
    """The step of `:fmt`: `rustfmt_check` (fmt.bzl) over the roots `fmt_plan` gives for the member's units in units.json and the files
    of the member at cargo's own target paths, with the member directory's config or else the workspace root's, as the table form's `:fmt`
    (cargo.bzl); one anonymous target, whose markers, one per edition, fill `fmt/`. A member `:fmt` cannot check as `cargo fmt` would is
    refused, naming why."""
    a = ctx.attrs
    j, name = _read(ctx, artifacts)
    units = j["units"]
    mine = [units[k] for k in sorted(units) if units[k]["source"] == "path" and units[k]["crate"] == name and units[k]["mode"] != "doctest"]
    why, refuse = recording()
    plan = fmt_plan(mine, a.discovered, a.configs, refuse = refuse)
    if plan == None:
        fail("{}: {}".format(ctx.label.raw_target(), why[0]))
    info = a.sources[CargoMemberInfo]
    files = info.files
    check = ctx.actions.anon_target(rustfmt_check, {
        "config": files[plan["config"]] if plan["config"] else a.rustfmt_config[DefaultInfo].default_outputs[0],
        "name": "//:fmt_rustfmt",
        "roots": {e: [files[r] for r in rs] for e, rs in plan["roots"].items()},
        "srcs": [files[p] for p in sorted(files) if p.endswith(".rs")] + list(info.extra_srcs),
        "toolchain": a.toolchains[j["rustc"]],
        "_check_exe": a._check_exe,
    })
    _fill_dir(ctx, outputs.values()[0], [(check, None)], lambda _n, o: o.basename)
    return None

def _fmt_impl(ctx):
    out = ctx.actions.declare_output("fmt", dir = True)
    ctx.actions.dynamic_output(dynamic = [ctx.attrs.units[DefaultInfo].default_outputs[0]], inputs = [], outputs = [out.as_output()], f = _fmt)
    return [DefaultInfo(default_output = out)]

_cargo_fmt = rule(
    impl = _fmt_impl,
    attrs = {
        # The member's files at one of cargo's own target paths (`AUTO_ROOTS`), and its rustfmt configs (`CONFIG_NAMES`), below the package.
        "configs": attrs.list(attrs.string(), default = []),
        "discovered": attrs.list(attrs.string(), default = []),
        # The member's directory, relative to the workspace root (`.` for the root).
        "path": attrs.string(),
        # The workspace's `:rustfmt_config` (cargo.bzl): its root's config, or rustfmt's defaults.
        "rustfmt_config": attrs.dep(),
        # The member's `:sources`.
        "sources": attrs.dep(providers = [CargoMemberInfo]),
        "toolchains": attrs.dict(attrs.string(), attrs.exec_dep(providers = [RustToolchainInfo])),
        "units": attrs.dep(),
        "_check_exe": attrs.exec_dep(default = "buildrules//rules/check:check", providers = [RunInfo]),
    },
)

def _is_label(s):
    """Whether an entry of `extra_srcs` names a target, as `attrs.source` reads it: it holds `:` or `//`."""
    return ":" in s or "//" in s

def check_actions(actions, targets):
    """The line's `actions` checked against `targets`, the member targets an action may name: each name an action builds is one of them, and
    no action has the name of one (nor of `:sources`). A refusal names the action, the name and the targets."""
    for act in sorted(actions):
        if act in targets or act == "sources":
            fail("cargo_package: the action {} has the name of a target of the member; an action takes a name of its own (the member's targets: {})".format(act, ", ".join(targets)))
        for step in actions[act]:
            if step not in targets:
                fail("cargo_package: the action {} names {}, which is not a target of the member (an action builds some of: {})".format(act, step, ", ".join(targets)))

def cargo_package_derived(path, third_party, extra_srcs = [], stamp_env = {}, stamp_rustc_env = {}, coverage_branches = True, actions = {}, build_script_files = {}):
    """The targets of one member in the derived form (see the module comment); the arguments are `cargo_package`'s."""
    ws, rel = derived_paths(member_dir(path), third_party)

    # The floor mechanism of every package (rules/coverage/README.md): no file, no target. The targets an action may name are those the
    # member has; they are checked before any is declared, so a refused line declares nothing.
    floor = native.glob(["coverage_floor.txt"])
    check_actions(actions, sorted(_VERBS.keys() + _TWINS.keys() + ["fmt"] + (["coverage_floor"] if floor else [])))
    _member_sources(
        name = "sources",
        srcs = native.glob(["**"], exclude = ["target/**", "BUCK"]) + ["BUCK"],
        extra_srcs = [s for s in extra_srcs if not _is_label(s)],
        extra_targets = [s for s in extra_srcs if _is_label(s)],
        stamp_env = stamp_env,
        stamp_rustc_env = stamp_rustc_env,
        build_script_files = build_script_files,
        coverage_branches = coverage_branches,
        visibility = ["PUBLIC"],
    )
    root = "//" + ws + ":"
    toolchains = {v: toolchain_for(v) for v in RUST_VERSIONS}
    for step in sorted(_VERBS) + sorted(_TWINS):
        kw = dict(
            name = step,
            step = step,
            path = rel,
            units = root + "units",
            members = root + "cargo_members",
            toolchains = toolchains,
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
    _cargo_fmt(
        name = "fmt",
        path = rel,
        units = root + "units",
        sources = ":sources",
        rustfmt_config = root + "rustfmt_config",
        discovered = native.glob(AUTO_ROOTS, exclude = ["target/**"]),
        configs = native.glob(["**/" + n for n in CONFIG_NAMES], exclude = ["target/**"]),
        toolchains = toolchains,
        visibility = ["PUBLIC"],
    )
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
