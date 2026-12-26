"""Tables and the recorder the toolchain-refusal targets of BUCK are made from, the inputs of the `:fmt` plan cases, of the dependency-edge cases and of
the source-glob cases and of the unit-attribute cases (a BUCK file may not define functions)."""

load("//cli/src/fixture:buildrules.lock.bzl", FIXTURE_PACKAGES = "PACKAGES", FIXTURE_RUSTC = "RUSTC", FIXTURE_UNITS = "UNITS")
load("//rules/rust:cargo.bzl", "check_toolchain")
load("//rules/rust:coverage.bzl", "check_coverage_toolchain")
load("@crates//:buildrules.lock.bzl", CRATES_PACKAGES = "PACKAGES", CRATES_UNITS = "UNITS")
load("@gitcrates//:buildrules.lock.bzl", GITCRATES_UNITS = "UNITS")
load("//rules/rust:fmt.bzl", "fmt_plan", "workspace_fmt_config")
load("//rules/rust:pins.bzl", "RUST_DEFAULT", "RUST_VERSIONS")
load("//rules/rust:refusal.bzl", "recording")
load("//rules/rust:unit_attrs.bzl", "cargo_unit_attrs", "globs_for", "unit_deps")

_COMPONENTS = ["rustc", "rust_std", "cargo", "clippy"]

def table(rustc, origin, sha = None):
    """The part of a generated table `check_toolchain` reads. `sha` defaults to the pinned hashes of `rustc`, or made-up ones."""
    row = RUST_VERSIONS.get(rustc)
    hashes = sha or ({k: row[k]["sha256"] for k in _COMPONENTS} if row else {k: "ab" * 32 for k in _COMPONENTS})
    return {"RUSTC": rustc, "TOOLCHAIN": {"version": rustc, "origin": origin, "default": rustc == RUST_DEFAULT, "sha256": hashes}}

def refused(tbl):
    """What `check_toolchain` says about `tbl`: a list of reasons, empty if it accepts."""
    got, refuse = recording()
    check_toolchain(tbl, refuse)
    return got

def coverage_refused(rustc):
    """What `check_coverage_toolchain` says about a table of rustc `rustc`: a list of reasons, empty if it accepts."""
    got, refuse = recording()
    check_coverage_toolchain(rustc, refuse)
    return got

def same(what, got, want):
    """[] when `got == want`, else the one mismatch: a list `refusal_test(none = True)` is green on only when it is empty."""
    return [] if got == want else ["{}: got {}, want {}".format(what, got, want)]

# Rust editions by name, for the `:fmt` plan cases (a year-like literal on a line that does not say "edition" is a date to tools/scrub).
OLD_EDITION = "2018"
MID_EDITION = "2021"
NEW_EDITION = "2024"

def unit(root, edition = MID_EDITION):
    """The part of a table unit `fmt_plan` reads."""
    return {"crate_root": root, "edition": edition}

def fmt_plan_of(units, discovered = [], configs = []):
    """(plan, refusals): what `fmt_plan` makes of a member with these units, discovered roots and configs."""
    got, refuse = recording()
    plan = fmt_plan(units, discovered, configs, refuse = refuse)
    return plan, got

def fmt_refusals(units, discovered = [], configs = []):
    return fmt_plan_of(units, discovered, configs)[1]

def fmt_plan_mismatch(units, discovered, configs, want):
    """[] when `fmt_plan` accepts and makes `want`, else what differs (a refusal counts as a difference)."""
    plan, got = fmt_plan_of(units, discovered, configs)
    return got + same("fmt_plan", plan, want)

def ws_config_of(members, configs):
    """(config, refusals): what `workspace_fmt_config` makes of a workspace with these member directories and found configs."""
    got, refuse = recording()
    conf = workspace_fmt_config(members, configs, refuse = refuse)
    return conf, got

# ---- the dependency edges of a unit (unit_attrs.bzl, `unit_deps`) ----------------------------------------------------------------------------------------------

def edge_unit(mode, deps = [], kind = "lib", name = "pkg", links = None):
    """The part of a table unit `unit_deps` reads: `deps` as [extern name, unit id], in the table's order."""
    u = {"crate": "pkg", "mode": mode, "target_kind": [kind], "target_name": name, "deps": deps}
    if links:
        u["links"] = links
    return u

def edges_of(u, units):
    """(edges, refusals): what `unit_deps` makes of `u`, a unit's label being ":" and its id."""
    got, refuse = recording()
    e = unit_deps(u, units, lambda did: ":" + did, refuse = refuse)
    return e, got

def edges_mismatch(u, units, want):
    """[] when `unit_deps` accepts `u` and makes `want`, else what differs (a refusal counts as a difference)."""
    e, got = edges_of(u, units)
    return got + same("unit_deps", e, want)

def edge_refusals(u, units):
    return edges_of(u, units)[1]

# ---- the sources of a member's unit (unit_attrs.bzl, `globs_for`) ----------------------------------------------------------------------------------------------

def globs_mismatch(cases):
    """[] when `globs_for` gives each unit of `cases` (target kind, crate root, wanted globs) the wanted globs, in order, else every difference."""
    out = []
    for kind, root, want in cases:
        out += same("globs_for({} {})".format(kind, root), globs_for({"target_kind": [kind], "crate_root": root}), want)
    return out

# ---- the attributes of a unit's cargo_unit (unit_attrs.bzl, `cargo_unit_attrs`) -------------------------------------------------------------------------------
# What each case wants is the attributes of the `cargo_unit` call the table's unit has today, but `name` and `visibility`: for a registry or git unit the
# call cli/src/buckgen.zig wrote into the example cell's third_party/buildrules/BUCK, for a member unit the call `cargo_package` makes. A dependency's
# label is the generated package's name for it (`third_party_label`), and a member's sources are the globs they are taken by (`globs_given`).

def third_party_label(uid):
    """The label of a unit in the generated third-party package, relative to it (cli/src/buckgen.zig, `tname`)."""
    return ":" + uid.replace(":", "_")

def globs_given(globs):
    """A member's sources as the globs `cargo_unit_attrs` asks for (cargo_package globs them, without the files no unit reads)."""
    return list(globs)

def merged(*ds):
    out = {}
    for d in ds:
        out.update(d)
    return out

def attrs_of(uid, units, **kwargs):
    """(attributes, refusals): what `cargo_unit_attrs` makes of unit `uid` of `units`."""
    got, refuse = recording()
    a = cargo_unit_attrs(uid, units[uid], units, third_party_label, refuse = refuse, **kwargs)
    return a, got

def attrs_mismatch(what, got, refusals, want):
    """[] when `got` (no refusal) has exactly the attributes `want`, else each attribute that differs, by name."""
    if refusals or got == None:
        return ["{}: refused: {}".format(what, refusals)]
    out = []
    for k in sorted({k: None for k in list(got.keys()) + list(want.keys())}.keys()):
        if (k in got) != (k in want) or got.get(k) != want.get(k):
            out.append("{} {}: got {}, want {}".format(what, k, got.get(k, "(absent)"), want.get(k, "(absent)")))
    return out

def unit_mismatch(uid, units, want, **kwargs):
    a, got = attrs_of(uid, units, **kwargs)
    return attrs_mismatch(uid, a, got, want)

CHECK_CFG = ["--check-cfg", "cfg(docsrs,test)", "--check-cfg", "cfg(feature, values())"]
DEBUG = {"debug_assertions": True, "debuginfo": "2", "opt_level": "0", "overflow_checks": True}
RELEASE = {"debug_assertions": False, "debuginfo": "0", "opt_level": "3", "overflow_checks": False, "strip": "debuginfo"}

# cli/src/fixture: every unit of its table, as `cargo_package(path = ".")` of crates/hello calls cargo_unit for it today.
_HELLO = {
    "crate_name": "hello",
    "crate_type": "bin",
    "edition": NEW_EDITION,
    "pkg": "hello",
    "root": "src/main.rs",
    "rustc": "1.95.0",
    "rustc_flags": CHECK_CFG,
    "side": "target",
    "srcs": ["src/**"],
    "target_kind": "bin",
    "target_name": "hello",
    "version": "0.1.0",
}

FIXTURE_WANT = {
    "hello-0.1.0:b9f12aa9b6": merged(_HELLO, DEBUG, {"crate_hash": "b9f12aa9b6", "mode": "build"}),
    "hello-0.1.0:bdbf35993b": merged(_HELLO, RELEASE, {"crate_hash": "bdbf35993b", "mode": "build"}),
    "hello-0.1.0:ea503d41e8": merged(_HELLO, DEBUG, {"crate_hash": "ea503d41e8", "mode": "test"}),
}

# The units `cargo_package` makes `_lint` and `_typecheck` twins of: those `cargo clippy -p hello --all-targets` checks (not the release build).
FIXTURE_CHECKED = ["hello-0.1.0:b9f12aa9b6", "hello-0.1.0:ea503d41e8"]

def fixture_mismatch():
    """[] when, for every unit of cli/src/fixture's table, `cargo_unit_attrs` gives the attributes of the unit's cargo_unit call."""
    out = same("the fixture's units", sorted(FIXTURE_UNITS), sorted(FIXTURE_WANT))
    for uid in sorted(FIXTURE_UNITS):
        out += unit_mismatch(uid, FIXTURE_UNITS, FIXTURE_WANT.get(uid, {}), row = FIXTURE_PACKAGES["hello"], sources = globs_given, rustc = FIXTURE_RUSTC)
    return out

def fixture_twin_mismatch():
    """[] when the `_lint` and `_typecheck` twins of the fixture's checked units are the unit's attributes in that mode: the unit's own mode kept as
    `unit_mode`, and for lint the member's clippy flags and `deny_warnings` (the fixture's workspace has no clippy.toml, so no `conf_dir`)."""
    out = []
    for uid in FIXTURE_CHECKED:
        want = FIXTURE_WANT[uid]
        for twin, extra in [("lint", {"deny_warnings": True, "lint_flags": []}), ("typecheck", {})]:
            out += unit_mismatch(
                uid,
                FIXTURE_UNITS,
                merged(want, extra, {"mode": twin, "unit_mode": want["mode"]}),
                row = FIXTURE_PACKAGES["hello"],
                sources = globs_given,
                rustc = FIXTURE_RUSTC,
                twin = twin,
            )
    return out

# examples/crates: members whose units have dependencies, link_deps and links, as `cargo_package` calls cargo_unit for them.
_CRATES_MEMBER = {"rustc": "1.95.0", "rustc_flags": CHECK_CFG, "side": "target", "version": "0.1.0"}

_SCRIPT_RUN = {
    "build_script_name": "build_script_build",
    "crate_type": "bin",
    "mode": "run-custom-build",
    "root": "build.rs",
    "srcs": ["**"],
    "target_kind": "custom-build",
    "target_name": "build-script-build",
}

CRATES_MEMBER_WANT = {
    "linked-0.1.0:11e2c99905": merged(_CRATES_MEMBER, DEBUG, _SCRIPT_RUN, {
        "crate_hash": "11e2c99905",
        "crate_name": "linked",
        "deps": {"build_script_build": ":linked-0.1.0_5279fe22d1"},
        "edition": NEW_EDITION,
        "links": "fixture_linked",
        "overflow_checks": False,
        "pkg": "linked",
    }),
    "linkuser-0.1.0:45311964f1": merged(_CRATES_MEMBER, DEBUG, {
        "crate_hash": "45311964f1",
        "crate_name": "linkuser",
        "crate_type": "rlib",
        "deps": {
            "build_script_build": ":linkuser-0.1.0_6cf4985840",
            "linked": ":linked-0.1.0_c0433ab04e",
            "zstd_sys": ":zstd-sys-2.0.9+zstd.1.5.5_be7803a03b",
        },
        "edition": NEW_EDITION,
        "mode": "build",
        "pkg": "linkuser",
        "root": "src/lib.rs",
        "srcs": ["src/**", "build.rs"],
        "target_kind": "lib",
        "target_name": "linkuser",
    }),
    "linkuser-0.1.0:6cf4985840": merged(_CRATES_MEMBER, DEBUG, _SCRIPT_RUN, {
        "crate_hash": "6cf4985840",
        "crate_name": "linkuser",
        "deps": {"build_script_build": ":linkuser-0.1.0_d6e06ae44e"},
        "edition": NEW_EDITION,
        "link_deps": [":linked-0.1.0_11e2c99905", ":zstd-sys-2.0.9+zstd.1.5.5_e2cbfce9d7"],
        "overflow_checks": False,
        "pkg": "linkuser",
    }),
}

def crates_member_mismatch():
    out = []
    for uid, want in sorted(CRATES_MEMBER_WANT.items()):
        out += unit_mismatch(uid, CRATES_UNITS, want, row = CRATES_PACKAGES[CRATES_UNITS[uid]["crate"]], sources = globs_given, rustc = "1.95.0")
    return out

# A member whose row has `[lints]` and a workspace with clippy.toml: the lint twin of linkuser's library with the row's rust lints after its
# check-cfg flags, its clippy lints, its `deny_warnings` and the workspace's clippy.toml.
def lint_policy_mismatch():
    row = merged(CRATES_PACKAGES["linkuser"], {"deny_warnings": False, "lints": {"clippy": ["-Wclippy::pedantic"], "rust": ["-Dunsafe_code"]}})
    want = merged(CRATES_MEMBER_WANT["linkuser-0.1.0:45311964f1"], {
        "conf_dir": "//:clippy.toml",
        "deny_warnings": False,
        "lint_flags": ["-Wclippy::pedantic"],
        "mode": "lint",
        "rustc_flags": CHECK_CFG + ["-Dunsafe_code"],
        "unit_mode": "build",
    })
    return unit_mismatch("linkuser-0.1.0:45311964f1", CRATES_UNITS, want, row = row, sources = globs_given, rustc = "1.95.0", twin = "lint", conf_dir = "//:clippy.toml")

# Registry and git units: each case is the unit's cargo_unit call in the cell's third_party/buildrules/BUCK, as written there. The crate_src label is the
# caller's (buckgen names it from the crate and version, or the repository and commit).
_REGISTRY = {"cap_lints": True}

REGISTRY_WANT = [
    (GITCRATES_UNITS, "proc-macro2-1.0.107:3a39de054e", ":src-proc-macro2-1.0.107", merged(_REGISTRY, {
        "cfgs": ["feature=\"default\"", "feature=\"proc-macro\""],
        "crate_hash": "3a39de054e",
        "crate_name": "proc_macro2",
        "crate_type": "rlib",
        "debug_assertions": False,
        "debuginfo": "0",
        "deps": {"build_script_build": ":proc-macro2-1.0.107_8833ebec67", "unicode_ident": ":unicode-ident-1.0.27_ed8e319fce"},
        "edition": MID_EDITION,
        "mode": "build",
        "opt_level": "0",
        "overflow_checks": False,
        "pkg": "proc-macro2",
        "root": "src/lib.rs",
        "side": "exec",
        "src": ":src-proc-macro2-1.0.107",
        "strip": "debuginfo",
        "version": "1.0.107",
    })),
    (GITCRATES_UNITS, "serde_derive-1.0.228:381df5e46e", ":git-serde-rs_serde-a866b336f14aa57a07f0d0be9f8762746e64ecb4", merged(_REGISTRY, DEBUG, {
        "cfgs": ["feature=\"default\""],
        "crate_hash": "381df5e46e",
        "crate_name": "serde_derive",
        "crate_type": "proc-macro",
        "deps": {
            "build_script_build": ":serde_derive-1.0.228_c37b4997b2",
            "proc_macro2": ":proc-macro2-1.0.107_86c3d727ab",
            "quote": ":quote-1.0.47_1f653f8a46",
            "syn": ":syn-2.0.119_bf346c012a",
        },
        "edition": MID_EDITION,
        "mode": "build",
        "pkg": "serde_derive",
        "root": "src/lib.rs",
        "side": "exec",
        "src": ":git-serde-rs_serde-a866b336f14aa57a07f0d0be9f8762746e64ecb4",
        "src_dir": "serde_derive",
        "version": "1.0.228",
    })),
    (GITCRATES_UNITS, "thiserror-2.0.12:1698eb18cd", ":git-dtolnay_thiserror-95a512669395f30cf9ae10343149726c0563ed76", merged(_REGISTRY, DEBUG, {
        "cfgs": ["feature=\"default\"", "feature=\"std\""],
        "crate_hash": "1698eb18cd",
        "crate_name": "thiserror",
        "crate_type": "rlib",
        "deps": {"build_script_build": ":thiserror-2.0.12_a7ba26e86f", "thiserror_impl": ":thiserror-impl-2.0.12_961498319c"},
        "edition": MID_EDITION,
        "mode": "build",
        "pkg": "thiserror",
        "root": "src/lib.rs",
        "side": "target",
        "src": ":git-dtolnay_thiserror-95a512669395f30cf9ae10343149726c0563ed76",
        "version": "2.0.12",
    })),
    (CRATES_UNITS, "zstd-safe-7.0.0:cf494dd824", ":src-zstd-safe-7.0.0", merged(_REGISTRY, DEBUG, {
        "build_script_name": "build_script_build",
        "cfgs": ["feature=\"std\""],
        "crate_hash": "cf494dd824",
        "crate_name": "zstd_safe",
        "crate_type": "bin",
        "deps": {"build_script_build": ":zstd-safe-7.0.0_ac8261526d"},
        "edition": OLD_EDITION,
        "link_deps": [":zstd-sys-2.0.9+zstd.1.5.5_e2cbfce9d7"],
        "mode": "run-custom-build",
        "overflow_checks": False,
        "pkg": "zstd-safe",
        "root": "build.rs",
        "side": "target",
        "src": ":src-zstd-safe-7.0.0",
        "version": "7.0.0",
    })),
    (CRATES_UNITS, "zstd-sys-2.0.9+zstd.1.5.5:6275130ba8", ":src-zstd-sys-2.0.9+zstd.1.5.5", merged(_REGISTRY, RELEASE, {
        "build_script_name": "build_script_build",
        "cfgs": ["feature=\"std\""],
        "crate_hash": "6275130ba8",
        "crate_name": "zstd_sys",
        "crate_type": "bin",
        "deps": {"build_script_build": ":zstd-sys-2.0.9+zstd.1.5.5_85c739feaf"},
        "edition": OLD_EDITION,
        "links": "zstd",
        "mode": "run-custom-build",
        "pkg": "zstd-sys",
        "root": "build.rs",
        "side": "target",
        "src": ":src-zstd-sys-2.0.9+zstd.1.5.5",
        "version": "2.0.9+zstd.1.5.5",
    })),
]

def registry_mismatch():
    out = []
    for units, uid, src, want in REGISTRY_WANT:
        out += unit_mismatch(uid, units, want, src = src)
    return out

# ---- made-up registry units: overrides, profile values and crate types at their edges, and refusals -------------------------------------------------------

def reg_unit(mode = "build", kind = "lib", crate_types = None, deps = [], profile = {}, links = None):
    """A registry unit of crate `z` 1.0.0 with a debug profile; `profile` replaces fields of it."""
    u = {
        "cfgs": ["feature=\"std\""],
        "crate": "z",
        "crate_root": "build.rs" if kind == "custom-build" else "src/lib.rs",
        "crate_types": crate_types if crate_types != None else (["bin"] if kind == "custom-build" else [kind]),
        "deps": deps,
        "edition": MID_EDITION,
        "mode": mode,
        "profile": merged({
            "codegen_backend": None,
            "codegen_units": None,
            "debug_assertions": True,
            "debuginfo": 2,
            "incremental": False,
            "lto": "false",
            "opt_level": "0",
            "overflow_checks": True,
            "panic": "unwind",
            "rpath": False,
            "split_debuginfo": None,
            "strip": {"deferred": "None"},
        }, profile),
        "side": "target",
        "source": "registry",
        "target_kind": [kind],
        "target_name": "build-script-build" if kind == "custom-build" else "z",
        "version": "1.0.0",
    }
    if links:
        u["links"] = links
    return u

# z's library, the run of its build script, the script's compile and a dependency d.
OVERRIDE_UNITS = {
    "d-1.0.0:aaaaaaaaa3": reg_unit(),
    "z-1.0.0:aaaaaaaaa1": reg_unit(deps = [["build_script_build", "z-1.0.0:aaaaaaaaa2"], ["d", "d-1.0.0:aaaaaaaaa3"]]),
    "z-1.0.0:aaaaaaaaa2": reg_unit("run-custom-build", "custom-build", deps = [["build_script_build", "z-1.0.0:aaaaaaaaa4"]]),
    "z-1.0.0:aaaaaaaaa4": reg_unit(kind = "custom-build"),
}

_OVERRIDE = {"cfgs": ["zstd_static"], "native_deps": ["//native:z"], "why": "the static library replaces the build script"}

def override_mismatch():
    """An override (third_party/buildrules/overrides.json, cli/src/buckgen.zig) whose `drop_build_script` dropped z's script: z's library loses the edge
    to the dropped run, gains the override's cfgs after its own and the native archives; the script's compile gets neither."""
    lib, got = attrs_of("z-1.0.0:aaaaaaaaa1", OVERRIDE_UNITS, src = ":src-z-1.0.0", override = _OVERRIDE, dropped = ["z-1.0.0:aaaaaaaaa2", "z-1.0.0:aaaaaaaaa4"])
    script, got2 = attrs_of("z-1.0.0:aaaaaaaaa4", OVERRIDE_UNITS, src = ":src-z-1.0.0", override = _OVERRIDE)
    out = []
    for what, a, refusals, keys, want in [
        ("library", lib, got, ["cfgs", "deps", "native_deps"], {"cfgs": ["feature=\"std\"", "zstd_static"], "deps": {"d": ":d-1.0.0_aaaaaaaaa3"}, "native_deps": ["//native:z"]}),
        ("script", script, got2, ["cfgs", "deps", "native_deps"], {"cfgs": ["feature=\"std\""]}),
    ]:
        out += attrs_mismatch(what, {k: a[k] for k in keys if a and k in a} if a else None, refusals, want)
    return out

# Each (profile fields, crate types, the attributes wanted of the unit): the values cargo's unit graph spells more than one way.
EDGE_CASES = [
    ({"strip": {"resolved": "Debuginfo"}}, None, {"strip": "debuginfo"}),
    ({"strip": {"resolved": {"Named": "Symbols"}}}, None, {"strip": "Symbols"}),
    ({"strip": {"resolved": "None"}}, None, {"strip": "(absent)"}),
    ({"strip": "none"}, None, {"strip": "(absent)"}),
    ({"strip": None}, None, {"strip": "(absent)"}),
    ({"panic": "abort", "codegen_units": 16}, None, {"codegen_units": "16", "panic": "abort"}),
    ({}, ["cdylib", "rlib"], {"crate_type": "rlib"}),
    ({}, ["lib"], {"crate_type": "rlib"}),
    ({}, ["proc-macro"], {"crate_type": "proc-macro"}),
]

def edge_mismatch():
    out = []
    for i, case in enumerate(EDGE_CASES):
        profile, cts, want = case
        units = {"z-1.0.0:aaaaaaaaa1": reg_unit(crate_types = cts, profile = profile)}
        a, got = attrs_of("z-1.0.0:aaaaaaaaa1", units, src = ":src-z-1.0.0")
        out += attrs_mismatch("edge case {}".format(i), {k: a.get(k, "(absent)") for k in want} if a else None, got, want)
    return out

# Each (a unit cargo_unit cannot build, what the refusal says).
REFUSED_CASES = [
    (reg_unit(profile = {"lto": "fat"}), "z-1.0.0:aaaaaaaaa1: lto=fat is not in v0"),
    (reg_unit(profile = {"codegen_backend": "cranelift"}), "z-1.0.0:aaaaaaaaa1: codegen_backend cranelift"),
    (reg_unit(profile = {"rpath": True}), "z-1.0.0:aaaaaaaaa1: rpath/incremental/split_debuginfo not supported"),
    (reg_unit(profile = {"incremental": True}), "z-1.0.0:aaaaaaaaa1: rpath/incremental/split_debuginfo not supported"),
    (reg_unit(profile = {"split_debuginfo": "packed"}), "z-1.0.0:aaaaaaaaa1: rpath/incremental/split_debuginfo not supported"),
    (reg_unit(profile = {"strip": "symbols"}), "z-1.0.0:aaaaaaaaa1: unrecognized strip value symbols"),
    (reg_unit(crate_types = ["cdylib"]), "z-1.0.0:aaaaaaaaa1: crate type cdylib not in v0"),
    (reg_unit(crate_types = []), "z-1.0.0:aaaaaaaaa1: no crate types"),
    (reg_unit(deps = [["d", "d-1.0.0:aaaaaaaaa3"], ["d", "d-1.0.0:aaaaaaaaa5"]]), "z: two dependencies named d"),
]

def refused_mismatch():
    """[] when each case of REFUSED_CASES is refused once, saying what it should, and gives no attributes."""
    out = []
    for u, want in REFUSED_CASES:
        units = {"d-1.0.0:aaaaaaaaa3": reg_unit(), "d-1.0.0:aaaaaaaaa5": reg_unit(), "z-1.0.0:aaaaaaaaa1": u}
        a, got = attrs_of("z-1.0.0:aaaaaaaaa1", units, src = ":src-z-1.0.0")
        if a != None or len(got) != 1 or want not in got[0]:
            out.append("want one refusal saying {!r} and no attributes; got {} and {}".format(want, got, a))
    return out
