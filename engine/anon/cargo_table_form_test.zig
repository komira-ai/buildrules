//! The table form of `cargo_package` (rules/rust/cargo.bzl), over an example workspace's committed table: what cargo_package_test.zig's
//! `exampleFixture` declares in each member's package beside the derived form, so the tests can hold the derived form's actions to it.
//! It is cargo.bzl's own code where that code loads in the engine (`cargo_unit`, `cargo_unit_attrs`, `rust_coverage`, `instrumented`,
//! `nested_members`, `zig_coverage_floor_rule`), and a copy of the lines of `cargo_package` that call it where cargo.bzl does not load
//! (it loads the sync, the fmt and rust-analyzer rules).

/// The table form of a member's units, as `cargo_package` (rules/rust/cargo.bzl) declares them from the committed table: one `cargo_unit`
/// per unit of the member but a doctest, named by its id, with the line's arguments, and a test unit with its run's data and the row's
/// Postgres; the roots of each step as `:table_<step>`, which writes the file name and the path of each output it gives into
/// `outputs.json`; and its coverage (`table_coverage_bzl`).
pub const table_form_bzl =
    \\load("@buildrules//rules/rust:cargo_unit.bzl", "cargo_unit")
    \\load("@buildrules//rules/rust:unit_attrs.bzl", "NOT_SOURCES", "cargo_unit_attrs", "run_data_globs", "unit_name")
    \\load("//:buildrules.lock.bzl", "MEMBERS", "PACKAGES", "RUSTC", "UNITS")
    \\load("//:table_coverage.bzl", "table_coverage")
    \\
    \\def _step_impl(ctx):
    \\    outs = []
    \\    for d in ctx.attrs.deps:
    \\        outs += d[DefaultInfo].default_outputs
    \\    ctx.actions.write_json("outputs.json", {o.basename: o for o in outs})
    \\    return [DefaultInfo(default_outputs = outs)]
    \\
    \\_step = rule(impl = _step_impl, attrs = {"deps": attrs.list(attrs.dep())})
    \\
    \\def _label(did):
    \\    d = UNITS[did]
    \\    return ("//third_party/buildrules:" if d["source"] != "path" else "//" + d["path"] + ":") + unit_name(did)
    \\
    \\def table_form(extra_srcs = [], stamp_env = {}, stamp_rustc_env = {}, coverage_branches = True):
    \\    here = native.package_name()
    \\    name = [n for n, row in PACKAGES.items() if row["path"] == here][0]
    \\    row = PACKAGES[name]
    \\    mine = {uid: u for uid, u in UNITS.items() if u["source"] == "path" and u["crate"] == name and u["mode"] != "doctest"}
    \\    for uid, u in sorted(mine.items()):
    \\        kw = cargo_unit_attrs(uid, u, UNITS, _label, row = row, sources = lambda g: native.glob(g, exclude = NOT_SOURCES), rustc = RUSTC)
    \\        if extra_srcs:
    \\            kw["extra_srcs"] = list(extra_srcs)
    \\        if u["mode"] == "test":
    \\            kw["run_data"] = native.glob(run_data_globs(mine))
    \\            if row.get("postgres"):
    \\                kw["postgres_url_env"] = row["postgres"]["url_env"]
    \\        if u["mode"] == "run-custom-build":
    \\            if stamp_env:
    \\                kw["stamp_env"] = dict(stamp_env)
    \\            if stamp_rustc_env:
    \\                kw["stamp_rustc_env"] = dict(stamp_rustc_env)
    \\        cargo_unit(name = unit_name(uid), visibility = ["PUBLIC"], **kw)
    \\    build = MEMBERS[name]["build"]["roots"]
    \\    libs = [r for r in build if "lib" in UNITS[r]["target_kind"] or "proc-macro" in UNITS[r]["target_kind"]]
    \\    bins = [r for r in build if "bin" in UNITS[r]["target_kind"]]
    \\    tests = [r for r in MEMBERS[name]["test"]["roots"] if UNITS[r]["mode"] == "test"]
    \\    for step, roots in [("lib", libs), ("bin", bins), ("debug", build), ("release", MEMBERS[name]["release"]["roots"]), ("test", tests)]:
    \\        _step(name = "table_" + step, deps = [":" + unit_name(r) for r in roots])
    \\    table_coverage(name, mine, extra_srcs, coverage_branches)
    \\
;

/// The coverage of a member in the table form, as `cargo_package` declares it (rules/rust/cargo.bzl, `_coverage`): the twin `<unit>_cov`
/// of each unit of the member that a test of the workspace links or runs and that `:coverage` instruments, and of each of its tests (the
/// `cargo_unit` macro makes a test's twin `<unit>_cov__bin` and its `cov_run` `<unit>_cov`), the line's arguments and the row's Postgres
/// with them; `:table_coverage`, the `rust_coverage` of the member's tests; and, with a `coverage_floor.txt`, `:table_coverage_floor`.
/// The workspace's `:check` is left out: it is a validation, not an action, and the derived form has none.
pub const table_coverage_bzl =
    \\load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64")
    \\load("@buildrules//rules/coverage:zig_cover.bzl", "zig_coverage_floor_rule")
    \\load("@buildrules//rules/rust:cargo_unit.bzl", "cargo_unit")
    \\load("@buildrules//rules/rust:coverage.bzl", "instrumented", "nested_members", "rust_coverage")
    \\load("@buildrules//rules/rust:select.bzl", "llvm_tools_for", "rust_version_for")
    \\load("@buildrules//rules/rust:unit_attrs.bzl", "NOT_SOURCES", "cargo_unit_attrs", "run_data_globs", "unit_name")
    \\load("//:buildrules.lock.bzl", "MEMBERS", "PACKAGES", "RUSTC", "UNITS")
    \\
    \\def _closure(roots):
    \\    seen = {}
    \\    todo = list(roots)
    \\    for _ in range(100000):
    \\        if not todo:
    \\            break
    \\        k = todo.pop()
    \\        if k in seen:
    \\            continue
    \\        seen[k] = True
    \\        for _ext, d in UNITS[k]["deps"]:
    \\            todo.append(d)
    \\    return seen
    \\
    \\def _cov_label(did):
    \\    d = UNITS[did]
    \\    lab = ("//third_party/buildrules:" if d["source"] != "path" else "//" + d["path"] + ":") + unit_name(did)
    \\    return lab + "_cov" if instrumented(d) else lab
    \\
    \\def table_coverage(name, mine, extra_srcs, coverage_branches):
    \\    row = PACKAGES[name]
    \\    tests = [r for r in MEMBERS[name]["test"]["roots"] if UNITS[r]["mode"] == "test"]
    \\    linked = _closure([r for m in MEMBERS.values() for r in m["test"]["roots"] if UNITS[r]["mode"] == "test"])
    \\    for uid, u in sorted(mine.items()):
    \\        if not ((instrumented(u) and uid in linked) or uid in tests):
    \\            continue
    \\        kw = cargo_unit_attrs(uid, u, UNITS, _cov_label, row = row, sources = lambda g: native.glob(g, exclude = NOT_SOURCES), rustc = RUSTC)
    \\        if extra_srcs:
    \\            kw["extra_srcs"] = list(extra_srcs)
    \\        if u["mode"] == "test":
    \\            kw["run_data"] = native.glob(run_data_globs(mine))
    \\            if row.get("postgres"):
    \\                kw["postgres_url_env"] = row["postgres"]["url_env"]
    \\        kw["coverage"] = True
    \\        if not coverage_branches:
    \\            kw["coverage_branches"] = False
    \\        cargo_unit(name = unit_name(uid) + "_cov", visibility = ["PUBLIC"], **kw)
    \\    rust_coverage(
    \\        name = "table_coverage",
    \\        anchor = "Cargo.toml",
    \\        runs = [":" + unit_name(r) + "_cov" for r in tests],
    \\        exclude = nested_members(PACKAGES, name),
    \\        extra = list(extra_srcs),
    \\        llvm_tools = llvm_tools_for(RUSTC),
    \\        rustc = rust_version_for(RUSTC),
    \\        branches = coverage_branches,
    \\    )
    \\    floor = native.glob(["coverage_floor.txt"])
    \\    if floor:
    \\        zig_coverage_floor_rule(name = "table_coverage_floor", coverage = ":table_coverage", floor = floor[0], exec_compatible_with = LINUX_X86_64)
    \\
;
