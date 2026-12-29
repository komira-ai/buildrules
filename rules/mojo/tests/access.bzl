"""`mojo_package(access = [...])` (rules/mojo/access.bzl, docs/contract.md section 12.15): what a Mojo package's macOS actions ask the farm for, refused when the BUCK
file loads in each way blackbox_test refuses its own `access` (rules/blackbox/checks.bzl, `check_access`), each refusal beside the accepted forms; where the
package's test runs and gated library are placed with and without it (rules/mojo/exec.bzl, the values of their `select`s); and what the configuration says of
`[buildrules_re] macos_loopback_properties` (rules/platforms.bzl, `loopback_state`). `:access` is the group of them all."""

load("//rules/core:platform.bzl", "LINUX_AARCH64", "LINUX_X86_64", "MACOS_AARCH64", "os_cpu_keys")
load("//rules/mojo:access.bzl", "check_package_access")
load("//rules/mojo:exec.bzl", "MACOS_LOOPBACK", "host_execs", "test_exec_branches")
load("//rules:platforms.bzl", "loopback_state")
load("//rules/rust:refusal.bzl", "accepts", "refuses")
load("//rules:matrix.bzl", "group")

_WHO = "//examples/mojo/app"

# (name, access, what the refusal says): the package is named, and so is what a Mojo package can ask for.
_REFUSED = [
    ("package_access_unknown_is_refused", ["network"], ["//examples/mojo/app: `access`: \"network\" is not an access a Mojo package can ask for (one of: loopback)"]),
    ("package_access_mount_is_refused", ["mount"], ["//examples/mojo/app: `access`: \"mount\" is not an access a Mojo package can ask for (one of: loopback)"]),
    ("package_access_named_as_a_property_is_refused", ["net=unix"], ["\"net=unix\" is not an access a Mojo package can ask for"]),
    ("package_access_named_twice_is_refused", ["loopback", "loopback"], ["//examples/mojo/app: `access` names \"loopback\" twice"]),
    ("package_access_not_a_list_is_refused", "loopback", ["//examples/mojo/app: `access` must be a list of access names (one of: loopback), got \"loopback\""]),
    ("package_access_not_a_string_is_refused", [1], ["1 is not an access a Mojo package can ask for"]),
]

_ACCEPTED = [
    ("package_access_none_is_accepted", []),
    ("package_access_loopback_is_accepted", ["loopback"]),
]

_MACOS_KEYS = os_cpu_keys("macos_aarch64")

def _expect(refuse, what, got, want):
    if got != want:
        refuse("{}: got {}, want {}".format(what, got, want))

def macos_test_runs_of_a_loopback_package_name_the_loopback_platform(refuse = fail):
    """With a macOS platform registered and `loopback` placed, every branch of a test run's `select` that a macOS target platform matches (in either vocabulary,
    or both) asks for the macOS platform with `MACOS_LOOPBACK`, which only `macos_aarch64_loopback` has; so does the gated library's (`host_execs`)."""
    for linux_ready in [True, False]:
        branches = test_exec_branches(linux_ready, True, loopback = True)
        for key in _MACOS_KEYS:
            _expect(refuse, "the test run of a loopback package on {} (linux aarch64 ready: {})".format(key, linux_ready), branches[key], MACOS_AARCH64 + [MACOS_LOOPBACK])
        _expect(refuse, "the gate of a loopback package on macOS (linux aarch64 ready: {})".format(linux_ready), host_execs(linux_ready, True, loopback = True)[2], MACOS_AARCH64 + [MACOS_LOOPBACK])

def linux_test_runs_of_a_loopback_package_are_as_without_it(refuse = fail):
    """`loopback` moves the macOS branches alone: every other branch of the test run's `select` (linux x86_64 at each ISA level, linux aarch64 at each Arm level
    and without one, the default) and the gated library's Linux values are what they are for a package that does not ask, and none names `MACOS_LOOPBACK`."""
    for linux_ready in [True, False]:
        for macos_ready in [True, False]:
            with_it = test_exec_branches(linux_ready, macos_ready, loopback = True)
            without = test_exec_branches(linux_ready, macos_ready)
            _expect(refuse, "the keys of the select", sorted(with_it.keys()), sorted(without.keys()))
            for key in sorted(without.keys()):
                if key in _MACOS_KEYS:
                    continue
                _expect(refuse, "the test run of a loopback package on {}".format(key), with_it[key], without[key])
                if MACOS_LOOPBACK in with_it[key]:
                    refuse("the test run of a loopback package on {} names {}".format(key, MACOS_LOOPBACK))
            _expect(refuse, "the gate's Linux values", host_execs(linux_ready, macos_ready, loopback = True)[:2], host_execs(linux_ready, macos_ready)[:2])
    _expect(refuse, "linux aarch64 with its platform", host_execs(True, True, loopback = True)[1], LINUX_AARCH64)

def a_package_that_does_not_ask_is_placed_as_before(refuse = fail):
    """No `loopback`: macOS is the macOS platform alone when one is registered and linux x86_64 when none is, as before `access` existed; and `loopback` with no
    macOS platform registered is linux x86_64 too (the package is then refused naming the macOS key, `unsupported_exec`)."""
    for key in _MACOS_KEYS:
        _expect(refuse, "a test run on " + key, test_exec_branches(False, True)[key], MACOS_AARCH64)
        _expect(refuse, "a test run on {} with no macOS platform".format(key), test_exec_branches(False, False)[key], LINUX_X86_64)
        _expect(refuse, "a loopback test run on {} with no macOS platform".format(key), test_exec_branches(False, False, loopback = True)[key], LINUX_X86_64)
    _expect(refuse, "the gate", host_execs(True, True), (LINUX_X86_64, LINUX_AARCH64, MACOS_AARCH64))

def _state(mode, macos_ready, config):
    return loopback_state(_WHO, mode, macos_ready, lambda key: config.get(key))

def loopback_is_placed_on_a_farm_with_the_key(refuse = fail):
    """Remote mode, a macOS platform and the key set: placed, nothing refused. Local mode (the local Mac runs no job sandbox) and remote mode with no macOS platform
    (refused naming the macOS key instead) need no key: not placed, nothing refused."""
    _expect(refuse, "remote with the key", _state("remote", True, {"macos_loopback_properties": "unix-sockets=allow"}), (True, ""))
    _expect(refuse, "local without the key", _state("local", True, {}), (False, ""))
    _expect(refuse, "remote with no macOS platform", _state("remote", False, {}), (False, ""))

def loopback_without_the_key_is_refused_naming_it(refuse = fail):
    """Remote mode with a macOS platform and the key unset: not placed, and the refusal is blackbox_test's, naming the package and the key."""
    placed, why = _state("remote", True, {})
    if placed:
        refuse("placed without the key")
    refuse(why)

def loopback_with_a_malformed_key_is_refused_naming_it(refuse = fail):
    """Remote mode with a macOS platform and the key holding a pair with no `=`: not placed, and refused naming the key and the pair."""
    placed, why = _state("remote", True, {"macos_loopback_properties": "unix-sockets"})
    if placed:
        refuse("placed with a malformed key")
    refuse(why)

def access_targets():
    targets = [refuses(name = n, check = check_package_access, args = [_WHO, a], contains = c) for n, a, c in _REFUSED]
    targets += [accepts(name = n, check = check_package_access, args = [_WHO, a]) for n, a in _ACCEPTED]
    targets += [accepts(name = n, check = c, args = []) for n, c in [
        ("loopback_macos_test_runs_name_the_loopback_platform", macos_test_runs_of_a_loopback_package_name_the_loopback_platform),
        ("loopback_leaves_linux_test_runs_as_they_were", linux_test_runs_of_a_loopback_package_are_as_without_it),
        ("no_access_is_placed_as_before", a_package_that_does_not_ask_is_placed_as_before),
        ("loopback_is_placed_on_a_farm_with_the_key", loopback_is_placed_on_a_farm_with_the_key),
    ]]
    targets.append(refuses(name = "loopback_without_the_key_is_refused_naming_it", check = loopback_without_the_key_is_refused_naming_it, args = [], contains = [
        "//examples/mojo/app: `access` names \"loopback\", and `[buildrules_re] macos_loopback_properties` is not set: set it in .buckconfig.local to the platform " +
        "properties (key=value, comma separated) with which the farm gives a Mac job Unix sockets below the job's directory",
    ]))
    targets.append(refuses(name = "loopback_with_a_malformed_key_is_refused_naming_it", check = loopback_with_a_malformed_key_is_refused_naming_it, args = [], contains = [
        "//examples/mojo/app: `[buildrules_re] macos_loopback_properties`: expected key=value, got \"unix-sockets\"",
    ]))
    group(name = "access", deps = targets, visibility = ["PUBLIC"])
