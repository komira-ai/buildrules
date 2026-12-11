"""one_page_change_reruns_one_action: the action graph of the docs_site fixture (rules/docs/tests/fixture) holds one block action per page.

An action runs again exactly when one of its inputs changes. So an edit of one page runs one block action again when each block action takes
exactly one page and each page is taken by its own block action and by no other. This reads the `docs_blocks` actions of the fixture's block
targets, finds the pages among the words of each command (a source is given by its repository path), and applies `check_page_actions`
(rules/docs/checks.bzl, whose analysis tests in rules/docs/BUCK hold that it refuses an action of two pages or of none, a page of no action and
a page in another's action). The pages are those the fixture's `:docs_manifest` is given, every Markdown file of the package, so a page with
no block target is found too.
"""

load("@buildrules//rules/docs:checks.bzl", "check_page_actions")

FIXTURE = "//rules/docs/tests/fixture"
PLATFORM = "buildrules//platforms:linux_x86_64"

# The category of the action of a block target (rules/docs/defs.bzl, `_docs_blocks`).
BLOCKS_CATEGORY = "docs_blocks"

def _words(action):
    """The words of an action's command, quotes taken off: the command is an opaque attribute that prints as `[arg, arg, ...]`."""
    return [w.strip("\"") for w in str(action.attrs.cmd).lstrip("[").rstrip("]").split(", ")]

def _path(attr):
    """The repository path of a source attribute, which prints as `<source artifact PATH>`."""
    text = str(attr).strip("\"")
    if text.startswith("<source artifact ") and text.endswith(">"):
        text = text[len("<source artifact "):-1]
    return text

def _pages(ctx):
    """The repository paths of the pages the fixture's manifest check is given."""
    node = ctx.configured_targets(FIXTURE + ":docs_manifest", target_platform = PLATFORM)
    return sorted([_path(p) for p in node.resolved_attrs_eager(ctx).pages])

def docs_site_problems(ctx):
    """Every way an edit of one page of the fixture would run more or fewer than one block action again: a list of strings, empty when it holds."""
    problems = []
    pages = _pages(ctx)
    if len(pages) < 2:
        return ["{}:docs_manifest is given {} page(s) ({}): the check needs two pages or more to hold anything".format(FIXTURE, len(pages), pages)]
    blocks = ctx.uquery().eval("kind('^_docs_blocks$', {}:)".format(FIXTURE))
    actions = {}
    own = {}
    for target in blocks:
        label = str(target.label)
        node = ctx.configured_targets(label, target_platform = PLATFORM)
        page = _path(node.resolved_attrs_eager(ctx).page)
        found = [a for a in ctx.aquery().all_actions([node]) if str(a.attrs.category) == BLOCKS_CATEGORY]
        if len(found) != 1:
            problems.append("{}: {} `{}` actions, not one".format(label, len(found), BLOCKS_CATEGORY))
            continue
        words = _words(found[0])
        actions[label] = [p for p in pages if p in words]
        own[page] = label
    for p in pages:
        if p not in own:
            own[p] = "(no block target)"
    refusals = []
    check_page_actions("one_page_change_reruns_one_action", actions, own, refuse = refusals.append)
    return problems + refusals
