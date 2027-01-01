//! The public CI workflow (.github/workflows/ci.yml) is what docs/contract.md section 14 says it is. A pure function per rule, so each
//! rule is tested against faulty text as well as against the real files (the zig_test's `data`, under BUILDRULES_TEST_WORK).
//!
//! What the rules catch:
//!  - an action referenced by a tag or branch (a moved tag changes what runs with the repository's token): every `uses:` is an
//!    owner/repo@<40 hex>, but for the farm-connect action, which is checked out at the commit a variable names and refused at any other;
//!  - a token with more than read access (but the `id-token: write` of a job that joins the farm), or a trigger that runs fork code with secrets
//!    (`pull_request_target`);
//!  - a CI that stops building what it promises (the targets ci/pr_targets.bxl selects from the files of the change: for a pull request those
//!    the change can affect, for every other run, a merge group's among them, the whole set //ci:all), stops running the completeness check,
//!    the selection on the changes ci/ knows its answer to, the check of which package a black-box test runs (ci/blackbox_candidate.bxl), or
//!    the side-by-side check of each BXL script that has a query-based replacement and the program that replaces it (docs/bxl-replacements.md);
//!  - a CI that builds anywhere but on the farm: every `./buck2` command that loads the graph, which is every one but `kill` and `--version`, build
//!    and bxl and audit and query and test alike, must pass `-c buildrules_re.mode=remote`, because the execution platforms are analysed by all of
//!    them, and in remote mode their executor runs no action on the machine that runs buck2 (rules/platforms.bzl); a `buildrules graph check`,
//!    which runs a buck2 of its own, must pass it as `--buck2-config buildrules_re.mode=remote`; any other value of that key anywhere is refused,
//!    but `local` in the analyses of local mode (`local_analyses`), each as written, in the `completeness` job before it joins the farm, and in
//!    the engine-corpus check's query of Buck2's targets, before `cli_checks` joins the farm, and its comparison (`corpus`); buck2 is
//!    run only as the literal `./buck2`: a bare `buck2`, `/path/buck2`, `$BUCK2`, or a shell wrapper (`bash -c`, `eval`, `env`, `sudo`, ...)
//!    around one is refused, because a command this check cannot read as `./buck2 <subcommand> <args>` is a command whose mode it cannot
//!    check; and no remote-execution endpoint is named;
//!  - a job that runs buck2 on the farm without joining it first (`farm_steps`, word for word, before its first such command: the refusal of
//!    a fork's pull request, the farm-connect action at the commit FARM_CONNECT_REF names, the section buildrules reads, and the refusal of a
//!    buckconfig that names no worker property set), or without the token the action joins with;
//!  - a step that restores or saves buck-out: every output comes from the farm's cache;
//!  - a buck2 install that drifted from the release pinned in tools/buck2 (url or sha256).
//!  - a run that leaves a shard out (the matrix of the `shard` job is not the rows of ci/shards.bzl, in their order, or a shard job does not
//!    select its own labels), a shard cancelled by another's failure (the matrix of the `shard` job does not set `fail-fast: false`), a part
//!    of the completeness check or a step of the side-by-side check outside its job (`without_cli` in the `completeness` job, `cli` and the
//!    side-by-side steps that pass files to each other in `cli_checks`, ci/cli_rows.bzl), or a check that does
//!    not wait for every job (the `build` job, the one a pull request and release.yml wait for, needs the `completeness` job, the `cli_checks`
//!    job and every shard, runs whatever they ended with, and is green only when each is).
//!  - a run that does not build the command line and the sync patch from a repository that has buildrules as a git external cell at the commit
//!    under test (tests/external_cell), in the `completeness` job.
//!  - a package installed from the runner's archive without an exact version (`apt-get install name`, not `name=version`): the gate would change with the archive.
//!  - a `push` trigger on ci.yml: a push to main is tested through release.yml (ci/release_check.zig), which calls this workflow.
//!
//! The pure checks that release.yml and beta.yml share with this file (`pinnedUses`, `localMode`, `buck2Install`) are public here: those two keep
//! local mode.
const std = @import("std");
const t = std.testing;

/// The whole set: //ci:all covers the tree, and ci/completeness.bxl (run by the workflow) fails when it does not. ci/pr_targets.bxl answers it for
/// every run but a pull request's, and for a pull request whose change it cannot narrow.
const aggregate = "//ci:all";

/// How a run comes to what it builds, each a command of its own and in this order: the job count the runner's memory holds (ci/runner_limits.zig,
/// which the build reads: buck2's default of one action per CPU took a hosted runner down), the files of the change (a pull request's checkout is its
/// merge commit, whose first parent is the base it merges into; a path as it is, not quoted), the targets ci/pr_targets.bxl selects from them for
/// the event of the run and the shard of the job (ci/shards.bzl), and the build of those targets (with nothing skipped: a selected target that is incompatible fails, as it fails the build
/// of //ci:all). A part missing, or out of order, is a run that builds something else than the selection, or selects from something else than the
/// change.
const selection = [_]struct { cmd: []const u8, does: []const u8 }{
    .{ .cmd = "./buck2 run --console simple -c buildrules_re.mode=remote //ci:runner_limits -- plan --per-job-mib 4096 --out \"$RUNNER_TEMP/jobs.args\"", .does = "write the job count the runner's memory holds" },
    .{ .cmd = "git -c core.quotePath=false diff --no-renames --name-only HEAD^1 HEAD > \"$RUNNER_TEMP/changed.txt\"", .does = "write the files of its change" },
    .{ .cmd = "./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @\"$RUNNER_TEMP/changed.txt\" --event \"$GITHUB_EVENT_NAME\" --shard \"$SHARD\" > \"$RUNNER_TEMP/targets.txt\"", .does = "select the targets it builds" },
    .{ .cmd = "./buck2 build --console simple -c buildrules_re.mode=remote @\"$RUNNER_TEMP/jobs.args\" @\"$RUNNER_TEMP/targets.txt\"", .does = "build the targets it selected" },
};

/// Whether the command `cmd` (an element of `commands`) is `want` itself, written alone or as the value of a `run:` key.
fn runs(cmd: []const u8, want: []const u8) bool {
    var c = cmd;
    if (std.mem.startsWith(u8, c, "- ")) c = c[2..];
    if (std.mem.startsWith(u8, c, "run: ")) c = c["run: ".len..];
    return std.mem.eql(u8, std.mem.trim(u8, c, " "), want);
}

/// The workflow runs the completeness check in two parts (ci/cli_rows.bzl), each in a job of its own beside the shards that build: the rows whose
/// build reaches the command line of this commit, whose tests take most of two hours, in `cli_checks`, and every other part in `completeness`.
const completeness = "./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:check -- --part without_cli";
const completeness_cli = "./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:check -- --part cli";

/// The jobs of the completeness check, each with the part it runs.
const completeness_jobs = [_]struct { job: []const u8, cmd: []const u8, does: []const u8 }{
    .{ .job = "completeness", .cmd = completeness, .does = "the completeness check, on a runner of its own" },
    .{ .job = "cli_checks", .cmd = completeness_cli, .does = "the rows of the completeness check that build the command line, and the side-by-side check that runs it, on a runner of their own" },
};

/// The report of the runner after a shard's build (ci/runner_limits.zig): the lines of its step after the name. It runs whatever the build ended
/// with (`if: always()`), so a run that loses memory or disk says so.
const report_step =
    "        if: always()\n" ++
    "        run: ./buck2 run --console simple -c buildrules_re.mode=remote //ci:runner_limits -- report\n";

/// The build of what other repositories build of buildrules, from a repository that has it as a git external cell (tests/external_cell/README.md):
/// the lines of its step after the name. Without `working-directory`, buck2 builds this repository, whose own cells are all declared.
const external_cell_step =
    "        working-directory: tests/external_cell\n" ++
    "        run: ./buck2 build --console simple -c buildrules_re.mode=remote -c external_cell_buildrules.git_origin=\"file://$GITHUB_WORKSPACE\" -c external_cell_buildrules.commit_hash=\"$GITHUB_SHA\" buildrules//cli:buildrules buildrules//rules/rust:sync_patch\n";

/// The mode of every `./buck2` command of ci.yml that loads the graph: remote, so its actions run on the farm (docs/contract.md section 14).
const ci_mode = "remote";

/// The analyses of local mode, each a command as written: BXL scripts that read configured targets and build nothing (ci/exec_select.bxl,
/// ci/tool_exec.bxl and ci/root_keys.bxl in their local states). Each holds where local mode places actions, and local mode refuses to load on a
/// machine that names a farm (rules/platforms.bzl), so these are the one place ci.yml passes `-c buildrules_re.mode=local`: in the `completeness`
/// job, before it joins the farm.
const local_analyses = [_][]const u8{
    "./buck2 bxl -c buildrules_re.mode=local //ci:exec_select.bxl:check -- --state absent",
    "./buck2 bxl -c buildrules_re.mode=local -c buildrules_re.linux_arm64_enabled=true //ci:exec_select.bxl:check -- --state absent_enabled",
    "./buck2 bxl -c buildrules_re.mode=local //ci:tool_exec.bxl:check -- --state local_linux",
    "./buck2 bxl -c buildrules_re.mode=local --config-file ci/tool_exec/local_mac.buckconfig //ci:tool_exec.bxl:check -- --state local_mac",
    "./buck2 bxl -c buildrules_re.mode=local --config-file ci/tool_exec/local_mac_named.buckconfig //ci:tool_exec.bxl:check -- --state local_mac_named",
    "./buck2 bxl -c buildrules_re.mode=local --config-file ci/tool_exec/local_mac_mixed.buckconfig //ci:tool_exec.bxl:check -- --state local_mac_mixed",
    "./buck2 bxl -c buildrules_re.mode=local --config-file ci/tool_exec/local_mac_sentinel.buckconfig //ci:tool_exec.bxl:check -- --state local_mac_sentinel",
    "./buck2 bxl -c buildrules_re.mode=local -c buildrules//buildrules_re.linux_arm64_enabled=true //ci:root_keys.bxl:check -- --state local",
};

/// The job in which the analyses of local mode run.
const local_analyses_job = "completeness";

/// The query of Buck2's targets for the engine-corpus check: in local mode, in `cli_checks` before it joins the farm, as an analysis of local mode is.
const corpus_query = corpus[1];

/// The job the steps of the engine-corpus check run in.
const corpus_job = "cli_checks";

/// The `./buck2` commands of ci.yml held to local mode: the analyses of local mode and the query of the engine-corpus check.
const local_buck2 = local_analyses ++ [_][]const u8{corpus_query};

/// The commands of ci.yml whose line may pass `buildrules_re.mode=local`: those of `local_buck2`, and the engine-corpus check's comparison, which
/// evaluates the packages in the mode of its query and runs no buck2.
const local_held = local_buck2 ++ [_][]const u8{corpus[2]};

/// The last step of `farm_steps`: it stops the job unless the machine buckconfig names the farm's linux x86_64 worker property set under the section
/// buildrules reads. The one command of ci.yml that may name that key: it reads whether the key is set, and prints no value.
const farm_guard = "./buck2 audit config -c buildrules_re.mode=remote buildrules_re.linux_x86_64_properties --style json | grep -q '\":[[:space:]]*\"[^\"]' || { echo \"::error title=farm::the machine buckconfig names no worker property set of the farm under [buildrules_re], so this job has no farm configured, and it builds nowhere else.\"; exit 1; }";

/// The farm-connect action, checked out of the repository FARM_CONNECT_REPO names at the commit FARM_CONNECT_REF names (the step after the checkout
/// refuses any other commit): a local path, so it carries no `@<sha>` of its own.
const farm_action = "./farm-action/.github/actions/farm-connect";

/// How a job of ci.yml joins the farm, word for word, before its first `./buck2` command on the farm: a pull request from a fork has no access to
/// the farm and is refused, saying so; the farm-connect action is checked out at the commit FARM_CONNECT_REF names, and refused at any other (the
/// comparison is an `if:`, so no value is printed); the action joins the farm with the variables beta.yml's farm leg gives it (it refuses empty
/// ones and a farm that does not answer within its bounded wait, and writes the machine buckconfig); the worker property set it writes is put
/// under `[buildrules_re]`, the section buildrules reads (as tools/stage/farm.zig does for the beta and gamma stages: no tool of this repository
/// is built before the farm is joined); and `farm_guard` stops the job unless the buckconfig then names it.
const farm_steps =
    "      - name: A pull request from a fork has no farm access\n" ++
    "        if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != github.repository\n" ++
    "        run: echo \"::error title=farm::this pull request comes from a fork, which has no access to the build farm, and this job builds nowhere else. A maintainer pushes the change to a branch of this repository to have it checked.\" && exit 1\n" ++
    "      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n" ++
    "        with:\n" ++
    "          repository: ${{ vars.FARM_CONNECT_REPO }}\n" ++
    "          ref: ${{ vars.FARM_CONNECT_REF }}\n" ++
    "          path: farm-action\n" ++
    "          sparse-checkout: .github/actions/farm-connect\n" ++
    "          sparse-checkout-cone-mode: false\n" ++
    "          persist-credentials: false\n" ++
    "      - name: The commit the action that joins the farm is checked out at\n" ++
    "        id: farm_action\n" ++
    "        run: echo \"commit=$(git -C farm-action rev-parse HEAD)\" >> \"$GITHUB_OUTPUT\"\n" ++
    "      - name: The action that joins the farm is at the commit FARM_CONNECT_REF names\n" ++
    "        if: steps.farm_action.outputs.commit != vars.FARM_CONNECT_REF\n" ++
    "        run: echo \"::error title=farm::the action that joins the farm is not checked out at the full commit FARM_CONNECT_REF names (the variable is empty, or names no full commit), so this job has no farm configured, and it builds nowhere else.\" && exit 1\n" ++
    "      - name: Connect to the farm\n" ++
    "        uses: " ++ farm_action ++ "\n" ++
    "        with:\n" ++
    "          ts-client-id: ${{ vars.TS_CLIENT_ID }}\n" ++
    "          ts-audience: ${{ vars.TS_AUDIENCE }}\n" ++
    "          farm-address: ${{ vars.FARM_ADDRESS }}\n" ++
    "          farm-instance: ${{ vars.FARM_INSTANCE }}\n" ++
    "          farm-properties: ${{ vars.FARM_LINUX_X86_64_PROPERTIES }}\n" ++
    "          tls: ${{ vars.FARM_TLS || 'false' }}\n" ++
    "      - name: The farm's worker property set, under the section buildrules reads\n" ++
    "        run: sed -i 's/^\\[[a-z]*_re\\]$/[buildrules_re]/' \"$HOME/.buckconfig.d/farm.buckconfig\"\n" ++
    "      - name: The buckconfig names the farm\n" ++
    "        run: " ++ farm_guard ++ "\n";

/// The token of a job that joins the farm: read access, and the OIDC token the farm-connect action exchanges for its place on the farm's network.
const farm_permissions = "    permissions:\n      contents: read\n      id-token: write\n";

/// The selection script driven through the arguments the run that builds passes it (ci/pr_targets.args), on a change and an event written
/// in ci/, each failing when its labels are not those its expectations name: a pull request's engine change, the same change in a push and
/// a merge group, a pull request that names no file, and a pull request that changes a shared rule file; and with `--shard`, as each shard job
/// runs it, the engine shard of the whole set and of the engine change. Each is a command as written.
const selection_runs = [_][]const u8{
    "./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event pull_request @ci/pr_targets_engine.expect",
    "./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event push @ci/pr_targets_whole.expect",
    "./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event merge_group @ci/pr_targets_whole.expect",
    "./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args --event pull_request @ci/pr_targets_whole.expect",
    "./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_shared.changed --event pull_request @ci/pr_targets_whole.expect",
    "./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event push --shard engine @ci/pr_targets_shard_engine.expect",
    "./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event pull_request --shard engine @ci/pr_targets_shard_engine_change.expect",
};

/// The package a black-box test runs, through the real configuration, in both states (ci/blackbox_candidate.bxl), each output kept for the
/// side-by-side check, so in its job (`cli_checks`).
const blackbox_candidate = [_][]const u8{
    "./buck2 bxl -c buildrules_re.mode=remote //ci:blackbox_candidate.bxl:check -- --state absent > \"$RUNNER_TEMP/blackbox_candidate_absent.old\"",
    "./buck2 bxl -c buildrules_re.mode=remote --config-file ci/blackbox_candidate.buckconfig //ci:blackbox_candidate.bxl:check -- --state given > \"$RUNNER_TEMP/blackbox_candidate_given.old\"",
};

/// The side-by-side check of each BXL script that has a query-based replacement (docs/bxl-replacements.md): the script's output, the graph
/// stored and queried, the program that replaces it, and the comparison of the two outputs. Each is a command as written, and runs in the job
/// whose other steps write the files it reads (under $RUNNER_TEMP, which a job does not share); one missing is a replacement no run holds to
/// its script.
const side_by_side = [_]Step{
    // The coverage check of ci/completeness.bxl and tools/guards, in the completeness job: the script's lines on the tree and on the
    // fixture ci/guards_fixture, Buck2's graph of the tree, and the program's lines compared with each (on the fixture, also with its
    // problems.txt).
    .{ .job = "completeness", .cmd = "./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:problems > \"$RUNNER_TEMP/completeness_bxl.txt\"" },
    .{ .job = "completeness", .cmd = "./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:problems -- --data //ci/guards_fixture:data > \"$RUNNER_TEMP/fixture_bxl.txt\"" },
    .{ .job = "completeness", .cmd = "./buck2 uquery -c buildrules_re.mode=remote \"deps(//... + crates//... + gitcrates//... + toolchains//... + rootcell//... + docs_consumer//...)\" --output-all-attributes --json > \"$RUNNER_TEMP/graph.json\"" },
    .{ .job = "completeness", .cmd = "./buck2 run -c buildrules_re.mode=remote //tools/guards:guards -- completeness --graph \"$RUNNER_TEMP/graph.json\" --old \"$RUNNER_TEMP/completeness_bxl.txt\" --exclusions tools/guards/exclusions.tsv" },
    .{ .job = "completeness", .cmd = "./buck2 run -c buildrules_re.mode=remote //tools/guards:guards -- completeness --graph \"$RUNNER_TEMP/graph.json\" --data //ci/guards_fixture:data --old \"$RUNNER_TEMP/fixture_bxl.txt\" --exclusions ci/guards_fixture/exclusions.tsv --want ci/guards_fixture/problems.txt" },
    // ci/blackbox_candidate.bxl's outputs (above) and ci/mojo_versions.bxl's beside those of tools/query_checks, in `cli_checks`, the job that
    // builds the command line the programs read the graph with.
    .{ .job = "cli_checks", .cmd = "./buck2 bxl -c buildrules_re.mode=remote //ci:mojo_versions.bxl:check > \"$RUNNER_TEMP/mojo_versions.old\"" },
    .{ .job = "cli_checks", .cmd = "./buck2 build --console simple -c buildrules_re.mode=remote --out ci-query-checks //tools/query_checks:query_checks" },
    .{ .job = "cli_checks", .cmd = "./buck2 build --console simple -c buildrules_re.mode=remote --out ci-buildrules //cli:buildrules_linux_x86_64" },
    .{ .job = "cli_checks", .cmd = "./buck2 uquery -c buildrules_re.mode=remote --output-all-attributes --json 'set(//ci/blackbox_candidate/... //examples/mojo/versions/...)' > \"$RUNNER_TEMP/graph_absent.json\"" },
    .{ .job = "cli_checks", .cmd = "./buck2 uquery -c buildrules_re.mode=remote --config-file ci/blackbox_candidate.buckconfig --output-all-attributes --json //ci/blackbox_candidate/... > \"$RUNNER_TEMP/graph_given.json\"" },
    .{ .job = "cli_checks", .cmd = "./ci-buildrules graph from-buck2 --uquery \"$RUNNER_TEMP/graph_absent.json\" --cell buildrules --trunk 1 --out \"$RUNNER_TEMP/graph\" --space absent" },
    .{ .job = "cli_checks", .cmd = "./ci-buildrules graph from-buck2 --uquery \"$RUNNER_TEMP/graph_given.json\" --cell buildrules --trunk 1 --out \"$RUNNER_TEMP/graph\" --space given" },
    .{ .job = "cli_checks", .cmd = "./ci-buildrules uquery 'set(//ci/blackbox_candidate:released_package //ci/blackbox_candidate:released_package.package0)' --store \"$RUNNER_TEMP/graph\" --cell buildrules --space absent --json --output-attribute '^(pins|url)$' > \"$RUNNER_TEMP/blackbox_candidate_absent.json\"" },
    .{ .job = "cli_checks", .cmd = "./ci-buildrules uquery 'set(//ci/blackbox_candidate:released_package //ci/blackbox_candidate:released_package.package0)' --store \"$RUNNER_TEMP/graph\" --cell buildrules --space given --json --output-attribute '^(pins|url)$' > \"$RUNNER_TEMP/blackbox_candidate_given.json\"" },
    .{ .job = "cli_checks", .cmd = "./ci-buildrules uquery 'set(//examples/mojo/versions/app:lib_ungated //examples/mojo/versions/util:lib_ungated //examples/mojo/versions/reg:lib_ungated //examples/mojo/versions/reg:prebuilt_nsshim)' --store \"$RUNNER_TEMP/graph\" --cell buildrules --space absent --json --output-attribute '^(archive|closure_ids|deps|graph|mojo|natives|toolchain|unit_id)$' > \"$RUNNER_TEMP/mojo_versions.json\"" },
    .{ .job = "cli_checks", .cmd = "./ci-query-checks blackbox-candidate --state absent \"$RUNNER_TEMP/blackbox_candidate_absent.json\" > \"$RUNNER_TEMP/blackbox_candidate_absent.new\"" },
    .{ .job = "cli_checks", .cmd = "./ci-query-checks blackbox-candidate --state given \"$RUNNER_TEMP/blackbox_candidate_given.json\" > \"$RUNNER_TEMP/blackbox_candidate_given.new\"" },
    .{ .job = "cli_checks", .cmd = "./ci-query-checks mojo-versions \"$RUNNER_TEMP/mojo_versions.json\" > \"$RUNNER_TEMP/mojo_versions.new\"" },
    .{ .job = "cli_checks", .cmd = "./ci-query-checks side-by-side --exclusions tools/query_checks/exclusions.txt blackbox_candidate_absent \"$RUNNER_TEMP/blackbox_candidate_absent.old\" \"$RUNNER_TEMP/blackbox_candidate_absent.new\" blackbox_candidate_given \"$RUNNER_TEMP/blackbox_candidate_given.old\" \"$RUNNER_TEMP/blackbox_candidate_given.new\" mojo_versions \"$RUNNER_TEMP/mojo_versions.old\" \"$RUNNER_TEMP/mojo_versions.new\"" },
};

/// The engine-corpus check (docs/corpus-differences.md): the tree of the prelude, Buck2's targets of this checkout and the engine's compared
/// with them, in `cli_checks`, the job that builds the command line the last step runs; the steps pass files to each other under $RUNNER_TEMP.
/// Buck2's targets are queried in local mode, before the job joins the farm (`corpus_query`), and the engine evaluates the packages in the mode
/// that query ran with: in remote mode both would read the farm's worker property set, which the targets they print would then hold.
const corpus = [_][]const u8{
    "./buck2 build --console simple -c buildrules_re.mode=remote --out \"$RUNNER_TEMP/buck2-source\" //engine/rules_toml:buck2",
    "./buck2 uquery -c buildrules_re.mode=local --output-all-attributes --json '//...' > \"$RUNNER_TEMP/corpus_buildrules.json\"",
    "./ci-buildrules check-corpus --repo . --against \"$RUNNER_TEMP/corpus_buildrules.json\" --listed docs/corpus-differences.md --config buildrules_re.mode=local --cell-dir prelude=\"$RUNNER_TEMP/buck2-source/buck2-5b3b13d3eacefe325bf971369197e33c5f4b3968/prelude\" --summary \"$GITHUB_STEP_SUMMARY\" --name \"$GITHUB_REPOSITORY\"",
};

/// A command of the workflow and the job it runs in.
const Step = struct { job: []const u8, cmd: []const u8 };

pub const Findings = std.ArrayList([]const u8);

pub fn add(a: std.mem.Allocator, f: *Findings, comptime fmt: []const u8, args: anytype) !void {
    try f.append(try std.fmt.allocPrint(a, fmt, args));
}

pub fn isHex40(s: []const u8) bool {
    if (s.len != 40) return false;
    for (s) |c| {
        if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    }
    return true;
}

/// The value of `"digest": "..."` and the first provider url inside the `linux-x86_64` block of a dotslash file.
pub const DotslashPin = struct { digest: []const u8, url: []const u8 };

pub fn dotslashLinux(text: []const u8) ?DotslashPin {
    return dotslashPlatform(text, "linux-x86_64");
}

/// The same for the platform `name` (`linux-aarch64`): its block ends where the next platform's key begins.
pub fn dotslashPlatform(text: []const u8, name: []const u8) ?DotslashPin {
    var key_buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "\"{s}\"", .{name}) catch return null;
    const at = std.mem.indexOf(u8, text, key) orelse return null;
    const rest = text[at + key.len ..];
    var end = rest.len;
    for ([_][]const u8{ "\"linux-", "\"macos-" }) |next| {
        if (std.mem.indexOf(u8, rest, next)) |i| end = @min(end, i);
    }
    const block = rest[0..end];
    const digest = between(block, "\"digest\": \"", "\"") orelse return null;
    const url = between(block, "{\"url\": \"", "\"") orelse return null;
    return .{ .digest = digest, .url = url };
}

pub fn between(s: []const u8, open: []const u8, close: []const u8) ?[]const u8 {
    const i = std.mem.indexOf(u8, s, open) orelse return null;
    const from = i + open.len;
    const j = std.mem.indexOfPos(u8, s, from, close) orelse return null;
    return s[from..j];
}

pub fn hasLine(text: []const u8, exact: []const u8) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (std.mem.eql(u8, std.mem.trimRight(u8, line, " \r"), exact)) return true;
    }
    return false;
}

/// `s` without a trailing YAML comment and without surrounding blanks.
fn stripComment(s: []const u8) []const u8 {
    var end = s.len;
    for (s, 0..) |c, i| {
        if (c == '#' and (i == 0 or s[i - 1] == ' ' or s[i - 1] == '\t')) {
            end = i;
            break;
        }
    }
    return std.mem.trim(u8, s[0..end], " \t\r");
}

/// Why the `on:` block of `text` cannot be checked line by line, or null when it is plain block style with its triggers indented two spaces.
/// The trigger checks above compare whole lines (`  push:`), so `on: push`, `on: [push, pull_request]` and `  push: {branches: [main]}` would
/// slip past them; those spellings are refused rather than parsed.
pub fn triggerStyleProblem(text: []const u8) ?[]const u8 {
    var in_on = false;
    var base: ?usize = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimRight(u8, raw, " \t\r");
        const body = std.mem.trimLeft(u8, line, " ");
        if (body.len == 0 or body[0] == '#') continue;
        const indent = line.len - body.len;
        if (indent == 0) {
            in_on = false;
            for ([_][]const u8{ "on:", "\"on\":", "'on':" }) |key| {
                if (!std.mem.startsWith(u8, line, key)) continue;
                in_on = true;
                if (stripComment(line[key.len..]).len != 0) return "`on:` is written in flow or scalar form (`on: push`, `on: [push]`, `on: {push: {}}`): write one trigger per line, as a block";
            }
            if (!in_on and (std.mem.startsWith(u8, line, "on ") or std.mem.startsWith(u8, line, "on\t") or std.mem.startsWith(u8, line, "\"on\" ") or std.mem.startsWith(u8, line, "'on' "))) {
                return "`on` has blanks before its colon: write the key as `on:`, which is the spelling the trigger checks read";
            }
            continue;
        }
        if (!in_on) continue;
        if (base == null) {
            base = indent;
            if (indent != 2) return "the triggers under `on:` are not indented two spaces, which is the spelling the trigger checks read";
        }
        if (indent == base.?) {
            if (body[0] == '"' or body[0] == '\'') return "a trigger under `on:` is quoted: write the key bare, which is the spelling the trigger checks read";
            const colon = std.mem.indexOfScalar(u8, body, ':') orelse return "a line under `on:` is not a `trigger:` key (a list or flow form is refused): write one trigger per line, as a block";
            if (colon > 0 and (body[colon - 1] == ' ' or body[colon - 1] == '\t')) return "a trigger under `on:` has blanks before its colon: write `trigger:`, which is the spelling the trigger checks read";
            if (stripComment(body[colon + 1 ..]).len != 0) return "a trigger under `on:` has its value on the same line (`push: {branches: [main]}`, `push: null`): write the trigger alone and its settings as a block below it";
        } else if (indent > base.? and (body[0] == '{' or body[0] == '[')) {
            return "a trigger under `on:` is given a flow-style value: write its settings as a block";
        }
    }
    return null;
}

/// Whether a line of the workflow (not a comment) is the target `tg`, as a line of the build command: `//pkg:name \\` or `//pkg:name`.
fn hasTargetLine(text: []const u8, tg: []const u8) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \r");
        if (std.mem.endsWith(u8, line, "\\")) line = std.mem.trimRight(u8, line[0 .. line.len - 1], " ");
        if (std.mem.eql(u8, line, tg)) return true;
    }
    return false;
}

/// The commands of the workflow's shell, one per logical line: a trailing `\` joins the next line, and a word that starts with `#` begins a
/// comment that runs to the end of its physical line (so the rest of that line is not part of any command).
pub fn commands(a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    var cur = std.ArrayList(u8).init(a);
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \r");
        var comment = false;
        for (line, 0..) |c, i| {
            if (c == '#' and (i == 0 or line[i - 1] == ' ')) {
                line = std.mem.trimRight(u8, line[0..i], " ");
                comment = true;
                break;
            }
        }
        if (!comment and std.mem.endsWith(u8, line, "\\")) {
            try cur.appendSlice(std.mem.trimRight(u8, line[0 .. line.len - 1], " "));
            try cur.append(' ');
            continue;
        }
        try cur.appendSlice(line);
        if (cur.items.len > 0) try out.append(try cur.toOwnedSlice());
    }
    if (cur.items.len > 0) try out.append(try cur.toOwnedSlice());
    return out.toOwnedSlice();
}

const mode_key = "buildrules_re.mode";

/// Whether the `./buck2` invocation `inv` has `-c buildrules_re.mode=<mode>` as whole arguments.
fn inMode(a: std.mem.Allocator, inv: []const u8, mode: []const u8) !bool {
    return hasArgs(inv, try std.fmt.allocPrint(a, "-c " ++ mode_key ++ "={s}", .{mode}));
}

const buck2 = "./buck2 ";

/// The command line's `graph check` runs a buck2 of its own (`--buck2 BUCK2`), whose uquery loads the graph as a `./buck2` command does, and hands
/// it each `--buck2-config KEY=VALUE` as `-c KEY=VALUE` (graphstore/graph_cmd.zig). It is held to the workflow's mode the same way, in its own spelling.
const graph_check = "buildrules graph check ";

/// The command line's `check-corpus` evaluates the packages of the checkout as Buck2 does (docs/corpus-differences.md), its `read_config`
/// answering each `--config KEY=VALUE`: it reads the platforms local mode declares only when it is given the mode its uquery ran with.
const corpus_check = "check-corpus ";
const corpus_check_local = "--config " ++ mode_key ++ "=local";

/// `./buck2` subcommands that load no graph, so no execution platform is analysed and no mode is needed. Everything else is held to
/// the workflow's mode (an allow-list of the exempt, so a subcommand this parser has not heard of, or a global flag before it, is not exempt).
const no_graph = [_][]const u8{ "kill", "--version" };

/// The text of `cmd` up to the first shell separator (`&&`, `||`, `;`, `|`, `&`, a parenthesis or a backtick): one command.
fn untilSeparator(cmd: []const u8) []const u8 {
    for (cmd, 0..) |c, i| {
        if (isSep(c)) return cmd[0..i];
    }
    return cmd;
}

fn isSep(c: u8) bool {
    return c == ';' or c == '&' or c == '|' or c == '(' or c == ')' or c == '`';
}

/// Whether the `./buck2` invocation `inv` (the text after `./buck2 `, up to the next invocation) loads the graph. It does not only when the
/// command is exactly `kill` or `--version`, each alone (redirections aside): `./buck2 kill build //x` is a build.
fn loadsGraph(inv: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, untilSeparator(inv), " \t");
    const first = words.next() orelse return true;
    var exempt = false;
    for (no_graph) |n| {
        if (std.mem.eql(u8, first, n)) exempt = true;
    }
    if (!exempt) return true;
    while (words.next()) |w| {
        if (std.mem.indexOfScalar(u8, w, '>') == null) return true;
    }
    return false;
}

const shells = [_][]const u8{ "bash", "sh", "zsh", "dash", "eval" };
const wrappers = [_][]const u8{ "sudo", "exec", "env", "command", "nohup", "time", "xargs", "then", "do", "else", "if", "while", "until", "!", "run:", "-", "export", "declare", "local", "readonly" };

fn inList(list: []const []const u8, w: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, w)) return true;
    }
    return false;
}

fn namesBuck2(w: []const u8) bool {
    return std.ascii.indexOfIgnoreCase(w, "buck2") != null;
}

/// Every buck2 that is run as anything but the literal `./buck2`, in the commands of `line`: the command word (after env assignments and
/// wrappers such as `sudo`, `env`, `exec`, `xargs`; and, inside `bash -c '...'`/`sh -c`/`eval`, the commands of the quoted text) that
/// names buck2 and is not `./buck2` (`buck2`, `/path/buck2`, `$BUCK2`, `"${BUCK2}"`), and an assignment whose value names buck2 (a
/// variable that is then run as a command). A `buck2` that is an argument (`chmod +x buck2`, `-o buck2`) is not a command.
fn nonLiteralBuck2(a: std.mem.Allocator, f: *Findings, line: []const u8) error{OutOfMemory}!void {
    // A YAML key (`key: ...`, `name: ...`, `uses: ...`, `if: ...`) is not a shell command; `run:` is the one whose value is.
    const lead = std.mem.trimLeft(u8, std.mem.trim(u8, line, " \t"), "- ");
    const key = lead[0 .. std.mem.indexOfAny(u8, lead, " \t") orelse lead.len];
    if (std.mem.endsWith(u8, key, ":") and !std.mem.eql(u8, key, "run:")) return;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= line.len) : (i += 1) {
        if (i < line.len and !isSep(line[i])) continue;
        try oneCommand(a, f, line[start..i], line);
        start = i + 1;
    }
}

fn oneCommand(a: std.mem.Allocator, f: *Findings, seg: []const u8, line: []const u8) error{OutOfMemory}!void {
    var rest = std.mem.trim(u8, seg, " \t");
    var after_wrapper = false;
    while (rest.len > 0) {
        const end = std.mem.indexOfAny(u8, rest, " \t") orelse rest.len;
        const word = std.mem.trim(u8, rest[0..end], "'\"");
        const next = std.mem.trimLeft(u8, rest[end..], " \t");
        if (word.len == 0) {
            rest = next;
            continue;
        }
        if (after_wrapper and word[0] == '-') {
            rest = next;
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, word, '=');
        if (eq != null and word[0] != '-' and word[0] != '$' and std.mem.indexOfScalar(u8, word[0..eq.?], '/') == null) {
            if (namesBuck2(word[eq.? + 1 ..])) try add(a, f, "a variable is set to buck2, which is then run through the variable (run `./buck2` itself): {s}", .{line});
            rest = next;
            continue;
        }
        if (inList(&wrappers, word)) {
            after_wrapper = true;
            rest = next;
            continue;
        }
        if (inList(&shells, word)) {
            // `bash -c '...'`: the quoted text is a command line of its own.
            var r = next;
            while (r.len > 0 and r[0] == '-') r = std.mem.trimLeft(u8, r[std.mem.indexOfAny(u8, r, " \t") orelse r.len ..], " \t");
            const unq = try a.dupe(u8, r);
            for (unq) |*c| {
                if (c.* == '\'' or c.* == '"') c.* = ' ';
            }
            try nonLiteralBuck2(a, f, unq);
            return;
        }
        if (namesBuck2(word) and !std.mem.eql(u8, word, "./buck2"))
            try add(a, f, "buck2 is run as `{s}`, not the literal `./buck2` (its mode cannot be checked): {s}", .{ word, line });
        return;
    }
}

/// Whether `args` occurs in `cmd` as whole space-separated words.
fn hasArgs(cmd: []const u8, args: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, cmd, from, args)) |i| : (from = i + 1) {
        const before_ok = i == 0 or cmd[i - 1] == ' ';
        const e = i + args.len;
        if (before_ok and (e == cmd.len or cmd[e] == ' ')) return true;
    }
    return false;
}

/// Every `uses:` line of `workflow` is `owner/repo@<40 hex>`; returns how many there are. `local_ok` lists the values that
/// may stand without a pin (a local reusable workflow, `./.github/workflows/ci.yml`; a local action checked out from a pinned commit).
pub fn pinnedUses(a: std.mem.Allocator, f: *Findings, workflow: []const u8, local_ok: []const []const u8) !usize {
    var uses: usize = 0;
    var it = std.mem.splitScalar(u8, workflow, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " -");
        if (std.mem.startsWith(u8, line, "#")) continue;
        if (!std.mem.startsWith(u8, line, "uses:")) continue;
        uses += 1;
        var v = std.mem.trim(u8, line["uses:".len..], " ");
        if (std.mem.indexOfScalar(u8, v, '#')) |h| v = std.mem.trim(u8, v[0..h], " ");
        var local = false;
        for (local_ok) |ok| {
            if (std.mem.eql(u8, v, ok)) local = true;
        }
        if (local) continue;
        const at = std.mem.indexOfScalar(u8, v, '@');
        if (at == null or !isHex40(v[at.? + 1 ..])) try add(a, f, "`uses: {s}` is not pinned to a full commit sha", .{v});
    }
    return uses;
}

/// The local-mode rules for every `./buck2` command and every `buildrules graph check` of `workflow` (release.yml and beta.yml): `modeRules` in
/// local mode, with no command held to another mode. Returns the number of `./buck2 build` commands.
pub fn localMode(a: std.mem.Allocator, f: *Findings, workflow: []const u8) !usize {
    return modeRules(a, f, workflow, "local", &.{}, "");
}

/// Whether the command `cmd` (an element of `commands`) is one of `held` as written.
fn isHeld(cmd: []const u8, held: []const []const u8) bool {
    for (held) |h| {
        if (runs(cmd, h)) return true;
    }
    return false;
}

/// Whether the line `line` of the workflow is one of `held` as written and nothing more (`cmd`, `run: cmd` or `- run: cmd`).
fn holdsHeld(line: []const u8, held: []const []const u8) bool {
    return isHeld(std.mem.trim(u8, line, " \r"), held);
}

/// The mode rules for every `./buck2` command and every `buildrules graph check` of `workflow`: `-c buildrules_re.mode=<mode>` on each command that
/// loads the graph, `--buck2-config buildrules_re.mode=<mode>` on each graph check (not on an echo, a comment or another command), no other value of
/// the key anywhere (comments included), no buck2 run any way but the literal `./buck2`, and no remote-execution endpoint. The commands of `held`, each
/// exactly as written, are held to local mode instead (ci.yml's analyses of local mode; where they may run is `farmJobs`'s rule). `key_cmd` is the one
/// command that may name the worker property set's key (ci.yml's `farm_guard`, which reads whether it is set), or empty. Returns the number of
/// `./buck2 build` commands.
fn modeRules(a: std.mem.Allocator, f: *Findings, workflow: []const u8, mode: []const u8, held: []const []const u8, key_cmd: []const u8) !usize {
    var builds: usize = 0;
    var mode_uses: usize = 0;
    var mode_on_graph: usize = 0;
    const graph_flag = try std.fmt.allocPrint(a, "--buck2-config " ++ mode_key ++ "={s}", .{mode});
    for (try commands(a, workflow)) |cmd| {
        mode_uses += std.mem.count(u8, cmd, mode_key);
        try nonLiteralBuck2(a, f, cmd);
        const want = if (isHeld(cmd, held)) "local" else mode;
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, cmd, from, buck2)) |i| {
            const start = i + buck2.len;
            const end = std.mem.indexOfPos(u8, cmd, start, buck2) orelse cmd.len;
            const inv = untilSeparator(cmd[start..end]);
            from = start;
            // `graph check --buck2 ./buck2`: the buck2 a graph check runs, held by the loop below, not a command of its own
            if (std.mem.endsWith(u8, cmd[0..i], "--buck2 ")) continue;
            if (!loadsGraph(inv)) continue;
            if (std.mem.startsWith(u8, inv, "build ")) builds += 1;
            mode_on_graph += std.mem.count(u8, inv, mode_key);
            if (!try inMode(a, inv, want)) try add(a, f, "a `./buck2` command that loads the graph does not pass `-c buildrules_re.mode={s}`: {s}", .{ want, cmd });
        }
        from = 0;
        while (std.mem.indexOfPos(u8, cmd, from, graph_check)) |i| {
            const inv = untilSeparator(cmd[i..]);
            from = i + graph_check.len;
            mode_on_graph += std.mem.count(u8, inv, mode_key);
            if (!hasArgs(inv, graph_flag)) try add(a, f, "a `buildrules graph check` runs buck2 without `{s}`: {s}", .{ graph_flag, cmd });
        }
        from = 0;
        while (std.mem.indexOfPos(u8, cmd, from, corpus_check)) |i| {
            const inv = untilSeparator(cmd[i..]);
            from = i + corpus_check.len;
            mode_on_graph += std.mem.count(u8, inv, mode_key);
            if (!hasArgs(inv, corpus_check_local)) try add(a, f, "a `buildrules check-corpus` evaluates the packages without `{s}`: {s}", .{ corpus_check_local, cmd });
        }
    }
    if (mode_uses != mode_on_graph) try add(a, f, "`{s}` appears outside a `./buck2` command that loads the graph, a `buildrules graph check` or a `buildrules check-corpus`", .{mode_key});
    var mit = std.mem.splitScalar(u8, workflow, '\n');
    while (mit.next()) |line| {
        const value = if (holdsHeld(line, held)) "local" else mode;
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, line, from, mode_key)) |i| : (from = i + mode_key.len) {
            const rest = line[i + mode_key.len ..];
            const n = value.len + 1;
            const ok = rest.len >= n and rest[0] == '=' and std.mem.eql(u8, rest[1..n], value) and (rest.len == n or rest[n] == ' ' or rest[n] == '`' or rest[n] == ',' or rest[n] == ')' or rest[n] == '.');
            if (!ok) try add(a, f, "`{s}` is set to something other than `{s}`: {s}", .{ mode_key, value, std.mem.trim(u8, line, " ") });
        }
    }
    for ([_][]const u8{ "engine_address", "cas_address", "action_cache_address", "linux_x86_64_properties", "--no-remote-cache" }) |bad| {
        // the one command that may name a key names it this many times, wherever it is written
        const allowed = if (key_cmd.len == 0) 0 else std.mem.count(u8, workflow, key_cmd) * std.mem.count(u8, key_cmd, bad);
        if (std.mem.count(u8, workflow, bad) > allowed) try add(a, f, "the workflow mentions `{s}`", .{bad});
    }
    return builds;
}

/// The buck2 the workflow downloads is the release pinned in tools/buck2 (url and sha256).
pub fn buck2Install(a: std.mem.Allocator, f: *Findings, workflow: []const u8, dotslash: []const u8) !void {
    if (dotslashLinux(dotslash)) |p| {
        if (std.mem.indexOf(u8, workflow, p.url) == null) try add(a, f, "the workflow does not download the url pinned in tools/buck2", .{});
        const line = try std.fmt.allocPrint(a, "{s}  buck2.zst", .{p.digest});
        if (std.mem.indexOf(u8, workflow, line) == null) try add(a, f, "the workflow does not check the sha256 pinned in tools/buck2", .{});
    } else try add(a, f, "tools/buck2 has no linux-x86_64 digest and url (this parser is blind)", .{});
}

/// The runners a workflow that a pull request starts may name: hosted linux x86_64 (the owner's rule: x86_64 linux tests are the pull-request checks, and every other
/// platform is a beta stage of the release, beta.yml). `ubuntu-24.04-arm`, `macos-*`, `windows-*`, a self-hosted label, a list of labels, a `group:` and an expression
/// (`${{ matrix.os }}`, which could be any of them) are all refused.
const pr_runners = [_][]const u8{ "ubuntu-latest", "ubuntu-24.04", "ubuntu-22.04" };

pub fn prRunners(a: std.mem.Allocator, f: *Findings, workflow: []const u8) !void {
    var it = std.mem.splitScalar(u8, workflow, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (!std.mem.startsWith(u8, line, "runs-on:")) continue;
        var v = std.mem.trim(u8, line["runs-on:".len..], " ");
        if (std.mem.indexOf(u8, v, " #")) |h| v = std.mem.trim(u8, v[0..h], " ");
        var ok = false;
        for (pr_runners) |r| {
            if (std.mem.eql(u8, v, r)) ok = true;
        }
        if (!ok) try add(a, f, "a job a pull request runs names the runner `{s}`: a pull request runs on linux x86_64 (`ubuntu-latest`, `ubuntu-24.04`, `ubuntu-22.04`) alone; another platform is a job of the beta stage (beta.yml)", .{v});
    }
}

/// The findings of the aarch64 host leg alone, on the workflow that holds it (beta.yml): the install and the job.
pub fn armLeg(a: std.mem.Allocator, workflow: []const u8, dotslash: []const u8) !Findings {
    var f = Findings.init(a);
    try buck2InstallArm(a, &f, workflow, dotslash);
    try hostArm(a, &f, workflow);
    return f;
}

/// The aarch64 leg's install:tools/buck2 pins a linux-aarch64 release, and the workflow downloads that url and checks that sha256 (the same
/// `buck2.zst` line as the x86 install, with the aarch64 digest).
pub fn buck2InstallArm(a: std.mem.Allocator, f: *Findings, workflow: []const u8, dotslash: []const u8) !void {
    const p = dotslashPlatform(dotslash, "linux-aarch64") orelse {
        try add(a, f, "tools/buck2 has no linux-aarch64 digest and url (the host_arm job installs it)", .{});
        return;
    };
    if (std.mem.indexOf(u8, workflow, p.url) == null) try add(a, f, "the workflow does not download the linux-aarch64 url pinned in tools/buck2", .{});
    const line = try std.fmt.allocPrint(a, "{s}  buck2.zst", .{p.digest});
    if (std.mem.indexOf(u8, workflow, line) == null) try add(a, f, "the workflow does not check the linux-aarch64 sha256 pinned in tools/buck2", .{});
    if (std.mem.indexOf(u8, workflow, "runs-on: ubuntu-24.04-arm") == null) try add(a, f, "`runs-on: ubuntu-24.04-arm` is missing (the host_arm job)", .{});
}

/// The lines of job `name` (`host_arm`): from its `  name:` line to the next job key (two spaces, then a name).
fn jobBlock(workflow: []const u8, name: []const u8, buf: []u8) ?[]const u8 {
    const key = std.fmt.bufPrint(buf, "\n  {s}:\n", .{name}) catch return null;
    const at = std.mem.indexOf(u8, workflow, key) orelse return null;
    const body = workflow[at + 1 ..];
    var end = body.len;
    var pos: usize = key.len - 1;
    while (std.mem.indexOfPos(u8, body, pos, "\n  ")) |i| {
        const c = if (i + 3 < body.len) body[i + 3] else ' ';
        if (c != ' ' and c != '#' and c != '\n') {
            end = i;
            break;
        }
        pos = i + 1;
    }
    return body[0..end];
}

/// Whether one of `cmds` is exactly `want` (the line of a `run: |` block) or `run: ` and `want` (a one-line step).
fn hasCommand(cmds: []const []const u8, want: []const u8) bool {
    for (cmds) |c| {
        if (std.mem.eql(u8, c, want)) return true;
        if (std.mem.startsWith(u8, c, "run: ") and std.mem.eql(u8, std.mem.trim(u8, c["run: ".len..], " "), want)) return true;
    }
    return false;
}

const arm_platform = "buildrules//platforms:linux_aarch64";
const arm_target = "//rules/pins:host_downloads";
const arm_grep = "grep --fixed-strings --quiet \"Execution platform: " ++ arm_platform ++ "\"";

/// What the `host_arm` job must do besides installing buck2, each as a command of that job (a comment that names it does not count):
/// assert the machine is aarch64, assert the execution platform local mode resolves to is `platforms:linux_aarch64`, and build the pinned
/// downloads of the aarch64 hosts for that target platform in local mode. A job without these still goes green on an x86 machine or with a
/// platform that was not chosen, and checks nothing.
pub fn hostArm(a: std.mem.Allocator, f: *Findings, workflow: []const u8) !void {
    var buf: [64]u8 = undefined;
    const job = jobBlock(workflow, "host_arm", &buf) orelse {
        try add(a, f, "the `host_arm` job is missing (ubuntu-24.04-arm: the machine, its execution platform and the pinned downloads of the aarch64 hosts)", .{});
        return;
    };
    const cmds = try commands(a, job);
    if (!hasCommand(cmds, "test \"$(uname -m)\" = aarch64")) try add(a, f, "the host_arm job does not assert `uname -m` is aarch64 (`test \"$(uname -m)\" = aarch64`)", .{});
    var resolved = false;
    var built = false;
    for (cmds) |c| {
        const body = if (std.mem.startsWith(u8, c, "run: ")) c["run: ".len..] else c;
        if (std.mem.startsWith(u8, body, "./buck2 audit execution-platform-resolution ")) {
            const bar = std.mem.indexOfScalar(u8, body, '|') orelse continue;
            const left = std.mem.trim(u8, body[0..bar], " ");
            const right = std.mem.trim(u8, body[bar + 1 ..], " ");
            if (hasArgs(left, arm_target) and try inMode(a, left, "local") and std.mem.eql(u8, right, arm_grep)) resolved = true;
        }
        if (std.mem.startsWith(u8, body, "./buck2 build ")) {
            if (hasArgs(body, arm_target) and try inMode(a, body, "local") and hasArgs(body, "--target-platforms " ++ arm_platform)) built = true;
        }
    }
    if (!resolved) try add(a, f, "the host_arm job does not assert the execution platform: `./buck2 audit execution-platform-resolution -c buildrules_re.mode=local {s} | {s}`", .{ arm_target, arm_grep });
    if (!built) try add(a, f, "the host_arm job does not build {s} with `--target-platforms {s}` in local mode", .{ arm_target, arm_platform });
}

/// `continue-on-error` lets a red job or step pass: a workflow that gates a release has none, at job or step level, unless it is `false`. Any other
/// value (`true`, an expression, a quoted string) is a finding, wherever the key is (a flow mapping included).
pub fn noContinueOnError(a: std.mem.Allocator, f: *Findings, workflow: []const u8) !void {
    var it = std.mem.splitScalar(u8, workflow, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len > 0 and line[0] == '#') continue;
        const key = "continue-on-error:";
        const i = std.mem.indexOf(u8, line, key) orelse continue;
        var v = std.mem.trim(u8, line[i + key.len ..], " ");
        if (std.mem.indexOf(u8, v, " #")) |h| v = std.mem.trim(u8, v[0..h], " ");
        if (!std.mem.eql(u8, v, "false"))
            try add(a, f, "`continue-on-error` is set to `{s}`: a red job or step would pass (only `false` is allowed)", .{v});
    }
}

/// A `${{ }}` expression that reads `vars.` or `github.event.` inside the text of a `run:` (the one line, or the block scalar under it) is expanded into the
/// script before the shell parses it, so a value with a quote or a `;` becomes code. The value goes through `env:` and the script reads `"$NAME"`.
pub fn noInlineContext(a: std.mem.Allocator, f: *Findings, workflow: []const u8) !void {
    var it = std.mem.splitScalar(u8, workflow, '\n');
    var block_indent: ?usize = null;
    while (it.next()) |raw| {
        const trimmed = std.mem.trimLeft(u8, raw, " ");
        const indent = raw.len - trimmed.len;
        if (block_indent) |bi| {
            if (trimmed.len == 0 or indent > bi) {
                try inlineExprs(a, f, trimmed);
                continue;
            }
            block_indent = null;
        }
        if (trimmed.len > 0 and trimmed[0] == '#') continue;
        var rest = trimmed;
        if (std.mem.startsWith(u8, rest, "- ")) rest = std.mem.trimLeft(u8, rest[2..], " ");
        if (!std.mem.startsWith(u8, rest, "run:")) continue;
        const v = std.mem.trim(u8, rest["run:".len..], " \r");
        if (v.len > 0 and (v[0] == '|' or v[0] == '>')) {
            block_indent = indent;
        } else try inlineExprs(a, f, v);
    }
}

fn inlineExprs(a: std.mem.Allocator, f: *Findings, text: []const u8) !void {
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, text, pos, "${{")) |s| {
        const e = std.mem.indexOfPos(u8, text, s, "}}") orelse text.len;
        const expr = text[s..e];
        for ([_][]const u8{ "vars.", "github.event." }) |ctx| {
            if (std.mem.indexOf(u8, expr, ctx) != null)
                try add(a, f, "a `run:` line expands `{s}` inline ({s}): pass it through `env:` and read it as \"$NAME\"", .{ ctx, text });
        }
        pos = e;
    }
}

/// Every package an `apt-get install` or `apt install` of `workflow` names carries an exact version (`name=version`). A package installed by name alone is
/// whatever the runner's archive holds that day, so the gate would change with no change of ours; this workflow installs nothing from an archive.
pub fn aptInstalls(a: std.mem.Allocator, f: *Findings, workflow: []const u8) !void {
    for (try commands(a, workflow)) |cmd| {
        var words = std.mem.tokenizeAny(u8, cmd, " \t");
        // `after_apt`: an apt command word was seen and its subcommand has not yet; `installing`: the subcommand was `install`.
        var after_apt = false;
        var installing = false;
        var skip_value = false;
        while (words.next()) |w| {
            if (std.mem.eql(u8, w, "&&") or std.mem.eql(u8, w, "||") or std.mem.eql(u8, w, ";") or std.mem.eql(u8, w, "|")) {
                after_apt = false;
                installing = false;
                skip_value = false;
            } else if (skip_value) {
                skip_value = false;
            } else if (w[0] == '-') {
                // an option of the apt command; these take their value as the next word
                if (after_apt or installing) skip_value = std.mem.eql(u8, w, "-o") or std.mem.eql(u8, w, "-t") or std.mem.eql(u8, w, "-c") or std.mem.eql(u8, w, "-a");
            } else if (installing) {
                if (std.mem.indexOfScalar(u8, w, '=') == null)
                    try add(a, f, "`{s}` is installed from the archive without an exact version (`name=version`): {s}", .{ w, cmd });
            } else if (after_apt) {
                after_apt = false;
                installing = std.mem.eql(u8, w, "install");
            } else if (std.mem.eql(u8, w, "apt-get") or std.mem.eql(u8, w, "apt") or std.mem.eql(u8, w, "aptitude")) {
                after_apt = true;
            }
        }
    }
}

/// `text` without its comment-only lines.
fn withoutComments(a: std.mem.Allocator, text: []const u8) ![]u8 {
    var out = std.ArrayList(u8).init(a);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " "), "#")) continue;
        try out.appendSlice(line);
        try out.append('\n');
    }
    return out.toOwnedSlice();
}

/// The names of the shards of ci/shards.bzl, in order: the first string of each row of `SHARDS = [` up to its closing `]`. None when the
/// file has no such list (the caller reports it, so a renamed list is not read as no shards).
pub fn shardNames(a: std.mem.Allocator, shards_bzl: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    const open = "SHARDS = [\n";
    const at = if (std.mem.startsWith(u8, shards_bzl, open)) 0 else (std.mem.indexOf(u8, shards_bzl, "\n" ++ open) orelse return out.toOwnedSlice()) + 1;
    var lines = std.mem.splitScalar(u8, shards_bzl[at + open.len ..], '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (std.mem.eql(u8, line, "]")) break;
        if (between(line, "(\"", "\"")) |name| try out.append(name);
    }
    return out.toOwnedSlice();
}

/// The jobs of the run: the matrix of the `shard` job is the shards of ci/shards.bzl in their order, and each shard is passed to the selection
/// (`SHARD`, which the selection command reads), and one failed shard does not cancel the others (`fail-fast: false`: GitHub's default cancels
/// every shard still running, and their results are not known); the `shard` job selects, then builds; the `completeness` job runs the part
/// `without_cli` of the completeness check and the `cli_checks` job its part `cli`, and each side-by-side step and black-box candidate step
/// runs in its job; and the `build` job, the check a pull request and release.yml wait for, needs all three, runs whatever they ended with
/// (`if: always()`: a job whose needs failed is otherwise skipped, and a skipped check passes) and is green only when the result of each is
/// `success`.
pub fn shardJobs(a: std.mem.Allocator, f: *Findings, workflow: []const u8, shards_bzl: []const u8) !void {
    const names = try shardNames(a, shards_bzl);
    if (names.len == 0) try add(a, f, "ci/shards.bzl declares no shard (no row under `SHARDS = [`, or this parser is blind)", .{});

    // A part of the selection the workflow does not run at all is `check`'s finding; here, one it runs in another job than the shard's.
    const all = try commands(a, workflow);
    var buf: [64]u8 = undefined;
    if (jobBlock(workflow, "shard", &buf)) |job| {
        if (names.len > 0) {
            const matrix = try std.fmt.allocPrint(a, "        shard: [{s}]", .{try std.mem.join(a, ", ", names)});
            if (!hasLine(job, matrix)) try add(a, f, "the matrix of the `shard` job is not the shards of ci/shards.bzl in their order: want `{s}`", .{std.mem.trim(u8, matrix, " ")});
        }
        if (!hasLine(job, "      fail-fast: false")) try add(a, f, "the matrix of the `shard` job does not set `fail-fast: false`: one failed shard would cancel the others, and their results would not be known", .{});
        if (!hasLine(job, "      SHARD: ${{ matrix.shard }}")) try add(a, f, "the `shard` job does not pass its shard to the selection (`SHARD: ${{{{ matrix.shard }}}}` under the job's `env:`)", .{});
        // `include` and `exclude` add or drop a combination of the matrix: a shard dropped is green with nothing built
        var lines = std.mem.splitScalar(u8, job, '\n');
        while (lines.next()) |raw| {
            const l = std.mem.trimLeft(u8, raw, " ");
            for ([_][]const u8{ "include:", "exclude:" }) |k| {
                if (std.mem.startsWith(u8, l, k)) try add(a, f, "the matrix of the `shard` job has `{s}`: every shard of ci/shards.bzl runs, and nothing else", .{k[0 .. k.len - 1]});
            }
        }
        const cmds = try commands(a, job);
        for (selection) |part| {
            if (!hasRun(all, part.cmd)) continue;
            if (!hasRun(cmds, part.cmd)) {
                try add(a, f, "the `shard` job does not {s}: another job does", .{part.does});
            } else if (try stepHasIf(a, job, part.cmd)) try add(a, f, "the step of the `shard` job that does {s} has an `if:`: a shard that skips it is green with nothing built", .{part.does});
        }
        // the report of the runner after the build, whatever the build ended with (the build is the one step that reads the selected targets)
        if (std.mem.indexOf(u8, job, report_step)) |at| {
            const built = std.mem.indexOf(u8, job, "@\"$RUNNER_TEMP/targets.txt\"") orelse at;
            if (at < built) try add(a, f, "the `shard` job reports the runner's peak memory and disk before its build, not after it", .{});
        } else try add(a, f, "the `shard` job does not report the runner's peak memory and disk after its build, whatever the build ended with: want a step of\n{s}", .{report_step});
    } else try add(a, f, "the `shard` job is missing (one job per shard of ci/shards.bzl: select its labels, then build them)", .{});

    for (completeness_jobs) |cj| {
        if (jobBlock(workflow, cj.job, &buf)) |job| {
            if (!hasRun(try commands(a, job), cj.cmd)) try add(a, f, "the `{s}` job does not run `{s}`", .{ cj.job, cj.cmd });
        } else try add(a, f, "the `{s}` job is missing ({s})", .{ cj.job, cj.does });
    }
    if (jobBlock(workflow, "completeness", &buf)) |job| {
        if (std.mem.indexOf(u8, job, external_cell_step) == null) try add(a, f, "the `completeness` job does not build the command line and the sync patch from tests/external_cell, where buildrules is a git external cell at the commit under test: want a step of\n{s}", .{external_cell_step});
        if (try stepHasIf(a, job, external_cell_step["        working-directory: tests/external_cell\n        run: ".len .. external_cell_step.len - 1])) try add(a, f, "the step of the `completeness` job that builds from tests/external_cell has an `if:`: a run that skips it is green with nothing built", .{});
    }
    // A step that reads a file another step wrote under $RUNNER_TEMP runs in that step's job: a job does not see another's files. A step the
    // workflow does not run at all is `check`'s finding.
    for (side_by_side) |step| try inJob(a, f, workflow, all, step, "the side-by-side check");
    for (blackbox_candidate) |cmd| try inJob(a, f, workflow, all, .{ .job = "cli_checks", .cmd = cmd }, "the check of which package a black-box test runs");
    for (corpus) |cmd| try inJob(a, f, workflow, all, .{ .job = corpus_job, .cmd = cmd }, "the engine-corpus check");

    const needed = [_][]const u8{ "completeness", "cli_checks", "shard" };
    if (jobBlock(workflow, "build", &buf)) |job| {
        if (!hasLine(job, "    needs: [completeness, cli_checks, shard]")) try add(a, f, "the `build` job does not wait for the completeness check, the checks of the command line and every shard (`needs: [completeness, cli_checks, shard]`)", .{});
        if (!hasLine(job, "    if: always()")) try add(a, f, "the `build` job does not run whatever the jobs it needs ended with (`if: always()`): a job whose needs failed is skipped, and a skipped check passes", .{});
        for (needed) |of| {
            const want = try std.fmt.allocPrint(a, "          RESULT: ${{{{ needs.{s}.result }}}}\n        run: test \"$RESULT\" = success\n", .{of});
            if (std.mem.indexOf(u8, job, want) == null) try add(a, f, "the `build` job is not red unless the `{s}` job is green (`RESULT: ${{{{ needs.{s}.result }}}}` and `test \"$RESULT\" = success`)", .{ of, of });
        }
    } else try add(a, f, "the `build` job is missing (the check a pull request and release.yml wait for)", .{});
}

/// The key lines of the jobs of `workflow`, without their indent: each line indented exactly two spaces under `jobs:` that is not a comment, up to the
/// next key of the top level. A job written `  name:` alone on its line gives `name:`; any other spelling (a comment after the key, a CR LF line end) is
/// returned as it is written, for `farmJobs` to refuse by name.
fn jobNames(a: std.mem.Allocator, workflow: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    const open = "\njobs:\n";
    const at = std.mem.indexOf(u8, workflow, open) orelse return out.toOwnedSlice();
    var lines = std.mem.splitScalar(u8, workflow[at + open.len ..], '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimRight(u8, raw, " \r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] != ' ') break;
        if (line.len < 3 or line[1] != ' ' or line[2] == ' ' or line[2] == '#') continue;
        try out.append(line[2..]);
    }
    return out.toOwnedSlice();
}

/// Where in `job` the first `./buck2` command on the farm is: one that loads the graph and is not an analysis of local mode, on a line that is not a
/// comment, outside `[skip_from, skip_to)` (the farm steps, whose last step is such a command). Null when the job runs none.
fn firstFarmBuck2(job: []const u8, skip_from: usize, skip_to: usize) ?usize {
    var pos: usize = 0;
    var lines = std.mem.splitScalar(u8, job, '\n');
    while (lines.next()) |line| : (pos += line.len + 1) {
        if (pos >= skip_from and pos < skip_to) continue;
        const body = std.mem.trimLeft(u8, line, " ");
        if (body.len > 0 and body[0] == '#') continue;
        if (holdsHeld(line, &local_buck2)) continue;
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, line, from, buck2)) |i| {
            from = i + buck2.len;
            if (std.mem.endsWith(u8, line[0..i], "--buck2 ")) continue;
            if (loadsGraph(line[from..])) return pos + i;
        }
    }
    return null;
}

/// Where in `job` the command `cmd` runs as written (a line that is `cmd`, `run: cmd` or `- run: cmd`), or null.
fn runAt(job: []const u8, cmd: []const u8) ?usize {
    var pos: usize = 0;
    var lines = std.mem.splitScalar(u8, job, '\n');
    while (lines.next()) |line| : (pos += line.len + 1) {
        if (runs(std.mem.trim(u8, line, " \r"), cmd)) return pos;
    }
    return null;
}

/// The jobs of ci.yml and the farm. A job that runs a `./buck2` command on the farm (one that loads the graph and is not an analysis of local mode)
/// holds `farm_steps` word for word, before the first such command, and `farm_permissions`. `id-token` is named in the permissions of those jobs and
/// nowhere else: a job that joins no farm needs no token. An analysis of local mode runs in the `completeness` job, before the job joins the farm,
/// where local mode still loads.
pub fn farmJobs(a: std.mem.Allocator, f: *Findings, workflow: []const u8) !void {
    var tokens: usize = 0;
    var buf: [64]u8 = undefined;
    for (try jobNames(a, workflow)) |key| {
        // a job the check cannot find is refused by name, never passed unchecked
        const job = (if (key[key.len - 1] == ':') jobBlock(workflow, key[0 .. key.len - 1], &buf) else null) orelse {
            try add(a, f, "the check cannot read the job `{s}`: write its key alone on its line, `  <name>:`, so that its farm steps and permissions are checked", .{key});
            continue;
        };
        const name = key[0 .. key.len - 1];
        const farm_at = std.mem.indexOf(u8, job, farm_steps);
        const skip_to = if (farm_at) |at| at + farm_steps.len else 0;
        if (firstFarmBuck2(job, farm_at orelse 0, skip_to)) |first| {
            if (farm_at == null) {
                try add(a, f, "the job `{s}` runs buck2 without joining the farm: before its first `./buck2` command its steps must be exactly\n{s}", .{ name, farm_steps });
            } else if (farm_at.? > first) try add(a, f, "the job `{s}` runs a `./buck2` command before it joins the farm", .{name});
            if (std.mem.indexOf(u8, job, farm_permissions) != null) {
                tokens += 1;
            } else try add(a, f, "the job `{s}` joins the farm without exactly `contents: read` and `id-token: write` (the token the farm-connect action joins with)", .{name});
        }
        for (local_analyses) |cmd| {
            const at = runAt(job, cmd) orelse continue;
            if (!std.mem.eql(u8, name, local_analyses_job)) {
                try add(a, f, "an analysis of local mode runs outside the `{s}` job: `{s}`", .{ local_analyses_job, cmd });
            } else if (farm_at != null and at > farm_at.?) try add(a, f, "an analysis of local mode runs after its job joins the farm, where local mode does not load: `{s}`", .{cmd});
        }
        // the job of the corpus query is `shardJobs`'s rule (the steps of the engine-corpus check run in `cli_checks`)
        if (std.mem.eql(u8, name, corpus_job)) {
            if (runAt(job, corpus_query)) |at| {
                if (farm_at != null and at > farm_at.?) try add(a, f, "the engine-corpus check queries Buck2's targets after its job joins the farm, where local mode does not load: `{s}`", .{corpus_query});
            }
        }
    }
    if (std.mem.count(u8, try withoutComments(a, workflow), "id-token") != tokens)
        try add(a, f, "`id-token` is named outside the permissions of a job that joins the farm: only those jobs hold the token the farm-connect action joins with", .{});
}

/// No step restores or saves buck-out (`actions/cache` of `buck-out`): the outputs of a run come from the farm's cache. A cache of something else is
/// not this rule's.
pub fn noBuckOutCache(a: std.mem.Allocator, f: *Findings, workflow: []const u8) !void {
    var steps = std.mem.splitSequence(u8, try withoutComments(a, workflow), "\n      - ");
    while (steps.next()) |step| {
        if (std.mem.indexOf(u8, step, "actions/cache") != null and std.mem.indexOf(u8, step, "buck-out") != null)
            try add(a, f, "a step caches buck-out (`actions/cache`): every output of a run comes from the farm's cache", .{});
    }
}

/// A finding when the workflow runs `step.cmd` (one of `all`, its commands) and not in the job `step.job`: `of` names the check the step is a part of.
fn inJob(a: std.mem.Allocator, f: *Findings, workflow: []const u8, all: []const []const u8, step: Step, of: []const u8) !void {
    if (!hasRun(all, step.cmd)) return;
    var buf: [64]u8 = undefined;
    const job = jobBlock(workflow, step.job, &buf) orelse "";
    if (!hasRun(try commands(a, job), step.cmd)) try add(a, f, "a step of {s} runs outside the `{s}` job, whose other steps write the files it reads or read the files it writes: `{s}`", .{ of, step.job, step.cmd });
}

/// Whether a step of `job` (from one `      - ` line to the next) that runs the command `cmd` has an `if:` key.
fn stepHasIf(a: std.mem.Allocator, job: []const u8, cmd: []const u8) !bool {
    var steps = std.mem.splitSequence(u8, job, "\n      - ");
    while (steps.next()) |step| {
        const text = try std.mem.concat(a, u8, &.{ "      - ", step, "\n" });
        if (!hasRun(try commands(a, text), cmd)) continue;
        if (std.mem.indexOf(u8, text, "\n        if:") != null or std.mem.startsWith(u8, text, "      - if:")) return true;
    }
    return false;
}

/// Whether one of `cmds` is `want` itself (`runs`).
fn hasRun(cmds: []const []const u8, want: []const u8) bool {
    for (cmds) |c| {
        if (runs(c, want)) return true;
    }
    return false;
}

/// Everything wrong with `workflow`, given the dotslash file of the pinned buck2, ci/BUCK and ci/shards.bzl.
pub fn check(a: std.mem.Allocator, workflow: []const u8, dotslash: []const u8, ci_buck: []const u8, shards_bzl: []const u8) !Findings {
    var f = Findings.init(a);

    try noContinueOnError(a, &f, workflow);
    try noInlineContext(a, &f, workflow);
    try aptInstalls(a, &f, workflow);

    // Every `uses:` is pinned to a full commit.
    const uses = try pinnedUses(a, &f, workflow, &.{farm_action});
    if (uses == 0) try add(a, &f, "no `uses:` line found (the checkout step is missing, or this parser is blind)", .{});

    // Permissions: contents: read at the top level, nothing broader anywhere but the `id-token: write` of a job that joins the farm (`farmJobs`).
    if (!hasLine(workflow, "permissions:") or !hasLine(workflow, "  contents: read")) try add(a, &f, "top-level `permissions:` with `contents: read` is missing", .{});
    if (std.mem.count(u8, workflow, ": write") != std.mem.count(u8, workflow, "id-token: write")) try add(a, &f, "a `: write` permission is granted", .{});
    if (std.mem.indexOf(u8, workflow, "write-all") != null) try add(a, &f, "`write-all` is granted", .{});
    if (std.mem.indexOf(u8, workflow, "pull_request_target") != null) try add(a, &f, "`pull_request_target` runs fork code with the base repository's token", .{});
    if (std.mem.indexOf(u8, workflow, "secrets.") != null) try add(a, &f, "the workflow reads a secret", .{});
    // This workflow runs for every pull request and as the gate of release.yml: no job of it declares an environment. The only environment of the
    // repository, `release`, holds the release bot's key and belongs to the jobs of release.yml that read it (ci/release_check.zig).
    var lines = std.mem.splitScalar(u8, workflow, '\n');
    while (lines.next()) |line| {
        const l = std.mem.trimLeft(u8, line, " ");
        if (std.mem.startsWith(u8, l, "environment:")) try add(a, &f, "a job declares an `environment:` (only the jobs of release.yml that read the release bot's key do)", .{});
    }

    // Triggers and runner.
    if (triggerStyleProblem(workflow)) |why| try add(a, &f, "{s}", .{why});
    if (!hasLine(workflow, "  pull_request:")) try add(a, &f, "`on: pull_request` is missing", .{});
    // A push to main is tested by release.yml (its gate stage calls this workflow), not twice.
    if (!hasLine(workflow, "  workflow_call:")) try add(a, &f, "`on: workflow_call` is missing (release.yml calls this workflow as its gate stage)", .{});
    if (hasLine(workflow, "  push:")) try add(a, &f, "`on: push` is present: a push to main is tested through release.yml, and would run this workflow twice", .{});
    // A merge queue, when the repository turns one on, waits for this check on the group's commit, which builds the whole set.
    if (!hasLine(workflow, "  merge_group:")) try add(a, &f, "`on: merge_group` is missing (a merge group's commit is checked with the whole set before it lands)", .{});
    if (std.mem.indexOf(u8, workflow, "runs-on: ubuntu-latest") == null) try add(a, &f, "`runs-on: ubuntu-latest` is missing", .{});

    // The tiers (RELEASING.md): a pull request runs build and unit tests (with coverage, where there is coverage) and nothing else. The beta, the gamma, the
    // signing, the attestation and the verification are the release's, after the merge (release.yml). So this workflow, which is the pull-request check, is
    // triggered by a pull request and by the release's call alone, never calls the beta, never builds or runs the stage tool or the release tool, and holds
    // no signing identity (the one OIDC token, `id-token`, is the farm's, in the jobs that join it: `farmJobs`).
    for ([_][]const u8{ "  workflow_dispatch:", "  schedule:", "  workflow_run:" }) |trigger| {
        if (hasLine(workflow, trigger)) try add(a, &f, "`{s}` triggers the pull-request checks: only a pull request and the release's call do", .{std.mem.trim(u8, trigger, " :")});
    }
    const live = try withoutComments(a, workflow);
    for ([_][]const u8{ "./.github/workflows/beta.yml", "tools/stage", "tool/stage", "tools/release", "tool/release", "cosign", "sigstore", "attest-build-provenance" }) |later| {
        if (std.mem.indexOf(u8, live, later) != null) try add(a, &f, "the pull-request checks name `{s}`: a pull request runs build and unit tests only; the beta, the gamma and the signing belong to the release (release.yml)", .{later});
    }

    // The cancel group. release.yml calls this workflow for every push to main: a group shared by all of them, with cancelling on, lets a
    // re-run of an old main run cancel the gate of the newest commit. So the group of a non-pull-request event holds the commit, and only
    // a pull request cancels.
    if (std.mem.indexOf(u8, workflow, "github.event.pull_request.number || github.sha }}") == null)
        try add(a, &f, "the concurrency group is not per-commit for events other than a pull request (it must end `github.event.pull_request.number || github.sha`)", .{});
    if (!hasLine(workflow, "  cancel-in-progress: ${{ github.event_name == 'pull_request' }}"))
        try add(a, &f, "`cancel-in-progress` is not `${{{{ github.event_name == 'pull_request' }}}}`: only a pull request may cancel a run", .{});

    // Remote mode (but the analyses of local mode), every job that builds on the farm joined to it first, never a remote-execution endpoint,
    // every promised target.
    const builds = try modeRules(a, &f, workflow, ci_mode, &local_held, farm_guard);
    if (builds == 0) try add(a, &f, "no `./buck2 build` command found (the build does not pass `-c buildrules_re.mode=remote`; or this parser is blind)", .{});
    try farmJobs(a, &f, workflow);
    var ran_completeness = [_]bool{false} ** completeness_jobs.len;
    var ran_candidate = [_]bool{false} ** blackbox_candidate.len;
    var ran_corpus = [_]bool{false} ** corpus.len;
    var ran_selection = [_]?usize{null} ** selection.len;
    var ran_selection_run = [_]bool{false} ** selection_runs.len;
    var ran_side_by_side = [_]bool{false} ** side_by_side.len;
    for (try commands(a, workflow), 0..) |cmd, at| {
        for (blackbox_candidate, 0..) |want, k| {
            if (std.mem.endsWith(u8, cmd, want)) ran_candidate[k] = true;
        }
        for (corpus, 0..) |want, k| {
            if (runs(cmd, want)) ran_corpus[k] = true;
        }
        for (selection, 0..) |part, k| {
            if (ran_selection[k] == null and runs(cmd, part.cmd)) ran_selection[k] = at;
        }
        for (selection_runs, 0..) |want, k| {
            if (runs(cmd, want)) ran_selection_run[k] = true;
        }
        for (side_by_side, 0..) |want, k| {
            if (runs(cmd, want.cmd)) ran_side_by_side[k] = true;
        }
        for (completeness_jobs, 0..) |cj, k| {
            if (runs(cmd, cj.cmd)) ran_completeness[k] = true;
        }
    }
    for (selection, ran_selection, 0..) |part, ran, k| {
        if (ran == null) {
            try add(a, &f, "the workflow does not {s}, `{s}`", .{ part.does, part.cmd });
        } else if (k > 0 and ran_selection[k - 1] != null and ran_selection[k - 1].? > ran.?) {
            try add(a, &f, "the workflow does not {s} after it does {s}: the steps are out of order", .{ part.does, selection[k - 1].does });
        }
    }
    for (completeness_jobs, ran_completeness) |cj, ran| {
        if (!ran) try add(a, &f, "the workflow does not run `{s}`", .{cj.cmd});
    }
    for (selection_runs, ran_selection_run) |want, ran| {
        if (!ran) try add(a, &f, "the workflow does not run the selection on a change it knows the answer to, `{s}`", .{want});
    }
    for (blackbox_candidate, ran_candidate) |want, ran| {
        if (!ran) try add(a, &f, "the workflow does not check which package a black-box test runs, `{s}`", .{want});
    }
    for (corpus, ran_corpus) |want, ran| {
        if (!ran) try add(a, &f, "the workflow does not run the engine-corpus check of this checkout, `{s}`", .{want});
    }
    for (side_by_side, ran_side_by_side) |want, ran| {
        if (!ran) try add(a, &f, "the workflow does not run the side-by-side check of a BXL script and the program that replaces it, `{s}`", .{want.cmd});
    }
    // The whole set exists in ci/BUCK.
    const want = try std.fmt.allocPrint(a, "name = \"{s}\"", .{aggregate["//ci:".len..]});
    if (std.mem.indexOf(u8, ci_buck, want) == null) try add(a, &f, "{s} is not declared in ci/BUCK", .{aggregate});
    if (hasTargetLine(workflow, "//ci:mojo")) try add(a, &f, "//ci:mojo is built, and it needs a mirror a public runner does not have", .{});
    if (std.mem.indexOf(u8, workflow, "# //ci:mojo is not built") == null) try add(a, &f, "the comment that says why //ci:mojo is not built is missing", .{});

    // The shards, and the one check that waits for every job.
    try shardJobs(a, &f, workflow, shards_bzl);

    // The buck2 install is the release pinned in tools/buck2.
    try buck2Install(a, &f, workflow, dotslash);
    // A pull request runs on linux x86_64 alone; the aarch64 host job is the beta stage's (beta.yml, ci/stages_check.zig).
    try prRunners(a, &f, workflow);

    // No buck-out cache: the outputs come from the farm's cache.
    try noBuckOutCache(a, &f, workflow);
    return f;
}

// ---- tests ------------------------------------------------------------------------------------------------------------------------------

fn work(a: std.mem.Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const p = try std.fs.path.join(a, &.{ w, sub });
    return std.fs.cwd().readFileAlloc(a, p, 1 << 20);
}

const Real = struct { wf: []const u8, ds: []const u8, cb: []const u8, sb: []const u8 };

fn real(a: std.mem.Allocator) !Real {
    return .{ .wf = try work(a, ".github/workflows/ci.yml"), .ds = try work(a, "tools/buck2"), .cb = try work(a, "ci/BUCK"), .sb = try work(a, "ci/shards.bzl") };
}

/// `wf` with the first `from` replaced by `to`; fails the test if `from` is absent (a variant that changes nothing proves nothing).
fn mutate(a: std.mem.Allocator, wf: []const u8, from: []const u8, to: []const u8) ![]u8 {
    const i = std.mem.indexOf(u8, wf, from) orelse return error.DefectDidNotApply;
    return std.mem.concat(a, u8, &.{ wf[0..i], to, wf[i + from.len ..] });
}

/// As `mutate`, at the last occurrence (the code, where a comment above also names the text).
fn mutateLast(a: std.mem.Allocator, wf: []const u8, from: []const u8, to: []const u8) ![]u8 {
    const i = std.mem.lastIndexOf(u8, wf, from) orelse return error.DefectDidNotApply;
    return std.mem.concat(a, u8, &.{ wf[0..i], to, wf[i + from.len ..] });
}

/// `wf` with `step` added as the last step of the shard job (the job before `build`), which has joined the farm: a command added there is judged
/// on its mode, not on where it runs.
fn withStep(a: std.mem.Allocator, wf: []const u8, step: []const u8) ![]u8 {
    return mutate(a, wf, "\n  build:\n", try std.mem.concat(a, u8, &.{ "\n", step, "  build:\n" }));
}

fn expectFinding(a: std.mem.Allocator, r: Real, wf: []const u8, needle: []const u8) !void {
    try expectIn(try check(a, wf, r.ds, r.cb, r.sb), needle);
}

/// A finding of `f` has `needle`; the defect survived otherwise.
fn expectIn(f: Findings, needle: []const u8) !void {
    for (f.items) |m| {
        if (std.mem.indexOf(u8, m, needle) != null) return;
    }
    std.debug.print("expected a finding with `{s}`, got {d}:\n", .{ needle, f.items.len });
    for (f.items) |m| std.debug.print("  {s}\n", .{m});
    return error.DefectSurvived;
}

// ---- synthetic fixtures -------------------------------------------------------------------------------------------------------------------
//
// The faulty-defect tests below run on this text and not on the real ci.yml: every variant anchors on text this file itself holds, so it cannot fail
// with `DefectDidNotApply` because the real workflow was reworded, and each red run is the rule under test (the test of the unmutated fixture
// first requires that it has no finding at all). The real workflow is checked by "the real workflow has no findings" alone.

const fixture_wf =
    \\name: ci
    \\
    \\on:
    \\  pull_request:
    \\  workflow_call:
    \\  merge_group:
    \\
    \\permissions:
    \\  contents: read
    \\
    \\concurrency:
    \\  group: ci-${{ github.workflow }}-${{ github.event.pull_request.number || github.sha }}
    \\  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
    \\
    \\jobs:
    \\  completeness:
    \\    runs-on: ubuntu-latest
    \\    permissions:
    \\      contents: read
    \\      id-token: write
    \\    steps:
    \\      - name: An analysis of local mode
    \\        run: ./buck2 bxl -c buildrules_re.mode=local //ci:exec_select.bxl:check -- --state absent
    \\      - name: Another analysis of local mode
    \\        run: ./buck2 bxl -c buildrules_re.mode=local -c buildrules//buildrules_re.linux_arm64_enabled=true //ci:root_keys.bxl:check -- --state local
    \\      - name: Stop the buck2 of the analyses of local mode
    \\        run: ./buck2 kill
    \\      - name: A pull request from a fork has no farm access
    \\        if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != github.repository
    \\        run: echo "::error title=farm::this pull request comes from a fork, which has no access to the build farm, and this job builds nowhere else. A maintainer pushes the change to a branch of this repository to have it checked." && exit 1
    \\      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
    \\        with:
    \\          repository: ${{ vars.FARM_CONNECT_REPO }}
    \\          ref: ${{ vars.FARM_CONNECT_REF }}
    \\          path: farm-action
    \\          sparse-checkout: .github/actions/farm-connect
    \\          sparse-checkout-cone-mode: false
    \\          persist-credentials: false
    \\      - name: The commit the action that joins the farm is checked out at
    \\        id: farm_action
    \\        run: echo "commit=$(git -C farm-action rev-parse HEAD)" >> "$GITHUB_OUTPUT"
    \\      - name: The action that joins the farm is at the commit FARM_CONNECT_REF names
    \\        if: steps.farm_action.outputs.commit != vars.FARM_CONNECT_REF
    \\        run: echo "::error title=farm::the action that joins the farm is not checked out at the full commit FARM_CONNECT_REF names (the variable is empty, or names no full commit), so this job has no farm configured, and it builds nowhere else." && exit 1
    \\      - name: Connect to the farm
    \\        uses: ./farm-action/.github/actions/farm-connect
    \\        with:
    \\          ts-client-id: ${{ vars.TS_CLIENT_ID }}
    \\          ts-audience: ${{ vars.TS_AUDIENCE }}
    \\          farm-address: ${{ vars.FARM_ADDRESS }}
    \\          farm-instance: ${{ vars.FARM_INSTANCE }}
    \\          farm-properties: ${{ vars.FARM_LINUX_X86_64_PROPERTIES }}
    \\          tls: ${{ vars.FARM_TLS || 'false' }}
    \\      - name: The farm's worker property set, under the section buildrules reads
    \\        run: sed -i 's/^\[[a-z]*_re\]$/[buildrules_re]/' "$HOME/.buckconfig.d/farm.buckconfig"
    \\      - name: The buckconfig names the farm
    \\        run: ./buck2 audit config -c buildrules_re.mode=remote buildrules_re.linux_x86_64_properties --style json | grep -q '":[[:space:]]*"[^"]' || { echo "::error title=farm::the machine buckconfig names no worker property set of the farm under [buildrules_re], so this job has no farm configured, and it builds nowhere else."; exit 1; }
    \\      - name: Every target of the tree is covered
    \\        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:check -- --part without_cli
    \\      - name: Coverage side by side, step 1
    \\        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:problems > "$RUNNER_TEMP/completeness_bxl.txt"
    \\      - name: Coverage side by side, step 2
    \\        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:problems -- --data //ci/guards_fixture:data > "$RUNNER_TEMP/fixture_bxl.txt"
    \\      - name: Coverage side by side, step 3
    \\        run: ./buck2 uquery -c buildrules_re.mode=remote "deps(//... + crates//... + gitcrates//... + toolchains//... + rootcell//... + docs_consumer//...)" --output-all-attributes --json > "$RUNNER_TEMP/graph.json"
    \\      - name: Coverage side by side, step 4
    \\        run: ./buck2 run -c buildrules_re.mode=remote //tools/guards:guards -- completeness --graph "$RUNNER_TEMP/graph.json" --old "$RUNNER_TEMP/completeness_bxl.txt" --exclusions tools/guards/exclusions.tsv
    \\      - name: Coverage side by side, step 5
    \\        run: ./buck2 run -c buildrules_re.mode=remote //tools/guards:guards -- completeness --graph "$RUNNER_TEMP/graph.json" --data //ci/guards_fixture:data --old "$RUNNER_TEMP/fixture_bxl.txt" --exclusions ci/guards_fixture/exclusions.tsv --want ci/guards_fixture/problems.txt
    \\      - name: From an external cell
    \\        working-directory: tests/external_cell
    \\        run: ./buck2 build --console simple -c buildrules_re.mode=remote -c external_cell_buildrules.git_origin="file://$GITHUB_WORKSPACE" -c external_cell_buildrules.commit_hash="$GITHUB_SHA" buildrules//cli:buildrules buildrules//rules/rust:sync_patch
    \\      - run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event pull_request @ci/pr_targets_engine.expect
    \\      - run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event push @ci/pr_targets_whole.expect
    \\      - run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event merge_group @ci/pr_targets_whole.expect
    \\      - run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args --event pull_request @ci/pr_targets_whole.expect
    \\      - run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_shared.changed --event pull_request @ci/pr_targets_whole.expect
    \\      - run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event push --shard engine @ci/pr_targets_shard_engine.expect
    \\      - run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event pull_request --shard engine @ci/pr_targets_shard_engine_change.expect
    \\  cli_checks:
    \\    runs-on: ubuntu-latest
    \\    permissions:
    \\      contents: read
    \\      id-token: write
    \\    steps:
    \\      - name: Corpus, step 2
    \\        run: ./buck2 uquery -c buildrules_re.mode=local --output-all-attributes --json '//...' > "$RUNNER_TEMP/corpus_buildrules.json"
    \\      - name: A pull request from a fork has no farm access
    \\        if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != github.repository
    \\        run: echo "::error title=farm::this pull request comes from a fork, which has no access to the build farm, and this job builds nowhere else. A maintainer pushes the change to a branch of this repository to have it checked." && exit 1
    \\      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
    \\        with:
    \\          repository: ${{ vars.FARM_CONNECT_REPO }}
    \\          ref: ${{ vars.FARM_CONNECT_REF }}
    \\          path: farm-action
    \\          sparse-checkout: .github/actions/farm-connect
    \\          sparse-checkout-cone-mode: false
    \\          persist-credentials: false
    \\      - name: The commit the action that joins the farm is checked out at
    \\        id: farm_action
    \\        run: echo "commit=$(git -C farm-action rev-parse HEAD)" >> "$GITHUB_OUTPUT"
    \\      - name: The action that joins the farm is at the commit FARM_CONNECT_REF names
    \\        if: steps.farm_action.outputs.commit != vars.FARM_CONNECT_REF
    \\        run: echo "::error title=farm::the action that joins the farm is not checked out at the full commit FARM_CONNECT_REF names (the variable is empty, or names no full commit), so this job has no farm configured, and it builds nowhere else." && exit 1
    \\      - name: Connect to the farm
    \\        uses: ./farm-action/.github/actions/farm-connect
    \\        with:
    \\          ts-client-id: ${{ vars.TS_CLIENT_ID }}
    \\          ts-audience: ${{ vars.TS_AUDIENCE }}
    \\          farm-address: ${{ vars.FARM_ADDRESS }}
    \\          farm-instance: ${{ vars.FARM_INSTANCE }}
    \\          farm-properties: ${{ vars.FARM_LINUX_X86_64_PROPERTIES }}
    \\          tls: ${{ vars.FARM_TLS || 'false' }}
    \\      - name: The farm's worker property set, under the section buildrules reads
    \\        run: sed -i 's/^\[[a-z]*_re\]$/[buildrules_re]/' "$HOME/.buckconfig.d/farm.buckconfig"
    \\      - name: The buckconfig names the farm
    \\        run: ./buck2 audit config -c buildrules_re.mode=remote buildrules_re.linux_x86_64_properties --style json | grep -q '":[[:space:]]*"[^"]' || { echo "::error title=farm::the machine buckconfig names no worker property set of the farm under [buildrules_re], so this job has no farm configured, and it builds nowhere else."; exit 1; }
    \\      - name: The pinned package, with no candidate
    \\        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:blackbox_candidate.bxl:check -- --state absent > "$RUNNER_TEMP/blackbox_candidate_absent.old"
    \\      - name: The candidate
    \\        run: ./buck2 bxl -c buildrules_re.mode=remote --config-file ci/blackbox_candidate.buckconfig //ci:blackbox_candidate.bxl:check -- --state given > "$RUNNER_TEMP/blackbox_candidate_given.old"
    \\      - name: Side by side, step 1
    \\        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:mojo_versions.bxl:check > "$RUNNER_TEMP/mojo_versions.old"
    \\      - name: Side by side, step 2
    \\        run: ./buck2 build --console simple -c buildrules_re.mode=remote --out ci-query-checks //tools/query_checks:query_checks
    \\      - name: The known defects that build the command line
    \\        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:check -- --part cli
    \\      - name: Side by side, the command line
    \\        run: ./buck2 build --console simple -c buildrules_re.mode=remote --out ci-buildrules //cli:buildrules_linux_x86_64
    \\      - name: Corpus, step 1
    \\        run: ./buck2 build --console simple -c buildrules_re.mode=remote --out "$RUNNER_TEMP/buck2-source" //engine/rules_toml:buck2
    \\      - name: Corpus, step 3
    \\        run: ./ci-buildrules check-corpus --repo . --against "$RUNNER_TEMP/corpus_buildrules.json" --listed docs/corpus-differences.md --config buildrules_re.mode=local --cell-dir prelude="$RUNNER_TEMP/buck2-source/buck2-5b3b13d3eacefe325bf971369197e33c5f4b3968/prelude" --summary "$GITHUB_STEP_SUMMARY" --name "$GITHUB_REPOSITORY"
    \\      - name: Side by side, step 3
    \\        run: ./buck2 uquery -c buildrules_re.mode=remote --output-all-attributes --json 'set(//ci/blackbox_candidate/... //examples/mojo/versions/...)' > "$RUNNER_TEMP/graph_absent.json"
    \\      - name: Side by side, step 4
    \\        run: ./buck2 uquery -c buildrules_re.mode=remote --config-file ci/blackbox_candidate.buckconfig --output-all-attributes --json //ci/blackbox_candidate/... > "$RUNNER_TEMP/graph_given.json"
    \\      - name: Side by side, step 5
    \\        run: ./ci-buildrules graph from-buck2 --uquery "$RUNNER_TEMP/graph_absent.json" --cell buildrules --trunk 1 --out "$RUNNER_TEMP/graph" --space absent
    \\      - name: Side by side, step 6
    \\        run: ./ci-buildrules graph from-buck2 --uquery "$RUNNER_TEMP/graph_given.json" --cell buildrules --trunk 1 --out "$RUNNER_TEMP/graph" --space given
    \\      - name: Side by side, step 7
    \\        run: ./ci-buildrules uquery 'set(//ci/blackbox_candidate:released_package //ci/blackbox_candidate:released_package.package0)' --store "$RUNNER_TEMP/graph" --cell buildrules --space absent --json --output-attribute '^(pins|url)$' > "$RUNNER_TEMP/blackbox_candidate_absent.json"
    \\      - name: Side by side, step 8
    \\        run: ./ci-buildrules uquery 'set(//ci/blackbox_candidate:released_package //ci/blackbox_candidate:released_package.package0)' --store "$RUNNER_TEMP/graph" --cell buildrules --space given --json --output-attribute '^(pins|url)$' > "$RUNNER_TEMP/blackbox_candidate_given.json"
    \\      - name: Side by side, step 9
    \\        run: ./ci-buildrules uquery 'set(//examples/mojo/versions/app:lib_ungated //examples/mojo/versions/util:lib_ungated //examples/mojo/versions/reg:lib_ungated //examples/mojo/versions/reg:prebuilt_nsshim)' --store "$RUNNER_TEMP/graph" --cell buildrules --space absent --json --output-attribute '^(archive|closure_ids|deps|graph|mojo|natives|toolchain|unit_id)$' > "$RUNNER_TEMP/mojo_versions.json"
    \\      - name: Side by side, step 10
    \\        run: ./ci-query-checks blackbox-candidate --state absent "$RUNNER_TEMP/blackbox_candidate_absent.json" > "$RUNNER_TEMP/blackbox_candidate_absent.new"
    \\      - name: Side by side, step 11
    \\        run: ./ci-query-checks blackbox-candidate --state given "$RUNNER_TEMP/blackbox_candidate_given.json" > "$RUNNER_TEMP/blackbox_candidate_given.new"
    \\      - name: Side by side, step 12
    \\        run: ./ci-query-checks mojo-versions "$RUNNER_TEMP/mojo_versions.json" > "$RUNNER_TEMP/mojo_versions.new"
    \\      - name: Side by side, step 13
    \\        run: ./ci-query-checks side-by-side --exclusions tools/query_checks/exclusions.txt blackbox_candidate_absent "$RUNNER_TEMP/blackbox_candidate_absent.old" "$RUNNER_TEMP/blackbox_candidate_absent.new" blackbox_candidate_given "$RUNNER_TEMP/blackbox_candidate_given.old" "$RUNNER_TEMP/blackbox_candidate_given.new" mojo_versions "$RUNNER_TEMP/mojo_versions.old" "$RUNNER_TEMP/mojo_versions.new"
    \\      - name: Stop buck2
    \\        if: always()
    \\        run: ./buck2 kill
    \\  shard:
    \\    runs-on: ubuntu-latest
    \\    permissions:
    \\      contents: read
    \\      id-token: write
    \\    strategy:
    \\      matrix:
    \\        shard: [one, two, rest]
    \\      fail-fast: false
    \\    env:
    \\      SHARD: ${{ matrix.shard }}
    \\    steps:
    \\      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
    \\        with:
    \\          persist-credentials: false
    \\      - name: Install buck2
    \\        run: |
    \\          curl --output buck2.zst https://example.invalid/2026-09-15/buck2-x86_64-unknown-linux-gnu.zst
    \\          echo "1268fce33fb600000000000000000000000000000000000000000000000000ff  buck2.zst" | sha256sum --check --strict -
    \\          ./buck2 --version
    \\      - name: A pull request from a fork has no farm access
    \\        if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != github.repository
    \\        run: echo "::error title=farm::this pull request comes from a fork, which has no access to the build farm, and this job builds nowhere else. A maintainer pushes the change to a branch of this repository to have it checked." && exit 1
    \\      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
    \\        with:
    \\          repository: ${{ vars.FARM_CONNECT_REPO }}
    \\          ref: ${{ vars.FARM_CONNECT_REF }}
    \\          path: farm-action
    \\          sparse-checkout: .github/actions/farm-connect
    \\          sparse-checkout-cone-mode: false
    \\          persist-credentials: false
    \\      - name: The commit the action that joins the farm is checked out at
    \\        id: farm_action
    \\        run: echo "commit=$(git -C farm-action rev-parse HEAD)" >> "$GITHUB_OUTPUT"
    \\      - name: The action that joins the farm is at the commit FARM_CONNECT_REF names
    \\        if: steps.farm_action.outputs.commit != vars.FARM_CONNECT_REF
    \\        run: echo "::error title=farm::the action that joins the farm is not checked out at the full commit FARM_CONNECT_REF names (the variable is empty, or names no full commit), so this job has no farm configured, and it builds nowhere else." && exit 1
    \\      - name: Connect to the farm
    \\        uses: ./farm-action/.github/actions/farm-connect
    \\        with:
    \\          ts-client-id: ${{ vars.TS_CLIENT_ID }}
    \\          ts-audience: ${{ vars.TS_AUDIENCE }}
    \\          farm-address: ${{ vars.FARM_ADDRESS }}
    \\          farm-instance: ${{ vars.FARM_INSTANCE }}
    \\          farm-properties: ${{ vars.FARM_LINUX_X86_64_PROPERTIES }}
    \\          tls: ${{ vars.FARM_TLS || 'false' }}
    \\      - name: The farm's worker property set, under the section buildrules reads
    \\        run: sed -i 's/^\[[a-z]*_re\]$/[buildrules_re]/' "$HOME/.buckconfig.d/farm.buckconfig"
    \\      - name: The buckconfig names the farm
    \\        run: ./buck2 audit config -c buildrules_re.mode=remote buildrules_re.linux_x86_64_properties --style json | grep -q '":[[:space:]]*"[^"]' || { echo "::error title=farm::the machine buckconfig names no worker property set of the farm under [buildrules_re], so this job has no farm configured, and it builds nowhere else."; exit 1; }
    \\      - name: The runner's limits and the build's job count
    \\        run: ./buck2 run --console simple -c buildrules_re.mode=remote //ci:runner_limits -- plan --per-job-mib 4096 --out "$RUNNER_TEMP/jobs.args"
    \\      # //ci:mojo is not built: its packages need a mirror.
    \\      - name: The files of the change
    \\        run: git -c core.quotePath=false diff --no-renames --name-only HEAD^1 HEAD > "$RUNNER_TEMP/changed.txt"
    \\      - name: The targets this run builds and tests
    \\        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @"$RUNNER_TEMP/changed.txt" --event "$GITHUB_EVENT_NAME" --shard "$SHARD" > "$RUNNER_TEMP/targets.txt"
    \\      - name: Build and test
    \\        run: |
    \\          ./buck2 build --console simple -c buildrules_re.mode=remote \
    \\            @"$RUNNER_TEMP/jobs.args" \
    \\            @"$RUNNER_TEMP/targets.txt"
    \\      - name: The runner's peak memory and disk
    \\        if: always()
    \\        run: ./buck2 run --console simple -c buildrules_re.mode=remote //ci:runner_limits -- report
    \\      - name: Stop buck2
    \\        if: always()
    \\        run: ./buck2 kill
    \\  build:
    \\    needs: [completeness, cli_checks, shard]
    \\    if: always()
    \\    runs-on: ubuntu-latest
    \\    steps:
    \\      - name: The completeness check passed
    \\        env:
    \\          RESULT: ${{ needs.completeness.result }}
    \\        run: test "$RESULT" = success
    \\      - name: The checks of the command line passed
    \\        env:
    \\          RESULT: ${{ needs.cli_checks.result }}
    \\        run: test "$RESULT" = success
    \\      - name: Every shard passed
    \\        env:
    \\          RESULT: ${{ needs.shard.result }}
    \\        run: test "$RESULT" = success
    \\
;

/// The rows of a ci/shards.bzl, as the real file writes them.
const fixture_sb =
    \\SHARDS = [
    \\    ("one", ["one"]),
    \\    ("two", ["two", "tools/two"]),
    \\    ("rest", []),
    \\]
    \\
;

/// The aarch64 host job as beta.yml holds it, and the rules of `armLeg` run on it: a pull request does not run it.
const fixture_arm_wf =
    \\jobs:
    \\  host_arm:
    \\    runs-on: ubuntu-24.04-arm
    \\    steps:
    \\      - name: Install buck2
    \\        run: |
    \\          curl --output buck2.zst https://example.invalid/2026-09-15/buck2-aarch64-unknown-linux-gnu.zst
    \\          echo "e35027a8e3f700000000000000000000000000000000000000000000000000ff  buck2.zst" | sha256sum --check --strict -
    \\      - name: The machine is aarch64
    \\        run: test "$(uname -m)" = aarch64
    \\      - name: The execution platform of this machine is platforms:linux_aarch64
    \\        run: |
    \\          ./buck2 audit execution-platform-resolution -c buildrules_re.mode=local //rules/pins:host_downloads \
    \\            | grep --fixed-strings --quiet "Execution platform: buildrules//platforms:linux_aarch64"
    \\      - name: Download and verify the pins of the aarch64 hosts
    \\        run: |
    \\          ./buck2 build --console simple -c buildrules_re.mode=local \
    \\            --target-platforms buildrules//platforms:linux_aarch64 \
    \\            //rules/pins:host_downloads
    \\
;

const fixture_ds =
    \\{
    \\  "platform": {
    \\    "linux-x86_64": {
    \\      "digest": "1268fce33fb600000000000000000000000000000000000000000000000000ff",
    \\      "providers": [{"url": "https://example.invalid/2026-09-15/buck2-x86_64-unknown-linux-gnu.zst"}]
    \\    },
    \\    "linux-aarch64": {
    \\      "digest": "e35027a8e3f700000000000000000000000000000000000000000000000000ff",
    \\      "providers": [{"url": "https://example.invalid/2026-09-15/buck2-aarch64-unknown-linux-gnu.zst"}]
    \\    },
    \\    "macos-aarch64": {}
    \\  }
    \\}
    \\
;

const fixture_cb = "group(name = \"all\", deps = [])\n";

/// The synthetic fixture; the real files are `real`.
fn fx(a: std.mem.Allocator) !Real {
    _ = a;
    return .{ .wf = fixture_wf, .ds = fixture_ds, .cb = fixture_cb, .sb = fixture_sb };
}

/// The aarch64 host job alone, with the same pins.
fn fxArm(a: std.mem.Allocator) !Real {
    _ = a;
    return .{ .wf = fixture_arm_wf, .ds = fixture_ds, .cb = fixture_cb, .sb = fixture_sb };
}

/// `expectFinding` for `armLeg`.
fn expectArm(a: std.mem.Allocator, r: Real, wf: []const u8, needle: []const u8) !void {
    try expectIn(try armLeg(a, wf, r.ds), needle);
}

test "the synthetic fixture has no finding, so every variant below is red for its own rule" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const f = try check(a, r.wf, r.ds, r.cb, r.sb);
    for (f.items) |m| std.debug.print("finding: {s}\n", .{m});
    try t.expectEqual(@as(usize, 0), f.items.len);
}

test "the cancel group of a called workflow is per commit, and only a pull request cancels" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    // the shape that let a re-run of an old main run cancel the newest commit's gate: one group for every push, and cancelling
    try expectFinding(a, r, try mutate(a, r.wf, "github.event.pull_request.number || github.sha", "github.event.pull_request.number || github.ref"), "per-commit");
    try expectFinding(a, r, try mutate(a, r.wf, "cancel-in-progress: ${{ github.event_name == 'pull_request' }}", "cancel-in-progress: true"), "only a pull request");
    try expectFinding(a, r, try mutate(a, r.wf, "concurrency:\n  group: ci-${{ github.workflow }}-${{ github.event.pull_request.number || github.sha }}\n  cancel-in-progress: ${{ github.event_name == 'pull_request' }}\n\n", ""), "per-commit");
}

test "a pull request runs on linux x86_64 runners alone" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    // the runners a pull request may use
    for ([_][]const u8{ "ubuntu-latest", "ubuntu-24.04", "ubuntu-22.04" }) |ok| {
        const f = try check(a, try mutate(a, r.wf, "runs-on: ubuntu-latest", try std.fmt.allocPrint(a, "runs-on: {s}", .{ok})), r.ds, r.cb, r.sb);
        for (f.items) |m| try t.expect(std.mem.indexOf(u8, m, "a pull request runs on linux x86_64") == null);
    }
    // every other platform, a self-hosted label, a list of labels, a group and an expression are refused in a job a pull request runs
    for ([_][]const u8{ "ubuntu-24.04-arm", "ubuntu-22.04-arm", "macos-15", "macos-latest", "macos-13", "windows-latest", "self-hosted", "[self-hosted, linux, x64]", "${{ matrix.os }}", "ubuntu-latest-large", "" }) |bad| {
        try expectFinding(a, r, try mutate(a, r.wf, "runs-on: ubuntu-latest", try std.fmt.allocPrint(a, "runs-on: {s}", .{bad})), "a pull request runs on linux x86_64");
    }
    // a comment after the value is not part of it, and a job added beside the ubuntu one is judged on its own
    {
        const f = try check(a, try mutate(a, r.wf, "runs-on: ubuntu-latest", "runs-on: ubuntu-latest # the runner"), r.ds, r.cb, r.sb);
        for (f.items) |m| try t.expect(std.mem.indexOf(u8, m, "a pull request runs on linux x86_64") == null);
    }
    try expectFinding(a, r, try mutate(a, r.wf, "  build:\n", "  mac:\n    runs-on: macos-15\n    steps:\n      - run: true\n  build:\n"), "`macos-15`");
    try expectFinding(a, r, try mutate(a, r.wf, "  build:\n", "  arm:\n    runs-on: ubuntu-24.04-arm\n    steps:\n      - run: true\n  build:\n"), "`ubuntu-24.04-arm`");
    // the aarch64 host job, which used to be a job of this workflow, is refused here
    try expectFinding(a, r, try mutate(a, r.wf, "\n  build:\n", try std.mem.concat(a, u8, &.{ "\n", fixture_arm_wf["jobs:\n".len..], "  build:\n" })), "`ubuntu-24.04-arm`");
}

test "the real workflow has no findings" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try real(a);
    const f = try check(a, r.wf, r.ds, r.cb, r.sb);
    for (f.items) |m| std.debug.print("finding: {s}\n", .{m});
    try t.expectEqual(@as(usize, 0), f.items.len);
}

test "an action pinned by tag, by branch or by a short sha is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const sha = "3d3c42e5aac5ba805825da76410c181273ba90b1";
    try expectFinding(a, r, try mutate(a, r.wf, "actions/checkout@" ++ sha, "actions/checkout@v7"), "not pinned");
    try expectFinding(a, r, try mutate(a, r.wf, "actions/checkout@" ++ sha, "actions/checkout@main"), "not pinned");
    try expectFinding(a, r, try mutate(a, r.wf, "actions/checkout@" ++ sha, "actions/checkout@3d3c42e"), "not pinned");
    try expectFinding(a, r, try mutate(a, r.wf, "actions/checkout@" ++ sha, "actions/checkout"), "not pinned");
    // a 40-character value that is not hex
    try expectFinding(a, r, try mutate(a, r.wf, "actions/checkout@" ++ sha, "actions/checkout@" ++ "z" ** 40), "not pinned");
}

test "a workflow with no uses lines is found, not passed" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, r, "name: x\n", "no `uses:`");
}

test "a broader token, a fork-code trigger or a secret is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, r, try mutate(a, r.wf, "  contents: read", "  contents: write"), "permissions");
    try expectFinding(a, r, try mutate(a, r.wf, "  contents: read", "  contents: read\n  packages: write"), "write");
    try expectFinding(a, r, try mutate(a, r.wf, "permissions:\n  contents: read\n", ""), "permissions");
    try expectFinding(a, r, try mutate(a, r.wf, "  pull_request:", "  pull_request_target:"), "pull_request_target");
    try expectFinding(a, r, try mutate(a, r.wf, "persist-credentials: false", "token: ${{ secrets.X }}"), "secret");
    // defect: this workflow declares an environment, the release one or another
    try expectFinding(a, r, try mutate(a, r.wf, "runs-on: ubuntu-latest", "runs-on: ubuntu-latest\n    environment: release"), "declares an `environment:`");
    try expectFinding(a, r, try mutate(a, r.wf, "runs-on: ubuntu-latest", "runs-on: ubuntu-latest\n    environment: prod"), "declares an `environment:`");
}

test "a missing trigger or runner is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, r, try mutate(a, r.wf, "  pull_request:\n", ""), "pull_request");
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", ""), "workflow_call");
    try expectFinding(a, r, try mutate(a, r.wf, "  merge_group:\n", ""), "`on: merge_group` is missing");
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  push:\n    branches: [main]\n"), "`on: push` is present");
    try expectFinding(a, r, try mutate(a, r.wf, "runs-on: ubuntu-latest", "runs-on: self-hosted"), "ubuntu-latest");
}

test "a trigger spelled in flow or scalar style is refused, whichever trigger it names" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const on_block = "on:\n  pull_request:\n  workflow_call:\n";
    // the whole `on:` in one line
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "on: push\n"), "flow or scalar");
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "on: [push, pull_request, workflow_call]\n"), "flow or scalar");
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "on: {pull_request: {}, workflow_call: {}, push: {branches: [main]}}\n"), "flow or scalar");
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "\"on\": [push, pull_request]\n"), "flow or scalar");
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "on: [pull_request, workflow_call] # not a block\n"), "flow or scalar");
    // one trigger with its value on its own line
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  push: {branches: [main]}\n"), "same line");
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  workflow_dispatch: {}\n"), "same line");
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  schedule: [{cron: '0 3 * * *'}]\n"), "same line");
    try expectFinding(a, r, try mutate(a, r.wf, "  pull_request:\n", "  pull_request: {branches: [main]}\n"), "same line");
    // a flow value on the line below its trigger, a list under `on:`, and a trigger indented four spaces
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  push:\n    {branches: [main]}\n"), "flow-style value");
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "on:\n  - push\n  - pull_request\n"), "not a `trigger:` key");
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "on:\n    pull_request:\n    workflow_call:\n    push:\n"), "indented two spaces");
    // a flow sequence on the line below its trigger
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  push:\n    [main]\n"), "flow-style value");
    // a `#` with no blank before it is part of the value, not a comment
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  push: main#branch\n"), "same line");
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "on: push#not-a-comment\n"), "flow or scalar");
    // a quoted trigger key, and blanks before a colon
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  \"push\":\n"), "quoted");
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  push :\n"), "blanks before its colon");
    try expectFinding(a, r, try mutate(a, r.wf, on_block, "on :\n  pull_request:\n  workflow_call:\n  push:\n"), "blanks before its colon");
    // block style with settings below a trigger, and a comment after a key, stay accepted
    const ok = try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call: # the release's gate\n    inputs:\n      x:\n        type: string\n");
    const f = try check(a, ok, r.ds, r.cb, r.sb);
    for (f.items) |m| try t.expect(std.mem.indexOf(u8, m, "`on:`") == null and std.mem.indexOf(u8, m, "same line") == null);
    try t.expect(triggerStyleProblem(r.wf) == null);
}

test "a pull-request check that runs more than build and unit tests is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    // the other triggers
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  workflow_dispatch:\n"), "`workflow_dispatch` triggers");
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  schedule:\n    - cron: '0 3 * * *'\n"), "`schedule` triggers");
    try expectFinding(a, r, try mutate(a, r.wf, "  workflow_call:\n", "  workflow_call:\n  workflow_run:\n    workflows: [release]\n"), "`workflow_run` triggers");
    // a later tier among the pull-request checks
    try expectFinding(a, r, try mutate(a, r.wf, "    steps:\n", "    steps:\n      - uses: ./.github/workflows/beta.yml\n"), "name `./.github/workflows/beta.yml`");
    try expectFinding(a, r, try mutate(a, r.wf, "      - name: Stop buck2\n", "      - name: Beta\n        run: ./buck2 build -c buildrules_re.mode=remote //tools/stage:stage\n      - name: Stop buck2\n"), "name `tools/stage`");
    try expectFinding(a, r, try mutate(a, r.wf, "      - name: Stop buck2\n", "      - name: Sign\n        run: tool/release sign --dist dist --dry false\n      - name: Stop buck2\n"), "name `tool/release`");
    try expectFinding(a, r, try mutate(a, r.wf, "    runs-on: ubuntu-latest\n", "    runs-on: ubuntu-latest\n    permissions:\n      id-token: write\n"), "`id-token` is named outside the permissions of a job that joins the farm");
    // a comment that names a later tier is not a job that runs it
    const noted = try mutate(a, r.wf, "    steps:\n", "    # the beta (tool/stage) runs in release.yml\n    steps:\n");
    const f = try check(a, noted, r.ds, r.cb, r.sb);
    for (f.items) |m| try t.expect(std.mem.indexOf(u8, m, "pull-request checks name") == null);
}

test "a build in local mode or an endpoint is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const need = "does not pass `-c buildrules_re.mode=remote`";
    // the shape of every run before the farm: the build in local mode, on the runner
    try expectFinding(a, r, try mutateLast(a, r.wf, "-c buildrules_re.mode=remote", "-c buildrules_re.mode=local"), need);
    // every command in local mode, as ci.yml was: refused, and the analyses of local mode still accepted
    {
        const f = try check(a, try std.mem.replaceOwned(u8, a, r.wf, "-c buildrules_re.mode=remote", "-c buildrules_re.mode=local"), r.ds, r.cb, r.sb);
        try expectIn(f, need);
        for (f.items) |m| {
            for (local_analyses) |cmd| try t.expect(std.mem.indexOf(u8, m, cmd) == null);
        }
    }
    // an endpoint, or the remote cache turned off
    for ([_][]const u8{ "engine_address", "cas_address", "action_cache_address" }) |key| {
        try expectFinding(a, r, try mutate(a, r.wf, "--console simple", try std.fmt.allocPrint(a, "--console simple -c buck2_re_client.{s}=x", .{key})), key);
    }
    try expectFinding(a, r, try mutate(a, r.wf, "--console simple", "--console simple --no-remote-cache"), "--no-remote-cache");
    // the worker property set's key anywhere but in the guard of the farm steps, in a command or in a comment
    const prop = "the workflow mentions `linux_x86_64_properties`";
    try expectFinding(a, r, try mutate(a, r.wf, "--console simple", "--console simple -c buildrules_re.linux_x86_64_properties=x"), prop);
    try expectFinding(a, r, try withStep(a, r.wf, "      # linux_x86_64_properties\n"), prop);
}

test "a run that does not read its change, select its targets from it, or build what it selected is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const change = "the workflow does not write the files of its change";
    const select = "the workflow does not select the targets it builds";
    const build = "the workflow does not build the targets it selected";
    // the change with renames folded (the old path of a renamed file is not named), with a path that is not plain ASCII quoted (no file has that
    // name), or read against another base than the merge commit's first parent
    try expectFinding(a, r, try mutate(a, r.wf, "git -c core.quotePath=false diff --no-renames --name-only", "git -c core.quotePath=false diff --name-only"), change);
    try expectFinding(a, r, try mutate(a, r.wf, "git -c core.quotePath=false diff", "git diff"), change);
    try expectFinding(a, r, try mutate(a, r.wf, "HEAD^1 HEAD >", "origin/main HEAD >"), change);
    // the selection without the event (every run would be read as a pull request's, or none), from another file, or only echoed
    try expectFinding(a, r, try mutate(a, r.wf, " --event \"$GITHUB_EVENT_NAME\"", ""), select);
    try expectFinding(a, r, try mutate(a, r.wf, "@\"$RUNNER_TEMP/changed.txt\" --event", "@ci/pr_targets.args --event"), select);
    try expectFinding(a, r, try mutate(a, r.wf, "run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @\"$RUNNER_TEMP", "run: echo ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @\"$RUNNER_TEMP"), select);
    // the build of the whole set whatever the selection says, of another file, or one that skips a selected target that is incompatible (a change
    // that makes a target incompatible would pass, where the build of //ci:all fails)
    try expectFinding(a, r, try mutate(a, r.wf, "            @\"$RUNNER_TEMP/targets.txt\"\n", "            //ci:all\n"), build);
    try expectFinding(a, r, try mutateLast(a, r.wf, "@\"$RUNNER_TEMP/targets.txt\"\n", "@\"$RUNNER_TEMP/changed.txt\"\n"), build);
    try expectFinding(a, r, try mutate(a, r.wf, "            @\"$RUNNER_TEMP/targets.txt\"\n", "            --skip-incompatible-targets @\"$RUNNER_TEMP/targets.txt\"\n"), build);
    // the build before the selection, and the selection before the files of the change: each reads a file not written yet
    const select_step = "      - name: The targets this run builds and tests\n        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @\"$RUNNER_TEMP/changed.txt\" --event \"$GITHUB_EVENT_NAME\" --shard \"$SHARD\" > \"$RUNNER_TEMP/targets.txt\"\n";
    const change_step = "      - name: The files of the change\n        run: git -c core.quotePath=false diff --no-renames --name-only HEAD^1 HEAD > \"$RUNNER_TEMP/changed.txt\"\n";
    // (after the build, at the end of the shard job: its `Stop buck2` is the fixture's last)
    const late_select = try mutateLast(a, try mutate(a, r.wf, select_step, ""), "      - name: Stop buck2\n", select_step ++ "      - name: Stop buck2\n");
    try expectFinding(a, r, late_select, "does not build the targets it selected after it does select the targets it builds");
    const late_change = try mutate(a, try mutate(a, r.wf, change_step, ""), select_step, select_step ++ change_step);
    try expectFinding(a, r, late_change, "does not select the targets it builds after it does write the files of its change");
    // the build at buck2's default of one action per CPU (no job count), the job count never written, or written after the build reads it
    try expectFinding(a, r, try mutate(a, r.wf, "            @\"$RUNNER_TEMP/jobs.args\" \\\n", ""), build);
    const plan_step = "      - name: The runner's limits and the build's job count\n        run: ./buck2 run --console simple -c buildrules_re.mode=remote //ci:runner_limits -- plan --per-job-mib 4096 --out \"$RUNNER_TEMP/jobs.args\"\n";
    try expectFinding(a, r, try mutate(a, r.wf, plan_step, ""), "the workflow does not write the job count the runner's memory holds");
    const late_plan = try mutateLast(a, try mutate(a, r.wf, plan_step, ""), "      - name: Stop buck2\n", plan_step ++ "      - name: Stop buck2\n");
    try expectFinding(a, r, late_plan, "does not write the files of its change after it does write the job count the runner's memory holds");
    // the report of the runner dropped, run only when the build passed (no `if: always()`, so a lost-memory run says nothing), or before the build
    const report = "      - name: The runner's peak memory and disk\n" ++ report_step;
    const no_report = "the `shard` job does not report the runner's peak memory and disk after its build";
    try expectFinding(a, r, try mutate(a, r.wf, report, ""), no_report);
    try expectFinding(a, r, try mutate(a, r.wf, report, "      - name: The runner's peak memory and disk\n        run: ./buck2 run --console simple -c buildrules_re.mode=remote //ci:runner_limits -- report\n"), no_report);
    try expectFinding(a, r, try mutate(a, try mutate(a, r.wf, report, ""), "      - name: Build and test\n", report ++ "      - name: Build and test\n"), "reports the runner's peak memory and disk before its build");
    // each finding is its own: the fixture's other parts stay green
    const f = try check(a, try mutate(a, r.wf, "git -c core.quotePath=false diff --no-renames", "git -c core.quotePath=false diff"), r.ds, r.cb, r.sb);
    try t.expectEqual(@as(usize, 1), f.items.len);
}

test "the mode flag must be on the build command, and no other mode may appear" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const flag = " -c buildrules_re.mode=remote \\\n";
    // the flag moves from the build command to an echo line: the old substring check passed this
    const moved = try mutateLast(a, r.wf, "./buck2 build --console simple" ++ flag, "echo -c buildrules_re.mode=remote\n          ./buck2 build --console simple \\\n");
    try expectFinding(a, r, moved, "does not pass `-c buildrules_re.mode=remote`");
    try expectFinding(a, r, moved, "appears outside a `./buck2` command that loads the graph");
    // a later build in local mode, after the remote one: the old check passed the like of this too
    const later = try withStep(a, r.wf, "      - run: ./buck2 build -c buildrules_re.mode=local //x:y\n");
    try expectFinding(a, r, later, "something other than `remote`");
    try expectFinding(a, r, later, "does not pass `-c buildrules_re.mode=remote`");
    // the other value on its own line, in the same command, or in a comment
    try expectFinding(a, r, try mutateLast(a, r.wf, " -c buildrules_re.mode=remote \\\n", " -c buildrules_re.mode=remote -c buildrules_re.mode=local \\\n"), "something other than `remote`");
    try expectFinding(a, r, try withStep(a, r.wf, "# -c buildrules_re.mode=local\n"), "something other than `remote`");
    try expectFinding(a, r, try mutateLast(a, r.wf, "buildrules_re.mode=remote \\\n", "buildrules_re.mode=remotex \\\n"), "does not pass");
    // the flag dropped altogether; and a workflow with no build command
    try expectFinding(a, r, try mutateLast(a, r.wf, flag, " \\\n"), "does not pass");
    try expectFinding(a, r, "name: x\nuses: a/b@" ++ "0" ** 40 ++ "\n", "no `./buck2 build` command");
    // the flag in a comment above the build does not count
    try expectFinding(a, r, try mutateLast(a, r.wf, flag, " \\\n          # -c buildrules_re.mode=remote\n"), "does not pass");
}

test "every buck2 command that loads the graph must run in remote mode" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const need = "does not pass `-c buildrules_re.mode=remote`";
    // the shape of the first public CI run: the completeness bxl without the flag (its platforms failed to analyse), the build with it
    const old = try mutate(a, r.wf, "./buck2 bxl -c buildrules_re.mode=remote //ci:completeness", "./buck2 bxl //ci:completeness");
    try expectFinding(a, r, old, need);
    // every other graph-loading command is held to the same
    const cmds = [_][]const u8{ "audit providers //ci:all", "cquery //ci:all", "uquery //ci:all", "aquery //ci:all", "test //ci:all", "targets //...", "run //x:y" };
    for (cmds) |c| {
        const extra = try std.fmt.allocPrint(a, "      - run: ./buck2 {s}\n", .{c});
        try expectFinding(a, r, try withStep(a, r.wf, extra), need);
        // and with the flag it is green
        const ok = try std.fmt.allocPrint(a, "      - run: ./buck2 {s} -c buildrules_re.mode=remote\n", .{c});
        const f = try check(a, try withStep(a, r.wf, ok), r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 0), f.items.len);
    }
    // a global flag before the subcommand does not exempt it, nor does a second invocation on the same line
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: ./buck2 --console simple bxl //x:y\n"), need);
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: ./buck2 build -c buildrules_re.mode=remote //x:y && ./buck2 bxl //x:y\n"), need);
    // the flag on one command does not cover the next
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: ./buck2 build -c buildrules_re.mode=remote //x:y && ./buck2 audit providers //x:y\n"), need);
    // the commands that load no graph need no mode (the real workflow has both)
    try t.expect(std.mem.indexOf(u8, r.wf, "./buck2 kill") != null and std.mem.indexOf(u8, r.wf, "./buck2 --version") != null);
    // another value is refused on any of them
    try expectFinding(a, r, try mutate(a, r.wf, "bxl -c buildrules_re.mode=remote", "bxl -c buildrules_re.mode=local"), "something other than `remote`");
    try expectFinding(a, r, try mutate(a, r.wf, "bxl -c buildrules_re.mode=remote", "bxl -c buildrules_re.mode=local"), need);
}

test "a buildrules graph check runs its buck2 in remote mode, passed as --buck2-config" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const need = "a `buildrules graph check` runs buck2 without `--buck2-config buildrules_re.mode=remote`";
    const with = struct {
        const step = "      - run: tool/buildrules graph check --buck2 \"$GITHUB_WORKSPACE/tool/buck2\" --cell buildrules{s} --out \"$RUNNER_TEMP/graph\"\n";
        fn wf(al: std.mem.Allocator, base: []const u8, flags: []const u8) ![]u8 {
            return std.mem.concat(al, u8, &.{ base, try std.fmt.allocPrint(al, step, .{flags}) });
        }
    };
    // with the flag it is green: the key is counted as on a command that loads the graph, not outside one
    const ok = try check(a, try with.wf(a, r.wf, " --buck2-config buildrules_re.mode=remote"), r.ds, r.cb, r.sb);
    for (ok.items) |m| std.debug.print("finding: {s}\n", .{m});
    try t.expectEqual(@as(usize, 0), ok.items.len);
    // the shape of the release's beta job before the flag: no mode at all (its buck2 failed to load platforms/exec)
    try expectFinding(a, r, try with.wf(a, r.wf, ""), need);
    // another config does not stand for the mode, nor does buck2's own spelling, nor a value glued to another word
    try expectFinding(a, r, try with.wf(a, r.wf, " --buck2-config buildrules_re.linux_arm64_enabled=true"), need);
    try expectFinding(a, r, try with.wf(a, r.wf, " -c buildrules_re.mode=remote"), need);
    try expectFinding(a, r, try with.wf(a, r.wf, " --buck2-config buildrules_re.mode=remotex"), need);
    // another value is refused
    try expectFinding(a, r, try with.wf(a, r.wf, " --buck2-config buildrules_re.mode=local"), "something other than `remote`");
    // the flag after a separator belongs to the next command, not to the graph check
    try expectFinding(a, r, try with.wf(a, r.wf, " && echo --buck2-config buildrules_re.mode=remote"), need);
    // nor does a graph check's flag cover a `./buck2` command beside it
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: tool/buildrules graph check --buck2 b2 --buck2-config buildrules_re.mode=remote --out o && ./buck2 uquery //...\n"), "does not pass `-c buildrules_re.mode=remote`");
    // the buck2 a graph check is given as `./buck2` is its own, not a command that needs `-c`; its mode is counted once
    const lit = try check(a, try withStep(a, r.wf, "      - run: ./buildrules graph check --buck2 ./buck2 --cell buildrules --buck2-config buildrules_re.mode=remote --out o\n"), r.ds, r.cb, r.sb);
    for (lit.items) |m| std.debug.print("finding: {s}\n", .{m});
    try t.expectEqual(@as(usize, 0), lit.items.len);
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: ./buildrules graph check --buck2 ./buck2 --cell buildrules --out o\n"), need);
    // two graph checks in one command are each held to it
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: tool/buildrules graph check --buck2-config buildrules_re.mode=remote --out o && tool/buildrules graph check --out p\n"), need);
}

test "the completeness check must run, both of its parts" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, r, try mutate(a, r.wf, "run: ./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:check", "run: echo ./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:chec"), "completeness");
    // either part dropped, each found by its own command and alone
    for ([_][]const u8{ completeness, completeness_cli }) |cmd| {
        const wf = try mutate(a, r.wf, try std.mem.concat(a, u8, &.{ "        run: ", cmd, "\n" }), "        run: true\n");
        const f = try check(a, wf, r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 2), f.items.len);
        try expectIn(f, try std.fmt.allocPrint(a, "the workflow does not run `{s}`", .{cmd}));
        try expectIn(f, try std.fmt.allocPrint(a, "job does not run `{s}`", .{cmd}));
    }
    // the check with no part (the whole of it, as before it was split), or the other part's in place of one: a part is held nowhere
    try expectFinding(a, r, try mutate(a, r.wf, " -- --part without_cli\n", "\n"), "the workflow does not run `" ++ completeness ++ "`");
    try expectFinding(a, r, try mutate(a, r.wf, " -- --part cli\n", " -- --part without_cli\n"), "the workflow does not run `" ++ completeness_cli ++ "`");
    try expectFinding(a, r, try mutate(a, r.wf, " -- --part cli\n", " -- --part all\n"), "the workflow does not run `" ++ completeness_cli ++ "`");
}

test "every shard of ci/shards.bzl is a job that selects its own labels, and the one check waits for every job" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "one", "two", "rest" }), try shardNames(a, r.sb));
    const matrix = "        shard: [one, two, rest]\n";
    const not_rows = "the matrix of the `shard` job is not the shards of ci/shards.bzl in their order";
    // the matrix without `fail-fast: false`, or with GitHub's default written out: one failed shard would cancel the others
    const no_ff = "does not set `fail-fast: false`";
    try expectFinding(a, r, try mutate(a, r.wf, "      fail-fast: false\n    env:\n", "    env:\n"), no_ff);
    try expectFinding(a, r, try mutate(a, r.wf, "      fail-fast: false\n    env:\n", "      fail-fast: true\n    env:\n"), no_ff);
    // a shard left out of the matrix (its targets would go unbuilt), one the rows do not have, the rows in another order, and no matrix at all
    try expectFinding(a, r, try mutate(a, r.wf, matrix, "        shard: [one, rest]\n"), not_rows);
    try expectFinding(a, r, try mutate(a, r.wf, matrix, "        shard: [one, two, three, rest]\n"), not_rows);
    try expectFinding(a, r, try mutate(a, r.wf, matrix, "        shard: [two, one, rest]\n"), not_rows);
    try expectFinding(a, r, try mutate(a, r.wf, "    strategy:\n      matrix:\n" ++ matrix, ""), not_rows);
    // a row added to ci/shards.bzl that the matrix does not run; rows the parser cannot find are a finding, not an empty list that passes
    try expectFinding(a, .{ .wf = r.wf, .ds = r.ds, .cb = r.cb, .sb = try mutate(a, r.sb, "    (\"rest\", []),\n", "    (\"three\", [\"three\"]),\n    (\"rest\", []),\n") }, r.wf, not_rows);
    try expectFinding(a, .{ .wf = r.wf, .ds = r.ds, .cb = r.cb, .sb = try mutate(a, r.sb, "SHARDS = [", "ROWS = [") }, r.wf, "declares no shard");
    // the rows after other text are read as well as at the top of the file
    try t.expectEqualDeep(@as([]const []const u8, &.{ "one", "two", "rest" }), try shardNames(a, try std.mem.concat(a, u8, &.{ "\"\"\"doc\"\"\"\n\n", r.sb })));
    // the shard not passed to the selection: every job would select the same labels, or none
    try expectFinding(a, r, try mutate(a, r.wf, "    env:\n      SHARD: ${{ matrix.shard }}\n", ""), "does not pass its shard to the selection");
    try expectFinding(a, r, try mutate(a, r.wf, " --shard \"$SHARD\"", ""), "the workflow does not select the targets it builds");
    // the selection or the build in another job than the one with the matrix: it would run once, for no shard
    try expectFinding(a, r, try mutate(a, r.wf, "  shard:\n", "  shards:\n"), "the `shard` job is missing");
    const build_step = "      - name: Build and test\n        run: |\n          ./buck2 build --console simple -c buildrules_re.mode=remote \\\n            @\"$RUNNER_TEMP/jobs.args\" \\\n            @\"$RUNNER_TEMP/targets.txt\"\n";
    const moved_build = try mutate(a, try mutate(a, r.wf, build_step, ""), "      - name: The completeness check passed\n", build_step ++ "      - name: The completeness check passed\n");
    try expectFinding(a, r, moved_build, "the `shard` job does not build the targets it selected: another job does");
    // the completeness check moved into the shard job, which runs it once per shard and gives the check no job of its own
    const comp_step = "      - name: Every target of the tree is covered\n        run: ./buck2 bxl -c buildrules_re.mode=remote //ci:completeness.bxl:check -- --part without_cli\n";
    try expectFinding(a, r, try mutateLast(a, try mutate(a, r.wf, comp_step, ""), "      - name: Stop buck2\n", comp_step ++ "      - name: Stop buck2\n"), "the `completeness` job does not run");
    try expectFinding(a, r, try mutate(a, r.wf, "  completeness:\n", "  covered:\n"), "the `completeness` job is missing");
    // the part `cli` moved into the completeness job, which would wait for the command line again, and the job of the command line renamed
    const cli_step = "      - name: The known defects that build the command line\n        run: " ++ completeness_cli ++ "\n";
    try expectFinding(a, r, try mutate(a, try mutate(a, r.wf, cli_step, ""), comp_step, comp_step ++ cli_step), "the `cli_checks` job does not run `" ++ completeness_cli ++ "`");
    try expectFinding(a, r, try mutate(a, r.wf, "  cli_checks:\n", "  command_line:\n"), "the `cli_checks` job is missing");
    // the check that waits: without one of the jobs, skipped when one failed (a skipped check passes), or green whatever a job ended with
    const needs = "    needs: [completeness, cli_checks, shard]\n";
    const not_all = "does not wait for the completeness check, the checks of the command line and every shard";
    try expectFinding(a, r, try mutate(a, r.wf, needs, "    needs: [shard]\n"), not_all);
    try expectFinding(a, r, try mutate(a, r.wf, needs, "    needs: [completeness, shard]\n"), not_all);
    try expectFinding(a, r, try mutate(a, r.wf, needs, "    needs: [cli_checks, shard]\n"), not_all);
    try expectFinding(a, r, try mutate(a, r.wf, needs ++ "    if: always()\n", needs), "`if: always()`");
    try expectFinding(a, r, try mutate(a, r.wf, needs ++ "    if: always()\n", needs ++ "    if: success()\n"), "`if: always()`");
    try expectFinding(a, r, try mutateLast(a, r.wf, "        run: test \"$RESULT\" = success\n", "        run: true\n"), "is not red unless the `shard` job is green");
    try expectFinding(a, r, try mutate(a, r.wf, "RESULT: ${{ needs.completeness.result }}", "RESULT: ${{ needs.shard.result }}"), "is not red unless the `completeness` job is green");
    try expectFinding(a, r, try mutate(a, r.wf, "RESULT: ${{ needs.cli_checks.result }}", "RESULT: ${{ needs.shard.result }}"), "is not red unless the `cli_checks` job is green");
    try expectFinding(a, r, try mutate(a, r.wf, "  build:\n", "  gate:\n"), "the `build` job is missing");
    // a combination added or dropped, or a selection or build step a shard can skip, and the matrix written in another job instead
    try expectFinding(a, r, try mutate(a, r.wf, matrix, matrix ++ "        exclude:\n          - shard: two\n"), "has `exclude`");
    try expectFinding(a, r, try mutate(a, r.wf, matrix, matrix ++ "        include:\n          - shard: three\n"), "has `include`");
    try expectFinding(a, r, try mutate(a, r.wf, "      - name: Build and test\n", "      - name: Build and test\n        if: matrix.shard != 'two'\n"), "the step of the `shard` job that does build the targets it selected has an `if:`");
    try expectFinding(a, r, try mutate(a, r.wf, "      - name: The targets this run builds and tests\n", "      - name: The targets this run builds and tests\n        if: false\n"), "the step of the `shard` job that does select the targets it builds has an `if:`");
    const moved_matrix = try mutate(a, try mutate(a, r.wf, "    strategy:\n      matrix:\n" ++ matrix, ""), "  completeness:\n    runs-on: ubuntu-latest\n", "  completeness:\n    runs-on: ubuntu-latest\n    strategy:\n      matrix:\n" ++ matrix);
    try expectFinding(a, r, moved_matrix, not_rows);
    // each finding is its own: a shard left out is the one finding
    const f = try check(a, try mutate(a, r.wf, matrix, "        shard: [one, rest]\n"), r.ds, r.cb, r.sb);
    try t.expectEqual(@as(usize, 1), f.items.len);
}

test "the selection must run on each change it knows the answer to, through the arguments the build's selection gets" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const missing = "the workflow does not run the selection on a change it knows the answer to";
    // each run dropped, one at a time: exactly that one is found
    for (selection_runs) |want| {
        const wf = try mutate(a, r.wf, try std.mem.concat(a, u8, &.{ "      - run: ", want, "\n" }), "");
        const got = try check(a, wf, r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 1), got.items.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}, `{s}`", .{ missing, want }), got.items[0]);
    }
    // the expectations left off: the run prints labels and checks nothing
    try expectFinding(a, r, try mutate(a, r.wf, "--event pull_request @ci/pr_targets_engine.expect", "--event pull_request"), missing);
    // another event: a push expecting the pull request's answer
    try expectFinding(a, r, try mutate(a, r.wf, "@ci/pr_targets_engine.changed --event merge_group", "@ci/pr_targets_engine.changed --event pull_request"), missing);
    // the shard run without its shard: it checks the whole set's labels against the engine shard's expectations
    try expectFinding(a, r, try mutate(a, r.wf, "--event push --shard engine @ci/pr_targets_shard_engine.expect", "--event push @ci/pr_targets_shard_engine.expect"), missing);
    // the change written out of the argument file of the build's selection
    try expectFinding(a, r, try mutate(a, r.wf, "@ci/pr_targets.args @ci/pr_targets_shared.changed", "-- --changed rules/zig/zig.bzl"), missing);
    // a run only echoed, or after a comment mark
    try expectFinding(a, r, try mutate(a, r.wf, "- run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args --event", "- run: echo ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args --event"), missing);
    try expectFinding(a, r, try mutate(a, r.wf, "- run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event push", "- run: true # ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @ci/pr_targets_engine.changed --event push"), missing);
}

test "the check of which package a black-box test runs must run, in both states" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, r, try mutate(a, r.wf, "//ci:blackbox_candidate.bxl:check -- --state absent", "//ci:blackbox_candidate.bxl:check -- --state given"), "which package a black-box test runs");
    try expectFinding(a, r, try mutate(a, r.wf, "--config-file ci/blackbox_candidate.buckconfig ", ""), "which package a black-box test runs");
}

test "the side-by-side check of each BXL script and its query program must run, each step as written" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const missing = "the workflow does not run the side-by-side check of a BXL script and the program that replaces it";
    // each step dropped, one at a time: exactly that one is found
    for (side_by_side) |want| {
        const wf = try mutate(a, r.wf, try std.mem.concat(a, u8, &.{ "        run: ", want.cmd, "\n" }), "        run: true\n");
        const got = try check(a, wf, r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 1), got.items.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}, `{s}`", .{ missing, want.cmd }), got.items[0]);
    }
    // the comparison without the exclusions it is held to, or without a pair
    try expectFinding(a, r, try mutate(a, r.wf, "side-by-side --exclusions tools/query_checks/exclusions.txt", "side-by-side --exclusions /dev/null"), missing);
    try expectFinding(a, r, try mutate(a, r.wf, " mojo_versions \"$RUNNER_TEMP/mojo_versions.old\" \"$RUNNER_TEMP/mojo_versions.new\"", ""), missing);
    // a program run on the other state's query
    try expectFinding(a, r, try mutate(a, r.wf, "--state given \"$RUNNER_TEMP/blackbox_candidate_given.json\"", "--state given \"$RUNNER_TEMP/blackbox_candidate_absent.json\""), missing);
}

test "the engine-corpus check runs in cli_checks, each step as written: one dropped or moved to another job is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    for (corpus, 0..) |want, k| {
        const line = try std.mem.concat(a, u8, &.{ "        run: ", want, "\n" });
        const dropped = try check(a, try mutate(a, r.wf, line, "        run: true\n"), r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 1), dropped.items.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the workflow does not run the engine-corpus check of this checkout, `{s}`", .{want}), dropped.items[0]);
        const whole = try std.fmt.allocPrint(a, "      - name: Corpus, step {d}\n{s}", .{ k + 1, line });
        const moved = try mutateLast(a, try mutate(a, r.wf, whole, ""), "      - name: Stop buck2\n", try std.mem.concat(a, u8, &.{ whole, "      - name: Stop buck2\n" }));
        const f = try check(a, moved, r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 1), f.items.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "a step of the engine-corpus check runs outside the `cli_checks` job, whose other steps write the files it reads or read the files it writes: `{s}`", .{want}), f.items[0]);
    }
    // the comparison with no page of listed differences: every difference fails, and the page's rows are never held to the code
    try expectFinding(a, r, try mutate(a, r.wf, " --listed docs/corpus-differences.md", ""), "the engine-corpus check");
    // the engine evaluating the packages in another mode than Buck2's uquery: the platforms of local mode are not those it reads
    const mode = " --config buildrules_re.mode=local";
    try expectFinding(a, r, try mutate(a, r.wf, mode, ""), "a `buildrules check-corpus` evaluates the packages without `--config buildrules_re.mode=local`");
    // the mode moved to a command after the corpus check, an echo, is outside every command that loads the graph
    try expectFinding(a, r, try mutate(a, r.wf, mode ++ " --cell-dir", " --cell-dir prelude=x && echo" ++ mode ++ " --cell-dir"), "appears outside a `./buck2` command that loads the graph, a `buildrules graph check` or a `buildrules check-corpus`");
}

test "the engine-corpus check queries Buck2 in local mode before cli_checks joins the farm, builds the prelude on the farm, and compares in the query's mode" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const query = "      - name: Corpus, step 2\n        run: " ++ corpus_query ++ "\n";
    // the query moved after the farm steps of its job, where local mode does not load: found, and found alone
    {
        const after = "      - name: The pinned package, with no candidate\n";
        const f = try check(a, try mutate(a, try mutate(a, r.wf, query, ""), after, query ++ after), r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 1), f.items.len);
        try t.expectEqualStrings("the engine-corpus check queries Buck2's targets after its job joins the farm, where local mode does not load: `" ++ corpus_query ++ "`", f.items[0]);
    }
    // the query in remote mode: its targets would hold the farm's worker property set, and the comparison's mode would differ from it; it is not
    // the corpus query, and it runs on the farm before its job joins it
    {
        const f = try check(a, try mutate(a, r.wf, "./buck2 uquery -c buildrules_re.mode=local --output-all-attributes --json '//...'", "./buck2 uquery -c buildrules_re.mode=remote --output-all-attributes --json '//...'"), r.ds, r.cb, r.sb);
        try expectIn(f, "the workflow does not run the engine-corpus check of this checkout, `" ++ corpus_query ++ "`");
        try expectIn(f, "the job `cli_checks` runs a `./buck2` command before it joins the farm");
    }
    // the prelude built in local mode, on the runner
    try expectFinding(a, r, try mutate(a, r.wf, "-c buildrules_re.mode=remote --out \"$RUNNER_TEMP/buck2-source\"", "-c buildrules_re.mode=local --out \"$RUNNER_TEMP/buck2-source\""), "does not pass `-c buildrules_re.mode=remote`");
    // the comparison in remote mode, other than its query's
    try expectFinding(a, r, try mutate(a, r.wf, "--listed docs/corpus-differences.md --config buildrules_re.mode=local", "--listed docs/corpus-differences.md --config buildrules_re.mode=remote"), "a `buildrules check-corpus` evaluates the packages without `--config buildrules_re.mode=local`");
    // another uquery in local mode, beside the corpus query before the farm, is not the corpus query
    try expectFinding(a, r, try mutate(a, r.wf, query, query ++ "      - run: ./buck2 uquery -c buildrules_re.mode=local --json '//x/...'\n"), "does not pass `-c buildrules_re.mode=remote`");
}

test "each step of a side-by-side check runs in the job whose steps write the files it reads" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const outside = "runs outside the `";
    // every step moved, one at a time, into the shard job (the last job before `build`): exactly that step is found, naming its job
    for (side_by_side) |step| {
        const line = try std.mem.concat(a, u8, &.{ "        run: ", step.cmd, "\n" });
        const at = std.mem.indexOf(u8, r.wf, line) orelse return error.DefectDidNotApply;
        const name_at = std.mem.lastIndexOf(u8, r.wf[0..at], "      - ") orelse return error.DefectDidNotApply;
        const whole = r.wf[name_at .. at + line.len];
        const wf = try mutateLast(a, try mutate(a, r.wf, whole, ""), "      - name: Stop buck2\n", try std.mem.concat(a, u8, &.{ whole, "      - name: Stop buck2\n" }));
        const f = try check(a, wf, r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 1), f.items.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "a step of the side-by-side check runs outside the `{s}` job, whose other steps write the files it reads or read the files it writes: `{s}`", .{ step.job, step.cmd }), f.items[0]);
    }
    // the steps of the black-box candidate, whose outputs the comparison reads, in the completeness job
    const candidate = "      - name: The pinned package, with no candidate\n        run: " ++ blackbox_candidate[0] ++ "\n";
    const moved = try mutate(a, try mutate(a, r.wf, candidate, ""), "      - name: Coverage side by side, step 1\n", candidate ++ "      - name: Coverage side by side, step 1\n");
    try expectFinding(a, r, moved, "a step of the check of which package a black-box test runs " ++ outside ++ "cli_checks` job");
    // with no `cli_checks` job, every step of it is outside its job: those of the side-by-side checks, the black-box candidate and the
    // engine-corpus check
    const gone = try check(a, try mutate(a, r.wf, "  cli_checks:\n", "  command_line:\n"), r.ds, r.cb, r.sb);
    var outside_count: usize = 0;
    for (gone.items) |m| {
        if (std.mem.indexOf(u8, m, outside ++ "cli_checks` job") != null) outside_count += 1;
    }
    var want: usize = blackbox_candidate.len + corpus.len;
    for (side_by_side) |step| {
        if (std.mem.eql(u8, step.job, "cli_checks")) want += 1;
    }
    try t.expectEqual(want, outside_count);
}

test "the command line and the sync patch must be built from a repository that has buildrules as an external cell, at the commit under test" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const missing = "does not build the command line and the sync patch from tests/external_cell";
    const step = "      - name: From an external cell\n" ++ external_cell_step;
    // the step dropped, run at this repository's root, or run in another job
    try expectFinding(a, r, try mutate(a, r.wf, step, ""), missing);
    try expectFinding(a, r, try mutate(a, r.wf, "        working-directory: tests/external_cell\n", ""), missing);
    try expectFinding(a, r, try mutateLast(a, try mutate(a, r.wf, step, ""), "      - name: Stop buck2\n", step ++ "      - name: Stop buck2\n"), missing);
    // one of the two targets left out, the pin of tests/external_cell/.buckconfig (no commit) not replaced, or replaced with another commit's
    for ([_][2][]const u8{
        .{ " buildrules//rules/rust:sync_patch\n", "\n" },
        .{ " buildrules//cli:buildrules ", " " },
        .{ " -c external_cell_buildrules.commit_hash=\"$GITHUB_SHA\"", "" },
        .{ "commit_hash=\"$GITHUB_SHA\"", "commit_hash=\"$GITHUB_BASE_SHA\"" },
        .{ " -c external_cell_buildrules.git_origin=\"file://$GITHUB_WORKSPACE\"", "" },
    }) |m| try expectFinding(a, r, try mutate(a, r.wf, m[0], m[1]), missing);
    // skipped by a condition
    try expectFinding(a, r, try mutate(a, r.wf, "      - name: From an external cell\n", "      - name: From an external cell\n        if: github.ref == 'x'\n"), "that builds from tests/external_cell has an `if:`");
}

test "a selection or a build named only in a comment is not run" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    // the line that names what the build builds is a comment; the command left is the build of nothing
    const target_line = "            @\"$RUNNER_TEMP/targets.txt\"\n";
    try expectFinding(a, r, try mutate(a, r.wf, target_line, "            # @\"$RUNNER_TEMP/targets.txt\"\n"), "the workflow does not build the targets it selected");
    // the selection after a comment mark
    try expectFinding(a, r, try mutate(a, r.wf, "run: ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @\"$RUNNER_TEMP", "run: true # ./buck2 bxl -c buildrules_re.mode=remote //ci:pr_targets.bxl:targets @ci/pr_targets.args @\"$RUNNER_TEMP"), "the workflow does not select the targets it builds");
}

test "mojo may only appear with its reason" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, r, try mutate(a, r.wf, "@\"$RUNNER_TEMP/targets.txt\"\n", "@\"$RUNNER_TEMP/targets.txt\" \\\n            //ci:mojo\n"), "//ci:mojo is built");
    try expectFinding(a, r, try mutate(a, r.wf, "# //ci:mojo is not built", "# //ci:mojo is built"), "comment that says why");
}

test "a buck2 install that drifted from tools/buck2 is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, r, try mutate(a, r.wf, "2026-09-15/buck2-x86_64", "2026-09-16/buck2-x86_64"), "url pinned");
    try expectFinding(a, r, try mutate(a, r.wf, "1268fce33fb6", "0268fce33fb6"), "sha256 pinned");
    // the pin moves and the workflow does not
    try expectFinding(a, .{ .wf = r.wf, .ds = try mutate(a, r.ds, "1268fce33fb6", "9999fce33fb6"), .cb = r.cb, .sb = r.sb }, r.wf, "sha256 pinned");
    try expectFinding(a, .{ .wf = r.wf, .ds = "{}", .cb = r.cb, .sb = r.sb }, r.wf, "blind");
}

test "an aarch64 buck2 install that drifted from tools/buck2 is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fxArm(a);
    try expectArm(a, r, try mutate(a, r.wf, "2026-09-15/buck2-aarch64", "2026-09-16/buck2-aarch64"), "linux-aarch64 url");
    try expectArm(a, r, try mutate(a, r.wf, "e35027a8e3f7", "f35027a8e3f7"), "linux-aarch64 sha256");
    // the pin moves and the workflow does not
    try expectArm(a, .{ .wf = r.wf, .ds = try mutate(a, r.ds, "e35027a8e3f7", "9999fce33fb6"), .cb = r.cb, .sb = r.sb }, r.wf, "linux-aarch64 sha256");
    // the job runs on the wrong machine, or the pin is dropped
    try expectArm(a, r, try mutate(a, r.wf, "runs-on: ubuntu-24.04-arm", "runs-on: ubuntu-24.04"), "ubuntu-24.04-arm");
    try expectArm(a, .{ .wf = r.wf, .ds = try mutate(a, r.ds, "\"linux-aarch64\"", "\"linux-arm\""), .cb = r.cb, .sb = r.sb }, r.wf, "no linux-aarch64");
    // the x86 digest is not read from the aarch64 block, nor the reverse
    const ds = dotslashPlatform(r.ds, "linux-aarch64").?;
    try t.expect(std.mem.startsWith(u8, ds.digest, "e35027a8e3f7"));
    try t.expect(std.mem.startsWith(u8, dotslashLinux(r.ds).?.digest, "1268fce33fb6"));
}

test "the host_arm job must assert the machine, the execution platform and build the aarch64 pins" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fxArm(a);
    const uname = "      - name: The machine is aarch64\n        run: test \"$(uname -m)\" = aarch64\n";
    const grep = " \\\n            | grep --fixed-strings --quiet \"Execution platform: buildrules//platforms:linux_aarch64\"";
    // the machine check
    try expectArm(a, r, try mutate(a, r.wf, uname, ""), "uname -m");
    try expectArm(a, r, try mutate(a, r.wf, "= aarch64\n", "= x86_64\n"), "uname -m");
    try expectArm(a, r, try mutate(a, r.wf, "run: test \"$(uname -m)\" = aarch64", "run: echo ok # test \"$(uname -m)\" = aarch64"), "uname -m");
    // the execution-platform check: dropped, loosened, aimed at another platform or another target, or without the mode
    try expectArm(a, r, try mutate(a, r.wf, grep, ""), "execution platform");
    try expectArm(a, r, try mutate(a, r.wf, " \\\n            | grep --fixed-strings --quiet \"Execution platform: buildrules//platforms:linux_aarch64\"", " \\\n            | grep --quiet \"Execution platform: buildrules//platforms:linux_aarch64\""), "execution platform");
    try expectArm(a, r, try mutate(a, r.wf, "Execution platform: buildrules//platforms:linux_aarch64", "Execution platform: buildrules//platforms:linux_x86_64"), "execution platform");
    try expectArm(a, r, try mutate(a, r.wf, "-c buildrules_re.mode=local //rules/pins:host_downloads \\\n", "-c buildrules_re.mode=local //rules/pins:zig \\\n"), "execution platform");
    try expectArm(a, r, try mutate(a, r.wf, "audit execution-platform-resolution", "audit configurations"), "execution platform");
    // the build: not for the aarch64 target platform, not the downloads, or gone
    try expectArm(a, r, try mutate(a, r.wf, "            --target-platforms buildrules//platforms:linux_aarch64 \\\n", ""), "--target-platforms");
    try expectArm(a, r, try mutate(a, r.wf, "--target-platforms buildrules//platforms:linux_aarch64", "--target-platforms buildrules//platforms:linux_x86_64"), "--target-platforms");
    try expectArm(a, r, try mutate(a, r.wf, "            //rules/pins:host_downloads\n", "            //rules/pins:zig\n"), "--target-platforms");
    try expectArm(a, r, try mutate(a, r.wf, "      - name: Download and verify the pins of the aarch64 hosts\n        run: |\n          ./buck2 build --console simple -c buildrules_re.mode=local \\\n            --target-platforms buildrules//platforms:linux_aarch64 \\\n            //rules/pins:host_downloads\n", ""), "--target-platforms");
    // the job itself, or its steps under another job
    try expectArm(a, r, try mutate(a, r.wf, "\n  host_arm:\n", "\n  host_x:\n"), "`host_arm` job is missing");
    try expectArm(a, r, try mutate(a, r.wf, "      - name: The machine is aarch64\n", "  other:\n    runs-on: ubuntu-latest\n    steps:\n      - name: The machine is aarch64\n"), "uname -m");
}

test "a step that caches buck-out is found, and a cache of something else is not" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const found = "a step caches buck-out";
    const pin = "@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0";
    // the restore-and-save step the shards had, and the restore alone the other jobs had, and a save alone
    for ([_][]const u8{ "actions/cache", "actions/cache/restore", "actions/cache/save" }) |action| {
        const step = try std.fmt.allocPrint(a, "      - name: The buck2 output cache\n        uses: {s}{s}\n        with:\n          path: buck-out\n          key: buck-out-${{{{ runner.os }}}}-${{{{ hashFiles('tools/buck2') }}}}\n", .{ action, pin });
        try expectFinding(a, r, try withStep(a, r.wf, step), found);
    }
    // buck-out among other paths
    try expectFinding(a, r, try withStep(a, r.wf, "      - uses: actions/cache" ++ pin ++ "\n        with:\n          path: |\n            ~/.cache/zig\n            buck-out\n          key: k\n"), found);
    // a cache of something else, and a comment that names buck-out beside a cache of something else, are not a cache of buck-out
    for ([_][]const u8{
        "      - uses: actions/cache" ++ pin ++ "\n        with:\n          path: ~/.cache/zig\n          key: zig-${{ hashFiles('rules/pins/tool_zig.bzl') }}\n",
        "      - uses: actions/cache" ++ pin ++ "\n        # not buck-out\n        with:\n          path: ~/.cache/zig\n          key: k\n",
    }) |step| {
        const f = try check(a, try withStep(a, r.wf, step), r.ds, r.cb, r.sb);
        for (f.items) |m| std.debug.print("unexpected: {s}\n", .{m});
        try t.expectEqual(@as(usize, 0), f.items.len);
    }
}

/// `wf` with the `n`-th occurrence of `from` (from 0) replaced by `to`; fails the test if there is no such occurrence.
fn mutateNth(a: std.mem.Allocator, wf: []const u8, from: []const u8, n: usize, to: []const u8) ![]u8 {
    var at: usize = 0;
    var k: usize = 0;
    while (std.mem.indexOfPos(u8, wf, at, from)) |i| : (k += 1) {
        if (k == n) return std.mem.concat(a, u8, &.{ wf[0..i], to, wf[i + from.len ..] });
        at = i + from.len;
    }
    return error.DefectDidNotApply;
}

test "every job that runs buck2 on the farm joins it first, with the farm's token, and no other job holds that token" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    // the fixture's three jobs that build each hold the farm steps; the farm steps gone from one: that job, and that job alone, is found
    const jobs = [_][]const u8{ "completeness", "cli_checks", "shard" };
    try t.expectEqual(jobs.len, std.mem.count(u8, r.wf, farm_steps));
    for (jobs, 0..) |name, n| {
        const f = try check(a, try mutateNth(a, r.wf, farm_steps, n, ""), r.ds, r.cb, r.sb);
        try t.expectEqual(@as(usize, 1), f.items.len);
        try t.expect(std.mem.startsWith(u8, f.items[0], try std.fmt.allocPrint(a, "the job `{s}` runs buck2 without joining the farm", .{name})));
    }
    // a step of them changed: the job no longer joins the farm as the farm steps say
    const unjoined = "the job `completeness` runs buck2 without joining the farm";
    for ([_][2][]const u8{
        // a fork's pull request not refused, or refused for every event
        .{ "        if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != github.repository\n", "        if: false\n" },
        .{ "        if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != github.repository\n", "" },
        // the action from a branch, at any commit, or with no check of its commit
        .{ "          ref: ${{ vars.FARM_CONNECT_REF }}\n", "          ref: main\n" },
        .{ "        if: steps.farm_action.outputs.commit != vars.FARM_CONNECT_REF\n", "" },
        .{ "&& exit 1\n      - name: Connect to the farm\n", "\n      - name: Connect to the farm\n" },
        // the action given another platform's workers, or an action of the workflow's own
        .{ "${{ vars.FARM_LINUX_X86_64_PROPERTIES }}", "${{ vars.FARM_DARWIN_ARM64_PROPERTIES }}" },
        .{ "        uses: " ++ farm_action ++ "\n", "        uses: ./.github/actions/farm-connect\n" },
        // the property set left under the section buildrules does not read, or the guard dropped or made to pass
        .{ "        run: sed -i 's/^\\[[a-z]*_re\\]$/[buildrules_re]/' \"$HOME/.buckconfig.d/farm.buckconfig\"\n", "        run: true\n" },
        .{ "        run: " ++ farm_guard ++ "\n", "        run: true\n" },
        .{ "; exit 1; }", "; exit 0; }" },
    }) |m| try expectFinding(a, r, try mutate(a, r.wf, m[0], m[1]), unjoined);
    // a build before the job joins the farm: the first build of the completeness job moved above the farm steps
    const first = "      - name: Every target of the tree is covered\n        run: " ++ completeness ++ "\n";
    const fork_step = "      - name: A pull request from a fork has no farm access\n";
    try expectFinding(a, r, try mutate(a, try mutate(a, r.wf, first, ""), fork_step, first ++ fork_step), "the job `completeness` runs a `./buck2` command before it joins the farm");
    // a job added that builds, with no farm steps
    try expectFinding(a, r, try mutate(a, r.wf, "  build:\n", "  extra:\n    runs-on: ubuntu-latest\n    steps:\n      - run: ./buck2 build -c buildrules_re.mode=remote //x:y\n  build:\n"), "the job `extra` runs buck2 without joining the farm");
    // the token dropped from a job that joins the farm
    try expectFinding(a, r, try mutate(a, r.wf, farm_permissions, "    permissions:\n      contents: read\n"), "the job `completeness` joins the farm without exactly `contents: read` and `id-token: write`");
    // the token granted to the job that builds nothing, or to the whole workflow
    const elsewhere = "`id-token` is named outside the permissions of a job that joins the farm";
    try expectFinding(a, r, try mutate(a, r.wf, "    if: always()\n", "    if: always()\n" ++ farm_permissions), elsewhere);
    try expectFinding(a, r, try mutate(a, r.wf, "permissions:\n  contents: read\n\n", "permissions:\n  contents: read\n  id-token: write\n\n"), elsewhere);
    // a write scope beside it is still a broader token
    try expectFinding(a, r, try mutate(a, r.wf, farm_permissions, farm_permissions ++ "      packages: write\n"), "a `: write` permission is granted");
    // the farm-connect action is the one local `uses:` allowed without a commit of its own
    try expectFinding(a, r, try withStep(a, r.wf, "      - uses: ./elsewhere/.github/actions/farm-connect\n"), "not pinned");
}

test "a job whose key the check cannot read is refused by name, not passed unchecked" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const job = "    runs-on: ubuntu-latest\n    steps:\n      - run: ./buck2 build -c buildrules_re.mode=remote //x:y\n  build:\n";
    // a comment after the key, a line ending of CR LF: each a job that builds without the farm steps, found by its key
    for ([_][]const u8{ "  extra: # why\n", "  extra:\r\n" }) |key| {
        const wf = try mutate(a, r.wf, "  build:\n", try std.mem.concat(a, u8, &.{ key, job }));
        const want = try std.fmt.allocPrint(a, "the check cannot read the job `{s}`", .{std.mem.trimRight(u8, key[2..], "\r\n")});
        try expectFinding(a, r, wf, want);
    }
    // a quoted key is read, and the job checked as any other
    try expectFinding(a, r, try mutate(a, r.wf, "  build:\n", "  'extra':\n" ++ job), "the job `'extra'` runs buck2 without joining the farm");
    // a name too long for the check's buffer is refused too
    const long = "  " ++ "x" ** 70 ++ ":\n";
    try expectFinding(a, r, try mutate(a, r.wf, "  build:\n", long ++ job), "the check cannot read the job `" ++ "x" ** 70 ++ ":`");
}

test "local mode is held to the analyses of local mode, in the completeness job before it joins the farm" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const fork_step = "      - name: A pull request from a fork has no farm access\n";
    const before_farm = struct {
        fn wf(al: std.mem.Allocator, base: []const u8, steps: []const u8) ![]u8 {
            return mutate(al, base, fork_step, try std.mem.concat(al, u8, &.{ steps, fork_step }));
        }
    };
    // every analysis of local mode, as written, before the completeness job joins the farm: accepted
    {
        var steps = std.ArrayList(u8).init(a);
        for (local_analyses) |cmd| try steps.appendSlice(try std.mem.concat(a, u8, &.{ "      - run: ", cmd, "\n" }));
        const f = try check(a, try before_farm.wf(a, r.wf, steps.items), r.ds, r.cb, r.sb);
        for (f.items) |m| std.debug.print("unexpected: {s}\n", .{m});
        try t.expectEqual(@as(usize, 0), f.items.len);
    }
    const analysis = "      - name: An analysis of local mode\n        run: " ++ local_analyses[0] ++ "\n";
    // one moved after the job joins the farm, where local mode does not load
    const first = "      - name: Every target of the tree is covered\n";
    try expectFinding(a, r, try mutate(a, try mutate(a, r.wf, analysis, ""), first, analysis ++ first), "an analysis of local mode runs after its job joins the farm");
    // one in another job: one that joined the farm, and one that never does
    const outside = "an analysis of local mode runs outside the `completeness` job";
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: " ++ local_analyses[0] ++ "\n"), outside);
    try expectFinding(a, r, try mutate(a, r.wf, "  build:\n", "  analyses:\n    runs-on: ubuntu-latest\n    steps:\n      - run: " ++ local_analyses[0] ++ "\n  build:\n"), outside);
    // local mode on any other command, before the farm too: another state of the same script, a build, or a build chained to an analysis
    const need = "does not pass `-c buildrules_re.mode=remote`";
    for ([_][]const u8{
        "      - run: ./buck2 bxl -c buildrules_re.mode=local //ci:exec_select.bxl:check -- --state configured\n",
        "      - run: ./buck2 build -c buildrules_re.mode=local //x:y\n",
        "      - run: " ++ local_analyses[0] ++ " && ./buck2 build -c buildrules_re.mode=local //x:y\n",
    }) |step| {
        const f = try check(a, try before_farm.wf(a, r.wf, step), r.ds, r.cb, r.sb);
        try expectIn(f, need);
        try expectIn(f, "something other than `remote`");
    }
}

test "release.yml and beta.yml keep local mode: localMode refuses remote mode and the property set's key" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const base = "jobs:\n  x:\n    steps:\n      - run: ./buck2 build -c buildrules_re.mode=local //x:y\n";
    {
        var f = Findings.init(a);
        try t.expectEqual(@as(usize, 1), try localMode(a, &f, base));
        try t.expectEqual(@as(usize, 0), f.items.len);
    }
    for ([_][2][]const u8{
        .{ base[0 .. base.len - "-c buildrules_re.mode=local //x:y\n".len] ++ "-c buildrules_re.mode=remote //x:y\n", "does not pass `-c buildrules_re.mode=local`" },
        .{ base[0 .. base.len - "-c buildrules_re.mode=local //x:y\n".len] ++ "-c buildrules_re.mode=remote //x:y\n", "something other than `local`" },
        .{ base ++ "      - run: tool/buildrules graph check --buck2-config buildrules_re.mode=remote --out o\n", "without `--buck2-config buildrules_re.mode=local`" },
        .{ base ++ "      # linux_x86_64_properties\n", "the workflow mentions `linux_x86_64_properties`" },
    }) |m| {
        var f = Findings.init(a);
        _ = try localMode(a, &f, m[0]);
        try expectIn(f, m[1]);
    }
}

test "a //ci: target missing from ci/BUCK is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, .{ .wf = r.wf, .ds = r.ds, .cb = "name = \"matrix\"\n", .sb = r.sb }, r.wf, "//ci:all is not declared");
}

test "buck2 run any way but the literal ./buck2 is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const not_literal = "not the literal `./buck2`";
    // each of these ran the graph in remote mode, past the check, before: with the flag and without it
    const slips = [_][]const u8{
        "$BUCK2 bxl //x:y",
        "${BUCK2} bxl //x:y",
        "\"$BUCK2\" bxl //x:y",
        "buck2 bxl //x:y",
        "/usr/local/bin/buck2 bxl //x:y",
        "~/bin/buck2 bxl //x:y",
        "bash -c 'buck2 bxl //x:y'",
        "sh -c \"/opt/buck2 bxl //x:y\"",
        "eval buck2 bxl //x:y",
        "sudo buck2 bxl //x:y",
        "env FOO=1 buck2 bxl //x:y",
        "exec buck2 bxl //x:y",
        "echo hi && buck2 bxl //x:y",
        "echo $(buck2 bxl //x:y)",
        "FOO=1 buck2 bxl //x:y",
        "./buck2 build -c buildrules_re.mode=remote //x:y && buck2 bxl //x:y",
        "buck2 bxl -c buildrules_re.mode=remote //x:y",
    };
    for (slips) |c| {
        const wf = try withStep(a, r.wf, try std.mem.concat(a, u8, &.{ "      - run: ", c, "\n" }));
        try expectFinding(a, r, wf, not_literal);
    }
    // a variable that holds buck2 and is run through the variable
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: B=./buck2; $B bxl //x:y\n"), "variable is set to buck2");
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: export BUCK2=buck2\n"), "variable is set to buck2");
    // what stays allowed: buck2 as an argument or in prose, and the literal form in a wrapper with the flag
    const fine = [_][]const u8{
        "chmod +x buck2",
        "echo installing buck2",
        "echo \"buck2 is ready\"",
        "zstd --decompress buck2.zst -o buck2",
        "bash -c './buck2 build -c buildrules_re.mode=remote //ci:all'",
        "env FOO=1 ./buck2 build -c buildrules_re.mode=remote //ci:all",
    };
    for (fine) |c| {
        const wf = try withStep(a, r.wf, try std.mem.concat(a, u8, &.{ "      - run: ", c, "\n" }));
        const f = try check(a, wf, r.ds, r.cb, r.sb);
        for (f.items) |m| std.debug.print("unexpected: {s}\n", .{m});
        try t.expectEqual(@as(usize, 0), f.items.len);
    }
}

test "kill and --version are exempt only alone, not when more words follow" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const need = "does not pass `-c buildrules_re.mode=remote`";
    for ([_][]const u8{ "kill build //x:y", "kill bxl //x:y", "--version build //x:y", "kill && ./buck2 build //x:y", "kill; ./buck2 test //x:y" }) |c| {
        const wf = try withStep(a, r.wf, try std.mem.concat(a, u8, &.{ "      - run: ./buck2 ", c, "\n" }));
        try expectFinding(a, r, wf, need);
    }
    // alone, with a redirection, or chained to a command that has the flag, they are exempt
    for ([_][]const u8{ "kill", "kill 2>/dev/null", "--version", "kill && ./buck2 build -c buildrules_re.mode=remote //x:y" }) |c| {
        const wf = try withStep(a, r.wf, try std.mem.concat(a, u8, &.{ "      - run: ./buck2 ", c, "\n" }));
        const f = try check(a, wf, r.ds, r.cb, r.sb);
        for (f.items) |m| std.debug.print("unexpected: {s}\n", .{m});
        try t.expectEqual(@as(usize, 0), f.items.len);
    }
    // the flag after a separator belongs to the next command, not to the build before it
    try expectFinding(a, r, try withStep(a, r.wf, "      - run: ./buck2 build //x:y && echo -c buildrules_re.mode=remote\n"), need);
}

test "ci.yml: continue-on-error and an inline vars or github.event expansion in a run line are found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    try expectFinding(a, r, try mutate(a, r.wf, "    runs-on: ubuntu-latest\n", "    runs-on: ubuntu-latest\n    continue-on-error: true\n"), "`continue-on-error` is set to");
    try expectFinding(a, r, try mutate(a, r.wf, "        run: " ++ completeness ++ "\n", "        run: " ++ completeness ++ " ${{ vars.X }}\n"), "expands `vars.` inline");
    try expectFinding(a, r, try mutate(a, r.wf, "          ./buck2 --version\n", "          ./buck2 --version ${{ github.event.pull_request.title }}\n"), "expands `github.event.` inline");
}

test "ci.yml: a package installed from the archive without an exact version is found" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try fx(a);
    const stop = "      - name: Stop buck2\n";
    try expectFinding(a, r, try mutate(a, r.wf, stop, "      - run: sudo apt-get install -y -qq lintian\n" ++ stop), "`lintian` is installed");
    try expectFinding(a, r, try mutate(a, r.wf, stop, "      - run: sudo apt install lintian=2.1 file\n" ++ stop), "`file` is installed");
    try expectFinding(a, r, try mutate(a, r.wf, stop, "      - run: sudo apt-get update -qq && sudo apt-get install -y lintian\n" ++ stop), "`lintian` is installed");
    try expectFinding(a, r, try mutate(a, r.wf, stop, "      - run: |\n          sudo apt-get install -y \\\n            lintian\n" ++ stop), "`lintian` is installed");
    // options before the subcommand do not hide the install
    try expectFinding(a, r, try mutate(a, r.wf, stop, "      - run: sudo apt-get -y install lintian\n" ++ stop), "`lintian` is installed");
    try expectFinding(a, r, try mutate(a, r.wf, stop, "      - run: sudo apt --yes install lintian\n" ++ stop), "`lintian` is installed");
    try expectFinding(a, r, try mutate(a, r.wf, stop, "      - run: sudo apt-get -o Dpkg::Options=x install lintian\n" ++ stop), "`lintian` is installed");
    // an option value is not a package
    {
        const f = try check(a, try mutate(a, r.wf, stop, "      - run: sudo apt-get -o Dpkg::Options=x install -t jammy lintian=2.1\n" ++ stop), r.ds, r.cb, r.sb);
        for (f.items) |m| try t.expect(std.mem.indexOf(u8, m, "installed from the archive") == null);
    }
    // an exact version, an update, and a comment that names the command are not installs of an unpinned package
    for ([_][]const u8{
        "      - run: sudo apt-get install -y -qq lintian=2.122.0ubuntu2.1\n",
        "      - run: sudo apt-get update -qq\n",
        "      # sudo apt-get install lintian\n",
    }) |ok| {
        const f = try check(a, try mutate(a, r.wf, stop, try std.mem.concat(a, u8, &.{ ok, stop })), r.ds, r.cb, r.sb);
        for (f.items) |m| try t.expect(std.mem.indexOf(u8, m, "installed from the archive") == null);
    }
}
