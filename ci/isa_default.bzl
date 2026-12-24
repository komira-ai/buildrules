"""The CPU the Rust and Zig rules and the cxx toolchain compile for, read off configured targets (rules/isa.bzl, `DEFAULT_X86_64_LEVEL`): on a platform with no ISA
level, in either vocabulary or neither (ci/platforms), it is the level of the constant, x86-64-v3; on a platform with a level, the level's own. The Mojo half is
ci/mojo_target_cpu.bzl; the machine code itself is audited by //ci:isa_default (examples/isa, `isa_audit`).

  - Rust: the `isa_flags` of a `rust_library`, of a `rust_test`'s compile, and of cargo units of the target side (a library, a test's compile); a build script
    (`side = "exec"`) and a unit for an Arm triple (the fixtures of ci/negative/BUCK) get none, its control for the x86_64 triple gets the level's;
  - Zig: the `-mcpu` of the compile actions of a `zig_test` and a `zig_exe`; what names the baseline (`ZIG_X86_64_BASELINE`: //ci:cpu_check, a release's
    `buildrules` and the pinned `unpack`) keeps it on every platform, and a compile for `aarch64-macos` carries no `-mcpu`;
  - C: the `target_cpu` of the cxx toolchain, which toolchains/BUCK declares with `cxx_toolchains()` and no `target_cpu` (its default, `zig_cpu()`), on the platforms it is compatible with (linux x86_64 in this package's vocabulary).

The expected values are written out here, not read from rules/isa.bzl, so raising the constant changes them in the same pull request. `isa_default_problems` is a
part of ci/negative.bxl, which the public CI runs as a part of ci/completeness.bxl.
"""

_V1_RUSTC = ["-C", "target-cpu=x86-64"]
_V3_RUSTC = ["-C", "target-cpu=x86-64-v3"]
_V4_RUSTC = ["-C", "target-cpu=x86-64-v4"]

# (target platform, rustc flags, zig `-mcpu`, the cxx toolchain's `target_cpu`, whether the cxx toolchain is compatible with it). The first four have no level.
PLATFORMS = [
    ("buildrules//platforms:linux_x86_64", _V3_RUSTC, "-mcpu=x86_64_v3", "x86-64-v3", True),
    ("//ci/platforms:prelude_linux_x86_64", _V3_RUSTC, "-mcpu=x86_64_v3", "x86-64-v3", False),
    ("//ci/platforms:both_linux_x86_64", _V3_RUSTC, "-mcpu=x86_64_v3", "x86-64-v3", True),
    ("//ci/platforms:neither", _V3_RUSTC, "-mcpu=x86_64_v3", "x86-64-v3", False),
    ("buildrules//platforms:linux_x86_64_v1", _V1_RUSTC, "-mcpu=x86_64", "x86-64", True),
    ("buildrules//platforms:linux_x86_64_v4", _V4_RUSTC, "-mcpu=x86_64_v4", "x86-64-v4", True),
]

# Rust targets that run on the target, each given the platform's flags.
RUST_TARGET_SIDE = [
    "//examples/isa:isa_lib",
    "//examples/isa:isa_lib_test__bin",
    "//examples/p4ws/crates/probe_ok:probe_ok-0.1.0_35cff8487e",
    "//examples/p4ws/crates/probe_ok:probe_ok-0.1.0_2662e7548e__bin",
]

# A build script compiles for the build host: never a flag.
RUST_HOST_SIDE = ["//examples/p4ws/crates/probe_ok:probe_ok-0.1.0_b4d1ce1de2"]

# The fixtures of ci/negative/BUCK, compatible with the platforms that state their CPU in the prelude's values (no level): a unit for an Arm triple gets no
# flag, its control for the default triple gets the default level's.
RUST_ARM_TRIPLE = "//ci/negative:rust_unit_for_an_arm_triple"
RUST_ARM_CONTROL = "//ci/negative:rust_unit_for_an_x86_64_triple"
_PRELUDE_CPU_PLATFORMS = ["//ci/platforms:prelude_linux_x86_64", "//ci/platforms:both_linux_x86_64"]

ZIG_DEFAULT = ["//ci:cpu_check_unit", "//ci:no_shell_exe"]
ZIG_BASELINE = ["//ci:cpu_check", "//cli:buildrules_linux_x86_64", "//tools/bootstrap:unpack_linux_x86_64"]
ZIG_ARM = "//rules/pins:macos_applets"

CXX_TOOLCHAIN = "toolchains//:cxx"

def mcpu_problems(who, tokens, want):
    """Every way the `-mcpu` flags among `tokens` (the words of a target's commands) are not `want`: each command that compiles names it, and nothing else.
    `want` None: no `-mcpu` at all."""
    got = sorted({w: True for w in tokens if w.startswith("-mcpu=")}.keys())
    if want == None:
        return ["{}: its compile carries {}: a compile for an Arm triple is given no x86-64 CPU".format(who, got)] if got else []
    if got != [want]:
        return ["{}: its compile carries {}, not {} alone".format(who, got or "no -mcpu", want)]
    return []

def flags_problems(who, got, want):
    """`got`, a target's `isa_flags`, against `want`: a list of strings."""
    return [] if got == want else ["{}: isa_flags is {}, not {}".format(who, got, want)]

def _node(ctx, label, platform, problems):
    node = ctx.configured_targets(label, target_platform = platform)
    if node == None:
        problems.append("{} on {}: incompatible with the platform".format(label, platform))
    return node

def _words(ctx, node):
    """The words of every command of `node`'s own actions, a script's split on spaces and line ends too, quotes taken off. An action that runs no command
    (a file it writes) has none."""
    out = []
    for action in ctx.aquery().all_actions(node):
        if hasattr(action.attrs, "cmd"):
            text = str(action.attrs.cmd).replace("\\n", " ").replace("\n", " ").replace(",", " ").replace("[", " ").replace("]", " ")
            out += [w.strip("\"\\") for w in text.split(" ") if w.strip("\"\\")]
    return out

def isa_default_problems(ctx):
    """Every way a Rust, Zig or C compile is not given the CPU of its platform: a list of strings, empty when all holds."""
    problems = _refusal_problems()
    for platform, rustc, mcpu, cxx_cpu, cxx_compatible in PLATFORMS:
        for label in RUST_TARGET_SIDE:
            node = _node(ctx, label, platform, problems)
            if node:
                problems += flags_problems("{} on {}".format(label, platform), list(node.attrs_eager().isa_flags.value()), rustc)
        for label in RUST_HOST_SIDE:
            node = _node(ctx, label, platform, problems)
            if node:
                problems += flags_problems("{} on {}".format(label, platform), list(node.attrs_eager().isa_flags.value()), [])
        for label in ZIG_DEFAULT:
            node = _node(ctx, label, platform, problems)
            if node:
                problems += mcpu_problems("{} on {}".format(label, platform), _words(ctx, node), mcpu)
        for label in ZIG_BASELINE:
            node = _node(ctx, label, platform, problems)
            if node:
                problems += mcpu_problems("{} on {}".format(label, platform), _words(ctx, node), "-mcpu=x86_64")
        node = _node(ctx, ZIG_ARM, platform, problems)
        if node:
            problems += mcpu_problems("{} on {}".format(ZIG_ARM, platform), _words(ctx, node), None)
        if cxx_compatible:
            node = _node(ctx, CXX_TOOLCHAIN, platform, problems)
            if node and node.attrs_eager().target_cpu.value() != cxx_cpu:
                problems.append("{} on {}: target_cpu is {}, not {}".format(CXX_TOOLCHAIN, platform, node.attrs_eager().target_cpu.value(), cxx_cpu))
    for platform in _PRELUDE_CPU_PLATFORMS:
        for label, want in [(RUST_ARM_TRIPLE, []), (RUST_ARM_CONTROL, _V3_RUSTC)]:
            node = _node(ctx, label, platform, problems)
            if node:
                problems += flags_problems("{} on {}".format(label, platform), list(node.attrs_eager().isa_flags.value()), want)
    return problems

# Commands the check must refuse, each for its reason: (the words, the `-mcpu` wanted, the text of the problem). The first is what a Zig compile on a platform
# with no level carried before the constant: none.
REFUSED = [
    (["zig", "test", "-target", "x86_64-linux-musl", "a.zig"], "-mcpu=x86_64_v3", "no -mcpu"),
    (["zig", "test", "-mcpu=x86_64", "a.zig"], "-mcpu=x86_64_v3", "not -mcpu=x86_64_v3 alone"),
    (["zig", "test", "-mcpu=x86_64_v3", "-mcpu=x86_64_v4", "a.zig"], "-mcpu=x86_64_v3", "not -mcpu=x86_64_v3 alone"),
    (["zig", "build-exe", "-target", "aarch64-macos", "-mcpu=x86_64_v3"], None, "a compile for an Arm triple is given no x86-64 CPU"),
]

def _refusal_problems():
    """Every bad command of REFUSED that `mcpu_problems` accepts, or refuses for another reason, and a bad `isa_flags` it accepts."""
    problems = []
    for words, want, reason in REFUSED:
        got = mcpu_problems("a compile", words, want)
        if len(got) != 1 or reason not in got[0]:
            problems.append("the check gives {} for {} wanting {}: expected one problem saying \"{}\"".format(got, words, want, reason))
    if not flags_problems("a unit", [], _V3_RUSTC) or flags_problems("a unit", _V3_RUSTC, _V3_RUSTC):
        problems.append("the check of isa_flags accepts [] for {} or refuses {} for itself".format(_V3_RUSTC, _V3_RUSTC))
    return problems
