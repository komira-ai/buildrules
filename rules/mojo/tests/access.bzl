"""`mojo_package(access = [...])` (rules/mojo/access.bzl, docs/contract.md section 12.16): what a Mojo package's macOS actions ask the farm for, refused when the BUCK
file loads in each way blackbox_test refuses its own `access` (rules/blackbox/checks.bzl, `check_access`), each refusal beside the accepted forms; where the
package's test runs, gated library and `:check` are placed in each state of the configuration, with and without it (`package_placement`, the values `mojo_package`
gives their `select`s); what the configuration says of `[buildrules_re] macos_loopback_properties` (rules/platforms.bzl, `loopback_state`); and the property set of
the platform that gives Unix sockets (`loopback_platform_properties`). `:access` is the group of them all."""

load("//rules/core:platform.bzl", "LINUX_AARCH64", "LINUX_X86_64", "MACOS_AARCH64", "os_cpu_keys")
load("//rules/mojo:access.bzl", "check_package_access", "package_placement")
load("//rules/mojo:exec.bzl", "MACOS_LOOPBACK")
load("//rules:isa.bzl", "ISA_LEVELS", "isa_exec", "test_levels")
load("//rules:platforms.bzl", "loopback_platform_properties", "loopback_state")
load("//rules/rust:refusal.bzl", "accepts", "refuses")
load("//rules:matrix.bzl", "group")

_WHO = "//examples/mojo/app"

# (name, access, the whole refusal): the package is named, and so is what a Mojo package can ask for.
_NOT_AN_ACCESS = "//examples/mojo/app: `access`: {} is not an access a Mojo package can ask for (one of: loopback)"
_NOT_A_LIST = "//examples/mojo/app: `access` must be a list of access names (one of: loopback), got {}"
_REFUSED = [
    ("package_access_unknown_is_refused", ["network"], [_NOT_AN_ACCESS.format("\"network\"")]),
    ("package_access_mount_is_refused", ["mount"], [_NOT_AN_ACCESS.format("\"mount\"")]),
    ("package_access_loopback_beside_mount_is_refused", ["loopback", "mount"], [_NOT_AN_ACCESS.format("\"mount\"")]),
    ("package_access_named_as_a_property_is_refused", ["net=unix"], [_NOT_AN_ACCESS.format("\"net=unix\"")]),
    ("package_access_empty_name_is_refused", [""], [_NOT_AN_ACCESS.format("\"\"")]),
    ("package_access_named_twice_is_refused", ["loopback", "loopback"], ["//examples/mojo/app: `access` names \"loopback\" twice"]),
    ("package_access_not_a_list_is_refused", "loopback", [_NOT_A_LIST.format("\"loopback\"")]),
    ("package_access_none_is_refused", None, [_NOT_A_LIST.format("None")]),
    ("package_access_not_a_string_is_refused", [1], [_NOT_AN_ACCESS.format("1")]),
]

_ACCEPTED = [
    ("package_access_none_is_accepted", []),
    ("package_access_loopback_is_accepted", ["loopback"]),
]

_MACOS_KEYS = os_cpu_keys("macos_aarch64")
_KEY = "macos_loopback_properties"
_MISSING = {"linux-aarch64": "the linux aarch64 key is not set", "macos-aarch64": "the macOS key is not set"}
_NONE_MISSING = {"linux-aarch64": "", "macos-aarch64": ""}
_UNSET = "//examples/mojo/app: `access` names \"loopback\", and `[buildrules_re] macos_loopback_properties` is not set: set it in .buckconfig.local to the platform " + \
         "properties (key=value, comma separated) with which the farm gives a Mac job Unix sockets below the job's directory (rules/blackbox/README.md)"
_NO_PAIR = "//examples/mojo/app: `[buildrules_re] macos_loopback_properties` holds no key=value pair: set it to the platform properties with which the farm gives a " + \
           "Mac job Unix sockets below the job's directory"

def _expect(refuse, what, got, want):
    if got != want:
        refuse("{}: got {}, want {}".format(what, got, want))

def _state(mode, macos_ready, config):
    return loopback_state(_WHO, mode, macos_ready, lambda key: config.get(key))

def _placement(access, linux_ready, macos_ready, mode = "remote", config = {}, missing = _NONE_MISSING, refuse = fail):
    """The package's placement with the real `loopback_state` (as `mojo_package` has it) in a configuration of `mode`, the two hosts' readiness and `config`."""
    return package_placement(
        _WHO,
        access,
        {"linux-aarch64": linux_ready, "macos-aarch64": macos_ready},
        missing,
        lambda who: loopback_state(who, mode, macos_ready, lambda key: config.get(key)),
        refuse = refuse,
    )

def _baseline_test(linux_ready, macos_ready):
    """The branches of a test run's `select` as they were before `access` existed, written out: each x86_64 ISA level's platform, each Arm level on the linux aarch64
    host, the hosts, and the default."""
    linux_aarch64 = LINUX_AARCH64 if linux_ready else LINUX_X86_64
    m = {"DEFAULT": []}
    for level, row in ISA_LEVELS.items():
        want = [isa_exec(level)] if level in test_levels() else []
        if row["family"] == "x86_64":
            m["buildrules//platforms:isa_is_" + row["id"]] = want
        else:
            for prefix in ["", "prelude_", "both_"]:
                m["buildrules//platforms:" + prefix + "linux_aarch64_isa_is_" + row["id"]] = linux_aarch64 + want
    for key in os_cpu_keys("linux_aarch64"):
        m[key] = linux_aarch64
    for key in _MACOS_KEYS:
        m[key] = MACOS_AARCH64 if macos_ready else LINUX_X86_64
    return m

def _baseline_gate(linux_ready, macos_ready):
    return {"DEFAULT": LINUX_X86_64, "linux_aarch64": LINUX_AARCH64 if linux_ready else LINUX_X86_64, "macos_aarch64": MACOS_AARCH64 if macos_ready else LINUX_X86_64}

def a_package_that_does_not_ask_is_placed_as_before(refuse = fail):
    """No `access`: the test runs, the gated library and `:check` are the values written out before `access` existed, in every state of the two hosts, with or
    without the key, and `loopback_state` is not consulted (a package that does not ask is never refused for the key)."""
    for linux_ready in [True, False]:
        for macos_ready in [True, False]:
            for config in [{}, {_KEY: "unix-sockets=allow"}]:
                p = _placement([], linux_ready, macos_ready, config = config, missing = _MISSING)
                what = "no access (linux aarch64 {}, macOS {}, key {})".format(linux_ready, macos_ready, bool(config))
                _expect(refuse, what + ", the test runs", p.test, _baseline_test(linux_ready, macos_ready))
                _expect(refuse, what + ", the gate", p.gate, _baseline_gate(linux_ready, macos_ready))
                _expect(refuse, what + ", :check", p.check, {"DEFAULT": "", "linux_aarch64": _MISSING["linux-aarch64"], "macos_aarch64": _MISSING["macos-aarch64"]})
    asked = package_placement(_WHO, [], {"linux-aarch64": True, "macos-aarch64": True}, _NONE_MISSING, lambda who: (True, "consulted"), refuse = refuse)
    _expect(refuse, "no access with a loopback_state that would place it", asked.gate["macos_aarch64"], MACOS_AARCH64)

def macos_test_runs_of_a_loopback_package_name_the_loopback_platform(refuse = fail):
    """`loopback`, remote mode, a macOS platform and the key set: every branch of the test run's `select` that a macOS target platform matches (in either
    vocabulary, or both) and the gate's macOS branch ask for the macOS platform with `MACOS_LOOPBACK`, which only `macos_aarch64_loopback` has; `:check` refuses
    nothing on macOS."""
    for linux_ready in [True, False]:
        p = _placement(["loopback"], linux_ready, True, config = {_KEY: "unix-sockets=allow"})
        for key in _MACOS_KEYS:
            _expect(refuse, "the test run on {} (linux aarch64 {})".format(key, linux_ready), p.test[key], MACOS_AARCH64 + [MACOS_LOOPBACK])
        _expect(refuse, "the gate on macOS (linux aarch64 {})".format(linux_ready), p.gate["macos_aarch64"], MACOS_AARCH64 + [MACOS_LOOPBACK])
        _expect(refuse, ":check on macOS (linux aarch64 {})".format(linux_ready), p.check["macos_aarch64"], "")

def linux_test_runs_of_a_loopback_package_are_as_without_it(refuse = fail):
    """`loopback` placed moves the macOS branches alone: every other branch of the test run's `select` (linux x86_64 at each ISA level, linux aarch64 at each Arm
    level and without one, the default) and the gate's Linux branches are the values written out before `access` existed, and none names `MACOS_LOOPBACK`."""
    for linux_ready in [True, False]:
        p = _placement(["loopback"], linux_ready, True, config = {_KEY: "unix-sockets=allow"})
        want = _baseline_test(linux_ready, True)
        _expect(refuse, "the keys of the select", sorted(p.test.keys()), sorted(want.keys()))
        for key in sorted(want.keys()):
            if key in _MACOS_KEYS:
                continue
            _expect(refuse, "the test run on " + key, p.test.get(key), want[key])
            if MACOS_LOOPBACK in p.test.get(key, []):
                refuse("the test run on {} names {}".format(key, MACOS_LOOPBACK))
        for host in ["DEFAULT", "linux_aarch64"]:
            _expect(refuse, "the gate on " + host, p.gate[host], _baseline_gate(linux_ready, True)[host])
        _expect(refuse, ":check on linux aarch64", p.check["linux_aarch64"], "")

def a_loopback_package_without_the_key_is_refused_on_macos_alone(refuse = fail):
    """`loopback`, remote mode, a macOS platform and the key unset: `:check` refuses the package on macOS naming the key (so every target of it fails there), Linux
    refuses nothing, and the actions stay on the macOS platform (Buck2 does not first fail for want of a platform)."""
    p = _placement(["loopback"], True, True)
    _expect(refuse, ":check on macOS", p.check["macos_aarch64"], _UNSET)
    _expect(refuse, ":check on linux aarch64", p.check["linux_aarch64"], "")
    _expect(refuse, ":check elsewhere", p.check["DEFAULT"], "")
    _expect(refuse, "the gate on macOS", p.gate["macos_aarch64"], MACOS_AARCH64)
    for key in _MACOS_KEYS:
        _expect(refuse, "the test run on " + key, p.test[key], MACOS_AARCH64)

def a_loopback_package_with_no_macos_platform_is_refused_for_the_macos_key(refuse = fail):
    """`loopback` with no macOS platform registered (the key set or not): the refusal on macOS is the one naming the macOS workers' key, which comes first, and the
    test runs and the gate are on linux x86_64 there, as for any package."""
    for config in [{}, {_KEY: "unix-sockets=allow"}]:
        p = _placement(["loopback"], False, False, config = config, missing = _MISSING)
        _expect(refuse, ":check on macOS (key {})".format(bool(config)), p.check["macos_aarch64"], _MISSING["macos-aarch64"])
        _expect(refuse, "the gate on macOS (key {})".format(bool(config)), p.gate["macos_aarch64"], LINUX_X86_64)
        for key in _MACOS_KEYS:
            _expect(refuse, "the test run on {} (key {})".format(key, bool(config)), p.test[key], LINUX_X86_64)

def a_loopback_package_in_local_mode_needs_no_key(refuse = fail):
    """`loopback` in local mode on a Mac (which runs no job sandbox, and registers the loopback twin of its own platform): with or without the key, the test runs and
    the gate are placed on the twin, the rest as before, and nothing is refused. In local mode on Linux (no macOS platform) the package is placed as any package."""
    for config in [{}, {_KEY: "unix-sockets=allow"}]:
        p = _placement(["loopback"], False, True, mode = "local", config = config)
        what = "a local Mac (key {})".format(bool(config))
        _expect(refuse, what + ", the gate", p.gate, dict(_baseline_gate(False, True), macos_aarch64 = MACOS_AARCH64 + [MACOS_LOOPBACK]))
        for key in _MACOS_KEYS:
            _expect(refuse, what + ", the test run on " + key, p.test[key], MACOS_AARCH64 + [MACOS_LOOPBACK])
        _expect(refuse, what + ", the test runs elsewhere", {k: v for k, v in p.test.items() if k not in _MACOS_KEYS}, {k: v for k, v in _baseline_test(False, True).items() if k not in _MACOS_KEYS})
        _expect(refuse, what + ", :check", p.check, {"DEFAULT": "", "linux_aarch64": "", "macos_aarch64": ""})
        linux = _placement(["loopback"], False, False, mode = "local", config = config)
        what = "local linux (key {})".format(bool(config))
        _expect(refuse, what + ", the gate", linux.gate, _baseline_gate(False, False))
        _expect(refuse, what + ", the test runs", linux.test, _baseline_test(False, False))

def loopback_is_placed_on_a_farm_with_the_key(refuse = fail):
    """Remote mode, a macOS platform and the key holding pairs (trimmed, several): placed, nothing refused. Local mode on a Mac, with or without the key: placed (its
    twin needs no key), nothing refused. Local mode on Linux, and remote mode with no macOS platform (refused naming the macOS key instead), with or without the key:
    not placed, nothing refused."""
    _expect(refuse, "remote with the key", _state("remote", True, {_KEY: "unix-sockets=allow"}), (True, ""))
    _expect(refuse, "remote with two pairs", _state("remote", True, {_KEY: " unix-sockets = allow , sandbox=loopback "}), (True, ""))
    for config in [{}, {_KEY: "unix-sockets=allow"}]:
        _expect(refuse, "local on a Mac (key {})".format(bool(config)), _state("local", True, config), (True, ""))
        _expect(refuse, "local on linux (key {})".format(bool(config)), _state("local", False, config), (False, ""))
        _expect(refuse, "remote with no macOS platform (key {})".format(bool(config)), _state("remote", False, config), (False, ""))

# (name, the key's value, the whole refusal): remote mode with a macOS platform; none of them is placed.
_KEY_REFUSED = [
    ("loopback_without_the_key_is_refused_naming_it", None, _UNSET),
    ("loopback_with_an_empty_key_is_refused_naming_it", "", _UNSET),
    ("loopback_with_a_blank_key_is_refused_naming_it", "   ", _UNSET),
    ("loopback_with_a_key_of_commas_is_refused_naming_it", " , ,", _NO_PAIR),
    ("loopback_with_a_pair_without_an_equals_sign_is_refused_naming_it", "unix-sockets=allow,sandbox", "//examples/mojo/app: `[buildrules_re] macos_loopback_properties`: expected key=value, got \"sandbox\""),
    ("loopback_with_a_pair_without_a_name_is_refused_naming_it", "=allow", "//examples/mojo/app: `[buildrules_re] macos_loopback_properties`: expected key=value, got \"=allow\""),
]

def _refused_key(value, refuse = fail):
    placed, why = _state("remote", True, {} if value == None else {_KEY: value})
    if placed:
        refuse("placed with the key {}".format(repr(value)))
    if why:
        refuse(why)

def loopback_platform_has_the_macos_set_and_the_pairs(refuse = fail):
    """The registered platform's property set is the macOS workers' set, every key of it repeated in its order, with the key's pairs (trimmed) added after it."""
    got = loopback_platform_properties({"OSFamily": "macOS", "ISA": "aarch64"}, lambda key: {_KEY: " unix-sockets = allow , sandbox=loopback "}.get(key))
    _expect(refuse, "the property set", got, {"OSFamily": "macOS", "ISA": "aarch64", "unix-sockets": "allow", "sandbox": "loopback"})
    _expect(refuse, "the property set as JSON", json.encode(got), '{"OSFamily":"macOS","ISA":"aarch64","unix-sockets":"allow","sandbox":"loopback"}')

def access_targets():
    targets = [refuses(name = n, check = check_package_access, args = [_WHO, a], contains = c) for n, a, c in _REFUSED]
    targets += [accepts(name = n, check = check_package_access, args = [_WHO, a]) for n, a in _ACCEPTED]
    targets += [accepts(name = n, check = c, args = []) for n, c in [
        ("no_access_is_placed_as_before", a_package_that_does_not_ask_is_placed_as_before),
        ("loopback_macos_test_runs_name_the_loopback_platform", macos_test_runs_of_a_loopback_package_name_the_loopback_platform),
        ("loopback_leaves_linux_test_runs_as_they_were", linux_test_runs_of_a_loopback_package_are_as_without_it),
        ("loopback_without_the_key_is_refused_on_macos_alone", a_loopback_package_without_the_key_is_refused_on_macos_alone),
        ("loopback_with_no_macos_platform_is_refused_for_the_macos_key", a_loopback_package_with_no_macos_platform_is_refused_for_the_macos_key),
        ("loopback_in_local_mode_needs_no_key", a_loopback_package_in_local_mode_needs_no_key),
        ("loopback_is_placed_on_a_farm_with_the_key", loopback_is_placed_on_a_farm_with_the_key),
        ("loopback_platform_has_the_macos_set_and_the_pairs", loopback_platform_has_the_macos_set_and_the_pairs),
    ]]
    targets += [refuses(name = n, check = _refused_key, args = [v], contains = [c]) for n, v, c in _KEY_REFUSED]
    group(name = "access", deps = targets, visibility = ["PUBLIC"])
