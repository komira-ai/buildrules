"""The CPU a Mojo program or test is compiled for (`build_args` of its unit, rules/mojo/unit.bzl): `mojo build` without `--target-cpu` compiles for the CPU of the
worker that runs it, so it is always given one.

On a target platform with an ISA level it is the level's (rules/isa.bzl, `ISA_LEVELS`); on one without, the fixed CPU of the platform's OS and CPU
(rules/isa.bzl, `MOJO_DEFAULT_CPU`; linux x86_64's is the CPU of `DEFAULT_X86_64_LEVEL`, every language's level there), chosen in either vocabulary (rules/core/platform.bzl, `by_os_cpu`). The choice is here and not in rules/isa.bzl, which loads
nothing: the rules of other languages load that table, and the engine's tests stage it with what they load.
"""

load("//rules:isa.bzl", "ISA_LEVELS", "MOJO_DEFAULT_CPU", "isa_select", "mojo_default_cpu_args")
load("//rules/core:platform.bzl", "by_os_cpu")

def mojo_cpu_args():
    """The `mojo build` flags of the CPU a program or a test is compiled for: the level's on a platform with one, else the fixed CPU of its OS and CPU (a platform
    that states neither takes linux x86_64's, as `by_host` does). Never empty."""
    by_pair = {k: mojo_default_cpu_args(k) for k in MOJO_DEFAULT_CPU}
    by_pair["DEFAULT"] = mojo_default_cpu_args("linux_x86_64")
    return isa_select(lambda l: list(ISA_LEVELS[l]["mojo"]), by_os_cpu(by_pair))
