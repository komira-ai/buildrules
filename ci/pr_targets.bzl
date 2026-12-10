"""The targets a run of the public CI (.github/workflows/ci.yml) builds and tests. Today every run builds the whole set //ci:all, whatever
it changes; ci/pr_targets_cases.bzl holds what a pull request should build instead.
"""

# The whole set: the build of every target the public runner can build (ci/BUCK).
AGGREGATE = "buildrules//ci:all"

def pr_labels(event, r, not_built):
    """The labels a run builds, and why: struct(labels, why). Every run builds the whole set."""
    _ = (r, not_built)
    return struct(labels = [AGGREGATE], why = "the whole set: a run of event `{}` builds every target".format(event))

def pr_targets(ctx, event, changed):
    """`pr_labels` for a run: the graph is not read."""
    _ = (ctx, changed)
    return pr_labels(event, None, {})
