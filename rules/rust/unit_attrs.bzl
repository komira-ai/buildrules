"""What a cargo unit's body becomes, shared by the two forms of `cargo_package` (cargo.bzl): the table form, whose units are the generated table's
(`buildrules.lock.bzl`), and the derived form, whose units are units.json's, made in the build (derived.bzl). A unit body of units.json is a body
of the table, under the same id (docs/design/cargo-units.md, section 3.5), so one function maps either to the attributes of its `cargo_unit`
(`cargo_unit_attrs`), and both forms name a unit's target, and select a member unit's files, the same way.

Nothing here reads a file or declares a target, so the engine can load it beside cargo_unit.bzl (the derived form's analysis runs there).
"""

def unit_name(uid):
    """The target name of the unit `uid` (`<crate>-<version>:<10 hex>`): the id with `_` for `:`."""
    return uid.replace(":", "_")

def test_timeout(row, u):
    """The time limit in seconds of the run of the test unit `u` of the member whose package row is `row` (the table's PACKAGES, units.json's
    `packages`): the value `buildrules sync` baked from the package's `test-timeouts` for the unit's cargo target name, or None, the run's own
    default, for a unit that is not a test or a test the package names no limit for. The run passes it as its action's `timeout_seconds`
    (test_run.bzl)."""
    if u["mode"] != "test":
        return None
    return row.get("test_timeouts", {}).get(u["target_name"])

def _strip_of(p):
    """The `strip` of a cargo profile as cargo_unit takes it: None for none, a name, or False for a value the table does not spell."""
    s = p["strip"]
    if s in (None, "none", "None"):
        return None
    if type(s) == "dict":
        if "deferred" in s:
            return None
        r = s.get("resolved")
        if r == "None":
            return None
        if type(r) == "dict" and "Named" in r:
            return r["Named"]
        if type(r) == "string":
            return r.lower()
    return False

def join(a, b):
    """`a/b`, either part empty or `.` left out."""
    if not a or a == ".":
        return b
    if not b or b == ".":
        return a
    return a + "/" + b

def member_dir(path):
    """The member directory `path` (relative to the BUCK file calling cargo_package), cell-relative."""
    d = native.package_name()
    for part in path.split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            d = d.rsplit("/", 1)[0] if "/" in d else ""
        else:
            d = join(d, part)
    return d

def unit_deps(u, units, label_of, refuse = fail):
    """The dependency edges of table unit `u` as cargo_unit takes them: `{"deps": {extern name: label}, "link_deps": [label]}`.

    A binary of the package is keyed `bin:<name>` (it becomes CARGO_BIN_EXE_<name>, not `--extern`). A build-script run's dependencies on the
    runs of dependencies with `links` are its `link_deps` (their metadata reaches the script as DEP_<LINKS>_<KEY>), as cli/src/buckgen.zig
    makes them for registry units; its `deps` is then its own compiled script alone. The same edge listed twice is taken once: cargo lists a
    package's own library twice in a test's dependencies when a dev-dependency on the package itself turns on a feature.

    `label_of(id)` is the label of a unit. `refuse` is called with the reason when two different units have one name, or a run depends on
    the run of a package without `links`; the default, `fail`, stops the load. Returns None after a refusal that did not stop.
    """
    deps, ids, link_deps = {}, {}, []
    for ext, did in u["deps"]:
        d = units[did]
        if u["mode"] == "run-custom-build" and d["mode"] == "run-custom-build":
            if not d.get("links"):
                refuse("{}: depends on the run of {}, which has no links".format(u["crate"], did))
                return None
            link_deps.append(label_of(did))
            continue
        key = ("bin:" + d["target_name"]) if d["target_kind"] == ["bin"] and d["mode"] == "build" else ext
        if key in deps:
            if ids[key] == did:
                continue
            refuse("{}: two dependencies named {}".format(u["crate"], key))
            return None
        deps[key] = label_of(did)
        ids[key] = did
    return {"deps": deps, "link_deps": link_deps}

def cargo_unit_attrs(uid, u, units, label_of, row = None, sources = None, src = None, rustc = None, twin = None, conf_dir = None, override = None, dropped = [], refuse = fail):
    """The attributes of the `cargo_unit` of table unit `u` (id `uid`, `units` the table's units), but `name` and `visibility`: for a registry or
    git unit what cli/src/buckgen.zig writes into the generated third-party package, for a member's unit what `cargo_package` declares. What a
    member's `cargo_package()` line adds (extra_srcs, the test runs' data and Postgres, stamps, coverage) is the caller's.

    Args:
        label_of: a unit id -> the label of that unit: each value of `deps` and item of `link_deps` (`unit_deps`).
        row: a member unit: the member's PACKAGES row; its check-cfg flags and `[lints.rust]` are the unit's `rustc_flags`.
        sources: a member unit: globs relative to the member's directory -> the files they select; `srcs` is what it gives for `globs_for(u)`.
        src: a registry or git unit: its `crate_src`.
        rustc: the Rust version the unit names, or None for none.
        twin: "lint" or "typecheck" for the unit's twin in that mode (`unit_mode` keeps the unit's own); for lint also the row's clippy
            lints, its `deny_warnings` and `conf_dir`, the workspace's clippy.toml or None.
        override: a registry unit's entry of overrides.json: its `cfgs` are added to the crate's units but its build script's, its
            `native_deps` to a build of the crate.
        dropped: ids of units an override dropped; an edge to one is left out.
        refuse: called with the reason for what cargo_unit does not build (a profile or crate type not in v0, two dependencies under one
            name); `fail`, the default, stops the load. Returns None after a refusal that did not stop.
    """
    p = u["profile"]
    if str(p["lto"]) != "false":
        refuse("{}: lto={} is not in v0".format(uid, p["lto"]))
        return None
    if p["codegen_backend"] != None:
        refuse("{}: codegen_backend {}".format(uid, p["codegen_backend"]))
        return None
    if p["rpath"] or p["incremental"] or p.get("split_debuginfo"):
        refuse("{}: rpath/incremental/split_debuginfo not supported".format(uid))
        return None
    strip = _strip_of(p)
    if strip == False:
        refuse("{}: unrecognized strip value {}".format(uid, p["strip"]))
        return None
    cts = u["crate_types"]
    if not cts:
        refuse("{}: no crate types".format(uid))
        return None

    # A dependency is built as the library cargo links: a package that also declares cdylib or staticlib has them in its unit, but dependents take the rlib.
    ct = "rlib" if ("rlib" in cts or "lib" in cts) else cts[0]
    ctype = {"bin": "bin", "lib": "rlib", "proc-macro": "proc-macro", "rlib": "rlib"}.get(ct)
    if ctype == None:
        refuse("{}: crate type {} not in v0".format(uid, ct))
        return None
    edges = unit_deps(dict(u, deps = [d for d in u["deps"] if d[1] not in dropped]), units, label_of, refuse = refuse)
    if edges == None:
        return None
    member = u["source"] == "path"
    custom = u["target_kind"] == ["custom-build"]
    kw = dict(
        pkg = u["crate"],
        version = u["version"],
        crate_name = u["crate"].replace("-", "_") if custom else u["target_name"].replace("-", "_"),
        mode = u["mode"],
        crate_type = ctype,
        side = u["side"],
        edition = u["edition"],
        root = u["crate_root"],
        crate_hash = uid.split(":")[1],
        opt_level = str(p["opt_level"]),
        debuginfo = str(p["debuginfo"]),
        debug_assertions = p["debug_assertions"],
        overflow_checks = p["overflow_checks"],
    )
    if member:
        kw["target_kind"] = u["target_kind"][0]
        kw["target_name"] = u["target_name"]
        kw["rustc_flags"] = list(row["check_cfg"]) + list(row["lints"]["rust"])
        kw["srcs"] = sources(globs_for(u))
    else:
        # A registry or git crate's warnings are not the workspace's to fix, as under cargo (`--cap-lints`).
        kw["cap_lints"] = True
        kw["src"] = src
        if u.get("subdir"):
            kw["src_dir"] = u["subdir"]
    if custom:
        kw["build_script_name"] = u["target_name"].replace("-", "_")
    if u["mode"] == "run-custom-build" and u.get("links"):
        # The package's `links`: CARGO_MANIFEST_LINKS of its script, and the name its metadata reaches dependents' scripts under (DEP_<LINKS>_<KEY>).
        kw["links"] = u["links"]
    if p["panic"] != "unwind":
        kw["panic"] = p["panic"]
    if strip:
        kw["strip"] = strip
    if p["codegen_units"] != None:
        kw["codegen_units"] = str(p["codegen_units"])
    cfgs = list(u["cfgs"]) + (list(override.get("cfgs", [])) if override and not custom else [])
    if cfgs:
        kw["cfgs"] = cfgs
    if override and override.get("native_deps") and not custom and u["mode"] == "build":
        kw["native_deps"] = list(override["native_deps"])
    if edges["deps"]:
        kw["deps"] = edges["deps"]
    if edges["link_deps"]:
        kw["link_deps"] = edges["link_deps"]
    if rustc:
        kw["rustc"] = rustc
    if twin:
        kw["mode"] = twin
        kw["unit_mode"] = u["mode"]
        if twin == "lint":
            kw["lint_flags"] = list(row["lints"]["clippy"])
            kw["deny_warnings"] = row["deny_warnings"]
            if conf_dir:
                kw["conf_dir"] = conf_dir
    return kw

# Files of a package that no unit reads: the BUCK file, the manifest (the table holds what the compile needs from it, and `:check` its hash) and
# cargo's own output directory.
NOT_SOURCES = ["BUCK", "Cargo.toml", "coverage_floor.txt", "target/**"]

def globs_for(u):
    """The globs, relative to the package directory, of the files table unit `u` of a member compiles from (its `srcs`; `NOT_SOURCES` are left out).

    A build script, compiled and run, has the whole package (`**`). Any other unit has the directory of its kind: an integration test `tests/**`,
    every other target `src/**` (a library also `build.rs`). A target whose root is in another top directory of the package also has that
    directory: a `[[bin]]` at `tests/bin/example_hook.rs` has `tests/**`, a `[[test]]` at `src/check.rs` has `src/**`, a `[[bin]]` at
    `tools/lambda/canary/main.rs` has `tools/**`. A root at the top of the package (`path = "main.rs"`) adds nothing.
    """
    kind = u["target_kind"][0]

    # A build script, compiled and run, has the whole package, as under cargo: it reads what it compiles from (`proto/`) and its `#[path]`
    # modules (`src/names.rs`) from there. A cargo `rerun-if-changed` would narrow that; it is recorded, not used (cargo_unit.bzl).
    if kind == "custom-build":
        return ["**"]
    g = ["tests/**"] if kind == "test" else ["src/**"]
    if kind == "lib":
        g = g + ["build.rs"]
    root = u["crate_root"]
    if "/" in root:
        top = root.split("/", 1)[0] + "/**"
        if top not in g:
            g = g + [top]
    return g

def run_data_globs(mine):
    """The globs, relative to the member's directory, of the files the run of one of its tests reads (`run_data` of a test unit): `src/`, `tests/`
    and `build.rs`, and the directories outside `src/` and `tests/` that hold the roots of the member's targets (`mine`: its units, by id). A build
    script's whole package is its own input, so its unit adds no directory here."""
    out = ["src/**", "tests/**", "build.rs"]
    for u in mine.values():
        if u["target_kind"] == ["custom-build"]:
            continue
        for g in globs_for(u):
            if not (g.startswith("src/") or g.startswith("tests/") or g == "build.rs") and g not in out:
                out.append(g)
    return out
