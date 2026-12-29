"""Where the actions of a Mojo package run: on the execution platform of the target platform's kind (docs/contract.md, sections 12 and 14).

Mojo cannot cross-compile a `.mojoc`, so a package built for linux aarch64 is compiled on a linux aarch64 worker and one built for macOS arm64 on a macOS arm64
worker; linux x86_64 (at any ISA level) and every platform with no worker of its own stay on linux x86_64, with the action keys they always had.

    compile, test run, gated library, `.conda`, prebuilt unpack     `unit_exec()` / `test_exec_branches()`: the host of the target platform
    toolchain closure                                               `exec_for_target()` (rules/core/platform.bzl), read in the configuration of the
                                                                    execution platform that runs the compile, so the closure is unpacked by a tool
                                                                    for that host
    the tools those actions run (mopm, mojo_compile, mojo_launch,   a `select` on the same configuration: the pin of the host (rules/mopm/hosts.bzl),
    conda_unpack, prebuilt_unpack, check)                           the zig target of the host (rules/mojo/BUCK)
    `:check`, `:table`, `:workspace`, the coverage floor            linux x86_64 always: they read files and compare hashes of the committed table
    coverage and branch coverage                                    linux x86_64 only (kcov and the pinned llvm run there)

A farm registers a host's execution platform by `[buildrules_re] linux_aarch64_properties` or `macos_aarch64_properties` (rules/platforms.bzl). When the key of
the target platform's host is not set, no execution platform of that kind exists and Buck2 could only say that none is compatible. So `unit_exec()` keeps linux
x86_64 for such a platform, and `unsupported_branches()`, which `:check` is given, makes every target of the package fail analysis naming the key.

Every package's test runs, gated library and `:check` take these values from `package_placement` (rules/mojo/access.bzl), as `select`s of `test_exec_branches`,
`host_branches` and `unsupported_branches`. A package with `access = ["loopback"]` gets `loopback`: on macOS its test runs and gated library also require
`MACOS_LOOPBACK`, the constraint of the platform whose jobs may bind Unix sockets; every other value is the same.
"""

load("//rules:isa.bzl", "ISA_LEVELS", "isa_exec", "test_levels")
load("//rules:platforms.bzl", "exec_platform_missing", "exec_platform_ready", "linux_arm64_gate")
load("//rules/core:platform.bzl", "LINUX_AARCH64", "LINUX_X86_64", "MACOS_AARCH64", "by_os_cpu", "os_cpu_keys")

# The constraint of the macOS execution platform whose jobs may bind Unix sockets (platforms/BUCK, `macos_aarch64_loopback`).
MACOS_LOOPBACK = "buildrules//platforms:macos_loopback"

def host_branches(linux_aarch64_ready, macos_ready, loopback = False):
    """The branches (`by_os_cpu`) of the `exec_compatible_with` of an action that runs the Mojo compiler or what it built, given whether an execution platform of
    linux aarch64 and of macOS arm64 is registered: the host of the target platform when it is, else linux x86_64. `loopback` (a package's `access = ["loopback"]`,
    placed: rules/mojo/access.bzl) adds `MACOS_LOOPBACK` to macOS alone; the Linux values do not move."""
    return {
        "DEFAULT": LINUX_X86_64,
        "linux_aarch64": LINUX_AARCH64 if linux_aarch64_ready else LINUX_X86_64,
        "macos_aarch64": (MACOS_AARCH64 + ([MACOS_LOOPBACK] if loopback else [])) if macos_ready else LINUX_X86_64,
    }

def unit_exec():
    """`exec_compatible_with` of a rule that runs the Mojo compiler or what it built, for the target platform: its host when a farm has workers of it, else linux x86_64."""
    return by_os_cpu(host_branches(exec_platform_ready("linux-aarch64"), exec_platform_ready("macos-aarch64")))

def test_exec_branches(linux_aarch64_ready, macos_ready, loopback = False):
    """The branches of a test run's `exec_compatible_with` `select`, given what `host_branches` is given: `host_branches`'s value for each host, and for a target at an
    ISA level the execution platform of the level (rules/isa.bzl, `test_exec_compatible_with`).

    The Arm levels have no execution platform (no Arm worker reports an `exec_isa`), so an Arm test is refused as it always was. The `select` has a key for each Arm
    level that is also an aarch64 platform (`linux_aarch64_isa_is_<level>`), so that key, which is the more specific, is the one a platform at that level matches."""
    host = host_branches(linux_aarch64_ready, macos_ready, loopback)
    m = {}
    for level, row in ISA_LEVELS.items():
        want = [isa_exec(level)] if level in test_levels() else []
        if row["family"] == "x86_64":
            m["buildrules//platforms:isa_is_" + row["id"]] = want
        else:
            for prefix in ["", "prelude_", "both_"]:
                m["buildrules//platforms:" + prefix + "linux_aarch64_isa_is_" + row["id"]] = host["linux_aarch64"] + want
    for key in os_cpu_keys("linux_aarch64"):
        m[key] = host["linux_aarch64"]
    for key in os_cpu_keys("macos_aarch64"):
        m[key] = host["macos_aarch64"]
    m["DEFAULT"] = []
    return m

def unsupported_branches(linux_aarch64_missing, macos_missing, loopback_refusal = ""):
    """The branches (`by_os_cpu`) of what `:check` is given as `exec_missing`: empty on a target platform whose host has an execution platform, else the refusal that
    names the key (`exec_platform_missing`). On macOS `loopback_refusal` (rules/mojo/access.bzl) is given when there is a macOS platform: a package that asks for
    Unix sockets the configuration cannot give is refused, naming the key, rather than run without them. Linux never takes it."""
    return {
        "DEFAULT": "",
        "linux_aarch64": linux_aarch64_missing,
        "macos_aarch64": macos_missing or loopback_refusal,
    }

def gated(rule_fn):
    """`rule_fn` as every Mojo target of a package is declared: with the linux arm64 switch's `target_compatible_with` (rules/platforms.bzl, `linux_arm64_gate`)."""
    def declare(**kwargs):
        if "target_compatible_with" in kwargs:
            fail("{}: target_compatible_with is set by the Mojo rules (the linux arm64 switch)".format(kwargs.get("name")))
        rule_fn(target_compatible_with = linux_arm64_gate(), **kwargs)
    return declare
