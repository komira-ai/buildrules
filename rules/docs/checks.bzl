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

def check_bindings(who, tools, runners, refuse = fail):
    """`tools` and `runners` are the names `docs_site` binds as tools and as runners. A `[[binding]]` has one kind, so a name is a tool or a
    runner, not both."""
    for n in sorted(tools):
        if n in runners:
            refuse("{}: `{}` is bound as a tool and as a runner; a [[binding]] has one kind".format(who, n))

def check_cli(who, cli, commands, tools, refuse = fail):
    """`cli` is the name `docs_site` writes the command reference of (`[api] cli` of docs.toml), `commands` the commands it gives, and `tools`
    the names it binds as tools. The reference runs the program a tool is bound to, so `cli` must be one of `tools`, and commands without
    `cli` would be the commands of no program."""
    if cli == None:
        if commands:
            refuse("{}: `cli_commands` is given without `cli`; name the tool whose command reference they are".format(who))
        return
    if cli not in tools:
        refuse("{}: `cli` is `{}`, which is not one of `tools` ({}); the command reference runs the program of a tool".format(who, cli, ", ".join(sorted(tools)) or "none"))

def check_interpreters(who, langs, known, refuse = fail):
    """`langs` are the languages `docs_site` is given an interpreter of, and `known` those `docblocks run` takes an interpreter of by a flag of
    its own (defs.bzl, `_INTERPRETER_FLAGS`). Any other language runs through a runner docs.toml names and the call binds in `runners`."""
    for lang in sorted(langs):
        if lang not in known:
            refuse("{}: `{}` has no interpreter flag in docblocks run (only {}); bind its runner in `runners` and name it in docs.toml".format(who, lang, ", ".join(sorted(known))))

def check_page_targets(who, targets, refuse = fail):
    """`targets` maps each page to the name of its block target (defs.bzl, `docs_page_target`). Two pages whose paths come to one name would
    be one target, so each name must be the target of one page."""
    seen = {}
    for page in sorted(targets.keys()):
        target = targets[page]
        if target in seen:
            refuse("{}: the pages {} and {} are both the target {}; rename one".format(who, seen[target], page, target))
        else:
            seen[target] = page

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

def check_api(who, protos, has_descriptors, has_allow_file, require_comments, refuse = fail):
    """The API of a `docs_site` call. `protos` (the `.proto` files of docs.toml's `[api] protos`) and the descriptor set the reference pages
    are written from (`has_descriptors`) come together: render takes the pages exactly when docs.toml names protos. An allow file of
    undocumented elements is read only when comments are required. (`cli`, the command reference, is check_cli's.)"""
    if protos and not has_descriptors:
        refuse("{}: `protos` is given and `descriptors` is not; the API pages are written from the descriptor set of the protos".format(who))
    if has_descriptors and not protos:
        refuse("{}: `descriptors` is given and `protos` is not; list the .proto files docs.toml's `[api] protos` names".format(who))
    if has_allow_file and not require_comments:
        refuse("{}: `allow_undocumented` is given and `require_comments` is False; the allow file lists the exceptions to required comments".format(who))
