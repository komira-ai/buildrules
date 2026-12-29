"""`mojo_package(access = [...])` (rules/mojo/access.bzl, docs/contract.md section 12.15): what a Mojo package's macOS actions ask the farm for, refused when the BUCK
file loads in each way blackbox_test refuses its own `access` (rules/blackbox/checks.bzl, `check_access`), each refusal beside the accepted forms. `:access` is the
group of them all."""

load("//rules/mojo:access.bzl", "check_package_access")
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

def access_targets():
    targets = [refuses(name = n, check = check_package_access, args = [_WHO, a], contains = c) for n, a, c in _REFUSED]
    targets += [accepts(name = n, check = check_package_access, args = [_WHO, a]) for n, a in _ACCEPTED]
    group(name = "access", deps = targets, visibility = ["PUBLIC"])
