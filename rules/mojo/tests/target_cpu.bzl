"""The CPU a Mojo program or test is compiled for on a platform with no ISA level (rules/isa.bzl, `MOJO_DEFAULT_CPU`): the checks of rules/mojo/tests/BUCK.

ci/mojo_target_cpu.bzl reads the same values off configured targets for every platform with an execution platform or a graph; this check holds the table itself,
the linux aarch64 row too (no linux aarch64 target is configured while the linux arm64 switch is off), against the rows of `ISA_LEVELS` it stands for.
"""

load("//rules:isa.bzl", "ISA_LEVELS", "MOJO_DEFAULT_CPU", "mojo_default_cpu_args")
load("//rules/mojo:unit.bzl", "check_target_cpu")

# (OS and CPU, what its compiles are given): the ISA row each default is, or the CPU no row has (Apple silicon's first generation).
_WANT = [
    ("linux_aarch64", ISA_LEVELS["armv8.0-a"]["mojo"]),
    ("linux_x86_64", ISA_LEVELS["x86-64-v3"]["mojo"]),
    ("macos_aarch64", ["--target-cpu", "apple-m1"]),
]

def defaults_are_the_rows_they_stand_for(refuse = fail):
    """Every (OS, CPU) the rules choose by (rules/core/platform.bzl, `by_os_cpu`) has a default, and no other; each is the flags of the ISA row it stands for
    and passes the rule's own check of a test compile."""
    if sorted(MOJO_DEFAULT_CPU.keys()) != [k for k, _ in _WANT]:
        refuse("the defaults are for {}, not {}".format(sorted(MOJO_DEFAULT_CPU.keys()), [k for k, _ in _WANT]))
    for os_cpu, want in _WANT:
        got = mojo_default_cpu_args(os_cpu)
        if got != want:
            refuse("{}: a compile is given {}, not {}".format(os_cpu, got, want))
        check_target_cpu(os_cpu, "test", got, refuse)
