"""The coverage of Zig test targets, and the floor a package's coverage is held to (README.md, "Zig coverage").

`zig_coverage(name = "coverage", test_targets = [...], expect = [...])` runs each `zig_test` named in `test_targets` again, as the same compiles and the same
environment (its roots, target, data and tools), but built with block counters and under kcov (tools/zig_cover.zig, one action per test, and
per file of its `split`), and folds the reports of all of them into `coverage.txt`: lines hit and recorded per file, then the same for blocks, and the totals over `expect`, the
package's own sources. `<name>_floor` holds that text to the package's `coverage_floor.txt` (tools/cov_floor.zig): a fall below the floor fails; at or above it
passes, and above it the check says the floor may be raised.

Each run under kcov has a time limit, `timeout_seconds` (default `TIMEOUT_SECONDS`): a run that has not ended by then hung, since a test never waits on time, and
zig_cover stops it, prints the test that was running and every process of the run with its state, tracer and wchan, and fails the action
(tools/hang_report.zig). It ends a hang in minutes with the place it hung, where the executor's own limit would end it in an hour and say nothing.
Set it, per package, to a few times the longest run the package's coverage takes; never lower it to make a run pass.

A case that cannot run under kcov is listed in `not_under_kcov`, with the reason, and is left out of the coverage run only: see the attribute.

A part whose cases take long runs in shares, as its ordinary test does: the test's `shards` for the file spread its cases over that many actions
(the runner's `--shard`), and `sweep_shares` spreads the runs of each sweep instead, for a part one case of which is a long sweep (the runner's
`--sweep-share`; starlark/eval/testkit.zig asks for it). The shares build one executable; each writes the counter of every block, and one action
adds them up (`zig_cover merge`) into the block report one run of the whole part writes, so the figures are those of one run. Their line reports
go to the summary as they are: a line is hit when any report hit it, which is what one run's report says.

Block counters need the zig 0.15 of `rules/pins:zig_next` (0.12 has no `-ffuzz`); a package whose tests are built by 0.12 sets `blocks = False` and has lines
only. linux x86_64 only.
"""

load("@buildrules//rules/core:hang_limit.bzl", "HANG_LIMIT_S")
load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64")
load("@buildrules//rules/zig:zig.bzl", "ZigTestInfo")
load(":checks.bzl", "check_limit", "check_not_under_kcov", "check_skips_given", "check_sweep_shares", "check_test_targets")

# The default time limit, in seconds, of one run under kcov: the hang limit of every welded test (rules/core/hang_limit.bzl, 1800 s). A run of
# starlark/eval's tests under kcov on a hosted runner takes more than 600 s; a package whose run is longer still sets `timeout_seconds`.
TIMEOUT_SECONDS = HANG_LIMIT_S

def _file(dep):
    return dep[DefaultInfo].default_outputs[0]

def _skips(cases, filters):
    """The cases of `cases` (a test's `not_under_kcov` entry) that the part with the test filters `filters` builds: every case with no filter, else
    those whose name holds one of the filters (zig's `--test-filter`). The runner refuses a skip that names no case, so each part gets only its own."""
    return [c for c in sorted(cases.keys()) if not filters or [f for f in filters if f in c]]

def _cover(ctx, info, part, skips, reports, stamps, share = None):
    """Runs one part of a test (`ZigTestInfo.parts`) under coverage, leaving out the cases `skips`, or one share of it (`share`: the flag of zig_cover,
    `--shard` or `--sweep-share`, the share's number `k` and the number of shares `n`). Its line report is added to `reports`, its stamp to `stamps`;
    returns its block report, or a share's counters (None without blocks)."""
    name = part.name if share == None else "{}.{}{}of{}".format(part.name, "sweep" if share.flag == "--sweep-share" else "", share.k, share.n)
    lines = ctx.actions.declare_output(name + ".cobertura.xml")
    blk = ctx.actions.declare_output(name + (".blocks" if share == None else ".counters")) if ctx.attrs.blocks else None

    # zig_launch's own stamp: written when the tool succeeded, a file nothing reads.
    stamp = ctx.actions.declare_output(name + ".cover_ok")
    cmd = cmd_args(
        ctx.attrs._launcher[RunInfo],
        "run",
        "--busybox",
        info.busybox,
        "--exec",
        _file(ctx.attrs._cover),
        "--out",
        stamp.as_output(),
        "--stamp",
        "ok\n",
    )
    if info.data_manifest != None:
        cmd.add("--data", info.data_manifest, "--tools", info.tools_manifest)
    cmd.add(
        "--",
        "--zig",
        info.zig,
        "--target",
        info.target,
        "--root",
        part.root,
        "--kcov",
        _file(ctx.attrs._kcov),
        "--normalize",
        ctx.attrs._normalize[RunInfo],
        "--out-lines",
        lines.as_output(),
        "--must-contain",
        part.src,
        "--limit-s",
        str(ctx.attrs.timeout_seconds),
        "--label",
        "{} ({})".format(ctx.label.raw_target(), name),
    )
    if ctx.attrs.blocks and share == None:
        cmd.add("--runner", ctx.attrs._runner, "--out-blocks", blk.as_output())
    elif ctx.attrs.blocks:
        cmd.add("--runner", ctx.attrs._runner, "--out-counters", blk.as_output(), share.flag, "{}/{}".format(share.k, share.n))
    else:
        cmd.add("--no-blocks")
    for f in part.filters:
        cmd.add("--test-filter", f)
    for c in skips:
        cmd.add("--skip", c)
    for s in info.sources:
        cmd.add("--include", s)
    ctx.actions.run(cmd_args(cmd, hidden = info.hidden), category = "zig_cover", identifier = name, env = info.env)
    reports.append(lines)
    stamps.append(stamp)
    return blk

def _cover_part(ctx, info, part, skips, reports, blocks, stamps):
    """Runs one part under coverage: whole, or in the shares of its cases (the test's `shards` for the file) or of its sweeps (`sweep_shares`), whose
    counters one action merges into the part's block report (zig_cover.zig `merge`), the report one run of the whole part writes."""
    n = part.shards if ctx.attrs.blocks else 1
    flag = "--shard"
    if part.name in ctx.attrs.sweep_shares:
        n = ctx.attrs.sweep_shares[part.name]
        flag = "--sweep-share"
    if n == 1:
        blk = _cover(ctx, info, part, skips, reports, stamps)
        if blk != None:
            blocks.append(blk)
        return
    counters = [_cover(ctx, info, part, skips, reports, stamps, struct(flag = flag, k = k + 1, n = n)) for k in range(n)]
    blk = ctx.actions.declare_output(part.name + ".blocks")
    cmd = cmd_args(_file(ctx.attrs._cover), "merge", "--out-blocks", blk.as_output())
    for s in info.sources:
        cmd.add("--include", s)
    cmd.add(counters)
    ctx.actions.run(cmd, category = "zig_cover_merge", identifier = part.name)
    blocks.append(blk)

def _impl(ctx):
    who = ctx.label.raw_target()
    check_limit(who, ctx.attrs.timeout_seconds)
    check_not_under_kcov(who, ctx.attrs.not_under_kcov, [t.label.name for t in ctx.attrs.test_targets], ctx.attrs.blocks)
    reports = []
    blocks = []
    stamps = []
    check_test_targets(ctx.label.raw_target(), ctx.attrs.test_targets)

    # The whole test is one program: its `src` with every file that imports, no filter.
    programs = [(test, test[ZigTestInfo]) for test in ctx.attrs.test_targets]
    programs = [(test, info, [struct(name = test.label.name, src = info.src, root = info.root, filters = [], shards = 1)] if ctx.attrs.whole else info.parts) for test, info in programs]
    check_sweep_shares(who, ctx.attrs.sweep_shares, {p.name: p.shards for prog in programs for p in prog[2]}, ctx.attrs.blocks)
    for test, info, parts in programs:
        cases = ctx.attrs.not_under_kcov.get(test.label.name, {})
        given = []
        for part in parts:
            skips = _skips(cases, part.filters)
            given.extend(skips)
            _cover_part(ctx, info, part, skips, reports, blocks, stamps)
        check_skips_given(who, test.label.name, cases.keys(), given)
    out = ctx.actions.declare_output("coverage.txt")
    cmd = cmd_args(ctx.attrs._summary[RunInfo], "--out", out.as_output())
    for e in ctx.attrs.expect:
        cmd.add("--expect", e)
    for b in blocks:
        cmd.add("--blocks", b)
    for r in reports:
        cmd.add(r)
    ctx.actions.run(cmd, category = "zig_cov_summary", identifier = ctx.label.name)
    # `:coverage[reports]`: each test's reports, to read when the summary is refused.
    return [DefaultInfo(default_output = out, other_outputs = stamps + reports + blocks, sub_targets = {"reports": [DefaultInfo(default_outputs = reports + blocks)]})]

zig_coverage_rule = rule(
    impl = _impl,
    doc = "`coverage.txt` of the zig_test targets in `test_targets`, each run under kcov and with block counters; `expect` are the package's own sources, the files the totals count.",
    attrs = {
        # Build with block counters (zig 0.15) and report them; false for tests built by the 0.12 zig, which has none: their report is lines only.
        "blocks": attrs.bool(default = True),
        "expect": attrs.list(attrs.string()),
        # The time limit of each run under kcov, in seconds (file comment). Named as a test action's timeout is elsewhere (`timeout_seconds`),
        # so a general way for a package to name it can set this attribute.
        "timeout_seconds": attrs.int(default = TIMEOUT_SECONDS),
        # The cases that cannot run under kcov, each with the reason: {"<name of a target of test_targets>": {"<case name, as the runner prints it>":
        # "<reason>"}}. They are not run in the coverage run (the runner prints NOT UNDER KCOV for each, and fails when a name is no case of the
        # program), and they still run in the ordinary test action of their target. Every other case is measured.
        "not_under_kcov": attrs.dict(attrs.string(), attrs.dict(attrs.string(), attrs.string()), default = {}),
        # How many actions the runs of the sweeps of a part are spread over, by the part's name (a test target's name, or `<target>.<file stem>`
        # for a file of its `split`): every case runs in each, and a test kit that sweeps (starlark/eval/testkit.zig) makes only its share of
        # the sweep's runs in each (zig_cov_runner.zig, `--sweep-share`). For a part one of whose cases alone, a long sweep, takes long. 2 or
        # more; not for a file the test spreads over `shards`, whose cases the coverage spreads so already.
        "sweep_shares": attrs.dict(attrs.string(), attrs.int(), default = {}),
        "test_targets": attrs.list(attrs.dep(providers = [ZigTestInfo])),
        # Run each test as one program, in one action, whatever its `split`: for cases that do not run under kcov on their own. The `src`
        # must import every file of the `split`, or its cases are not in the figure.
        "whole": attrs.bool(default = False),
        "_cover": attrs.exec_dep(default = "buildrules//rules/coverage:zig_cover", providers = [RunInfo]),
        "_kcov": attrs.exec_dep(default = "buildrules//rules/coverage:kcov"),
        "_launcher": attrs.exec_dep(default = "buildrules//rules/zig:zig_launch", providers = [RunInfo]),
        "_normalize": attrs.exec_dep(default = "buildrules//rules/coverage:cov_normalize", providers = [RunInfo]),
        "_runner": attrs.source(default = "buildrules//rules/coverage:zig_cov_runner.zig"),
        "_summary": attrs.exec_dep(default = "buildrules//rules/coverage:cov_summary", providers = [RunInfo]),
    },
)

def _floor_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".txt")
    cmd = cmd_args(
        ctx.attrs._tool[RunInfo],
        "--coverage",
        _file(ctx.attrs.coverage),
        "--floor",
        ctx.attrs.floor,
        "--label",
        ctx.label.package,
        "--out",
        out.as_output(),
    )

    # A coverage that lists its missed branches (a mojo_package's `:coverage[missed_branches]`) has them named when the branch figure falls below its floor.
    missed = ctx.attrs.coverage[DefaultInfo].sub_targets.get("missed_branches")
    if missed != None:
        cmd.add("--missed-branches", missed[DefaultInfo].default_outputs[0])
    ctx.actions.run(
        cmd,
        category = "zig_cov_floor",
        identifier = ctx.label.name,
    )
    return [DefaultInfo(default_output = out)]

zig_coverage_floor_rule = rule(
    impl = _floor_impl,
    doc = "Green only if the coverage in `coverage` is its floor in `floor`: lower fails, and so does higher until the floor is raised to it. The output lists the figures and what the 99% target still needs.",
    attrs = {
        "coverage": attrs.dep(),
        "floor": attrs.source(),
        "_tool": attrs.exec_dep(default = "buildrules//rules/coverage:cov_floor", providers = [RunInfo]),
    },
)

def zig_coverage(test_targets, expect, name = "coverage", floor = "coverage_floor.txt", **kwargs):
    """The package's coverage (`<name>`) and its floor check (`<name>_floor`); see the file comment."""
    zig_coverage_rule(
        name = name,
        test_targets = test_targets,
        expect = expect,
        exec_compatible_with = LINUX_X86_64,
        **kwargs
    )
    zig_coverage_floor_rule(
        name = name + "_floor",
        coverage = ":" + name,
        floor = floor,
        exec_compatible_with = LINUX_X86_64,
        visibility = ["//ci:"],
    )
