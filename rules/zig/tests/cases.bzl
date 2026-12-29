"""Inputs of the refusal tests of BUCK (a BUCK file cannot define functions)."""

load("@buildrules//rules/zig:checks.bzl", "check_optimize", "test_filter")

def every_mode(who, refuse = fail):
    """The four modes zig has, one after the other: all must be accepted."""
    for m in ["Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall"]:
        check_optimize(who, m, refuse = refuse)

def filters_are(want, refuse = fail):
    """`test_filter` of each path of `want` is its value: the start zig gives the name of every test of that file, its dot included."""
    for path, filter in want.items():
        if test_filter(path) != filter:
            refuse("the filter of {} is {!r}, not {!r}".format(path, test_filter(path), filter))

def mod(name, label, below = []):
    """A `ZigModuleInfo` as the closure sees it: `below` are the (name, label) of the modules it reaches."""
    return struct(name = name, label = label, root = name + ".zig", inputs = [], passed = [], deps = [], links = [], closure = [mod(n, l) for n, l in below])
