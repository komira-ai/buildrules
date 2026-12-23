"""The CPU every Mojo compile that emits machine code is given (rules/mojo/target_cpu.bzl, `mojo_cpu_args`), read off configured targets, not off the macro.

`mojo build` without `--target-cpu` compiles for the CPU of the worker that runs it, so one action key would hold different bytes on a farm with two x86-64 CPU
generations, and a binary built on the newer one could stop with SIGILL on the older. Every unit target of a program or a test (`bin_<n>`, `<test>__bin`,
`<test>__cov_bin`, `<test>__bc`) of two packages is configured for each platform below, and its `build_args` must start with that platform's CPU, given once:

  - a platform with an ISA level (`buildrules//platforms:linux_x86_64_v1`, `..._v3`, `..._v4`) gets its level's CPU;
  - a platform with none gets the fixed CPU of its OS and CPU, in either vocabulary (this package's constraint values, the prelude's, or both: ci/platforms):
    linux x86_64 `x86-64-v3`, macOS arm64 `apple-m1`, linux aarch64 `generic`; a platform that states neither gets linux x86_64's.

A library (`lib_ungated`, a `.mojoc` of `mopm precompile`) holds no machine code and is given no CPU. The packages must between them have a unit of each of the four
kinds and a library, so the check never holds over nothing, and the check refuses the bad compiles of REFUSED, each for its reason, so it cannot pass by accepting all.

`target_cpu_problems` is a part of ci/negative.bxl, which the public CI runs as a part of ci/completeness.bxl.
"""

load(":subdirs.bzl", "LINUX_AARCH64_PLATFORMS")
load("//rules:platforms.bzl", "LINUX_ARM64_SKIPPED")

# The packages read: one with a program and the bitcode of branch coverage, one with a graph per conda subdir.
PACKAGES = ["//examples/mojo/build_setting", "//examples/mojo/subdirs"]

_X86_64_V3 = ["--target-cpu", "x86-64-v3"]
_APPLE_M1 = ["--target-cpu", "apple-m1"]
_GENERIC = ["--target-cpu", "generic"]

# (target platform, the CPU flags its program and test compiles start with).
PLATFORMS = [
    ("buildrules//platforms:linux_x86_64", _X86_64_V3),
    ("//ci/platforms:prelude_linux_x86_64", _X86_64_V3),
    ("//ci/platforms:both_linux_x86_64", _X86_64_V3),
    ("//ci/platforms:neither", _X86_64_V3),
    ("buildrules//platforms:linux_x86_64_v1", ["--target-cpu", "x86-64"]),
    ("buildrules//platforms:linux_x86_64_v3", _X86_64_V3),
    ("buildrules//platforms:linux_x86_64_v4", ["--target-cpu", "x86-64-v4"]),
    ("buildrules//platforms:macos_aarch64", _APPLE_M1),
    ("//ci/platforms:prelude_macos_aarch64", _APPLE_M1),
    ("//ci/platforms:both_macos_aarch64", _APPLE_M1),
    ("buildrules//platforms:linux_aarch64", _GENERIC),
    ("//ci/platforms:prelude_linux_aarch64", _GENERIC),
    ("//ci/platforms:both_linux_aarch64", _GENERIC),
]

_FLAG = "--target-cpu"

def unit_kind(name):
    """What a unit target of the Mojo rules builds, by its name (rules/mojo/defs.bzl): `bin`, `test`, `cov`, `bc` (machine code or its bitcode), `lib` (a `.mojoc`),
    or None for a name of none of these."""
    if name.startswith("bin_"):
        return "bin"
    for suffix, kind in [("__cov_bin", "cov"), ("__bin", "test"), ("__bc", "bc")]:
        if name.endswith(suffix):
            return kind
    if name == "lib_ungated":
        return "lib"
    return None

def cpu_problems(who, kind, args, want):
    """Every way the `build_args` of a unit of `kind` are not `want` as the CPU: a list of strings. A machine-code unit starts with `want` and names a CPU once; a library
    names none."""
    count = len([a for a in args if a == _FLAG])
    if kind == "lib":
        return ["{}: a library is given the CPU flags {}: a `.mojoc` holds no machine code".format(who, args)] if count else []
    if args[:len(want)] != want:
        return ["{}: its compile is given {}, which does not start with {}: without it `mojo build` compiles for the CPU of the worker".format(who, args, want)]
    if count != 1:
        return ["{}: its compile names a CPU {} times: {}".format(who, count, args)]
    return []

def _units(ctx, package, platform):
    """(name, kind, configured node) of every unit target of `package` on `platform`; None when the package is incompatible with it."""
    out = []
    for t in ctx.uquery().eval(package + ":"):
        if not t.rule_type.endswith(":mojo_unit_rule"):
            continue
        node = ctx.configured_targets(t.label, target_platform = platform)
        if node == None:
            return None
        out.append((t.label.name, unit_kind(t.label.name), node))
    return out

# Compiles the check must refuse, each for its reason: (kind, `build_args`, the text of the problem). The first is what the rules gave every program and test
# on a platform with no ISA level before the default existed.
REFUSED = [
    ("test", [], "does not start with"),
    ("bin", ["-D", "X=1"], "does not start with"),
    ("cov", ["--target-cpu", "x86-64"], "does not start with"),
    ("bc", _X86_64_V3 + ["--target-cpu", "native"], "names a CPU 2 times"),
    ("lib", _X86_64_V3, "a `.mojoc` holds no machine code"),
]

def _refusal_problems():
    """Every bad compile of REFUSED that `cpu_problems` accepts, or refuses for another reason."""
    problems = []
    for kind, args, reason in REFUSED:
        got = cpu_problems("a {} unit".format(kind), kind, args, _X86_64_V3)
        if len(got) != 1 or reason not in got[0]:
            problems.append("the check gives {} for a {} unit given {}: expected one problem saying \"{}\"".format(got, kind, args, reason))
    return problems

def target_cpu_problems(ctx):
    """Every way a Mojo compile of a program or a test is not given the CPU of its platform: a list of strings, empty when all holds."""
    problems = _refusal_problems()
    for platform, want in PLATFORMS:
        seen = {}
        for package in PACKAGES:
            units = _units(ctx, package, platform)
            if units == None:
                if platform not in LINUX_AARCH64_PLATFORMS:
                    problems.append("{} on {}: incompatible with the platform, which only linux aarch64 is while the linux arm64 switch is off".format(package, platform))
                else:
                    ctx.output.print("{} on {}: {} (the CPU of its compiles is not checked)".format(package, platform, LINUX_ARM64_SKIPPED))
                continue
            for name, kind, node in units:
                who = "{}:{} on {}".format(package, name, platform)
                if kind == None:
                    problems.append("{}: a unit target whose name says neither a program, a test build nor a library".format(who))
                    continue
                seen[kind] = True
                problems += cpu_problems(who, kind, node.attrs_eager().build_args.value(), want)
        if seen and sorted(seen.keys()) != ["bc", "bin", "cov", "lib", "test"]:
            problems.append("{}: the packages have units of the kinds {} only: the check needs a program, a test, its coverage build, its bitcode and a library".format(platform, sorted(seen.keys())))
    return problems
