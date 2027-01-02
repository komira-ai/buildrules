"""Hermetic Mojo toolchain.

Every tool an action runs is an input of that action: a static busybox (shell
and file utilities), the zig distribution (C link driver, and the compiler for
`conda_unpack`), and the compiler closure unpacked from the pinned `.conda`.
Actions never search the worker's PATH.
"""

def _on_tool_exec(rule_fn, targeted = False, compiles = False):
    """`rule_fn`, run on the tool execution platform (rules/core/platform.bzl, `TOOL_EXEC`: linux x86_64 on a farm, the Mac itself in local mode on macOS arm64) unless the call
    says otherwise. `targeted`: the rule has a zig `target`, which defaults to the one that platform runs (`TOOL_TARGET`) and is not written when it is the attribute's own
    default. `compiles`: the rule compiles for its `target`, at the CPU of `zig_x86_64_cpu()` (rules/isa.bzl) when that is an x86_64 triple, unless the call names
    `x86_64_cpu` itself."""
    def call(**kwargs):
        if "exec_compatible_with" not in kwargs:
            kwargs["exec_compatible_with"] = TOOL_EXEC
        if targeted and "target" not in kwargs and TOOL_TARGET != _DEFAULT_TARGET:
            kwargs["target"] = TOOL_TARGET
        if compiles and "x86_64_cpu" not in kwargs:
            kwargs["x86_64_cpu"] = zig_x86_64_cpu()
        return rule_fn(**kwargs)
    return call

def _cpu_flags(ctx):
    """zig's `-mcpu` of the compile: `x86_64_cpu` for an x86_64 `target`, nothing for another architecture's (its baseline, as before) or when it is empty."""
    if ctx.attrs.x86_64_cpu and ctx.attrs.target.split("-")[0] == "x86_64":
        return [ctx.attrs.x86_64_cpu]
    return []

# The attribute of every rule that compiles for a zig `target`: the `-mcpu` flag of an x86_64 one (`_cpu_flags`). The macros give it `zig_x86_64_cpu()`,
# the target platform's x86-64 level or DEFAULT_X86_64_LEVEL's (rules/isa.bzl); a tool that must run on a CPU below that level names a lower level's flag.
_CPU_ATTR = {"x86_64_cpu": attrs.string(default = "")}

# The `target` attribute's default of every zig rule below.
_DEFAULT_TARGET = "x86_64-linux-musl"

# What a `zig_exe` was built for: zig's -target triple of the executable.
ZigExeInfo = provider(fields = {
    "target": provider_field(str),
    # The labels of the `zig_test` targets it waits for (`unit_tests`), sorted.
    "unit_tests": provider_field(list),
})
load("@buildrules//rules/core:test_runtime.bzl", "RUNNER_ENV", "data_map")
load(":checks.bzl", "check_c_lib_target", "check_exe_target", "check_exec_tool_name", "check_module_name", "check_optimize", "check_same_tests", "check_shards", "check_split", "check_target_triple", "check_unique_dep_names", "check_unique_imports", "test_filter", "zig_closure")
load("@buildrules//rules/core:platform.bzl", "TOOL_EXEC", "TOOL_TARGET")
load("@buildrules//rules:isa.bzl", "zig_x86_64_cpu")
load("@buildrules//rules/core:unpack.bzl", "UNPACK", "unpack_cmd")
load("@buildrules//rules/core:rerun.bzl", "RERUN_ATTRS", "rerun_env", "rerun_info")
load("@buildrules//rules/graph:graph.bzl", "GRAPH_ATTRS", "graph_sub_targets")

# What a `zig_test` runs, for the rule that runs the same test under coverage (rules/coverage/zig_cover.bzl): the same root, zig, target, data and tools.
ZigTestInfo = provider(fields = {
    # The tools, data and env of a driver test; empty for a test without them.
    "data_manifest": provider_field(typing.Any),
    "env": provider_field(dict),
    # The compile's inputs other than the manifests: what the root names.
    "hidden": provider_field(list),
    # What the target runs, by file: structs of name (unique among them), src (the root source file's path from the repository root), root (the
    # root the compile is given), filters (its `--test-filter`s; empty: every test), shards (how many actions its cases are spread over: its
    # `shards`, or 1) and passed (the files its actions write when they passed: one, or one per share of its `shards`). One struct, the whole test,
    # unless the target has a `split`.
    "parts": provider_field(list),
    # The root the compile of the whole test is given, the cases of `split` files that `src` imports included: the source file, or the argument
    # file naming the modules.
    "root": provider_field(typing.Any),
    "busybox": provider_field(typing.Any),
    # The paths, from the repository root, of the test's own source and of every file it is built from (its imports and its modules'), sorted.
    "sources": provider_field(list),
    "src": provider_field(str),
    "target": provider_field(str),
    "tools_manifest": provider_field(typing.Any),
    "zig": provider_field(typing.Any),
})

def busybox_sh(busybox, script, *args):
    """argv running `script` under the declared busybox shell.

    The script receives the busybox path as $1 so it can install applet links
    into a private directory and set PATH to that directory only.
    """
    return cmd_args(busybox, "sh", "-euc", script, "sh", busybox, *args)

_PRELUDE = """
BB="$1"; shift
case "$BB" in /*) ;; *) BB="$PWD/$BB" ;; esac
# Private scratch. A remote action has its working directory to itself; a
# local one runs in the checkout root next to every other local action, so
# it takes the per-action scratch directory buck2 names in BUCK_SCRATCH_PATH.
case "${BUCK_SCRATCH_PATH:-}" in
    "") T="$PWD/.buildrules_action" ;;
    /*) T="$BUCK_SCRATCH_PATH/buildrules" ;;
    *) T="$PWD/$BUCK_SCRATCH_PATH/buildrules" ;;
esac
"$BB" mkdir -p "$T/bin"
"$BB" --install -s "$T/bin"
PATH="$T/bin"; export PATH
"""

def _zig_dist_impl(ctx):
    out = ctx.actions.declare_output("zig", dir = True)

    # The archive holds one directory, `strip_prefix`, with the distribution in it: that directory is what is kept (`--strip-components` is its number of components).
    ctx.actions.run(
        unpack_cmd(
            ctx.label,
            ctx.attrs.unpack,
            ctx.attrs.archive[DefaultInfo].default_outputs[0],
            out,
            ctx.attrs.sha256,
            ctx.attrs.size_bytes,
            ctx.attrs.max_output,
            len(ctx.attrs.strip_prefix.split("/")),
            "tar.xz",
        ),
        category = "zig_unpack",
    )
    return [DefaultInfo(default_output = out)]

# A Zig distribution (`.tar.xz`) unpacked by the pinned `unpack` (rules/core/unpack.bzl), with the archive's `sha256` and `size_bytes` (the pin's) and the `max_output` it
# may decompress to. `strip_prefix` is the one directory the archive holds, as `a` or `a/b`; the distribution is that directory's content.
zig_dist_rule = rule(
    impl = _zig_dist_impl,
    attrs = {
        "archive": attrs.dep(),
        "max_output": attrs.int(),
        "sha256": attrs.string(),
        "size_bytes": attrs.int(),
        "strip_prefix": attrs.string(),
        "unpack": attrs.exec_dep(default = UNPACK, providers = [RunInfo]),
    },
)

# A Zig source file other Zig targets import by name: `@import("<name>")`
# in a `zig_exe` or `zig_test` that lists the target in `deps`. Zig refuses
# a relative `@import` of a file outside the importing file's directory, so a
# file shared by tools in two packages is passed to the compiler as a module
# of its own (`-M<name>=<root>`). A module may import other modules by name:
# its `deps` are `zig_module` targets, and a compile that imports it is given
# the whole closure, each module with the imports of its own `deps` only (as
# `zig build` wires `addImport`). `<module>[graph]` is the index of the module's own `.zig` files and its `public.syms`, which follows the `public.syms` of its `deps`
# (rules/graph/README.md).
ZigModuleInfo = provider(fields = {
    # The import name: the target's name.
    "name": provider_field(str),
    # The module's root source file.
    "root": provider_field(typing.Any),
    # What a compile importing the module takes as inputs: the files `root`
    # imports by a relative name, and the `.passed` output of each of the
    # module's `unit_tests`, so nothing imports the module unless its tests
    # passed. (The same of its `deps` are in `closure`.)
    "inputs": provider_field(list),
    # The `.passed` outputs among `inputs`: what the weld of a `zig_exe` waits
    # for, and its compile does not.
    "passed": provider_field(list),
    # The modules this one imports by name, as import names.
    "deps": provider_field(list),
    # The target's label, as a string (what two modules of one name are told
    # apart by).
    "label": provider_field(str),
    # The C libraries the module calls (`c_libs`): the ZigCLibInfo of each,
    # linked into every executable and test that imports the module.
    "links": provider_field(list),
    # Every module this one reaches through `deps`, direct ones first, each
    # once: structs of name, label, root, inputs, passed, deps (import names)
    # and links.
    "closure": provider_field(list),
})

# A static C library built by the pinned zig (`zig_c_library`), for a
# `zig_module` to link.
ZigCLibInfo = provider(fields = {
    # The static archive.
    "archive": provider_field(typing.Any),
    # The target's label, as a string (what a refusal names).
    "label": provider_field(str),
    # zig's -target triple the archive was compiled for.
    "target": provider_field(str),
})

def _zig_module_impl(ctx):
    check_module_name(ctx.label.raw_target(), ctx.label.name)
    passed = [t[DefaultInfo].default_outputs[0] for t in ctx.attrs.unit_tests]
    mods = [d[ZigModuleInfo] for d in ctx.attrs.deps]
    names = [m.name for m in mods]
    check_unique_imports(ctx.label.raw_target(), names)
    where = str(ctx.label.raw_target())

    # The `[graph]` indexes the module's own Zig files: its root and the files the root imports by a relative name.
    srcs = [f for f in [ctx.attrs.src] + ctx.attrs.imports if f.short_path.endswith(".zig")]
    return [
        DefaultInfo(default_output = ctx.attrs.src, other_outputs = passed, sub_targets = graph_sub_targets(ctx, "zig", srcs, ctx.attrs.deps)),
        ZigModuleInfo(
            name = ctx.label.name,
            root = ctx.attrs.src,
            inputs = ctx.attrs.imports + passed,
            passed = passed,
            deps = names,
            label = where,
            links = [lib[ZigCLibInfo] for lib in ctx.attrs.c_libs],
            closure = zig_closure(where, mods),
        ),
    ]

zig_module_rule = rule(
    impl = _zig_module_impl,
    attrs = dict({
        # `zig_c_library` targets whose functions `src` declares `extern`:
        # each is linked, with libc, into what imports the module.
        "c_libs": attrs.list(attrs.dep(providers = [ZigCLibInfo]), default = []),
        # `zig_module` targets `src` imports by name.
        "deps": attrs.list(attrs.dep(providers = [ZigModuleInfo]), default = []),
        # Files `src` imports by a relative name (beside it).
        "imports": attrs.list(attrs.source(), default = []),
        "src": attrs.source(),
        # `zig_test` targets of the module; every importer waits for them.
        "unit_tests": attrs.list(attrs.dep(), default = []),
    }, **GRAPH_ATTRS),
)

def _package_of(label):
    """The package of a target label string (`cell//a/b:name` -> `a/b`)."""
    return label.split("//", 1)[1].split(":", 1)[0]

def _stem(artifact):
    """The name of the Zig file `artifact` without its directory and its `.zig`."""
    return artifact.basename.removesuffix(".zig")

def _repo_path(package, artifact):
    return (package + "/" if package else "") + artifact.short_path

def _zig_sources(ctx):
    """The repository paths of the source files `ctx`'s zig test is built from: `src`, `imports`, the roots of its modules and the files
    those import. A build output (a module's `.passed`) is not a source."""
    package = ctx.label.package
    paths = [_repo_path(package, ctx.attrs.src)] + [_repo_path(package, i) for i in ctx.attrs.imports]
    for e in zig_closure(str(ctx.label.raw_target()), [d[ZigModuleInfo] for d in ctx.attrs.deps]):
        owner = _package_of(e.label)
        paths.append(_repo_path(owner, e.root))
        paths += [_repo_path(owner, i) for i in e.inputs if i.is_source]
    return sorted({p: True for p in paths if p.endswith(".zig")}.keys())

def _zig_root(ctx, ungated = False, src = None, name = None):
    """(root, passed). `root` is what the compile is given as its root: `src` (the target's own unless given); with `deps`, an argument
    file naming `src` as the root module and each module it may import (the
    `deps` and what they import, with the imports of each module declared
    before it, and the C libraries of the modules with libc; `@file` is
    zig's own argument file, read in place of the argument). Without `deps`
    the command line is the one it always was, so no existing action
    changes its key. Two deps of one import name (the
    same target twice, or two targets of one name) fail analysis rather
    than zig's compile.

    The compile waits for the tests of every module it imports. With `ungated` it does not: `passed` is then the `.passed` output of
    each, for the action that waits in its place (`_zig_exe_impl`); it is empty otherwise."""
    src = src or ctx.attrs.src
    if not ctx.attrs.deps:
        return src, []
    mods = [d[ZigModuleInfo] for d in ctx.attrs.deps]
    check_unique_dep_names(ctx.label.raw_target(), [(m.name, d.label.raw_target()) for d, m in zip(ctx.attrs.deps, mods)])
    closure = zig_closure(str(ctx.label.raw_target()), mods)
    args = [cmd_args("--dep", m.name) for m in mods]
    args.append(cmd_args(src, format = "-Mroot={}"))
    for e in closure:
        args += [cmd_args("--dep", n) for n in e.deps]
        args.append(cmd_args(e.root, format = "-M" + e.name + "={}"))
    # The C libraries of the modules, each once, and the libc they call
    # (zig's own, for the target): link inputs of the whole compile, wherever
    # the argument file names them.
    archives = {}
    for e in closure:
        for lib in e.links:
            check_c_lib_target(ctx.label.raw_target(), lib.label, lib.target, ctx.attrs.target)
            archives[lib.label] = lib.archive
    if archives:
        args.append("-lc")
        args += [archives[k] for k in sorted(archives.keys())]
    argfile, _ = ctx.actions.write((name or ctx.label.name) + ".zig_modules", cmd_args(args), allow_args = True)
    passed = [p for e in closure for p in e.passed] if ungated else []
    inputs = [i for e in closure for i in e.inputs if i not in passed]
    return cmd_args(argfile, format = "@{}", hidden = [src] + [e.root for e in closure] + inputs + archives.values()), passed

def _zig_optimize(ctx):
    check_optimize(ctx.label.raw_target(), ctx.attrs.optimize)
    return ctx.attrs.optimize

def _zig_exe_impl(ctx):
    bb = ctx.attrs.busybox[DefaultInfo].default_outputs[0]
    zig = ctx.attrs.zig[DefaultInfo].default_outputs[0]
    # The compile waits for no test. Where there are tests (its own `unit_tests`, and those of the modules it imports), what it writes is
    # `<name>[ungated]`, and the executable is a copy of that file by an action that has each `.passed` as an input: it exists only if they
    # all passed, and its bytes are those of the one compile. With no test to wait for, the two are the one file the compile writes.
    root, passed = _zig_root(ctx, ungated = True)
    passed = passed + [t[DefaultInfo].default_outputs[0] for t in ctx.attrs.unit_tests]
    out = ctx.actions.declare_output(ctx.label.name)
    raw = ctx.actions.declare_output(ctx.label.name + "_ungated/" + ctx.label.name) if passed else out
    script = _PRELUDE + """
ZIG_GLOBAL_CACHE_DIR="$T/zig-global"; ZIG_LOCAL_CACHE_DIR="$T/zig-local"; HOME="$T/home"
export ZIG_GLOBAL_CACHE_DIR ZIG_LOCAL_CACHE_DIR HOME
"$1/zig" build-exe -OReleaseSafe -target TARGET -fstrip "$2" "-femit-bin=$3"
rm -rf "$T"
"""
    # The target, its CPU, the optimization mode and the strip flag are written into the script.
    check_target_triple(ctx.label, ctx.attrs.target)
    script = script.replace("-OReleaseSafe -target TARGET -fstrip ", "-O{} -target {} {} ".format(_zig_optimize(ctx), " ".join([ctx.attrs.target] + _cpu_flags(ctx)), "-fstrip" if ctx.attrs.strip else "-fno-strip"))
    cmd = busybox_sh(bb, script, zig, root, raw.as_output())
    if ctx.attrs.imports:
        # Files `src` imports by a relative name: inputs at their paths, so
        # beside it, and not on the command line.
        cmd = cmd_args(cmd, hidden = ctx.attrs.imports)
    ctx.actions.run(
        cmd,
        category = "zig_build_exe",
    )
    if passed:
        ctx.actions.run(
            cmd_args(bb, "cp", raw, out.as_output(), hidden = passed),
            category = "zig_weld",
        )
    ungated = [DefaultInfo(default_output = raw), RunInfo(args = cmd_args(raw))]
    return [DefaultInfo(default_output = out, sub_targets = {"ungated": ungated}), RunInfo(args = cmd_args(out)), ZigExeInfo(target = ctx.attrs.target, unit_tests = sorted([str(t.label.raw_target()) for t in ctx.attrs.unit_tests]))]

# An executable. It exists only if its `unit_tests`, and those of every module it imports, passed. `<name>[ungated]` is the same bytes before
# the tests: the compile alone, for a build of a commit whose tests another job has run (the release's, RELEASING.md).
zig_exe_rule = rule(
    impl = _zig_exe_impl,
    attrs = {
        "busybox": attrs.dep(default = "buildrules//rules/pins:busybox"),
        # `zig_module` targets `src` imports by name.
        "deps": attrs.list(attrs.dep(providers = [ZigModuleInfo]), default = []),
        "imports": attrs.list(attrs.source(), default = []),
        # zig's -O: the optimization mode.
        "optimize": attrs.string(default = "ReleaseSafe"),
        "src": attrs.source(),
        # Strip symbols and debug information from the executable.
        "strip": attrs.bool(default = True),
        # zig's -target: what the executable runs on (it is built on the
        # linux execution platform whatever this says).
        "target": attrs.string(default = _DEFAULT_TARGET),
        # `zig_test` targets the executable waits for.
        "unit_tests": attrs.list(attrs.dep(), default = []),
        "zig": attrs.dep(default = "buildrules//rules/pins:zig"),
    } | _CPU_ATTR,
)

# Variables a driver test's action sets itself (tools/mojo/tools/zig_launch.zig).
_ZIG_TEST_OWN_ENV = ["XDG_CACHE_HOME", "ZIG_GLOBAL_CACHE_DIR", "ZIG_LOCAL_CACHE_DIR", "BUILDRULES_TEST_WORK"]

def _zig_test_impl(ctx):
    bb = ctx.attrs.busybox[DefaultInfo].default_outputs[0]
    zig = ctx.attrs.zig[DefaultInfo].default_outputs[0]
    # A test that runs tools (`env_tools`) is also a validation: a target
    # that hands a tool out lists the test that runs it (`kcov_tool`'s
    # `cases`), as the test cannot be an input of the tool it runs. Its
    # result is then a validation result; a test without tools writes
    # `passed`, as it always did.
    validation = bool(ctx.attrs.env_tools or ctx.attrs.exec_tools)
    stamp = '{"version": 1, "data": {"status": "success", "message": "zig test passed"}}\n' if validation else "passed\n"
    check_target_triple(ctx.label, ctx.attrs.target)
    # The launcher (tools/zig_launch.zig; no shell) gives the tests the busybox
    # applets as their PATH and a HOME, TMPDIR and caches of their own inside
    # the action's scratch directory, runs `zig test`, and writes the stamp
    # when it passed. `-O<mode>` is left out for `Debug`, zig's own default.
    manifests = []
    # The pinned tools a test runs, as environment variables naming their
    # paths.
    env = {name: dep[DefaultInfo].default_outputs[0] for name, dep in ctx.attrs.env_tools.items()}
    env.update(rerun_env(ctx))
    hidden = list(ctx.attrs.imports)
    root, _ = _zig_root(ctx)
    data_manifest = None
    tools_manifest = None
    driver_hidden = []
    if ctx.attrs.exec_tools or ctx.attrs.data:
        # A driver test: built tools by absolute path, fixtures in a writable
        # directory (BUILDRULES_TEST_WORK). Both come from manifests the launcher
        # reads, so a test without them is not a driver.
        where = str(ctx.label.raw_target())
        for name in ctx.attrs.exec_tools:
            check_exec_tool_name(where, name, RUNNER_ENV + _ZIG_TEST_OWN_ENV + list(ctx.attrs.env_tools.keys()))
        srcs = data_map(ctx, where, ctx.attrs.data)
        tools = {name: dep[DefaultInfo].default_outputs[0] for name, dep in ctx.attrs.exec_tools.items()}
        data_manifest, _ = ctx.actions.write(ctx.label.name + ".data", [cmd_args(d, a, delimiter = "\t") for d, a in sorted(srcs.items())], allow_args = True)
        tools_manifest, _ = ctx.actions.write(ctx.label.name + ".tools", [cmd_args(n, t, delimiter = "\t") for n, t in sorted(tools.items())], allow_args = True)
        manifests = ["--data", data_manifest, "--tools", tools_manifest]
        driver_hidden = srcs.values() + tools.values()
        hidden += driver_hidden
    optimize = [] if _zig_optimize(ctx) == "Debug" else ["-O" + ctx.attrs.optimize]

    def run_part(part, passed, identifier, shard = []):
        ctx.actions.run(
            cmd_args(
                ctx.attrs._launcher[RunInfo],
                "test",
                "--busybox",
                bb,
                "--zig",
                zig,
                "--out",
                passed.as_output(),
                "--stamp",
                stamp,
                manifests,
                "--",
                "test",
                optimize,
                "-target",
                ctx.attrs.target,
                _cpu_flags(ctx),
                [["--test-filter", f] for f in part.filters],
                shard,
                part.root,
                hidden = hidden,
            ),
            category = "zig_test",
            identifier = identifier,
            env = env,
        )

    src_path = _repo_path(ctx.label.package, ctx.attrs.src)
    if ctx.attrs.split or ctx.attrs.shards:
        # One action per file, or per share of its cases, all at once. The target's output is the directory of their stamps, which Buck2 makes itself: it exists only if they
        # all passed, and no action of its own waits for a worker between this test and what is built behind it.
        check_split(ctx.label.raw_target(), ctx.attrs.src.short_path, [i.short_path for i in ctx.attrs.imports], [f.short_path for f in ctx.attrs.split], sorted(ctx.attrs.env_tools.keys() + ctx.attrs.exec_tools.keys()))
        check_shards(ctx.label.raw_target(), ctx.attrs.src.short_path, [f.short_path for f in ctx.attrs.split], ctx.attrs.shards)
        parts = []
        for f in [ctx.attrs.src] + ctx.attrs.split:
            name = "{}.{}".format(ctx.label.name, _stem(f))
            part_root = root if f == ctx.attrs.src else _zig_root(ctx, src = f, name = name)[0]
            shards = ctx.attrs.shards.get(f.short_path, 1)
            names = [name] if shards == 1 else ["{}.{}of{}".format(name, k + 1, shards) for k in range(shards)]
            stamps = [ctx.actions.declare_output("parts/" + n + ".passed") for n in names]
            parts.append(struct(name = name, src = _repo_path(ctx.label.package, f), root = part_root, filters = [test_filter(f.short_path)], shards = shards, passed = stamps))
            for k in range(shards):
                # zig's own runner takes no share of the cases; the coverage runner does, and zig starts a test program with arguments only so.
                shard = [] if shards == 1 else ["--test-runner", ctx.attrs._runner, "--test-cmd-bin", "--test-cmd", "--shard={}/{}".format(k + 1, shards)]
                run_part(parts[-1], stamps[k], names[k], shard)
        out = ctx.actions.copied_dir(ctx.label.name + ".passed", {s.basename: s for p in parts for s in p.passed})
    else:
        out = ctx.actions.declare_output(ctx.label.name + (".json" if validation else ".passed"))
        parts = [struct(name = ctx.label.name, src = src_path, root = root, filters = [], shards = 1, passed = [out])]
        run_part(parts[0], out, None)
    info = ZigTestInfo(
        busybox = bb,
        data_manifest = data_manifest,
        env = env,
        hidden = hidden,
        parts = parts,
        root = root,
        sources = _zig_sources(ctx),
        src = src_path,
        target = ctx.attrs.target,
        tools_manifest = tools_manifest,
        zig = zig,
    )
    if validation:
        return [
            DefaultInfo(default_output = out),
            ValidationInfo(validations = [ValidationSpec(name = ctx.label.name, validation_result = out)]),
            rerun_info(ctx),
            info,
        ]
    return [DefaultInfo(default_output = out), rerun_info(ctx), info]

# `zig test` of `src` (and the `test` blocks of the files it imports, the
# `imports`), run as a build action, or one or more per file with a `split`: the
# target exists only if every test passed. A `zig_exe` names it in
# `unit_tests` to be built behind it. A test that runs tools
# names them in `env_tools`; it is then also a validation,
# which a target that hands a tool out lists (`kcov_tool`'s `cases`), as it
# cannot be an input of the executable it runs. It can still be in the
# `unit_tests` of an executable it does not run (cov_zig's unit tests run a
# stand-in zig and debug_relocate).
zig_test_rule = rule(
    impl = _zig_test_impl,
    attrs = {
        "busybox": attrs.dep(default = "buildrules//rules/pins:busybox"),
        # `zig_module` targets `src` imports by name.
        "deps": attrs.list(attrs.dep(providers = [ZigModuleInfo]), default = []),
        # name -> a tool the tests run (its default output), in the
        # environment as its path. Configured for the execution platform like
        # the target that hands it out, so the same bytes. It may be a
        # directory of executables: the pinned zig
        # (buildrules//rules/pins:zig) is the directory holding `zig`.
        "env_tools": attrs.dict(attrs.string(), attrs.exec_dep(), default = {}),
        # Files a driver test reads and writes, copied into the writable
        # directory BUILDRULES_TEST_WORK: a list of sources (files or directories,
        # each at its path from the cell root) or {destination: source}.
        "data": attrs.one_of(attrs.list(attrs.source(allow_directory = True)), attrs.dict(attrs.string(), attrs.source(allow_directory = True)), default = []),
        # name -> a built tool the tests run, in the environment as its
        # ABSOLUTE path (env_tools' paths are relative to the action's
        # directory). Like env_tools, it makes the test a validation.
        "exec_tools": attrs.dict(attrs.string(), attrs.exec_dep(), default = {}),
        "imports": attrs.list(attrs.source(), default = []),
        # zig's -O: the optimization mode the tests are built with. `Debug`
        # is zig's own default (no flag is passed).
        "optimize": attrs.string(default = "Debug"),
        # {file: n}, the file `src` or one of `split`: its cases are spread over n actions, the k-th running every n-th case from the k-th on. For a
        # file whose cases take long one after another. An action with no case (n is more than the file has) fails.
        "shards": attrs.dict(attrs.string(), attrs.int(), default = {}),
        # Test files among the `imports`, beside `src`, that are each compiled as a root of their own and run in an action of their own, all at once,
        # beside the one that runs the cases of `src`: the target's output is the directory of their stamps, and it is there only if every action passed. Each action
        # runs the named cases of its own file alone, so a case runs once however many files import its own. A case in a file that is neither `src` nor
        # named here is not run. Not for a test that runs tools. zig 0.15 (its names of the tests).
        "split": attrs.list(attrs.source(), default = []),
        "_runner": attrs.source(default = "buildrules//rules/coverage:zig_cov_runner.zig"),
        "src": attrs.source(),
        # zig's -target. The tests run as part of the action, so it must be a
        # target the execution platform runs (the default, or another libc
        # of its cpu).
        "target": attrs.string(default = _DEFAULT_TARGET),
        "zig": attrs.dep(default = "buildrules//rules/pins:zig"),
        # The runner of the action (tools/zig_launch.zig), built by the
        # pinned zig directly: no test needs a shell to run.
        "_launcher": attrs.exec_dep(default = "buildrules//rules/zig:zig_launch"),
    } | RERUN_ATTRS | _CPU_ATTR,
)

def _zig_bootstrap_exe_impl(ctx):
    zig = ctx.attrs.zig[DefaultInfo].default_outputs[0]
    check_target_triple(ctx.label, ctx.attrs.target)
    # No script, no busybox: zig is run as the action's executable. Its caches
    # are directories of the action's working directory (as zig_cc_launcher's).
    env = {"ZIG_GLOBAL_CACHE_DIR": ".zig-cache/global", "ZIG_LOCAL_CACHE_DIR": ".zig-cache/local"}
    zig_exe = cmd_args(zig, "/zig", delimiter = "")
    inputs = [ctx.attrs.src] + ([ctx.attrs.test_src] if ctx.attrs.test_src else []) + ctx.attrs.imports
    passed = [t[DefaultInfo].default_outputs[0] for t in ctx.attrs.unit_tests]
    # `zig test` runs the tests of `test_src` and, given -femit-bin, leaves the
    # test executable behind: the output exists only if every test passed.
    # (Without a `test_src` the tests are the `unit_tests`: `zig_test` targets.)
    tested = []
    if ctx.attrs.test_src:
        tested = [ctx.actions.declare_output(ctx.label.name + ".tested")]
        ctx.actions.run(
            cmd_args(zig_exe, "test", "-target", ctx.attrs.target, _cpu_flags(ctx), ctx.attrs.test_src, cmd_args(tested[0].as_output(), format = "-femit-bin={}"), hidden = inputs),
            env = env,
            category = "zig_bootstrap_test",
        )
    out = ctx.actions.declare_output(ctx.label.name)
    ctx.actions.run(
        cmd_args(zig_exe, "build-exe", "-OReleaseSafe", "-target", ctx.attrs.target, _cpu_flags(ctx), "-fstrip", ctx.attrs.src, cmd_args(out.as_output(), format = "-femit-bin={}"), hidden = tested + passed + inputs),
        env = env,
        category = "zig_bootstrap_exe",
    )
    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out))]

# An executable built by the pinned zig with no shell and no busybox, behind
# the unit tests in `test_src` (which imports `src`): the launchers of the
# other rules are built this way, so those rules need no shell either. Built
# `-OReleaseSafe -fstrip` like `zig_exe`. A program built for another system
# than the one it is built on (`macos_applets`) has no `test_src` (`zig test`
# would run the tests on the system it is built for) and waits for `unit_tests`
# instead, `zig_test` targets that run on this one.
zig_bootstrap_exe_rule = rule(
    impl = _zig_bootstrap_exe_impl,
    attrs = {
        "imports": attrs.list(attrs.source(), default = []),
        "src": attrs.source(),
        "target": attrs.string(default = _DEFAULT_TARGET),
        "test_src": attrs.option(attrs.source(), default = None),
        "unit_tests": attrs.list(attrs.dep(), default = []),
        "zig": attrs.dep(default = "buildrules//rules/pins:zig"),
    } | _CPU_ATTR,
)

def _zig_c_library_impl(ctx):
    zig = ctx.attrs.zig[DefaultInfo].default_outputs[0]
    check_target_triple(ctx.label, ctx.attrs.target)
    out = ctx.actions.declare_output("lib" + ctx.label.name + ".a")
    # No script: zig is run as the action's executable, its caches in the
    # action's working directory (as zig_bootstrap_exe's). -lc gives the C
    # sources zig's libc headers for the target; nothing of libc goes into
    # the archive. -fstrip keeps the action's directory out of the objects.
    env = {"ZIG_GLOBAL_CACHE_DIR": ".zig-cache/global", "ZIG_LOCAL_CACHE_DIR": ".zig-cache/local"}
    cmd = cmd_args(
        cmd_args(zig, "/zig", delimiter = ""),
        "build-lib",
        "-static",
        "-O" + _zig_optimize(ctx),
        "-target",
        ctx.attrs.target,
        _cpu_flags(ctx),
        "-fstrip",
        "-lc",
        "--name",
        ctx.label.name,
        [cmd_args(d, format = "-I{}") for d in ctx.attrs.include_dirs],
        "-cflags",
        ctx.attrs.cflags,
        "--",
        ctx.attrs.srcs,
        cmd_args(out.as_output(), format = "-femit-bin={}"),
    )
    ctx.actions.run(cmd, env = env, category = "zig_c_library")
    return [
        DefaultInfo(default_output = out),
        ZigCLibInfo(archive = out, label = str(ctx.label.raw_target()), target = ctx.attrs.target),
    ]

# A static C library compiled by the pinned zig (`zig build-lib -static`),
# with no other C toolchain: the C sources of a `zig_module`'s `c_libs`. Its
# `target` must be the one of every zig_exe and zig_test that links it (they
# refuse another).
zig_c_library_rule = rule(
    impl = _zig_c_library_impl,
    attrs = {
        # Flags of every C compile, after zig's own (warnings off by default:
        # the sources are upstream code, built as upstream builds them).
        "cflags": attrs.list(attrs.string(), default = ["-w"]),
        # Directories the sources include from (-I), in this order.
        "include_dirs": attrs.list(attrs.source(allow_directory = True), default = []),
        # zig's -O for the C sources. ReleaseSafe and Debug would compile
        # them with zig's undefined-behaviour checks, whose runtime a static
        # archive does not carry.
        "optimize": attrs.string(default = "ReleaseFast"),
        # The C sources, compiled in this order.
        "srcs": attrs.list(attrs.source()),
        "target": attrs.string(default = _DEFAULT_TARGET),
        "zig": attrs.dep(default = "buildrules//rules/pins:zig"),
    } | _CPU_ATTR,
)

def _zig_shared_library_impl(ctx):
    zig = ctx.attrs.zig[DefaultInfo].default_outputs[0]
    check_target_triple(ctx.label, ctx.attrs.target)
    # No script, no busybox: zig is run as the action's executable, its caches directories of the action's working directory, named by
    # flags (no environment).
    out = ctx.actions.declare_output(ctx.attrs.soname)
    # The name a program records for the library: the ELF soname, or the Mach-O install name (found through the program's rpath).
    name_flag = ["-install_name", "@rpath/" + ctx.attrs.soname] if "-macos" in ctx.attrs.target else ["-fsoname=" + ctx.attrs.soname]
    passed = [t[DefaultInfo].default_outputs[0] for t in ctx.attrs.unit_tests]
    # Not ungated: the compile itself waits for the tests of the modules it imports (their `.passed` are hidden inputs of `root`), and for its own
    # `unit_tests` through `passed`.
    root, _ = _zig_root(ctx)
    ctx.actions.run(
        cmd_args(
            cmd_args(zig, "/zig", delimiter = ""),
            "build-lib",
            "--global-cache-dir",
            ".zig-cache/global",
            "--cache-dir",
            ".zig-cache/local",
            "-dynamic",
            "-lc",
            "-O" + _zig_optimize(ctx),
            "-target",
            ctx.attrs.target,
            _cpu_flags(ctx),
            "-fstrip",
            name_flag,
            root,
            cmd_args(out.as_output(), format = "-femit-bin={}"),
            hidden = ctx.attrs.imports + passed,
        ),
        category = "zig_shared_library",
    )
    return [DefaultInfo(default_output = out)]

# A shared library of a Zig source and the files it imports by a relative name: the functions `src` exports (`export fn`) are its symbols. It
# links libc (for the allocator and threads of a library loaded into a C program), is stripped, and is named `soname` (the file, and the ELF
# soname or the Mach-O install name `@rpath/<soname>`). `deps` are the `zig_module` targets it imports by
# name. Built behind `unit_tests`, like `zig_exe`. The tests of the library's C interface that load it are not among them (they need it
# built); they are targets of their own.
zig_shared_library_rule = rule(
    impl = _zig_shared_library_impl,
    attrs = {
        # `zig_module` targets `src` imports by name.
        "deps": attrs.list(attrs.dep(providers = [ZigModuleInfo]), default = []),
        "imports": attrs.list(attrs.source(), default = []),
        "optimize": attrs.string(default = "ReleaseSafe"),
        "soname": attrs.string(),
        "src": attrs.source(),
        # zig's -target: the glibc floor of the native libraries of the repository (rules/cxx `c_shared`), or `aarch64-macos`.
        "target": attrs.string(default = "x86_64-linux-gnu.2.34"),
        "unit_tests": attrs.list(attrs.dep(), default = []),
        "zig": attrs.dep(default = "buildrules//rules/pins:zig_next"),
    } | _CPU_ATTR,
)

def _conda_libs_impl(ctx):
    tool = ctx.attrs.unpacker[DefaultInfo].default_outputs[0]
    out = ctx.actions.declare_output("libs", dir = True)
    libs = []
    for member, package in sorted(ctx.attrs.libs.items()):
        libs.extend(["--lib", package[DefaultInfo].default_outputs[0], member])
    ctx.actions.run(
        cmd_args(tool, "--only-libs", out.as_output(), libs),
        category = "conda_unpack",
    )
    return [DefaultInfo(default_output = out)]

# Shared libraries taken out of pinned conda packages, for a tool that is not
# the Mojo compiler: `<out>/lib/<name>`, each a regular file (a library's
# SONAME link is resolved to the bytes it names).
conda_libs_rule = rule(
    impl = _conda_libs_impl,
    attrs = {
        # member path under lib/ -> the pinned package it is taken from.
        "libs": attrs.dict(attrs.string(), attrs.dep()),
        "unpacker": attrs.dep(),
    },
)


conda_libs = _on_tool_exec(conda_libs_rule)

# The distribution is unpacked on the tool execution platform: the pinned `unpack` of that platform runs it (rules/pins/BUCK, `:unpack`).
zig_dist = _on_tool_exec(zig_dist_rule)

zig_bootstrap_exe = _on_tool_exec(zig_bootstrap_exe_rule, targeted = True, compiles = True)
zig_exe = _on_tool_exec(zig_exe_rule, targeted = True, compiles = True)
zig_test = _on_tool_exec(zig_test_rule, targeted = True, compiles = True)
zig_module = zig_module_rule
zig_c_library = _on_tool_exec(zig_c_library_rule, targeted = True, compiles = True)
zig_shared_library = _on_tool_exec(zig_shared_library_rule, compiles = True)

def _zig_exe_target_test_impl(ctx):
    got = ctx.attrs.exe[ZigExeInfo].target
    check_exe_target(ctx.label.raw_target(), ctx.attrs.exe.label.raw_target(), got, ctx.attrs.expect)
    want_tests = ctx.attrs.same_tests_as[ZigExeInfo].unit_tests
    got_tests = ctx.attrs.exe[ZigExeInfo].unit_tests
    check_same_tests(ctx.label.raw_target(), ctx.attrs.exe.label.raw_target(), got_tests, ctx.attrs.same_tests_as.label.raw_target(), want_tests)
    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".passed", "{} is built for {}\n".format(ctx.attrs.exe.label.raw_target(), got)))]

# An analysis test: green only if `exe` (a `zig_exe`) is built for the zig target triple `expect`. It builds nothing but a marker, so it is
# cheap; the executable's own bytes are checked by a `zig_test` that reads its file header (cli/header_test.zig).
# `same_tests_as` is required: it is also green only if `exe` waits for exactly the `unit_tests` of that executable (and that it has some), so a cross-built
# copy of a program cannot ship with fewer tests than the program that is tested. A test that does not say which program it copies does not load.
zig_exe_target_test = rule(
    impl = _zig_exe_target_test_impl,
    attrs = {
        "exe": attrs.dep(providers = [ZigExeInfo]),
        "expect": attrs.string(),
        # An executable whose `unit_tests` must be exactly those of this one (the same program for another target: the same tests gate it), and not none.
        # Required: with no default, a test that leaves it out is a load error and not a test that checks less.
        "same_tests_as": attrs.dep(providers = [ZigExeInfo]),
    },
)
