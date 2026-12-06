"""The targets that make a Cargo workspace's units in the build, from Cargo.lock and the manifests (docs/design/cargo-units.md, sections 3.1,
3.2 and 3.4). `cargo_workspace(members = [...])` (cargo.bzl) declares them, beside `:cargo_shape` (shape.bzl):

    :cargo_sources           what Cargo.lock pins, each file downloaded by its sha256                         -> sources/
    :graph_<member>_<verb>   the pinned cargo's `--unit-graph` of one member and verb, with no network      -> <package>.<verb>.json
    :units                   `buildrules cargo units` over every graph                                      -> units.json
    ..._linux_arm64, ..._macos_arm64   the same graphs and units.json for the other release platforms
    :units_check             linux-x86_64's units.json against the committed table (buildrules.lock.bzl), by unit id -> units_check.txt

`<member>` is the last component of the member's directory, `<verb>` one of build, test and release (`cargo build`, `cargo test`, `cargo build
--release`). Each graph is one action, so they run in parallel: cargo unifies features over the packages it is asked for, so `-p <member>`
gives the graph `cargo build -p <member>` builds, which one `--workspace` run would not.

There is one set of graphs and one units.json per release platform (`RELEASE_TRIPLES`; docs/design/cargo-units.md, section 5, task 11):
linux-x86_64's are the names above, linux-arm64's and macos-arm64's end in `_linux_arm64` and `_macos_arm64` (`:units_linux_arm64`). A
graph is cargo's `--target <the platform's triple>`, made by the cargo of its host on the host's execution platform (`graph_exec`): the host
builds the units that run during the build (build scripts, proc macros), and cargo takes it from the rustc it runs. The host of every graph
is linux x86_64, the one host whose cargo and rustc pins.bzl pins, so every graph runs there whatever its target; each units.json names
that host and its target, and a unit compiled for another triple than the table's has an id of its own (cli/src/unitgen.zig).

:cargo_sources is the first two steps of `cargo_sync` (sync.bzl): `buildrules sync --list-sources` reads Cargo.lock and the record of the git
archives and runs no cargo, then a dynamic step downloads each file it names by its sha256 (and its size, when the record holds one). Nothing
here reads a member's source files, so an edit to code never runs it again.

A graph runs `buildrules cargo graph` (cli/src/cargo_graph.zig) over `:cargo_shape`, `:cargo_sources` and the record: in a copy of the shape
with the packages laid out from the sources, the pinned cargo and rustc of the workspace's Rust version print the graph, which is written with
the copy's path replaced by a fixed token, so the same inputs give the same bytes wherever the action runs. :units runs `buildrules cargo
units` (cli/src/cargo_units.zig) over every graph, in a copy laid out the same way; it compares the members the build file lists with
Cargo.toml's [workspace] members and refuses a difference, naming both lists (question 4 of the design).

:units_check (units_check.zig) is the check of section 4 of the design while Buck2 builds the crates from the committed table: the units.json
of linux-x86_64 (`:units`, the table's target) and buildrules.lock.bzl name the same unit ids with the same bodies, and the same members, verbs and roots. A stale table, or a generator that
writes a unit other than the table's, fails it, each difference by unit id (or by member and verb). It is declared when the root package has
the table.

The record of the git archives and the overrides are in the workspace's third_party/buildrules today (its `:files`), the package
`buildrules sync` writes; nothing here writes a file into the repository. A graph and :units each have a second output, `work/`, the
directory the copy is laid out in, left empty.
"""

load("//rules/core:platform.bzl", "LINUX_X86_64")
load(":pins.bzl", "RUST_TRIPLE", "vname")
load(":shape.bzl", "cargo_shape")
load(":sync.bzl", "fetch_sources")

# The verbs a member's graph is made for, as `buildrules cargo graph --verb` names them.
VERBS = ["build", "test", "release"]

# The release platforms and the triple each one's graphs are made for (`buildrules cargo graph --target`).
RELEASE_TRIPLES = {
    "linux-x86_64": "x86_64-unknown-linux-gnu",
    "linux-arm64": "aarch64-unknown-linux-gnu",
    "macos-arm64": "aarch64-apple-darwin",
}

# The platform whose targets keep the names without a platform: the one of the committed table.
_TABLE_PLATFORM = "linux-x86_64"

# The execution platform of each host a graph can be made on: the hosts whose cargo and rustc pins.bzl pins.
_HOST_EXEC = {RUST_TRIPLE: LINUX_X86_64}

def graph_exec(host, refuse = fail):
    """`exec_compatible_with` of a graph made on `host`: the execution platform of that host, which runs its pinned cargo. A host whose cargo
    pins.bzl does not pin is refused, naming it. `refuse` is `fail` in a build file; a test passes a recorder (refusal.bzl)."""
    if host not in _HOST_EXEC:
        refuse("cargo_graph: the host {} has no pinned cargo: rules/rust/pins.bzl pins the cargo and rustc of {} only, and a unit graph is made by its host's cargo, on that host's execution platform".format(host, ", ".join(sorted(_HOST_EXEC))))
        return None
    return _HOST_EXEC[host]

def _suffix(platform):
    """What the names of a platform's graph targets and units.json end in: nothing for the table's platform, else `_<os>_<cpu>`."""
    return "" if platform == _TABLE_PLATFORM else "_" + platform.replace("-", "_")

def _dir_of(dep):
    """A filegroup's or a rule's output directory."""
    return dep[DefaultInfo].default_outputs[0]

def _sources_impl(ctx):
    files = {"Cargo.lock": ctx.attrs.lock}
    if ctx.attrs.third_party:
        files["third_party/buildrules"] = _dir_of(ctx.attrs.third_party)
    workspace = ctx.actions.copied_dir("workspace", files)
    listing = ctx.actions.declare_output("sources.json")
    ctx.actions.run(
        cmd_args(ctx.attrs._buildrules[RunInfo], "sync", "--dir", workspace, "--list-sources", listing.as_output()),
        category = "cargo_sources_list",
        identifier = ctx.label.name,
    )
    sources = ctx.actions.declare_output("sources", dir = True)
    ctx.actions.dynamic_output_new(fetch_sources(listing = listing, url_map = ctx.attrs.url_map, sources = sources.as_output()))
    return [DefaultInfo(default_output = sources, sub_targets = {"listing": [DefaultInfo(default_output = listing)]})]

_cargo_sources = rule(
    impl = _sources_impl,
    doc = "Every file Cargo.lock pins (each crates.io package, each git commit's archive), downloaded by its sha256 into one directory.",
    attrs = {
        "lock": attrs.source(),
        # The directory of the record of the git archives (third_party/buildrules/git_archives.tsv): the package's `:files`.
        "third_party": attrs.option(attrs.dep(), default = None),
        # `buildrules.url_map` (rules/core/url_map.bzl): where the downloads come from on this machine; the hashes are checked all the same.
        "url_map": attrs.string(default = ""),
        "_buildrules": attrs.exec_dep(default = "buildrules//cli:buildrules", providers = [RunInfo]),
    },
)

def _graph_impl(ctx):
    out = ctx.actions.declare_output("graph", dir = True)
    work = ctx.actions.declare_output("work", dir = True)
    cmd = cmd_args(
        ctx.attrs._buildrules[RunInfo],
        "cargo",
        "graph",
        "--shape",
        _dir_of(ctx.attrs.shape),
        "--sources",
        _dir_of(ctx.attrs.sources),
        "--cargo",
        cmd_args(_dir_of(ctx.attrs.cargo), format = "{}/bin/cargo"),
        "--rustc",
        cmd_args(_dir_of(ctx.attrs.sysroot), format = "{}/bin/rustc"),
        "--member",
        ctx.attrs.member,
        "--verb",
        ctx.attrs.verb,
        "--target",
        ctx.attrs.target,
        "--work",
        work.as_output(),
        "--out",
        out.as_output(),
    )
    if ctx.attrs.third_party:
        cmd.add("--third-party", _dir_of(ctx.attrs.third_party))
    ctx.actions.run(cmd, category = "cargo_graph", identifier = ctx.label.name)
    return [DefaultInfo(default_output = out)]

_cargo_graph = rule(
    impl = _graph_impl,
    doc = "The pinned cargo's unit graph of one workspace member and verb for one target triple, made with no network in a copy of the workspace's shape.",
    attrs = {
        "cargo": attrs.exec_dep(),
        # The member's directory, as Cargo.toml's [workspace] members writes it.
        "member": attrs.string(),
        # The workspace as cargo reads it: `:cargo_shape`, or any directory holding the workspace (rules/rust/tests:cargo_graphs_shape gives
        # the whole tree).
        "shape": attrs.dep(),
        # `:cargo_sources`.
        "sources": attrs.dep(),
        "sysroot": attrs.exec_dep(),
        # The triple the graph is made for.
        "target": attrs.string(),
        "third_party": attrs.option(attrs.dep(), default = None),
        "verb": attrs.enum(VERBS),
        "_buildrules": attrs.exec_dep(default = "buildrules//cli:buildrules", providers = [RunInfo]),
    },
)

def _units_impl(ctx):
    out = ctx.actions.declare_output("units.json")
    work = ctx.actions.declare_output("work", dir = True)
    cmd = cmd_args(
        ctx.attrs._buildrules[RunInfo],
        "cargo",
        "units",
        "--shape",
        _dir_of(ctx.attrs.shape),
        "--sources",
        _dir_of(ctx.attrs.sources),
        "--work",
        work.as_output(),
        "--pins",
        _dir_of(ctx.attrs._pins),
        "--host",
        ctx.attrs.host,
        "--target",
        ctx.attrs.target,
        "--out",
        out.as_output(),
    )
    for g in ctx.attrs.graphs:
        cmd.add("--graphs", _dir_of(g))
    for m in ctx.attrs.members:
        cmd.add("--member", m)
    if ctx.attrs.third_party:
        cmd.add("--third-party", _dir_of(ctx.attrs.third_party))
    ctx.actions.run(cmd, category = "cargo_units", identifier = ctx.label.name)
    return [DefaultInfo(default_output = out)]

_cargo_units = rule(
    impl = _units_impl,
    doc = "units.json of one (host, target): `buildrules cargo units` over the graphs of every member and verb, with the members of the build file held to Cargo.toml's.",
    attrs = {
        "graphs": attrs.list(attrs.dep()),
        # The triple the graphs were made on, and the one they were made for.
        "host": attrs.string(),
        # The members the build file lists, compared with Cargo.toml's [workspace] members.
        "members": attrs.list(attrs.string()),
        "shape": attrs.dep(),
        "sources": attrs.dep(),
        "target": attrs.string(),
        "third_party": attrs.option(attrs.dep(), default = None),
        "_buildrules": attrs.exec_dep(default = "buildrules//cli:buildrules", providers = [RunInfo]),
        "_pins": attrs.exec_dep(default = "buildrules//rules/rust:pins.bzl"),
    },
)

def _units_check_impl(ctx):
    out = ctx.actions.declare_output("units_check.txt")
    ctx.actions.run(
        cmd_args(ctx.attrs._units_check[RunInfo], "--units", _dir_of(ctx.attrs.units), "--table", ctx.attrs.table, "--out", out.as_output()),
        category = "units_check",
        identifier = ctx.label.name,
    )
    return [DefaultInfo(default_output = out)]

_units_check = rule(
    impl = _units_check_impl,
    doc = "units.json held against the committed table: the same unit ids and bodies, and the same roots per member and verb; red naming each difference.",
    attrs = {
        # The committed table, buildrules.lock.bzl.
        "table": attrs.source(),
        # `:units`.
        "units": attrs.dep(),
        "_units_check": attrs.exec_dep(default = "buildrules//rules/rust:units_check", providers = [RunInfo]),
    },
)

def cargo_sources(name, lock, third_party = None, **kwargs):
    _cargo_sources(
        name = name,
        lock = lock,
        third_party = third_party,
        exec_compatible_with = LINUX_X86_64,
        url_map = read_config("buildrules", "url_map", ""),
        **kwargs
    )

def cargo_graph(name, rustc, shape, sources, member, verb, third_party = None, host = RUST_TRIPLE, target = RUST_TRIPLE, **kwargs):
    """`rustc`: the Rust version of the workspace's rust-toolchain.toml, whose pinned cargo and rustc make the graph. `target`: the triple the
    graph is made for. `host`: the triple of the machine that makes it, whose execution platform runs the action (`graph_exec`)."""
    _cargo_graph(
        name = name,
        cargo = "toolchains//:cargo_" + vname(rustc),
        exec_compatible_with = graph_exec(host),
        member = member,
        shape = shape,
        sources = sources,
        sysroot = "toolchains//:sysroot_" + vname(rustc),
        target = target,
        third_party = third_party,
        verb = verb,
        **kwargs
    )

def graph_names(members, platform = _TABLE_PLATFORM, refuse = fail):
    """{target name: (member, verb)}: `graph_<member>_<verb>` for each member of `members` (directories, as Cargo.toml writes them) and verb,
    ending in `_<os>_<cpu>` for a release platform other than linux-x86_64 (`graph_<member>_<verb>_macos_arm64`).

    A target is declared when the build file is read, so each member is a directory: a glob (Cargo.toml's `dir/*`) is refused, naming it. Two
    members whose directories end in the same name would declare the same targets, and are refused naming both. `refuse` is `fail` in a build
    file; a test passes a recorder (refusal.bzl)."""
    out = {}
    seen = {}
    for m in members:
        if "*" in m or "?" in m or "[" in m:
            refuse("cargo_workspace: the member {} is a glob: list each member's directory, in Cargo.toml and here (a graph target is declared per member)".format(m))
            continue
        base = m.rstrip("/").rsplit("/", 1)[-1]
        if base in seen:
            refuse("cargo_workspace: the members {} and {} both end in {}, the name of their graph targets".format(seen[base], m, base))
            continue
        seen[base] = m
        for v in VERBS:
            out["graph_{}_{}{}".format(base, v, _suffix(platform))] = (m, v)
    return out

def graph_plan(members, refuse = fail):
    """{target name: {"member", "verb", "host", "target", "exec_compatible_with"}}: every graph target `cargo_workspace(members = ...)` declares,
    for every release platform: the member and verb, the host that makes it and its execution platform, and the triple it is made for."""
    out = {}
    for platform, triple in RELEASE_TRIPLES.items():
        for name, (member, verb) in graph_names(members, platform, refuse).items():
            out[name] = {"exec_compatible_with": graph_exec(RUST_TRIPLE, refuse), "host": RUST_TRIPLE, "member": member, "target": triple, "verb": verb}
    return out

def units_plan(members, refuse = fail):
    """{target name: {"graphs", "host", "target"}}: the units.json of each release platform, `:units` and `:units_<os>_<cpu>`, over the graph
    targets of that platform (sorted), for its host and triple."""
    return {
        "units" + _suffix(platform): {"graphs": sorted(graph_names(members, platform, refuse)), "host": RUST_TRIPLE, "target": triple}
        for platform, triple in RELEASE_TRIPLES.items()
    }

def cargo_units_targets(ws, here, members, rustc):
    """`:cargo_shape`, `:cargo_sources`, the graph targets, the units.json of each release platform and (when the root has the table)
    `:units_check` of the workspace whose root package is `ws` (cell-relative); `here(f)` is the path of the root's file `f` in the package
    calling this. Called by `cargo_workspace(members = ...)`."""

    def label(path, target):
        return "//" + (ws + "/" + path if ws else path) + ":" + target

    third_party = label("third_party/buildrules", "files")

    cargo_shape(
        name = "cargo_shape",
        srcs = [here(f) for f in ["Cargo.toml", "Cargo.lock", "rust-toolchain.toml"]] + native.glob([here(".cargo/config"), here(".cargo/config.toml")]),
        deps = [label(m, "sources") for m in members],
        visibility = ["PUBLIC"],
    )
    cargo_sources(name = "cargo_sources", lock = here("Cargo.lock"), third_party = third_party, visibility = ["PUBLIC"])
    for name, g in graph_plan(members).items():
        cargo_graph(
            name = name,
            rustc = rustc,
            shape = ":cargo_shape",
            sources = ":cargo_sources",
            member = g["member"],
            verb = g["verb"],
            host = g["host"],
            target = g["target"],
            third_party = third_party,
            visibility = ["PUBLIC"],
        )
    for name, u in units_plan(members).items():
        _cargo_units(
            name = name,
            graphs = [":" + n for n in u["graphs"]],
            host = u["host"],
            members = members,
            shape = ":cargo_shape",
            sources = ":cargo_sources",
            target = u["target"],
            third_party = third_party,
            exec_compatible_with = LINUX_X86_64,
            visibility = ["PUBLIC"],
        )
    if native.glob([here("buildrules.lock.bzl")]):
        _units_check(
            name = "units_check",
            table = here("buildrules.lock.bzl"),
            units = ":units",
            exec_compatible_with = LINUX_X86_64,
            visibility = ["PUBLIC"],
        )
