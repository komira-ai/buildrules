"""rust_library, rust_binary, rust_test.

Every compile runs the pinned rustc (`RUST_DEFAULT`, or the version a target platform selects: select.bzl) through `rustc_launch`, which
links through zig. A crate `C` compiled by target `T` produces `T/libC.rlib` (or `T/C` for a
binary); a library sits alone in its directory, the transitive closure reaches rustc as one
`-Ldependency=<dir>` per crate and direct dependencies as `--extern <crate>=<file>`.

Tests are part of the build: `gate_tests = [":x_test"]` (Buck2 reserves `tests`) makes the published artifact a copy taken
by an action whose inputs include every test's `.passed` marker, so the artifact cannot be
built unless its tests pass (the weld).

`rust_library` has a `[graph]` sub-target (rules/graph/README.md): the index of its `.rs` files and its `public.syms`, which does not wait for the tests.

A binary links against glibc (`target_libc = "gnu"`, the default: rustc's own triple, `x86_64-unknown-linux-gnu`, linked by zig for
`x86_64-linux-gnu.2.34`, which cannot link statically) or statically against musl (`target_libc = "musl"`): rustc compiles for
`<arch>-unknown-linux-musl`, `<arch>` the target platform's CPU (`x86_64`, or `aarch64` on a linux aarch64 platform), with the toolchain's
`musl_sysroot`, and zig links for `<arch>-linux-musl`. musl's C library in that link is zig's own (its crt1.o, libc.a and libunwind), and rustc
adds none of the self-contained objects of the musl standard library (`-C link-self-contained=no`): one C library, not two (docs/contract.md,
section 6, "The musl target"). The dependencies of a musl binary are configured with the constraint `buildrules//platforms:rust_libc_musl` (a transition on its `deps`),
and a library compiled in that configuration is compiled for the same triple, so a binary and its libraries never mix targets. A version whose row of
rules/rust/pins.bzl pins no musl standard library for the arch (`rust_std_musl`) refuses such a compile by name, at analysis.
"""

load("//rules:isa.bzl", "required_isa", "rustc_isa_flags", "test_exec_compatible_with")
load("//rules/core:platform.bzl", "by_os_cpu")
load("//rules/graph:graph.bzl", "GRAPH_ATTRS", "graph_sub_targets")
load(":pins.bzl", "musl_triple", "zig_musl_target")
load(":providers.bzl", "RustCrateInfo", "RustToolchainInfo", "RustTestInfo", "TestUnitInfo")
load(":select.bzl", "toolchain_for")
load(":test_run.bzl", "test_run")

_TOOLCHAIN = "toolchains//:rust"

# Perturbs every rustc/test action key without changing any output: a determinism probe
# re-executes everything on the farm (`-c buildrules.nonce=2`) with the remote cache enabled.
_NONCE = read_config("buildrules", "nonce", "")

# The C library a binary links against: `gnu` (glibc, dynamically) or `musl` (statically).
_LIBCS = ["gnu", "musl"]

# How a musl binary's link takes its C runtime: zig's musl alone. zig cc adds its own crt1.o and libc.a to a static musl link (with `-nostdlib` too), so
# rustc's self-contained crt*.o and libc.a, its default for a musl triple, would be a second C runtime in the same link, which lld refuses (duplicate
# `_start`): rules/rust/crt_static_test.zig links each way and holds it.
_MUSL_LINK = ["-C", "link-self-contained=no"]

def _musl_impl(platform, refs):
    val = refs.value[ConstraintValueInfo]
    constraints = dict(platform.configuration.constraints)
    constraints[val.setting.label] = val

    # A transition must be idempotent: applying it to its own output gives the same platform, so the tag is added once.
    tag = "+" + val.label.name
    label = platform.label if tag in platform.label else platform.label + tag
    return PlatformInfo(
        label = label,
        configuration = ConfigurationInfo(constraints = constraints, values = platform.configuration.values),
    )

# The configuration of a musl binary's dependencies: the target platform with `rust_libc_musl`, which `rust_library` reads.
_TO_MUSL = transition(impl = _musl_impl, refs = {"value": "buildrules//platforms:rust_libc_musl"})

def _crate_name(ctx):
    return ctx.attrs.crate_name or ctx.label.name.replace("-", "_")

def _target(ctx, crate_type):
    """What the compile is for: (sysroot, cc target, the rustc flags that choose the target, the ISA flags). For glibc that is the toolchain as it
    always was (no `--target`: rustc's own triple); for musl, the toolchain's musl sysroot and the triple of the target's arch, refused by name when the
    version pins no musl standard library for it."""
    tc = ctx.attrs.toolchain[RustToolchainInfo]
    if ctx.attrs.target_libc == "gnu":
        return tc.sysroot, tc.cc_target, [], ctx.attrs.isa_flags
    arch = ctx.attrs.target_arch
    if tc.musl_sysroot == None or arch not in tc.musl_arches:
        fail(("{}: target_libc = \"musl\" compiles for {}, and rustc {} has no musl standard library for {}: its row in rules/rust/pins.bzl has no " +
              "`rust_std_musl` for {} (it pins {}; a version pinned in buildrules-pins.toml pins none). Use a version of rules/rust/pins.bzl that pins it").format(
            ctx.label.raw_target(),
            musl_triple(arch),
            tc.version,
            arch,
            arch,
            ", ".join(tc.musl_arches) if tc.musl_arches else "none",
        ))
    # The launcher passes `-C linker-features=-lld` to rustc 1.90 and newer (rules/rust/rustc_launch.zig), which is stable for the glibc triple only:
    # for a musl triple rustc takes it under `-Z unstable-options` alone, so the compile says it (with RUSTC_BOOTSTRAP, `_compile`). The option keeps
    # rustc off its own rust-lld, which is what it does for a musl triple anyway.
    flags = ["--target", musl_triple(arch), "-Z", "unstable-options"]
    if crate_type == "bin":
        flags += _MUSL_LINK
    return tc.musl_sysroot, zig_musl_target(arch), flags, (ctx.attrs.arm_isa_flags if arch == "aarch64" else ctx.attrs.isa_flags)

def _compile(ctx, crate_type, out, test = False):
    tc = ctx.attrs.toolchain[RustToolchainInfo]
    name = _crate_name(ctx)
    sysroot, cc_target, target_flags, isa_flags = _target(ctx, crate_type)
    cmd = cmd_args(tc.launcher, sysroot, tc.zig, cc_target, "--")
    cmd.add(target_flags)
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
    cmd.add(isa_flags)
    for f in ctx.attrs.rustc_flags:
        cmd.add(f)
    cmd.add("-o", out.as_output(), ctx.attrs.crate_root)
    cmd.add(cmd_args(hidden = [tc.version_ok, ctx.attrs.srcs, closure.values()]))
    env = {"BUILDRULES_NONCE": _NONCE}
    if ctx.attrs.target_libc == "musl":
        # `-Z unstable-options` (`_target`) on the pinned stable rustc; BR_PASSTHROUGH is how a variable crosses the launcher's cleared environment.
        # It also lets a crate of a musl compile use `#![feature(...)]`, which the same crate compiled for glibc is refused.
        env.update({"BR_PASSTHROUGH": "RUSTC_BOOTSTRAP", "RUSTC_BOOTSTRAP": "1"})
    ctx.actions.run(cmd, category = "rustc", identifier = ctx.label.name + (" test" if test else ""), env = env)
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
    # The ISA flags (below) of a compile for an aarch64 triple (a musl compile on a linux aarch64 platform): an Arm level's flags, none on a platform with none.
    "arm_isa_flags": attrs.list(attrs.string(), default = []),
    "crate_name": attrs.option(attrs.string(), default = None),
    "crate_root": attrs.source(),
    "deps": attrs.list(attrs.dep(providers = [RustCrateInfo]), default = []),
    "edition": attrs.string(default = "2021"),
    # The target platform's ISA level as rustc flags, DEFAULT_X86_64_LEVEL's on a platform with none (rules/isa.bzl); the macros below set it.
    "isa_flags": attrs.list(attrs.string(), default = []),
    "rustc_flags": attrs.list(attrs.string(), default = []),
    "srcs": attrs.list(attrs.source()),
    # The target platform's CPU as the first part of a Rust triple (`x86_64`, `aarch64`): what a musl compile is for. A glibc compile does not read it.
    "target_arch": attrs.string(default = "x86_64"),
    # `gnu` or `musl` (see the module comment). A library takes it from its configuration (`rust_library`), a binary from its own argument.
    "target_libc": attrs.enum(_LIBCS, default = "gnu"),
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

# A musl binary: the same rule, with its dependencies configured for musl (`_TO_MUSL`), so each library is compiled for the binary's triple.
_rust_binary_musl = rule(
    impl = _rust_binary_impl,
    attrs = dict(
        _COMMON,
        deps = attrs.list(attrs.transition_dep(cfg = _TO_MUSL, providers = [RustCrateInfo]), default = []),
        gate_tests = attrs.list(attrs.dep(providers = [RustTestInfo]), default = []),
    ),
)

_rust_test = rule(
    impl = _rust_test_impl,
    attrs = _COMMON,
)

def _target_attrs():
    """The attributes of a library's or a binary's target that come from the target platform: the ISA flags of each arch and the arch."""
    return {
        "arm_isa_flags": rustc_isa_flags("aarch64"),
        "isa_flags": rustc_isa_flags(),
        "target_arch": by_os_cpu({"DEFAULT": "x86_64", "linux_aarch64": "aarch64"}),
    }

def rust_library(rustc = None, **kwargs):
    """`rustc`: an exact Rust version of the toolchain table (None = the default); a `rust_version` platform overrides it. The library is compiled
    for musl in the configuration of a musl binary's dependencies (`rust_libc_musl`), else for glibc."""
    _rust_library(
        toolchain = kwargs.pop("toolchain", toolchain_for(rustc)),
        target_libc = select({"DEFAULT": "gnu", "buildrules//platforms:rust_libc_is_musl": "musl"}),
        **dict(_target_attrs(), **kwargs)
    )

def rust_binary(rustc = None, target_libc = "gnu", **kwargs):
    """`target_libc`: `gnu` (the default: linked against glibc, dynamically) or `musl` (linked statically against musl, with every library it depends
    on compiled for the same triple; see the module comment)."""
    if target_libc not in _LIBCS:
        fail("rust_binary {}: target_libc is {}: it is one of {}".format(kwargs.get("name"), repr(target_libc), ", ".join(_LIBCS)))
    rule = _rust_binary_musl if target_libc == "musl" else _rust_binary
    rule(toolchain = kwargs.pop("toolchain", toolchain_for(rustc)), target_libc = target_libc, **dict(_target_attrs(), **kwargs))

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
