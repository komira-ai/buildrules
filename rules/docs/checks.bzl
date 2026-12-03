"""What `proto_descriptors` (defs.bzl) refuses at analysis, each check taking the way it refuses (`fail` by default) so that BUCK can test the
refusal (rules/rust/refusal.bzl)."""

def check_dump(who, dump, outputs, refuse = fail):
    """`dump` is run as its target's default output, so it must have exactly one."""
    if outputs != 1:
        refuse("{}: dump {} has {} default outputs; proto_descriptors runs the program that is its one default output".format(who, dump, outputs))
