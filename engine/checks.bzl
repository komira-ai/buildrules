"""What `engine_module()` (defs.bzl) holds a module's tests to, as functions of plain values.

Each check takes the values it judges and `refuse`, which is `fail` in a rule: the build stops at the first refusal, with its message. A test passes a
recorder instead (rules/rust/refusal.bzl) and reads what was refused (engine/BUCK).
"""

# How the name of a test file ends that holds what the other test files of its module share, and no case (ci/engine_names_check.zig refuses one).
KIT = "kit_test.zig"

def case_files(files):
    """The files of `files` that hold a module's cases: each `*_test.zig` that is not a kit (`KIT`)."""
    return [f for f in files if f.endswith("_test.zig") and not f.endswith(KIT)]

def check_runs_every_test_file(who, files, ran, mac, refuse = fail):
    """Every case file (`case_files`) of `files`, the Zig files of a module's directory, is one `:unit` runs the cases of: `ran`, the files it runs,
    or one of `mac`, the files that hold cases for a Mac alone. A file left out of `test_srcs` is refused here: its cases would run nowhere, and nothing else would say so."""
    missing = [f for f in case_files(files) if f not in ran + mac]
    if missing:
        refuse("{}: :unit does not run the cases of {}: name each in test_srcs".format(who, ", ".join(missing)))
