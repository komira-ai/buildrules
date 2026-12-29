"""`rust_coverage`: a cargo member's `:coverage`, llvm-cov's line and branch figures of the member's own sources under its own tests.

`cargo_package` (cargo.bzl) builds, for each of the member's test targets, the same test again with coverage counters (cargo_unit.bzl,
`coverage = True`: `-C instrument-coverage -Z coverage-options=branch`), and with them every library and binary of the workspace's members the
test links or runs; registry and git crates, build scripts and proc-macros are the plain build's, so they stay shared with it. Each such test is
run by `cov_run` (test_run.bzl): the same command as `:test`'s, the Postgres fixture included, with the profiles its programs write kept.

The derived form of `cargo_package` (derived.bzl) builds and runs the same twins as anonymous targets and registers the same action in its step:
what both forms share is here, `instrumented`, `check_coverage_toolchain`, `nested_members` and the action itself, `coverage_action`.

This rule merges the profiles of every run with the pinned `llvm-profdata` and reads them with the pinned `llvm-cov` (the llvm-tools component of
the same Rust release, rules/rust/pins.bzl) against the instrumented programs, in one action (rust_cov.zig). Its output is `coverage.txt`, the
text cov_summary writes for the Zig and Mojo packages (rules/coverage/README.md): a row per source file of the member (those under its `tests/`,
`benches/` and `examples/` shown and marked `(not counted)`), `total`, and the same rows of branch arms (`branches ...`, `branches total`).
`[lcov]` is llvm-cov's report of the same files. A member with a `coverage_floor.txt` beside its BUCK file also has `:coverage_floor`, which holds
the figures to it with `cov_floor`, the check of every other package (rules/coverage/zig_cover.bzl).

What is counted, and what is not:
  - a member's figures are its own tests' runs over its own sources (its directory, and its `extra_srcs`): code of the member that only
    another member's tests run counts as not run. A member nested in another's directory is the other's to count, not this one's.
  - a line is one llvm-cov line record; a branch is one arm of a decision llvm-cov records (`if`, `match` arms, `&&`, `||`, `?`), hit when taken.
  - code in a `#[cfg(test)]` module of a source is in that source, as in llvm-cov's own report; doctests are not run (as for `:test`).
"""

load(":pins.bzl", "RUST_TRIPLE")
load(":providers.bzl", "RustCovRunInfo")
load(":select.bzl", "has_llvm_tools")

def instrumented(u):
    """True for a unit that a member's `:coverage` builds with coverage counters (`<unit>_cov`): a library or binary of a workspace member compiled
    for the target. Registry and git crates, build scripts and proc-macros (which run on the build host) stay the plain build's."""
    return (u["source"] == "path" and u["mode"] == "build" and u["side"] == "target" and
            u["target_kind"] != ["custom-build"] and "proc-macro" not in u["crate_types"])

def check_coverage_toolchain(rustc, refuse = fail):
    """True when a member compiled by rustc `rustc` (the table's `RUSTC`, or units.json's `rustc`) can have a `:coverage`: buildrules pins the
    llvm-tools component of that release (rules/rust/pins.bzl), whose llvm-profdata and llvm-cov read that rustc's profiles. Otherwise `refuse`
    is called with the reason and False is returned; `fail`, the default, stops the load (a test passes a recorder, rules/rust/refusal.bzl)."""
    if has_llvm_tools(rustc):
        return True
    refuse("coverage needs the llvm-tools component (llvm-profdata, llvm-cov) of rustc {}, which rules/rust/pins.bzl does not pin".format(rustc))
    return False

def nested_members(rows, name):
    """The directories of the members whose directory is inside member `name`'s, relative to it, sorted: `rows` is the table's PACKAGES (or
    units.json's `packages`), each row's `path` relative to the workspace root. The workspace root as a member holds every other member. Their
    sources are theirs to count, so `:coverage` of `name` leaves them out (`exclude`)."""
    mine_path = rows[name]["path"]
    nested = []
    for other, orow in rows.items():
        p = orow["path"]
        if other == name or p == mine_path:
            continue
        if mine_path in ("", "."):
            nested.append(p)
        elif p.startswith(mine_path + "/"):
            nested.append(p[len(mine_path) + 1:])
    return sorted(nested)

def coverage_action(ctx, out, lcov, tool, llvm_tools, rustc, anchor, branches, exclude, extra, runs):
    """Registers the one action of a member's `:coverage` (rust_cov.zig), as either form of `cargo_package` gives it: it writes `out`
    (`coverage.txt`) and `lcov`, from the profiles of `runs` (each run's `RustCovRunInfo`, in order) read against their programs. `tool` is
    rust_cov's `RunInfo`, `llvm_tools` the unpacked llvm-tools of the member's Rust release (None, for a release that pins none, fails naming
    `rustc`), `anchor` the member's Cargo.toml, `exclude` its `nested_members`, `extra` its `extra_srcs`, and `branches` whether its tests were
    built with branch counters."""
    if llvm_tools == None:
        fail("{}: coverage needs the llvm-tools component (llvm-profdata, llvm-cov) of the Rust release the member compiles with, and buildrules pins none for {} (rules/rust/pins.bzl)".format(ctx.label.raw_target(), rustc))
    tools = llvm_tools[DefaultInfo].default_outputs[0]
    bindir = "/lib/rustlib/" + RUST_TRIPLE + "/bin/"
    package = cmd_args(anchor, parent = 1)
    cmd = cmd_args(
        tool,
        "--profdata",
        cmd_args(tools, bindir + "llvm-profdata", delimiter = ""),
        "--llvm-cov",
        cmd_args(tools, bindir + "llvm-cov", delimiter = ""),
        "--package",
        package,
        "--out",
        out.as_output(),
        "--lcov",
        lcov.as_output(),
        "--branches",
        "yes" if branches else "no",
        hidden = [tools, anchor],
    )
    for d in exclude:
        cmd.add("--exclude", d)
    for e in extra:
        cmd.add("--extra", e)
    for info in runs:
        cmd.add("--profiles", info.profiles)
        for o in info.objects:
            cmd.add("--object", o)
    ctx.actions.run(cmd, category = "rust_coverage", identifier = ctx.label.name)

def _impl(ctx):
    out = ctx.actions.declare_output("coverage.txt")
    lcov = ctx.actions.declare_output("coverage.lcov")
    a = ctx.attrs
    coverage_action(ctx, out, lcov, a._tool[RunInfo], a.llvm_tools, a.rustc, a.anchor, a.branches, a.exclude, a.extra, [r[RustCovRunInfo] for r in a.runs])
    info = [DefaultInfo(default_output = out, sub_targets = {"lcov": [DefaultInfo(default_output = lcov)]})]
    if ctx.attrs.check:
        info.append(ValidationInfo(validations = [
            ValidationSpec(name = "cargo_table_in_sync", validation_result = ctx.attrs.check[DefaultInfo].default_outputs[0]),
        ]))
    return info

rust_coverage = rule(
    impl = _impl,
    doc = "`coverage.txt` of a cargo member: llvm-cov's lines and branch arms of its sources under its instrumented test runs (see the file comment).",
    attrs = {
        # A file at the member's directory (its Cargo.toml): the directory, from the project root, whose sources are the member's.
        "anchor": attrs.source(),
        # The tests were built with branch counters (cargo.bzl `coverage_branches`): `coverage.txt` has `branches` rows only then.
        "branches": attrs.bool(default = True),
        # The workspace's `:check`, carried as a validation as by every other step of the member.
        "check": attrs.option(attrs.dep(), default = None),
        # Directories of members nested in this one's, relative to it: their sources are theirs.
        "exclude": attrs.list(attrs.string(), default = []),
        # The member's `extra_srcs`: files it compiles that its units do not see by themselves (outside its directory, or in it), counted as its own.
        "extra": attrs.list(attrs.source(allow_directory = True), default = []),
        # The unpacked llvm-tools of the Rust release the member compiles with (its llvm-profdata and llvm-cov read that rustc's profiles).
        "llvm_tools": attrs.option(attrs.exec_dep(), default = None),
        # The Rust release the member compiles with (the table's, or the one a platform selects), for the refusal of one without llvm-tools.
        "rustc": attrs.string(default = ""),
        "runs": attrs.list(attrs.dep(providers = [RustCovRunInfo])),
        "_tool": attrs.exec_dep(default = "buildrules//rules/rust:rust_cov", providers = [RunInfo]),
    },
)
