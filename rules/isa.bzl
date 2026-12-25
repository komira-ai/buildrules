"""ISA levels: one table, every compiler's flags, and the selects that use it.

A target platform picks an instruction-set level with the `isa_level` constraint (platforms/BUCK builds one platform
per level: `buildrules//platforms:linux_x86_64_v3`). The level is in the Buck2 configuration, so a v1 and a v3 build
have different output paths and different action keys, and it is in the compilers' argv, so they differ again.

`ISA_LEVELS` is the ONE table behind rustc, zig cc and Mojo. A level never passes `native`: a farm matches a request
"at least, within the family" (a v3 test runs on a v3 or v4 worker, x86 never serves Arm), and code tuned to the
build host would be cached under a lower level's key.

Compile actions never ask for a level: they run on the ISA-agnostic execution platform (`ISA=x86-64`), because a
compiler emits v3 code on any worker. TEST actions of a target at level vN (N >= 2) run on the execution platform
of that level (`ISA=x86-64-vN`), chosen by `exec_compatible_with = test_exec_compatible_with()`; the farm then schedules them on a
worker that reports at least that level. x86-64-v1 is the baseline every x86-64 worker has, so it needs no platform of its own.

A platform with no level compiles x86-64 code for ONE level, `DEFAULT_X86_64_LEVEL`, in every language: rustc (`rustc_isa_flags`), `zig cc` of the
cxx toolchain (`zig_cpu`), the Zig rules (`zig_x86_64_cpu`) and Mojo (`MOJO_DEFAULT_CPU`, read by rules/mojo/target_cpu.bzl, `mojo_cpu_args`). Each takes
its spelling from that level's row of `ISA_LEVELS`, so raising the level is the one change of that constant, and every Rust, Zig, C and Mojo action key
of such a platform changes with it. For Mojo the CPU is required, not only chosen: `mojo build` without `--target-cpu` compiles for the CPU of the worker
that runs it, so one action key would hold different bytes on different workers, and a binary built on a worker with AVX-512 could stop with SIGILL on
one without. macOS arm64 and linux aarch64 keep their own CPUs (`MOJO_DEFAULT_CPU`; rustc and the Zig rules get no flag for an Arm triple).
A test on a platform with no level asks for no `ISA` property, so it runs on any x86-64 worker: every worker of a farm, and the CPU of a local build, must
run `DEFAULT_X86_64_LEVEL` (the CI checks its runner first: ci/cpu_check.zig reads the constant from this file). What stays at the x86-64 baseline on
purpose: what runs on machines other than the farm's (`ZIG_X86_64_BASELINE`: a native library other people link, the executables a release ships), and a
build script or a proc-macro (it runs on the build host and gets no flag).

Verified on the farm: `rustc -C target-cpu=x86-64-vN` and `zig cc -mcpu=x86_64_vN` (docs/contract.md section 11).
Mojo: the x86-64 spellings are verified on the farm (`mojo build --target-cpu x86-64-v3` is accepted and changes the test binary, rules/mojo); the Arm spellings are not.
"""

# level -> id (target-name suffix), family, the cpu constraint value, and each tool's flags.
# `property` is the REAPI `ISA` value a farm matches workers on ("x86-64" alone means the architecture only).
ISA_LEVELS = {
    "x86-64-v1": {"id": "x86_64_v1", "family": "x86_64", "property": "x86-64", "rustc": ["-C", "target-cpu=x86-64"], "zig": "-mcpu=x86_64", "mojo": ["--target-cpu", "x86-64"]},
    "x86-64-v2": {"id": "x86_64_v2", "family": "x86_64", "property": "x86-64-v2", "rustc": ["-C", "target-cpu=x86-64-v2"], "zig": "-mcpu=x86_64_v2", "mojo": ["--target-cpu", "x86-64-v2"]},
    "x86-64-v3": {"id": "x86_64_v3", "family": "x86_64", "property": "x86-64-v3", "rustc": ["-C", "target-cpu=x86-64-v3"], "zig": "-mcpu=x86_64_v3", "mojo": ["--target-cpu", "x86-64-v3"]},
    "x86-64-v4": {"id": "x86_64_v4", "family": "x86_64", "property": "x86-64-v4", "rustc": ["-C", "target-cpu=x86-64-v4"], "zig": "-mcpu=x86_64_v4", "mojo": ["--target-cpu", "x86-64-v4"]},
    "armv8.0-a": {"id": "armv8_0", "family": "aarch64", "property": "armv8.0-a", "rustc": ["-C", "target-cpu=generic"], "zig": "-mcpu=generic", "mojo": ["--target-cpu", "generic"]},
    "armv8.1-a": {"id": "armv8_1", "family": "aarch64", "property": "armv8.1-a", "rustc": ["-C", "target-cpu=generic", "-C", "target-feature=+v8.1a"], "zig": "-mcpu=generic+v8_1a", "mojo": ["--target-cpu", "generic", "--target-features", "+v8.1a"]},
    "armv8.2-a": {"id": "armv8_2", "family": "aarch64", "property": "armv8.2-a", "rustc": ["-C", "target-cpu=generic", "-C", "target-feature=+v8.2a"], "zig": "-mcpu=generic+v8_2a", "mojo": ["--target-cpu", "generic", "--target-features", "+v8.2a"]},
    "armv8.3-a": {"id": "armv8_3", "family": "aarch64", "property": "armv8.3-a", "rustc": ["-C", "target-cpu=generic", "-C", "target-feature=+v8.3a"], "zig": "-mcpu=generic+v8_3a", "mojo": ["--target-cpu", "generic", "--target-features", "+v8.3a"]},
    "armv8.4-a": {"id": "armv8_4", "family": "aarch64", "property": "armv8.4-a", "rustc": ["-C", "target-cpu=generic", "-C", "target-feature=+v8.4a"], "zig": "-mcpu=generic+v8_4a", "mojo": ["--target-cpu", "generic", "--target-features", "+v8.4a"]},
}

# The x86-64 level of a target platform with no ISA level (a key of `ISA_LEVELS`), for every language: the one line to change to raise it.
DEFAULT_X86_64_LEVEL = "x86-64-v3"

_PLATFORMS = "buildrules//platforms:"

def isa_is(level):
    """The config_setting that is true for a target at `level`."""
    return _PLATFORMS + "isa_is_" + ISA_LEVELS[level]["id"]

def isa_exec(level):
    """The constraint value only the execution platform of `level` carries."""
    return _PLATFORMS + "exec_isa_" + ISA_LEVELS[level]["id"]

def test_levels():
    """The levels whose tests need an execution platform of their own: all but x86-64-v1, which runs on any x86-64 worker."""
    return [l for l in ISA_LEVELS if l != "x86-64-v1"]

def exec_levels():
    """The levels with a registered execution platform: x86-64 v2..v4. Arm has none (no Arm worker is configured), so an
    Arm test finds no execution platform and is refused, rather than run on a machine that cannot execute it."""
    return [l for l in test_levels() if ISA_LEVELS[l]["family"] == "x86_64"]

def isa_select(per_level, default):
    """A `select` over the target's ISA level: `per_level(level)` for each, `default` when the platform has none."""
    m = {isa_is(l): per_level(l) for l in ISA_LEVELS}
    m["DEFAULT"] = default
    return select(m)

# The CPU of a Mojo compile on a platform with no ISA level, by its OS and CPU (the keys of rules/core/platform.bzl `by_os_cpu`; rules/mojo/target_cpu.bzl chooses).
# Linux x86_64: the CPU of `DEFAULT_X86_64_LEVEL`. A test on such a platform asks for no `ISA` property, so it runs on any x86-64 worker: a farm whose x86-64
# workers do not all run that level builds its Mojo tests on a platform with a level (docs/contract.md, section 11). macOS arm64: the first Apple silicon
# generation, so a binary runs on every Apple silicon Mac. Linux aarch64: the armv8.0-a row's CPU. A platform that states neither vocabulary takes linux
# x86_64's, as `by_host` does.
MOJO_DEFAULT_CPU = {
    "linux_aarch64": "generic",
    "linux_x86_64": ISA_LEVELS[DEFAULT_X86_64_LEVEL]["mojo"][1],
    "macos_aarch64": "apple-m1",
}

def mojo_default_cpu_args(os_cpu):
    """The `mojo build` flags of a platform with no ISA level whose OS and CPU are `os_cpu` (a key of `MOJO_DEFAULT_CPU`)."""
    return ["--target-cpu", MOJO_DEFAULT_CPU[os_cpu]]

def rustc_isa_flags(arch = "x86_64"):
    """rustc flags for the target's ISA level. On a platform without one: `DEFAULT_X86_64_LEVEL`'s when the unit is compiled for an x86_64 triple
    (`arch`, the triple's first part: every rustc of rules/rust compiles for x86_64 but a cargo unit of another release platform), else none."""
    return isa_select(lambda l: list(ISA_LEVELS[l]["rustc"]), list(ISA_LEVELS[DEFAULT_X86_64_LEVEL]["rustc"]) if arch == "x86_64" else [])

def _zig_cpu_name(level):
    return ISA_LEVELS[level]["zig"][len("-mcpu="):]

def zig_cpu():
    """zig cc `-mcpu` value for the cxx toolchain, as `cxx_toolchains(target_cpu =)` spells it (dashes): the target's level, `DEFAULT_X86_64_LEVEL`'s
    on a platform without one (a macOS arm64 target is compiled at zig's generic arm64 CPU whatever this says, rules/cxx/toolchain.bzl)."""
    return isa_select(lambda l: _zig_cpu_name(l).replace("_", "-"), _zig_cpu_name(DEFAULT_X86_64_LEVEL).replace("_", "-"))

def zig_x86_64_cpu():
    """The `-mcpu` flag of a Zig rule's compile for an x86_64 triple (rules/zig/zig.bzl): the target's level when it is an x86-64 one, else
    `DEFAULT_X86_64_LEVEL`'s (a platform with no level, or an Arm level, whose x86_64 tools are still x86_64 code). A compile for another triple gets no flag."""
    default = ISA_LEVELS[DEFAULT_X86_64_LEVEL]["zig"]
    return isa_select(lambda l: ISA_LEVELS[l]["zig"] if ISA_LEVELS[l]["family"] == "x86_64" else default, default)

def _family_baseline(family):
    """The level every CPU of `family` ("x86_64", "aarch64") runs: the family's first row of `ISA_LEVELS`."""
    return [l for l, v in ISA_LEVELS.items() if v["family"] == family][0]

# zig's `-mcpu` of the x86-64 baseline, whatever `DEFAULT_X86_64_LEVEL` is: what is made to run on machines other than the farm's is compiled for it, so it
# runs on any x86-64 CPU. That is a native library other people link (rules/native, rules/cxx/native.bzl), the executables a release ships (the `x86_64_cpu`
# of the release builds in cli/BUCK and tools/docs/, and of the pinned `unpack` of tools/bootstrap/BUCK), and //ci:cpu_check, which must run on a CPU below
# the level to name what it lacks.
ZIG_X86_64_BASELINE = ISA_LEVELS[_family_baseline("x86_64")]["zig"]

def required_isa():
    """The level a target at this platform requires, as its REAPI `ISA` value ("" when none)."""
    return isa_select(lambda l: ISA_LEVELS[l]["property"], "")

def test_exec_compatible_with():
    """`exec_compatible_with` of a TEST run target: the execution platform of the target's level (none = any worker)."""
    return isa_select(lambda l: [isa_exec(l)] if l in test_levels() else [], [])

def _ladder(family):
    return [v["property"] for v in ISA_LEVELS.values() if v["family"] == family]

def isa_satisfies(have, required):
    """True when an execution platform reporting `have` (an `ISA` value) can run code built for `required`: the same family and
    at least that level. The farm makes the same decision at scheduling time; this is the analysis-time copy that catches a test
    rule whose target level never reached its execution platform."""
    if not required:
        return True
    for family in ["x86_64", "aarch64"]:
        ladder = _ladder(family)
        if required in ladder:
            return have in ladder and ladder.index(have) >= ladder.index(required)
    fail("unknown ISA value " + repr(required))

def _vector_width(level):
    return "avx2" if level in ["x86-64-v3", "x86-64-v4"] else "none"

def expected_vector_width():
    """What an x86-64 binary built for the target's level must contain: "avx2" (256-bit `ymm` code, x86-64-v3 and up) or "none" (no `ymm`). A
    platform with no level builds at `DEFAULT_X86_64_LEVEL`."""
    return isa_select(_vector_width, _vector_width(DEFAULT_X86_64_LEVEL))
