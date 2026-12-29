"""`mojo_package(access = [...])`: what a Mojo package's macOS actions ask the farm for beyond what every Mac job has (docs/contract.md, section 12.15).

Every Mac job has TCP and UDP on the Mac's loopback, and the job service refuses it a Unix socket. A package whose tests bind and connect Unix sockets below
their directory asks for them, as blackbox_test does, with the same names and the same checks (rules/blackbox/checks.bzl, `ACCESS` and `check_access`):

    access      what the package's macOS test runs may then also do
    loopback    bind and connect Unix sockets below the job's own directory

A package takes `loopback` alone (blackbox_test's `mount` is a Mac job's mount, which no Mojo test asks for). With it the macOS test runs and the gated library
are placed on `buildrules//platforms:macos_aarch64_loopback` (rules/platforms.bzl, "Unix sockets on a Mac"); built for Linux nothing changes (a Linux job has
Unix sockets in a network namespace of its own), and a package that does not ask is placed as before.
"""

load("//rules/blackbox:checks.bzl", "check_access")
load("//rules:platforms.bzl", "exec_platform_missing", "exec_platform_ready", "macos_loopback_here")
load(":exec.bzl", "host_branches", "test_exec_branches", "unsupported_branches")

# The names of `ACCESS` a Mojo package takes.
PACKAGE_ACCESS = ["loopback"]

def check_package_access(who, access, refuse = fail):
    """`access`: a list of the names of `PACKAGE_ACCESS`, each at most once, refused as blackbox_test refuses its own (`check_access`), naming `who`."""
    check_access(who, access, refuse = refuse, names = PACKAGE_ACCESS, asker = "a Mojo package")

def package_placement(who, access, ready, missing, loopback_of, refuse = fail):
    """Where the actions of the package `who` that run its code go, as the branches of their `select`s: `struct(test, gate, check)`, the `exec_compatible_with` of
    its test runs (`test_exec_branches`) and of its gated library (`host_branches`, by `by_os_cpu`), and the `exec_missing` of its `:check`
    (`unsupported_branches`, by `by_os_cpu`). `access` is checked first (`check_package_access`).

    `ready` and `missing` map `linux-aarch64` and `macos-aarch64` to whether an execution platform of that host is registered and to the refusal naming its key
    (`exec_platform_ready`, `exec_platform_missing`); `loopback_of(who)` is `(placed, refusal)` for a package that asks for `loopback` (rules/platforms.bzl,
    `loopback_state`), and is not asked for one that does not, which is placed exactly as before `access` existed."""
    check_package_access(who, access, refuse)
    placed, refusal = False, ""
    if type(access) == "list" and "loopback" in access:
        placed, refusal = loopback_of(who)
    return struct(
        test = test_exec_branches(ready["linux-aarch64"], ready["macos-aarch64"], placed),
        gate = host_branches(ready["linux-aarch64"], ready["macos-aarch64"], placed),
        check = unsupported_branches(missing["linux-aarch64"], missing["macos-aarch64"], refusal),
    )

def package_placement_here(who, access, check_who):
    """`package_placement` in this configuration (the root cell's `[buildrules_re]`); `check_who` names `:check` in the refusals of a missing platform."""
    hosts = ["linux-aarch64", "macos-aarch64"]
    return package_placement(who, access, {h: exec_platform_ready(h) for h in hosts}, {h: exec_platform_missing(h, check_who) for h in hosts}, macos_loopback_here)
