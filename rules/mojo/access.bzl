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
load("//rules:platforms.bzl", "macos_loopback_here")

# The names of `ACCESS` a Mojo package takes.
PACKAGE_ACCESS = ["loopback"]

def check_package_access(who, access, refuse = fail):
    """`access`: a list of the names of `PACKAGE_ACCESS`, each at most once, refused as blackbox_test refuses its own (`check_access`), naming `who`."""
    check_access(who, access, refuse = refuse, names = PACKAGE_ACCESS, asker = "a Mojo package")

def package_access(who, access):
    """`(loopback, refusal)` for the package `who`: refuses a wrong `access` when the BUCK file loads; `loopback`, whether its macOS test runs and gated library
    require the platform that gives Unix sockets; `refusal`, why the package cannot be built for macOS here (`[buildrules_re] macos_loopback_properties`
    unset or malformed, rules/platforms.bzl `loopback_state`), or "". A package that does not ask: `(False, "")`."""
    check_package_access(who, access)
    if "loopback" not in access:
        return False, ""
    return macos_loopback_here(who)
