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
  proto_descriptors   runs `<dump> --out descriptors.binpb` (proto_descriptors_run.zig) with an empty environment in an empty directory,
                      and the target is that file, the bytes the dump wrote. The directory is the action's output; the target's default
                      output is the file in it, so a rule that is to read the set (`protodoc pages`, and later the MCP catalog) takes it
                      as it takes any file.
"""

load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64", "TOOL_EXEC")
load(":checks.bzl", "check_dump")

# files: the repository paths of the files the target lists (its srcs), sorted. marker: the sha256 of the srcs, written only after the run
# passed.
DocExamplesInfo = provider(fields = ["files", "marker"])

def _repo_path(where, package, src):
    """The repository path of `src`, a file of the tree; a file a rule makes is refused, as a listing names files of the tree."""
    if not src.is_source:
        fail("{}: {} is made by a rule, not a file of the tree: doc_examples lists the files of the tree its run tests".format(where, src))
    return (package + "/" if package else "") + src.short_path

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
    cmd = cmd_args(ctx.attrs._docblocks[RunInfo], "examples", "--docs", ctx.attrs.docs, "--report", report.as_output())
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
