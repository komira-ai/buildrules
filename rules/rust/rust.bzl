"""rust_library, rust_binary, rust_test.

Every compile runs the pinned rustc (`RUST_DEFAULT`, or the version a target platform selects: select.bzl) through `rustc_launch`, which
links through zig. A crate `C` compiled by target `T` produces `T/libC.rlib` (or `T/C` for a
binary); a library sits alone in its directory, the transitive closure reaches rustc as one
`-Ldependency=<dir>` per crate and direct dependencies as `--extern <crate>=<file>`.

Tests are part of the build: `gate_tests = [":x_test"]` (Buck2 reserves `tests`) makes the published artifact a copy taken
by an action whose inputs include every test's `.passed` marker, so the artifact cannot be
built unless its tests pass (the weld).

`rust_library` has a `[graph]` sub-target (rules/graph/README.md): the index of its `.rs` files and its `public.syms`, which does not wait for the tests.
"""

load("//rules:isa.bzl", "required_isa", "rustc_isa_flags", "test_exec_compatible_with")
load("//rules/graph:graph.bzl", "GRAPH_ATTRS", "graph_sub_targets")
load(":providers.bzl", "RustCrateInfo", "RustToolchainInfo", "RustTestInfo", "TestUnitInfo")
load(":select.bzl", "toolchain_for")
load(":test_run.bzl", "test_run")

_TOOLCHAIN = "toolchains//:rust"

# Perturbs every rustc/test action key without changing any output: a determinism probe
# re-executes everything on the farm (`-c buildrules.nonce=2`) with the remote cache enabled.
_NONCE = read_config("buildrules", "nonce", "")

def _crate_name(ctx):
    return ctx.attrs.crate_name or ctx.label.name.replace("-", "_")

def _compile(ctx, crate_type, out, test = False):
    tc = ctx.attrs.toolchain[RustToolchainInfo]
    name = _crate_name(ctx)
    cmd = cmd_args(tc.launcher, tc.sysroot, tc.zig, tc.cc_target, "--")
    cmd.add(
        "--crate-name",
        name,
        "--edition",
        ctx.attrs.edition,
        "--crate-type",
        crate_type,
        "-C",
        "metadata=" + name,
        "-C",
        "opt-level=2",
        "-C",
        "debuginfo=0",
        "-C",
        "codegen-units=1",
    )
    if test:
        cmd.add("--test")
    closure = {}
    for dep in ctx.attrs.deps:
        info = dep[RustCrateInfo]
        cmd.add("--extern", cmd_args(info.crate_name, info.lib, delimiter = "="))
        closure.update(info.closure)
    for lib in closure.values():
        cmd.add(cmd_args(lib, format = "-Ldependency={}", parent = 1))
    cmd.add(ctx.attrs.isa_flags)
    for f in ctx.attrs.rustc_flags:
        cmd.add(f)
    cmd.add("-o", out.as_output(), ctx.attrs.crate_root)
    cmd.add(cmd_args(hidden = [tc.version_ok, ctx.attrs.srcs, closure.values()]))
    ctx.actions.run(cmd, category = "rustc", identifier = ctx.label.name + (" test" if test else ""), env = {"BUILDRULES_NONCE": _NONCE})
    return closure

def _weld(ctx, raw, out, markers):
    """`out` is a copy of `raw` taken by an action that also reads every marker."""
    ctx.actions.run(
        cmd_args(ctx.attrs._check_exe[RunInfo], "copy", raw, out.as_output(), hidden = markers),
        category = "weld",
        identifier = ctx.label.name,
    )

def _markers(ctx):
    return [t[RustTestInfo].marker for t in ctx.attrs.gate_tests]

def _rust_library_impl(ctx):
    name = _crate_name(ctx)
    markers = _markers(ctx)
    final = ctx.actions.declare_output(ctx.label.name + "/lib" + name + ".rlib")
    raw = final if not markers else ctx.actions.declare_output(ctx.label.name + "_ungated/lib" + name + ".rlib")
    closure = _compile(ctx, "rlib", raw)
    if markers:
        _weld(ctx, raw, final, markers)
    closure[str(ctx.label)] = final

    # The `[graph]` indexes the Rust files among the sources, the crate root included, whether or not `srcs` lists it, and follows the `public.syms` of the dependencies.
    srcs = [f for f in [ctx.attrs.crate_root] + ctx.attrs.srcs if f.short_path.endswith(".rs")]
    return [
        DefaultInfo(default_output = final, sub_targets = graph_sub_targets(ctx, "rust", srcs, ctx.attrs.deps)),
        RustCrateInfo(crate_name = name, lib = final, closure = closure),
    ]

def _rust_binary_impl(ctx):
    markers = _markers(ctx)
    final = ctx.actions.declare_output(ctx.label.name)
    raw = final if not markers else ctx.actions.declare_output(ctx.label.name + "_ungated/" + ctx.label.name)
    _compile(ctx, "bin", raw)
    if markers:
        _weld(ctx, raw, final, markers)
    return [DefaultInfo(default_output = final), RunInfo(args = cmd_args(final))]

def _rust_test_impl(ctx):
    """Compiles the test binary; `test_run` (a target of its own, so it can ask for an ISA level) runs it."""
    exe = ctx.actions.declare_output(ctx.label.name + "_bin/" + _crate_name(ctx))
    _compile(ctx, "bin", exe, test = True)

    # The run is `check marker --capture` (test_run.bzl): `passed` is the marker, and the test's output is shown only if it failed.
    return [
        DefaultInfo(default_output = exe),
        TestUnitInfo(exe = exe, hidden = [], env = {"BUILDRULES_NONCE": _NONCE}, marker = ["--capture"]),
    ]

_COMMON = {
    "crate_name": attrs.option(attrs.string(), default = None),
    "crate_root": attrs.source(),
    "deps": attrs.list(attrs.dep(providers = [RustCrateInfo]), default = []),
    "edition": attrs.string(default = "2021"),
    # The target platform's ISA level as rustc flags, DEFAULT_X86_64_LEVEL's on a platform with none (rules/isa.bzl); the macros below set it.
    "isa_flags": attrs.list(attrs.string(), default = []),
    "rustc_flags": attrs.list(attrs.string(), default = []),
    "srcs": attrs.list(attrs.source()),
    "toolchain": attrs.exec_dep(default = _TOOLCHAIN, providers = [RustToolchainInfo]),
    "_check_exe": attrs.exec_dep(default = "buildrules//rules/check:check", providers = [RunInfo]),
}

_rust_library = rule(
    impl = _rust_library_impl,
    attrs = dict(_COMMON, gate_tests = attrs.list(attrs.dep(providers = [RustTestInfo]), default = []), **GRAPH_ATTRS),
)

_rust_binary = rule(
    impl = _rust_binary_impl,
    attrs = dict(_COMMON, gate_tests = attrs.list(attrs.dep(providers = [RustTestInfo]), default = [])),
)

_rust_test = rule(
    impl = _rust_test_impl,
    attrs = _COMMON,
)

def rust_library(rustc = None, **kwargs):
    """`rustc`: an exact Rust version of the toolchain table (None = the default); a `rust_version` platform overrides it."""
    _rust_library(toolchain = kwargs.pop("toolchain", toolchain_for(rustc)), isa_flags = rustc_isa_flags(), **kwargs)

def rust_binary(rustc = None, **kwargs):
    _rust_binary(toolchain = kwargs.pop("toolchain", toolchain_for(rustc)), isa_flags = rustc_isa_flags(), **kwargs)

def rust_test(name, rustc = None, **kwargs):
    """Two targets: `<name>__bin` compiles the test on the ISA-agnostic platform, `<name>` runs it on the platform of the target's ISA level."""
    _rust_test(
        name = name + "__bin",
        crate_name = kwargs.pop("crate_name", None) or name.replace("-", "_"),
        toolchain = kwargs.pop("toolchain", toolchain_for(rustc)),
        isa_flags = rustc_isa_flags(),
        visibility = ["PUBLIC"],
        **{k: v for k, v in kwargs.items() if k != "visibility"}
    )
    test_run(
        name = name,
        unit = ":" + name + "__bin",
        required_isa = required_isa(),
        exec_compatible_with = test_exec_compatible_with(),
        visibility = kwargs.get("visibility", []),
    )
