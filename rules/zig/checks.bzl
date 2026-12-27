"""What the Zig rules refuse (zig.bzl), as functions of plain values.

Each check takes the values it judges and `refuse`, which is `fail` in a rule: the build stops at the first refusal, with its message. A test passes a
recorder instead (rules/rust/refusal.bzl) and reads what was refused, so each refusal has a test that goes red when the rule stops refusing
(rules/zig/tests).
"""

# zig's optimization modes, for `optimize`.
ZIG_OPTIMIZE_MODES = ["Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall"]

# Names zig gives modules of its own: the importing file is `root`, and `std` and `builtin` are always there. A module of one of these names would
# clash with them.
ZIG_RESERVED_MODULES = ["root", "std", "builtin"]

def check_target_triple(who, target, refuse = fail):
    """`target` is spelled like a zig target triple (`x86_64-linux-musl`, `x86_64-linux-gnu.2.34`)."""
    if not regex_match("^[a-z0-9_.-]+$", target):
        refuse("{}: target {} is not a zig target triple".format(who, repr(target)))

def check_optimize(who, optimize, refuse = fail):
    """`optimize` is one of zig's optimization modes."""
    if optimize not in ZIG_OPTIMIZE_MODES:
        refuse("{}: optimize {} is not a zig optimization mode ({})".format(who, repr(optimize), ", ".join(ZIG_OPTIMIZE_MODES)))

def check_module_name(who, name, refuse = fail):
    """A `zig_module` is imported by its target name, which may not be a name zig uses itself."""
    if name in ZIG_RESERVED_MODULES:
        refuse("{}: a zig_module may not be named {} (zig's own module names: {})".format(who, name, ", ".join(ZIG_RESERVED_MODULES)))

def check_unique_imports(who, names, refuse = fail):
    """No two direct `deps` of a `zig_module` are imported under one name."""
    if len(names) != len(set(names)):
        refuse("{}: two deps are imported by one name (a zig_module's import name is its target name): {}".format(who, ", ".join(names)))

def check_unique_dep_names(who, pairs, refuse = fail):
    """No two direct `deps` of a `zig_exe` or `zig_test` are imported under one name: `pairs` are (import name, label) in order."""
    seen = {}
    for name, label in pairs:
        if name in seen:
            refuse("{}: two deps are imported as \"{}\": {} and {} (a zig_module's import name is its target name)".format(who, name, seen[name], label))
            continue
        seen[name] = label

def check_exec_tool_name(who, name, taken, refuse = fail):
    """An `exec_tools` name is an environment variable the test can read, and is not one the action, the runner or `env_tools` already sets
    (`taken`)."""
    if not regex_match("^[A-Za-z_][A-Za-z0-9_]*$", name):
        refuse("{}: exec_tools name {} is not a shell variable name".format(who, repr(name)))
    elif name in taken:
        refuse("{}: exec_tools name {} is set by the action or by env_tools".format(who, name))

def test_filter(path):
    """The `--test-filter` that keeps the named tests of the file `path`, the root of its compile: zig names a test `<file stem>.test.<name>`
    (`<file stem>.<container>.test.<name>` inside a container) and keeps one whose name holds the filter. A test of another file the root reaches is kept
    too when its name holds the filter (a file whose stem ends in this one): it then runs twice. A test of any other file is not kept."""
    return path.split("/")[-1].removesuffix(".zig") + "."

def check_split(who, src, imports, split, tools, refuse = fail):
    """Each file of a `zig_test`'s `split` can be a root of its own: a Zig file beside `src`, one of the `imports`, named once, and not `src`, whose
    cases always have an action of their own. `src`, `imports` and `split` are paths from the package. `tools`: the names of the
    tools the test runs (`env_tools`, `exec_tools`), of which a test with a `split` has none: a test that runs tools is a validation, one result."""
    if split and tools:
        refuse("{}: split, in a test that runs tools ({}): such a test is a validation, whose result is of one action".format(who, ", ".join(tools)))
    seen = {}
    for f in split:
        if f == src:
            refuse("{}: split names the test's own src {}, whose cases always run in an action of their own".format(who, f))
        elif f in seen:
            refuse("{}: split names {} twice".format(who, f))
        elif not f.endswith(".zig"):
            refuse("{}: split names {}, which is not a Zig file".format(who, f))
        elif f.split("/")[:-1] != src.split("/")[:-1]:
            refuse("{}: split names {}, which is not beside {}: as a root it could not import the files {} imports".format(who, f, src, src))
        elif f not in imports:
            refuse("{}: split names {}, which is not one of the imports".format(who, f))
        seen[f] = True

def check_shards(who, src, split, shards, refuse = fail):
    """`shards` ({file: how many actions its cases are spread over}) names files that have an action of their own, `src` or one of a not empty `split`,
    each with a number of actions that makes sense: 2 or more."""
    for f, n in shards.items():
        if not split:
            refuse("{}: shards names {}, and the test has no split: without one it is one action".format(who, f))
        elif f != src and f not in split:
            refuse("{}: shards names {}, which is neither the test's src nor one of its split".format(who, f))
        elif n < 2:
            refuse("{}: shards gives {} {} action(s): it is for a file whose cases take 2 or more".format(who, f, n))

def zig_closure(where, deps, refuse = fail):
    """The modules `deps` (ZigModuleInfo of the direct deps, in order) reach,
    each once, direct ones first. Refuses when two different targets of one
    import name are reached."""
    out = []
    labels = {}
    for dep in deps:
        for e in [struct(name = dep.name, label = dep.label, root = dep.root, inputs = dep.inputs, passed = dep.passed, deps = dep.deps, links = dep.links)] + dep.closure:
            if e.name in labels:
                if labels[e.name] != e.label:
                    refuse("{}: two different modules are imported as \"{}\": {} and {} (a zig_module's import name is its target name)".format(where, e.name, labels[e.name], e.label))
                continue
            labels[e.name] = e.label
            out.append(e)
    return out

def check_c_lib_target(who, lib, lib_target, target, refuse = fail):
    """A C library (`zig_c_library`) a compile links through a module's `c_libs` was compiled for the compile's own zig target: objects of
    another target, or of another libc, do not link (or link and call the wrong libc)."""
    if lib_target != target:
        refuse("{}: the C library {} is compiled for {}, not {}: give the zig_c_library the target of what links it".format(who, lib, repr(lib_target), repr(target)))

def check_exe_target(who, exe, got, expect, refuse = fail):
    """The executable `exe` is built for the zig target triple `expect`."""
    if got != expect:
        refuse("{}: {} is built for {}, not {}".format(who, exe, repr(got), repr(expect)))

def check_same_tests(who, exe, got_tests, same_as, want_tests, refuse = fail):
    """A cross-built copy of a program waits for exactly the unit tests of the program it copies, and that program has some."""
    if not want_tests or got_tests != want_tests:
        refuse("{}: {} waits for the unit tests {}, not those of {} ({}; an empty list is refused too)".format(who, exe, got_tests, same_as, want_tests))
