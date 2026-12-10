"""What `proto_descriptors` and `docs_site` (defs.bzl) refuse at analysis, and the check of the docs_site fixture's action graph
(ci/docs_site.bzl), each check taking the way it refuses (`fail` by default) so that BUCK can test the
refusal (rules/rust/refusal.bzl)."""

def check_dump(who, dump, outputs, refuse = fail):
    """`dump` is run as its target's default output, so it must have exactly one."""
    if outputs != 1:
        refuse("{}: dump {} has {} default outputs; proto_descriptors runs the program that is its one default output".format(who, dump, outputs))

def check_program(who, program, outputs, refuse = fail):
    """A tool or runner of `docs_site` is bound by its target's one default output, the path `docblocks run` links or runs, so it must have exactly one."""
    if outputs != 1:
        refuse("{}: {} has {} default outputs; docs_site binds the program that is its one default output".format(who, program, outputs))

def check_page_actions(who, actions, pages, refuse = fail):
    """`actions` maps each block target of a docs_site to the pages its action takes as inputs; `pages` maps each page to its block target.
    An edit of a page re-runs exactly the actions that take it, so each page must be an input of its own block action and of no other, and each
    block action must take exactly one page: then a page edit re-runs one block action."""
    for target in sorted(actions.keys()):
        taken = sorted(actions[target])
        if len(taken) != 1:
            refuse("{}: the block action of {} takes {} pages ({}); it must take exactly one, so an edit of one page re-runs one block action".format(who, target, len(taken), ", ".join(taken)))
    for page in sorted(pages.keys()):
        takers = sorted([t for t in actions.keys() if page in actions[t]])
        if takers != [pages[page]]:
            refuse("{}: an edit of {} re-runs {} block action(s) ({}); it must re-run exactly one, that of {}".format(who, page, len(takers), ", ".join(takers), pages[page]))
