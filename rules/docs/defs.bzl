"""The rules of the documentation tools (rules/docs/README.md): the examples of a repository's documentation, tested by the build, and the
one FileDescriptorSet of a repository's protobuf API, written by that repository's dump binary.

  doc_examples        lists example files (`srcs`) and runs a test program (`run`) as a build action, through `check marker` (rules/check). Its
                      marker, `<name>.sha256`, holds the sha256 of the srcs (`docblocks digest`, tools/docs/docblocks) and is written only after
                      the run passed, so the marker exists only for a run that passed on exactly these inputs, and a cache hit of it means
                      that. The rule writes no other file: an expected output the run compares with is a hand-written src, never written by
                      the build.
  doc_examples_check  holds the roots of `[examples]` of a docs.toml to the doc_examples targets: each file under a root (the build globs them
                      into `files`) that no target of `examples` lists fails the build with `example-untested` (`docblocks examples`). It
                      builds the marker of every target it is given, so it is green only when every example is listed and every run passed.
  docs_check          runs the docblocks a repository pins (a release's executable, by its sha256 and size) on a linux x86_64 execution
                      platform: `docblocks selftest-pass --report <name>.json` (rules/docs/README.md, "docs_check"; RELEASING.md, "The docs
                      tools").
  docs_site           a macro: the checks of a repository's documentation (`docblocks manifest`, `docblocks links`, `doc_examples_check`, and
                      one `docblocks run` action per page) and a target that groups them; the reference pages of its API (`protodoc
                      pages` on its descriptor set, comments required but where a shrink-only allow file lists them) and the command
                      reference of its command line (`cli_reference`) when it names one; the bundle of its skill (`skillbundle assemble`)
                      when it has one; the site, `docsite render`'s dist, written only once every check passed, check-dist on it and the
                      bundle of its held publish script; the check that two renders of the same tree at two paths are the same bytes
                      (`docs_repro`); and its MCP server, the program and the catalog it reads beside it, red with mcp-off when docs.toml
                      declares none (rules/docs/README.md, "docs_site").
  docs_repro          renders a site twice, from copies of its tree at two paths into two directories, and holds the two to each
                      other with `dist_same` (dist_same.zig): the same paths and the same bytes, or red naming each that differs. Its
                      one output, the listing of the files, is written only when they are the same.
  proto_descriptors   runs `<dump> --out descriptors.binpb` (proto_descriptors_run.zig) with an empty environment in an empty directory,
                      and the target is that file, the bytes the dump wrote. The directory is the action's output; the target's default
                      output is the file in it, so a rule that is to read the set (`protodoc pages`, the MCP catalog of docs_site) takes it
                      as it takes any file.
"""

load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64", "TOOL_EXEC")
load(":checks.bzl", "check_api", "check_bindings", "check_cli", "check_dump", "check_interpreters", "check_page_targets", "check_program")
load(":site_label.bzl", "DOCS_SITE_LABEL")

# files: the repository paths of the files the target lists (its srcs), sorted. marker: the sha256 of the srcs, written only after the run
# passed.
DocExamplesInfo = provider(fields = ["files", "marker"])

def _repo_path(where, package, src):
    """The repository path of `src`, a file of the tree; a file a rule makes is refused, as a listing names files of the tree."""
    if not src.is_source:
        fail("{}: {} is made by a rule, not a file of the tree: doc_examples lists the files of the tree its run tests".format(where, src))
    return (package + "/" if package else "") + src.short_path

def _tree_path(package, src):
    """`src`, a docs.toml or a page, on a command line by its repository path, the file a hidden input: docblocks and docsite take a page by
    the path docs.toml names it with, and Buck2 writes a file of the root package (README.md) as `./README.md`. A file a rule makes is
    given as it is."""
    if not src.is_source:
        return src
    return cmd_args((package + "/" if package else "") + src.short_path, hidden = src)

def _doc_examples_impl(ctx):
    where = str(ctx.label.raw_target())
    if not ctx.attrs.srcs:
        fail("{}: srcs is empty: a doc_examples target lists the example files its run tests".format(where))
    files = sorted([_repo_path(where, ctx.label.package, s) for s in ctx.attrs.srcs])

    # The run: the program and its arguments in the action's working directory, where each src is at its path; with a scratch directory of its
    # own (TMPDIR and HOME). `passed` is written only when it exits 0; when it fails, what it wrote (stdout, then stderr) is written to the
    # action's stdout (`--capture`), so the failure says why.
    passed = ctx.actions.declare_output(ctx.label.name + ".passed")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._check_exe[RunInfo],
            "marker",
            "--out",
            passed.as_output(),
            "--private-scratch",
            "--capture",
            "--",
            ctx.attrs.run[RunInfo],
            ctx.attrs.args,
            hidden = ctx.attrs.srcs,
        ),
        category = "doc_examples_run",
    )

    # The marker: the digest of the srcs, made only once `passed` is there (an input of the action).
    marker = ctx.actions.declare_output(ctx.label.name + ".sha256")
    ctx.actions.run(
        cmd_args(ctx.attrs._docblocks[RunInfo], "digest", "--out", marker.as_output(), "--src", ctx.attrs.srcs, hidden = [passed]),
        category = "doc_examples_marker",
    )
    return [DefaultInfo(default_output = marker), DocExamplesInfo(files = files, marker = marker)]

doc_examples = rule(
    impl = _doc_examples_impl,
    doc = "Lists example files and runs a test program over them as a build action; the marker, the sha256 of the files, exists only if the run passed.",
    attrs = {
        # The arguments of the program: the example files by their repository paths, say (the run starts in the action's working directory).
        "args": attrs.list(attrs.arg(), default = []),
        # A test program (an executable target, `RunInfo`): exit 0 is a pass, anything else a failure.
        "run": attrs.dep(providers = [RunInfo]),
        # The example files the run tests, files of the tree, and the expected files it compares with, written by hand.
        "srcs": attrs.list(attrs.source()),
        "_check_exe": attrs.exec_dep(default = "buildrules//rules/check:check", providers = [RunInfo]),
        "_docblocks": attrs.exec_dep(default = "buildrules//tools/docs/docblocks:docblocks", providers = [RunInfo]),
    },
)

def _doc_examples_check_impl(ctx):
    where = str(ctx.label.raw_target())
    files = sorted([_repo_path(where, ctx.label.package, f) for f in ctx.attrs.files])
    listed = {}
    for e in ctx.attrs.examples:
        for f in e[DocExamplesInfo].files:
            listed[f] = True
    report = ctx.actions.declare_output(ctx.label.name + ".json")
    cmd = cmd_args(ctx.attrs._docblocks[RunInfo], "examples", "--docs", _tree_path(ctx.label.package, ctx.attrs.docs), "--report", report.as_output())
    if files:
        cmd.add("--file", files)
    if listed:
        cmd.add("--listed", sorted(listed.keys()))
    ctx.actions.run(
        cmd_args(cmd, hidden = [e[DocExamplesInfo].marker for e in ctx.attrs.examples]),
        category = "doc_examples_check",
    )
    return [DefaultInfo(default_output = report)]

doc_examples_check = rule(
    impl = _doc_examples_check_impl,
    doc = "Fails with example-untested for each file under a root of [examples] in docs.toml that no doc_examples target lists.",
    attrs = {
        # The docs.toml whose `[examples] roots` are held.
        "docs": attrs.source(),
        # The doc_examples targets; their markers are built too.
        "examples": attrs.list(attrs.dep(providers = [DocExamplesInfo]), default = []),
        # The files on disk under the roots, files of the tree in this package: `glob(["<root>/**"])`. A glob does not go into a package below
        # (a directory with a BUCK file), so a root is held whole only by a check in the package that holds it.
        "files": attrs.list(attrs.source(), default = []),
        # The labels of the target: `docs_site` gives each it makes DOCS_SITE_LABEL (site_label.bzl), which the affected-target selector
        # (rules/affected) queries.
        "labels": attrs.list(attrs.string(), default = []),
        "_docblocks": attrs.exec_dep(default = "buildrules//tools/docs/docblocks:docblocks", providers = [RunInfo]),
    },
)

def _docs_check_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".json")
    ctx.actions.run(
        cmd_args(ctx.attrs.docblocks[RunInfo], "selftest-pass", "--report", report.as_output()),
        category = "docblocks",
        identifier = ctx.label.name,
    )
    return [DefaultInfo(default_output = report)]

_docs_check = rule(
    impl = _docs_check_impl,
    attrs = {
        # The docblocks executable to run: a `pinned_file(executable = True)` of a release's asset, or any target that runs it.
        "docblocks": attrs.exec_dep(providers = [RunInfo]),
    },
)

def docs_check(name, docblocks, visibility = None):
    """The report of the docs check of the package, written by the pinned `docblocks`; its execution platform is fixed (linux x86_64)."""
    extra = {} if visibility == None else {"visibility": visibility}
    _docs_check(name = name, docblocks = docblocks, exec_compatible_with = LINUX_X86_64, **extra)

def _proto_descriptors_impl(ctx):
    outputs = ctx.attrs.dump[DefaultInfo].default_outputs
    check_dump(ctx.label.raw_target(), ctx.attrs.dump.label.raw_target(), len(outputs))
    out = ctx.actions.declare_output("descriptors", dir = True)
    ctx.actions.run(
        # The dump's RunInfo is an input too: the files it runs with (its hidden inputs) reach the worker with it.
        cmd_args(ctx.attrs._run[RunInfo], "--dump", outputs[0], "--dir", out.as_output(), hidden = ctx.attrs.dump[RunInfo]),
        category = "proto_descriptors",
    )
    return [DefaultInfo(default_output = out.project("descriptors.binpb"))]

proto_descriptors_rule = rule(
    impl = _proto_descriptors_impl,
    attrs = {
        # The dump binary: a target whose one default output is the program (a Rust or Zig binary), built for the platform the action runs on.
        "dump": attrs.exec_dep(providers = [RunInfo]),
        "_run": attrs.exec_dep(default = "buildrules//rules/docs:proto_descriptors_run", providers = [RunInfo]),
    },
)

def proto_descriptors(**kwargs):
    """`proto_descriptors_rule`, run on the tool execution platform (rules/core/platform.bzl, `TOOL_EXEC`) unless the call says otherwise."""
    if "exec_compatible_with" not in kwargs:
        kwargs["exec_compatible_with"] = TOOL_EXEC
    proto_descriptors_rule(**kwargs)

# ---- docs_site ------------------------------------------------------------------------------------------------------------------------
# The checks of a repository's documentation, one target each (rules/docs/README.md, "docs_site"). Every action runs the docblocks of this
# commit on a linux x86_64 execution platform, and each writes its report only when it found nothing, so a cached build of a check means it
# passed on exactly the same inputs.

# The interpreters `docblocks run` takes by a flag of their own (tools/docs/README.md, "docblocks run"), by language.
_INTERPRETER_FLAGS = {"mojo": "--mojo", "python": "--python", "sh": "--sh"}

# The kind of a binding (`[[binding]] kind`, `docblocks manifest --bind NAME=KIND`): each name of `tools` is a command, each of `runners` a runner.
_TOOL_KIND = "command"
_RUNNER_KIND = "runner"

def _program(where, dep):
    """The one default output of `dep`: the path docblocks links (a tool) or runs (a runner)."""
    outputs = dep[DefaultInfo].default_outputs
    check_program(where, str(dep.label.raw_target()), len(outputs))
    return outputs[0]

def _docs_manifest_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".json")

    # `manifest` writes its marker beside the report, `<report>.sha256`, only when it found nothing.
    marker = ctx.actions.declare_output(ctx.label.name + ".json.sha256")
    # The protos `[api] protos` names are read by their repository paths (api-proto-missing, excluded-unused), so they are inputs.
    cmd = cmd_args(ctx.attrs._docblocks[RunInfo], "manifest", "--docs", _tree_path(ctx.label.package, ctx.attrs.docs), "--report", report.as_output(), hidden = [marker.as_output()] + ctx.attrs.protos)
    if ctx.attrs.pages:
        cmd.add("--page", [_tree_path(ctx.label.package, p) for p in ctx.attrs.pages])
    if ctx.attrs.binds:
        cmd.add("--bind", ["{}={}".format(n, ctx.attrs.binds[n]) for n in sorted(ctx.attrs.binds.keys())])

    # The program whose command reference the site carries (the call's `cli`): `manifest` holds it to `[api] cli` both ways
    # (cli-reference-missing), so docs.toml and the call never disagree on it unsaid.
    if ctx.attrs.cli_reference != None:
        cmd.add("--cli-reference", ctx.attrs.cli_reference)
    ctx.actions.run(cmd, category = "docs_manifest")
    return [DefaultInfo(default_output = report, other_outputs = [marker])]

_docs_manifest = rule(
    impl = _docs_manifest_impl,
    attrs = {
        # Each name the build binds and its kind: `--bind NAME=KIND`, held both ways to the `[[binding]]`s of `docs`.
        "binds": attrs.dict(attrs.string(), attrs.string(), default = {}),
        # The call's `cli`, the program whose command reference the site carries: `--cli-reference NAME`, given exactly when there is one.
        "cli_reference": attrs.option(attrs.string(), default = None),
        "docs": attrs.source(),
        # The Markdown files on disk: every page under a root, excluded ones too.
        "pages": attrs.list(attrs.source(), default = []),
        # The .proto files of `[api] protos`: `manifest` reads each (the methods `[api.excluded]` names must be declared by one).
        "protos": attrs.list(attrs.source(), default = []),
        # The labels of the target: `docs_site` gives each it makes DOCS_SITE_LABEL (site_label.bzl), which the affected-target selector
        # (rules/affected) queries.
        "labels": attrs.list(attrs.string(), default = []),
        "_docblocks": attrs.exec_dep(default = "buildrules//tools/docs/docblocks:docblocks", providers = [RunInfo]),
    },
)

def _docs_links_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".json")

    # The files under the example roots are read where a link names one, so they are inputs.
    cmd = cmd_args(ctx.attrs._docblocks[RunInfo], "links", "--docs", _tree_path(ctx.label.package, ctx.attrs.docs), "--report", report.as_output(), hidden = ctx.attrs.example_files)
    if ctx.attrs.pages:
        cmd.add("--page", [_tree_path(ctx.label.package, p) for p in ctx.attrs.pages])
    if ctx.attrs.example_roots:
        cmd.add("--example-root", ctx.attrs.example_roots)
    ctx.actions.run(cmd, category = "docs_links")
    return [DefaultInfo(default_output = report)]

_docs_links = rule(
    impl = _docs_links_impl,
    attrs = {
        "docs": attrs.source(),
        # The repository paths of the example roots: `[examples] roots` of `docs`, held both ways by docblocks.
        "example_roots": attrs.list(attrs.string(), default = []),
        # The files under the example roots.
        "example_files": attrs.list(attrs.source(), default = []),
        "pages": attrs.list(attrs.source(), default = []),
        # The labels of the target: `docs_site` gives each it makes DOCS_SITE_LABEL (site_label.bzl), which the affected-target selector
        # (rules/affected) queries.
        "labels": attrs.list(attrs.string(), default = []),
        "_docblocks": attrs.exec_dep(default = "buildrules//tools/docs/docblocks:docblocks", providers = [RunInfo]),
    },
)

def _docs_blocks_impl(ctx):
    where = str(ctx.label.raw_target())
    report = ctx.actions.declare_output(ctx.label.name + ".json")

    # The work directory of the run: bin/ (the tools), lang/ (the interpreters), text/ and dirs/ (each block's own); made by docblocks.
    work = ctx.actions.declare_output(ctx.label.name + ".work", dir = True)
    cmd = cmd_args(
        ctx.attrs._docblocks[RunInfo],
        "run",
        "--docs",
        _tree_path(ctx.label.package, ctx.attrs.docs),
        "--page",
        _tree_path(ctx.label.package, ctx.attrs.page),
        "--work",
        work.as_output(),
        "--report",
        report.as_output(),
    )
    for lang in sorted(ctx.attrs.interpreters.keys()):
        dep = ctx.attrs.interpreters[lang]
        cmd.add(_INTERPRETER_FLAGS[lang], cmd_args(_program(where, dep), hidden = dep[RunInfo]))

    # `--tool NAME=PROGRAM` puts a tool on the PATH of every block; `--bind NAME=PROGRAM` gives the program of a runner docs.toml names by its
    # [[binding]], which runs a block as `PROGRAM FILE DIR`.
    for flag, deps in [("--tool", ctx.attrs.tools), ("--bind", ctx.attrs.runners)]:
        if deps:
            cmd.add(flag, [cmd_args(_program(where, deps[n]), hidden = deps[n][RunInfo], format = n + "={}") for n in sorted(deps.keys())])
    ctx.actions.run(cmd, category = "docs_blocks", identifier = ctx.attrs.page.short_path)
    return [DefaultInfo(default_output = report, other_outputs = [work])]

_docs_blocks = rule(
    impl = _docs_blocks_impl,
    attrs = {
        "docs": attrs.source(),
        # The one page whose blocks this target runs: its action takes no other page, so an edit of another page does not re-run it.
        "page": attrs.source(),
        # The interpreter of `sh`, `python` and `mojo` blocks, by language (the macro refuses any other: check_interpreters).
        "interpreters": attrs.dict(attrs.string(), attrs.exec_dep(providers = [RunInfo]), default = {}),
        # The program of each runner docs.toml names, by the name of its [[binding]].
        "runners": attrs.dict(attrs.string(), attrs.exec_dep(providers = [RunInfo]), default = {}),
        # The tools on the PATH of every block, by name.
        "tools": attrs.dict(attrs.string(), attrs.exec_dep(providers = [RunInfo]), default = {}),
        # The labels of the target: `docs_site` gives each it makes DOCS_SITE_LABEL (site_label.bzl), which the affected-target selector
        # (rules/affected) queries.
        "labels": attrs.list(attrs.string(), default = []),
        "_docblocks": attrs.exec_dep(default = "buildrules//tools/docs/docblocks:docblocks", providers = [RunInfo]),
    },
)

def _docs_api_impl(ctx):
    # `protodoc pages` writes the API pages of the descriptor set into `api`, and nothing when it refuses one: a page over its cap, a name
    # no page path can be made of, and with --require-comments each element shown with no comment that the allow file does not list
    # (`undocumented-new`) and each name the allow file lists that is no such element (`allowlist-stale`): the list only shrinks.
    out = ctx.actions.declare_output("api", dir = True)
    cmd = cmd_args(ctx.attrs._protodoc[RunInfo], "pages", "--descriptors", ctx.attrs.descriptors, "--out", out.as_output(), "--cli-style", ctx.attrs.cli_style)
    if ctx.attrs.require_comments:
        cmd.add("--require-comments")
    if ctx.attrs.allow_undocumented:
        cmd.add("--allow-undocumented", ctx.attrs.allow_undocumented)
    ctx.actions.run(cmd, category = "docs_api")
    return [DefaultInfo(default_output = out)]

_docs_api = rule(
    impl = _docs_api_impl,
    attrs = {
        # The file of names of elements with no comment yet, one a line, which may only shrink: a file of the tree, written by hand.
        "allow_undocumented": attrs.option(attrs.source(), default = None),
        # How a method page names its command line (protodoc's --cli-style): `none` leaves it out, `hk` and `call` are protodoc's forms.
        "cli_style": attrs.enum(["call", "hk", "none"], default = "none"),
        # The FileDescriptorSet of the API: a `proto_descriptors` target, as a source (its one default output, which buck2 holds it to).
        "descriptors": attrs.source(),
        "labels": attrs.list(attrs.string(), default = []),
        "require_comments": attrs.bool(default = True),
        "_protodoc": attrs.exec_dep(default = "buildrules//tools/docs/protodoc:protodoc_cli", providers = [RunInfo]),
    },
)

def _docs_group_impl(ctx):
    outputs = []
    for d in ctx.attrs.checks:
        outputs.extend(d[DefaultInfo].default_outputs)
    return [DefaultInfo(default_outputs = outputs)]

_docs_group = rule(
    impl = _docs_group_impl,
    attrs = {
        "checks": attrs.list(attrs.dep(), default = []),
        # The labels of the target: `docs_site` gives each it makes DOCS_SITE_LABEL (site_label.bzl), which the affected-target selector
        # (rules/affected) queries.
        "labels": attrs.list(attrs.string(), default = []),
    },
)

# ---- the site docs_site writes ---------------------------------------------------------------------------------------------------------
# The site of a repository's documentation and what is made of it (rules/docs/README.md, "docs_site"): dist, written by `docsite render`
# only once every check above passed; check-dist's verdict on it; the bundle of the held publish script; and the gate of the site's MCP
# server. Each runs the docsite of this commit on a linux x86_64 execution platform.

def _dist_of(dep):
    """The directory `docsite render` wrote: the one default output of a `_docs_dist` target."""
    return dep[DefaultInfo].default_outputs[0]

def _docs_cli_impl(ctx):
    # `cli_reference` runs `<program> <words> --help` for each command, twice, each run in a new empty directory under `scratch` with an
    # environment of its own, and writes the page only when no help is refused (tools/docs/README.md, "cli_reference"): the action fails and
    # writes no page otherwise. `--command=` is the program itself.
    where = str(ctx.label.raw_target())
    page = ctx.actions.declare_output(ctx.label.name + ".md")
    scratch = ctx.actions.declare_output(ctx.label.name + ".scratch", dir = True)
    cmd = cmd_args(
        ctx.attrs._cli_reference[RunInfo],
        "--exe",
        cmd_args(_program(where, ctx.attrs.tool), hidden = ctx.attrs.tool[RunInfo]),
        "--name",
        ctx.attrs.tool_name,
        "--scratch",
        scratch.as_output(),
        "--out",
        page.as_output(),
    )
    for c in ctx.attrs.commands:
        cmd.add("--command=" + c)
    ctx.actions.run(cmd, category = "docs_cli")
    return [DefaultInfo(default_output = page, other_outputs = [scratch])]

_docs_cli = rule(
    impl = _docs_cli_impl,
    attrs = {
        # The commands whose help the page holds, in order, each its words after the program's name ("" is the program itself); none
        # means they are discovered from the program's own help (a clap `Commands:` block).
        "commands": attrs.list(attrs.string(), default = []),
        # The labels of the target: `docs_site` gives each it makes DOCS_SITE_LABEL (site_label.bzl), which the affected-target selector
        # (rules/affected) queries.
        "labels": attrs.list(attrs.string(), default = []),
        # The program: the tool of `tools` that `[api] cli` names.
        "tool": attrs.exec_dep(providers = [RunInfo]),
        # Its name, `[api] cli` of docs.toml: the H1 of the page and the first word of each H2.
        "tool_name": attrs.string(),
        "_cli_reference": attrs.exec_dep(default = "buildrules//tools/docs/cli_reference:cli_reference", providers = [RunInfo]),
    },
)

def _docs_skill_impl(ctx):
    # `skillbundle assemble` writes the skill of docs.toml's `[skill]` under `skill/`, its tree `<name>/` and tarball `<name>.tar.gz`, and
    # the report; it exits 1 with a refusal, so the action fails and writes no bundle. Every path it is given is a repository path, as
    # `docblocks links` takes them; the files under the example roots are read where the text links one, so they are inputs.
    bundle = ctx.actions.declare_output("skill", dir = True)
    report = ctx.actions.declare_output(ctx.label.name + ".json")
    cmd = cmd_args(
        ctx.attrs._skillbundle[RunInfo],
        "assemble",
        "--docs",
        _tree_path(ctx.label.package, ctx.attrs.docs),
        "--out",
        bundle.as_output(),
        "--report",
        report.as_output(),
        hidden = ctx.attrs.example_files,
    )
    if ctx.attrs.pages:
        cmd.add("--page", [_tree_path(ctx.label.package, p) for p in ctx.attrs.pages])
    if ctx.attrs.example_roots:
        cmd.add("--example-root", ctx.attrs.example_roots)

    # The command reference, `references/cli.md` of the bundle: given exactly when the call has `cli` (assemble refuses it, exit 2, unless
    # the skill includes `cli`, and a skill that includes `cli` without it).
    if ctx.attrs.cli:
        cmd.add("--cli", ctx.attrs.cli[DefaultInfo].default_outputs[0])
    ctx.actions.run(cmd, category = "docs_skill")
    return [DefaultInfo(default_output = bundle, other_outputs = [report])]

_docs_skill = rule(
    impl = _docs_skill_impl,
    attrs = {
        # The `_docs_cli` target of the site, when the call has `cli`: the command reference page cli_reference wrote.
        "cli": attrs.option(attrs.dep(), default = None),
        "docs": attrs.source(),
        # The repository paths of the example roots: `[examples] roots` of `docs`, held both ways by skillbundle.
        "example_roots": attrs.list(attrs.string(), default = []),
        # The files under the example roots.
        "example_files": attrs.list(attrs.source(), default = []),
        # The pages a link of the skill's text may name, and the text itself.
        "pages": attrs.list(attrs.source(), default = []),
        # The labels of the target: `docs_site` gives each it makes DOCS_SITE_LABEL (site_label.bzl), which the affected-target selector
        # (rules/affected) queries.
        "labels": attrs.list(attrs.string(), default = []),
        "_skillbundle": attrs.exec_dep(default = "buildrules//tools/docs/skillbundle:skillbundle", providers = [RunInfo]),
    },
)

def _site_tree(ctx, name):
    """The tree docs.toml names its files in, as the directory `name`: render reads every page and example file from the directory of
    `--docs` by the path docs.toml gives, a path from the repository's root, so the action is given a directory of its own that holds
    docs.toml at its root and each page and example file at its repository path. A docs.toml at the repository's root is at the same path
    in both."""
    where = str(ctx.label.raw_target())
    files = {_repo_path(where, ctx.label.package, f): f for f in ctx.attrs.pages + ctx.attrs.example_files}
    files["docs.toml"] = ctx.attrs.docs
    return ctx.actions.copied_dir(name, files)

def _docs_dist_impl(ctx):
    tree = _site_tree(ctx, ctx.label.name + ".tree")

    # dist: written only once every check of the site passed, each report a hidden input of the action. A check writes its report only
    # when it found nothing, so the action never runs while one is red, and a cache hit of dist means they all passed on these inputs.
    dist = ctx.actions.declare_output("dist", dir = True)
    checks = []
    for c in ctx.attrs.checks:
        checks.extend(c[DefaultInfo].default_outputs)
    cmd = cmd_args(
        ctx.attrs._docsite[RunInfo],
        "render",
        "--docs",
        cmd_args(tree, format = "{}/docs.toml"),
        "--out",
        dist.as_output(),
        hidden = checks,
    )

    # The skill's bundle, which render copies into skills/: given exactly when docs.toml has `[skill]` (render refuses either alone).
    if ctx.attrs.skill:
        cmd.add("--skill", ctx.attrs.skill[DefaultInfo].default_outputs[0])

    # The reference pages the build wrote: the API pages (`protodoc pages`' directory) and the command reference (cli_reference's page).
    if ctx.attrs.api:
        cmd.add("--api", ctx.attrs.api[DefaultInfo].default_outputs[0])
    if ctx.attrs.cli:
        cmd.add("--cli", ctx.attrs.cli[DefaultInfo].default_outputs[0])
    ctx.actions.run(cmd, category = "docs_render")
    return [DefaultInfo(default_output = dist)]

_docs_dist = rule(
    impl = _docs_dist_impl,
    attrs = {
        # The `_docs_api` target: its directory of API pages is render's --api.
        "api": attrs.option(attrs.dep(), default = None),
        # The checks of the site (the manifest, links, examples and block targets): their reports are hidden inputs of the render.
        "checks": attrs.list(attrs.dep(), default = []),
        # The `_docs_cli` target: its page is render's --cli.
        "cli": attrs.option(attrs.dep(), default = None),
        "docs": attrs.source(),
        # The files under the example roots: render copies each a page links to.
        "example_files": attrs.list(attrs.source(), default = []),
        # The labels of the target: `docs_site` gives each it makes DOCS_SITE_LABEL (site_label.bzl), which the affected-target selector
        # (rules/affected) queries.
        "labels": attrs.list(attrs.string(), default = []),
        "pages": attrs.list(attrs.source(), default = []),
        # The `_docs_skill` target of the site, when docs.toml has `[skill]`: the directory `skillbundle assemble` wrote.
        "skill": attrs.option(attrs.dep(), default = None),
        "_docsite": attrs.exec_dep(default = "buildrules//tools/docs/docsite:docsite", providers = [RunInfo]),
    },
)

def _docs_check_dist_impl(ctx):
    # `check marker` writes the marker only when `docsite check-dist` exits 0, and prints its refusals when it does not.
    passed = ctx.actions.declare_output(ctx.label.name + ".passed")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._check_exe[RunInfo],
            "marker",
            "--out",
            passed.as_output(),
            "--capture",
            "--",
            ctx.attrs._docsite[RunInfo],
            "check-dist",
            "--dist",
            _dist_of(ctx.attrs.dist),
        ),
        category = "docs_check_dist",
    )
    return [DefaultInfo(default_output = passed)]

_docs_check_dist = rule(
    impl = _docs_check_dist_impl,
    attrs = {
        "dist": attrs.dep(),
        "labels": attrs.list(attrs.string(), default = []),
        "_check_exe": attrs.exec_dep(default = "buildrules//rules/check:check", providers = [RunInfo]),
        "_docsite": attrs.exec_dep(default = "buildrules//tools/docs/docsite:docsite", providers = [RunInfo]),
    },
)

def _docs_publish_impl(ctx):
    # The bundle of the held publish script (tools/docs/docsite, `publish-script`): written only once check-dist passed on dist (its
    # marker, a hidden input). Nothing here publishes: the owner runs the script the bundle holds.
    bundle = ctx.actions.declare_output("publish", dir = True)
    ctx.actions.run(
        cmd_args(
            ctx.attrs._docsite[RunInfo],
            "publish-script",
            "--dist",
            _dist_of(ctx.attrs.dist),
            "--name",
            ctx.attrs.site_name,
            "--out",
            bundle.as_output(),
            hidden = ctx.attrs.checked[DefaultInfo].default_outputs,
        ),
        category = "docs_publish",
    )
    return [DefaultInfo(default_output = bundle)]

_docs_publish = rule(
    impl = _docs_publish_impl,
    attrs = {
        # The `_docs_check_dist` target of `dist`: its marker exists only when check-dist passed.
        "checked": attrs.dep(),
        "dist": attrs.dep(),
        "labels": attrs.list(attrs.string(), default = []),
        # The name of the script, publish_<site_name>.sh: lowercase letters, digits, `_` and `-` (docsite refuses any other, exit 2).
        "site_name": attrs.string(),
        "_docsite": attrs.exec_dep(default = "buildrules//tools/docs/docsite:docsite", providers = [RunInfo]),
    },
)

def _docs_mcp_impl(ctx):
    where = str(ctx.label.raw_target())
    package = ctx.label.package
    site = ctx.attrs.site_name

    # The tree docs.toml names its files in, as for the site: docs.toml at its root and each page, the instructions page one of them, at
    # its repository path. `docsite mcp-flags` writes the path of the instructions page from the directory of docs.toml, and
    # `protodoc catalog` reads it there.
    files = {_repo_path(where, package, f): f for f in ctx.attrs.pages}
    files["docs.toml"] = ctx.attrs.docs
    tree = ctx.actions.copied_dir(ctx.label.name + ".tree", files)

    # 1. The flags of `protodoc catalog`, one `--name=value` a line: `docsite mcp-flags` exits 1 with mcp-off for a docs.toml that declares
    # no [api.mcp] and with mcp-descriptors-missing for one that does when the site gives no `descriptors`. The manifest report is a
    # hidden input: it exists only when `docblocks manifest` found nothing, so mcp-needs-api and mcp-instructions-long, which only the
    # manifest knows, keep the action from running.
    flags = ctx.actions.declare_output(ctx.label.name + ".flags")
    descriptors = None
    cmd = cmd_args(ctx.attrs._docsite[RunInfo], "mcp-flags", "--docs", cmd_args(tree, format = "{}/docs.toml"), "--out", flags.as_output())
    if ctx.attrs.descriptors != None:
        outputs = ctx.attrs.descriptors[DefaultInfo].default_outputs
        if len(outputs) != 1:
            fail("{}: {} has {} default outputs; docs_site reads the FileDescriptorSet that is its one default output".format(where, ctx.attrs.descriptors.label.raw_target(), len(outputs)))
        descriptors = outputs[0]
        cmd.add("--descriptors", descriptors)
    ctx.actions.run(cmd_args(cmd, hidden = ctx.attrs.manifest_check[DefaultInfo].default_outputs), category = "docs_mcp_flags")

    # 2. The catalog, named for the program it is read by: `<site>-mcp.catalog.json` beside `<site>-mcp`. The descriptor set and the tree
    # (the instructions page) are inputs, as the flags file names them by path.
    catalog = ctx.actions.declare_output(site + "-mcp.catalog.json")
    inputs = [tree] if descriptors == None else [tree, descriptors]
    ctx.actions.run(
        cmd_args(
            ctx.attrs._protodoc[RunInfo],
            "catalog",
            "--flags-file",
            flags,
            "--out",
            catalog.as_output(),
            hidden = inputs,
        ),
        category = "docs_mcp_catalog",
    )

    # 3. The program: protomcp, byte for byte, copied (an executable stays one). protomcp started with no --catalog reads
    # `<its own path>.catalog.json`, so the catalog is a file beside it and nothing is appended to the program (appended bytes could
    # break the ad-hoc signature of a macOS binary).
    binary = ctx.actions.declare_output(site + "-mcp")
    ctx.actions.copy_file(binary, _program(where, ctx.attrs.protomcp))
    return [
        DefaultInfo(
            default_outputs = [binary, catalog],
            sub_targets = {
                "binary": [DefaultInfo(default_output = binary)],
                "catalog": [DefaultInfo(default_output = catalog)],
            },
        ),
        RunInfo(args = cmd_args(binary, hidden = catalog)),
    ]

_docs_mcp = rule(
    impl = _docs_mcp_impl,
    attrs = {
        "descriptors": attrs.option(attrs.dep(), default = None),
        "docs": attrs.source(),
        # The `_docs_manifest` target of the site: its report is a hidden input of the flags.
        "manifest_check": attrs.dep(),
        "pages": attrs.list(attrs.source(), default = []),
        # The program that is copied beside the catalog.
        "protomcp": attrs.dep(default = "buildrules//tools/docs/protomcp:protomcp_cli", providers = [RunInfo]),
        # The name of the site: the program is `<site_name>-mcp` and the catalog `<site_name>-mcp.catalog.json`.
        "site_name": attrs.string(),
        "_docsite": attrs.exec_dep(default = "buildrules//tools/docs/docsite:docsite", providers = [RunInfo]),
        "_protodoc": attrs.exec_dep(default = "buildrules//tools/docs/protodoc:protodoc_cli", providers = [RunInfo]),
    },
)

# The two places `:<name>_repro` renders the site at, each the directory of a copy of the tree and of its dist: two paths of two depths,
# so a path or its length written into the site makes the two renders differ.
_REPRO_PATHS = ["first", "second/deeper"]

def _docs_repro_impl(ctx):
    # The same tree copied to two paths and rendered into two directories, two actions; then dist_same (rules/docs/dist_same.zig) holds
    # the two dists to each other, the paths of their files and the bytes of each, and writes the listing of the files only when they are
    # the same. The renders take none of the reports of the checks: this target holds what the renderer writes, whatever the checks say.
    dists = []
    for at in _REPRO_PATHS:
        tree = _site_tree(ctx, at + "/tree")
        dist = ctx.actions.declare_output(at + "/dist", dir = True)
        cmd = cmd_args(ctx.attrs.renderer[RunInfo], "render", "--docs", cmd_args(tree, format = "{}/docs.toml"), "--out", dist.as_output())
        # The reference pages, as the site is given them (`_docs_dist`): the build writes them once, and both renders read the same.
        if ctx.attrs.api:
            cmd.add("--api", ctx.attrs.api[DefaultInfo].default_outputs[0])
        if ctx.attrs.cli:
            cmd.add("--cli", ctx.attrs.cli[DefaultInfo].default_outputs[0])

        # The skill's bundle, as `_docs_dist` gives it: render refuses `[skill]` without it.
        if ctx.attrs.skill:
            cmd.add("--skill", ctx.attrs.skill[DefaultInfo].default_outputs[0])
        ctx.actions.run(
            cmd,
            category = "docs_repro_render",
            identifier = at,
        )
        dists.append(dist)
    listing = ctx.actions.declare_output(ctx.label.name + ".files")
    ctx.actions.run(
        cmd_args(ctx.attrs._dist_same[RunInfo], "--first", dists[0], "--second", dists[1], "--out", listing.as_output()),
        category = "docs_repro",
    )
    return [DefaultInfo(default_output = listing)]

docs_repro_rule = rule(
    impl = _docs_repro_impl,
    doc = "Renders a site twice, from its tree at two paths into two directories, and fails on any path or byte that differs between them.",
    attrs = {
        # The `_docs_api` target, whose directory is render's --api, and the `_docs_cli` target, whose page is its --cli.
        "api": attrs.option(attrs.dep(), default = None),
        "cli": attrs.option(attrs.dep(), default = None),
        "docs": attrs.source(),
        "example_files": attrs.list(attrs.source(), default = []),
        "labels": attrs.list(attrs.string(), default = []),
        "pages": attrs.list(attrs.source(), default = []),
        # The program run as `<renderer> render --docs FILE --out DIR`: docsite. The tests of the rule give a variant of it with a defect
        # (rules/docs/tests/fixture_faulty/BUCK); `docs_site` gives none.
        "renderer": attrs.exec_dep(default = "buildrules//tools/docs/docsite:docsite", providers = [RunInfo]),
        # The `_docs_skill` target of the site, when docs.toml has `[skill]`: the directory `skillbundle assemble` wrote.
        "skill": attrs.option(attrs.dep(), default = None),
        "_dist_same": attrs.exec_dep(default = "buildrules//rules/docs:dist_same", providers = [RunInfo]),
    },
)

def docs_repro(**kwargs):
    """`docs_repro_rule` on a linux x86_64 execution platform unless the call says otherwise."""
    if "exec_compatible_with" not in kwargs:
        kwargs["exec_compatible_with"] = LINUX_X86_64
    docs_repro_rule(**kwargs)

def docs_page_target(name, page):
    """The name of the block target of `page` (a path relative to the package) in the docs_site `name`: `<name>_blocks_` and the path without
    `.md`, each character but a letter or digit made `_`: `docs/run-a-query.md` is `docs_blocks_docs_run_a_query`."""
    stem = page[:-len(".md")] if page.endswith(".md") else page
    return name + "_blocks_" + "".join([c if c.isalnum() else "_" for c in stem.elems()])

def docs_site(
        name,
        manifest,
        tools = {},
        runners = {},
        interpreters = {},
        examples = [],
        example_roots = [],
        pages = None,
        protos = None,
        descriptors = None,
        require_comments = True,
        allow_undocumented = None,
        api_cli_style = "none",
        protomcp = None,
        skill = False,
        cli = None,
        cli_commands = [],
        visibility = None):
    """The checks of a repository's documentation (rules/docs/README.md, "docs_site"):

      <name>_manifest          `docblocks manifest`: docs.toml against its schema and the pages, each binding both ways, and `cli`
                               against `[api] cli` both ways
      <name>_links             `docblocks links`: every link and anchor of the pages
      <name>_examples          `doc_examples_check`: every file under an example root is listed by a doc_examples target that passed
      <name>_blocks_<page>     `docblocks run`: the blocks of one page, one action and one report per page
      <name>_api               `protodoc pages`: the API pages of `descriptors`, red with undocumented-new and allowlist-stale (when
                               `descriptors` is given)
      <name>_check             all of the above
      <name>_cli               `cli_reference`, when `cli` is given: the command reference page of the tool `cli`, from its `--help`
      <name>_skill             `skillbundle assemble`, when `skill` is True: the bundle of the skill of docs.toml's `[skill]`, its tree
                               and tarball, with the command reference as `references/cli.md` when `cli` is given
      <name>                   `docsite render`: dist, the site, written only once every check above passed (their reports are hidden
                               inputs of the render), with the skill's tree and tarball under `skills/` when there is one
      <name>_check_dist        `docsite check-dist` on dist
      <name>_publish           `docsite publish-script` on dist, once check-dist passed: the bundle of the held publish script
      <name>_repro             `docsite render` twice, from the tree at two paths into two directories, and `dist_same` on the two:
                               red with `docs_repro: <path>: ...` for each path or byte that differs
      <name>_mcp               the MCP server of the site: `<name>-mcp`, the program (protomcp, copied), and `<name>-mcp.catalog.json`, the
                               catalog it reads (`protodoc catalog`), side by side in the target's output directory. `docsite mcp-flags`
                               is the first step, so the target is red with `mcp-off` when docs.toml declares no MCP server (`[api.mcp]`)

    Each target but `<name>_mcp` carries the label `docs_site` (site_label.bzl), by which the affected-target selector (rules/affected)
    finds them: `<name>_mcp` is red for every site that declares no MCP server, so no change selects it; it is built when asked for.

    `manifest` is the docs.toml; `tools` and `runners` bind the names of its `[[binding]]`s to targets (docs.toml holds no label): a tool is
    on the PATH of every block by its name, and a runner runs the blocks of the language docs.toml gives it, as `PROGRAM FILE DIR`.
    `interpreters` give the interpreter of `sh`, `python` and `mojo` blocks by language. `examples` are the doc_examples targets
    and `example_roots` the directories (relative to the package) of `[examples] roots`. `pages` are the Markdown files on disk, every
    `.md` file of the package by default. `protos` are the .proto files of `[api] protos`, which `manifest` reads: every `.proto` file of
    the package by default. `descriptors` is the target whose default output is the FileDescriptorSet of those protos (a
    `proto_descriptors` target): `protodoc pages` writes the API pages from it, comments required (`require_comments`, True by default)
    but on the elements the hand-written file `allow_undocumented` lists, a list that may only shrink, and `api_cli_style` is how a method
    page names its command line (protodoc's `--cli-style`, `none` by default, which writes none); the MCP catalog is made from it too, and
    a docs.toml whose `[api]` names protos, or that declares `[api.mcp]`, needs it (render refuses a docs.toml with `[api] protos` without the pages,
    exit 2). `[api.excluded]` is held by the manifest check to the methods of `protos` (excluded-unused). `protomcp` is the program the
    server is a copy of: `buildrules//tools/docs/protomcp:protomcp_cli` (linux x86_64) by default, or
    `buildrules//tools/docs/protomcp:protomcp_macos_arm64`. `skill` is True exactly when docs.toml has `[skill]` (render refuses either
    alone). `cli` is the name `[api] cli` of docs.toml gives, one of `tools`, and `cli_commands` the commands of its reference in order (""
    the program itself; none: discovered from a clap `Commands:` block); with `skill` too, the skill must include `cli` (assemble refuses
    the reference otherwise, exit 2). render puts the API pages and the command reference under /reference/ (tools/docs/README.md,
    "docsite"). A skill that includes `api` is not assembled here yet (`skillbundle assemble` stops, exit 2, without `--api`).
    """
    who = "docs_site " + name
    check_bindings(who, tools.keys(), runners.keys())
    check_interpreters(who, interpreters.keys(), _INTERPRETER_FLAGS.keys())
    check_api(who, descriptors != None, allow_undocumented != None, require_comments)
    check_cli(who, cli, cli_commands, tools.keys())
    package = native.package_name()
    prefix = package + "/" if package else ""
    pages = native.glob(["**/*.md"]) if pages == None else pages
    protos = native.glob(["**/*.proto"]) if protos == None else protos
    extra = {"labels": [DOCS_SITE_LABEL]}
    if visibility != None:
        extra["visibility"] = visibility
    binds = {n: _TOOL_KIND for n in tools}
    binds.update({n: _RUNNER_KIND for n in runners})
    example_files = native.glob([r + "/**" for r in example_roots]) if example_roots else []

    _docs_manifest(name = name + "_manifest", docs = manifest, pages = pages, protos = protos, binds = binds, cli_reference = cli, exec_compatible_with = LINUX_X86_64, **extra)
    _docs_links(
        name = name + "_links",
        docs = manifest,
        pages = pages,
        example_roots = [prefix + r for r in example_roots],
        example_files = example_files,
        exec_compatible_with = LINUX_X86_64,
        **extra
    )
    doc_examples_check(name = name + "_examples", docs = manifest, files = example_files, examples = examples, exec_compatible_with = LINUX_X86_64, **extra)
    checks = [":" + name + "_manifest", ":" + name + "_links", ":" + name + "_examples"]
    targets = {page: docs_page_target(name, page) for page in pages}
    check_page_targets(who, targets)
    for page in sorted(pages):
        target = targets[page]
        _docs_blocks(
            name = target,
            docs = manifest,
            page = page,
            interpreters = interpreters,
            runners = runners,
            tools = tools,
            exec_compatible_with = LINUX_X86_64,
            **extra
        )
        checks.append(":" + target)
    api = None
    if descriptors != None:
        api = ":" + name + "_api"
        _docs_api(
            name = name + "_api",
            descriptors = descriptors,
            require_comments = require_comments,
            allow_undocumented = allow_undocumented,
            cli_style = api_cli_style,
            exec_compatible_with = LINUX_X86_64,
            **extra
        )
        checks.append(api)
    _docs_group(name = name + "_check", checks = checks, **extra)
    cli_reference = ":" + name + "_cli" if cli != None else None
    if cli != None:
        _docs_cli(
            name = name + "_cli",
            tool = tools[cli],
            tool_name = cli,
            commands = cli_commands,
            exec_compatible_with = LINUX_X86_64,
            **extra
        )
    if skill:
        _docs_skill(
            name = name + "_skill",
            docs = manifest,
            pages = pages,
            example_roots = [prefix + r for r in example_roots],
            example_files = example_files,
            cli = cli_reference,
            exec_compatible_with = LINUX_X86_64,
            **extra
        )
    _docs_dist(
        name = name,
        docs = manifest,
        pages = pages,
        example_files = example_files,
        checks = checks,
        api = api,
        cli = cli_reference,
        skill = ":" + name + "_skill" if skill else None,
        exec_compatible_with = LINUX_X86_64,
        **extra
    )
    _docs_check_dist(name = name + "_check_dist", dist = ":" + name, exec_compatible_with = LINUX_X86_64, **extra)
    _docs_publish(
        name = name + "_publish",
        dist = ":" + name,
        checked = ":" + name + "_check_dist",
        site_name = name,
        exec_compatible_with = LINUX_X86_64,
        **extra
    )
    docs_repro(
        name = name + "_repro",
        docs = manifest,
        pages = pages,
        example_files = example_files,
        api = api,
        cli = cli_reference,
        skill = ":" + name + "_skill" if skill else None,
        **extra
    )
    mcp_extra = {} if visibility == None else {"visibility": visibility}
    mcp_args = {"descriptors": descriptors} if descriptors != None else {}
    if protomcp != None:
        mcp_args["protomcp"] = protomcp
    _docs_mcp(
        name = name + "_mcp",
        docs = manifest,
        pages = pages,
        manifest_check = ":" + name + "_manifest",
        site_name = name,
        exec_compatible_with = LINUX_X86_64,
        **dict(mcp_args, **mcp_extra)
    )
