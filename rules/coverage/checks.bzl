"""What the coverage rules refuse at analysis (zig_cover.bzl), as functions of plain values.

Each check takes the values it judges and `refuse`, which is `fail` in a rule: the build stops at the first refusal, with its message. A test passes a
recorder instead (rules/rust/refusal.bzl) and reads what was refused (rules/coverage/tests).
"""

def check_test_targets(who, test_targets, refuse = fail):
    """A package with no test has no coverage to measure."""
    if not test_targets:
        refuse("{}: test_targets is empty: a package with no test has no coverage to measure".format(who))

def check_limit(who, timeout_seconds, refuse = fail):
    """`timeout_seconds`, the time limit of a run under kcov, is a whole number of seconds above 0."""
    if type(timeout_seconds) != "int" or timeout_seconds <= 0:
        refuse("{}: timeout_seconds {} is not a whole number of seconds above 0 (set it to a few times the longest run; never lower it to make a run pass)".format(who, repr(timeout_seconds)))

def check_not_under_kcov(who, not_under_kcov, test_names, blocks, refuse = fail):
    """`not_under_kcov = {"<test target name>": {"<case name>": "<reason>"}}`: each key names a target of `test_targets`, each case has a name and a
    reason that is not blank, and the tests are built with block counters (zig's own runner, of a `blocks = False` build, cannot leave a case out)."""
    if not_under_kcov and not blocks:
        refuse("{}: not_under_kcov needs blocks = True: zig's own test runner cannot leave a case out".format(who))
    for target in sorted(not_under_kcov.keys()):
        if target not in test_names:
            refuse("{}: not_under_kcov names {}, which is not the name of a target of test_targets ({})".format(who, repr(target), ", ".join(sorted(test_names))))
        cases = not_under_kcov[target]
        if not cases:
            refuse("{}: not_under_kcov[{}] lists no case".format(who, repr(target)))
        for case in sorted(cases.keys()):
            if not case.strip():
                refuse("{}: not_under_kcov[{}] has a case with no name".format(who, repr(target)))
            if not cases[case].strip():
                refuse("{}: not_under_kcov[{}][{}] gives no reason: say why the case cannot run under kcov".format(who, repr(target), repr(case)))

def check_skips_given(who, target, cases, given, refuse = fail):
    """Every case of `not_under_kcov[target]` is given to some part of the test (zig_cover.bzl `_skips`): a name no part's filter builds would reach no
    runner, whose check of the names would then never see it."""
    for case in sorted(cases):
        if case not in given:
            refuse("{}: not_under_kcov[{}] names {}, which no part of the test builds (its file's filter is in no part): correct or remove the entry".format(who, repr(target), repr(case)))
