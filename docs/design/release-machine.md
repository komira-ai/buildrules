# Release machines: a graph of actions, defined in buildrules

Status: design. Nothing on this page is built. Section 9 gives the order of work, section 10 the decisions (this design's, and two that the
owner of the project took), and section 11 the questions that the owner must still answer; this design does not answer them.

A release machine is the graph of actions that a repository runs after a change lands: build the release, test it, publish it, deploy it,
open the follow-up changes. Today each repository writes this graph as GitHub workflow files. This design moves the definition of the graph
into BUCK files, as targets of buildrules rules.

The design splits a release machine in two parts, as GitHub splits a workflow file from the Actions service that runs it:

- The definition is data: the actions (each a target, its arguments and its environment values), the `needs` edges between them, the
  triggers and the typed inputs. It is a target of the rule `release_machine`. A build of that target is pure and gives the plan, a JSON
  file named by its digest.
- The runner is any system that reads the plan and runs it. It is a state machine with run state: it starts runs, submits one job per
  action, waits for people, holds locks, counts attempts, gives credentials and keeps records. None of that is in buildrules. A build is a
  pure function: it cannot wait for a person, hold a lock, remember that a publish happened, or try again.

buildrules gives three things: the `release_machine` rule and its plan; the effect rule kinds (`publish`, `deploy`, `propose`,
`live_check` and `sign`) whose targets are the actions that change the world or read it live; and the contract of an effect program, which
keeps a cached build from ever publishing or deploying.

## 1. The end state

### 1.1 What a person writes

One `release_machine` target per machine, in the BUCK file of the release package. A short machine, complete:

```python
load("@buildrules//rules/release:defs.bzl", "action", "land", "output_is", "release_machine")

release_machine(
    name = "release",
    owner = "release",                      # a group name; the runner maps it to people (section 3.9)
    triggers = [land()],
    actions = [
        action("plan", "//release:plan"),                                    # live_check: reads the tags on GitHub
        action("dist", "//release:dist",                                     # build: pure, cached
               args = ["-c", "buildrules.release_version=@plan.number"],
               needs = ["plan"], when = [output_is("plan.released", "true")]),
        action("publish", "//release:github_release",                        # publish: uncached, holds a credential
               args = ["--tag", "@plan.tag", "--dist", "@dist"],
               secrets = ["github-release"], lock = "tag:buildrules",
               needs = ["plan", "dist"]),
    ],
)
```

The target of each action is an ordinary target. Its rule kind says what the action is (section 3.2): `//release:dist` is a build target,
so the action builds it; `//release:github_release` is a target of the effect rule `publish`, so the action runs its program in a job that
holds the credential `github-release`. No action carries a label that says "build" or "run".

The macro `release_machine` and the functions beside it are plain Starlark in `rules/release/defs.bzl`. They use no builtin that Buck2 does
not have (`rule`, `attrs`, `provider`, `ctx.actions.write_json`, `attrs.transition_dep`).

The attributes of `release_machine`:

| attribute | type | what it holds |
|---|---|---|
| `name` | string | the target name |
| `owner` | string | a group name that the runner maps to the people who get the alert of a failed run and who sponsor a proposed change. Never a person's name or address: this tree can be public |
| `triggers` | list of triggers | when a run starts: `land()`, `schedule(cron)`, `manual()`, `after_record(machine, outcome = "passed")`. A machine can list more than one |
| `inputs` | dict of name to input | the typed inputs of a run: `input_string(max_bytes, required = False, default = "")`, `input_bool(default)`, `input_choice(values, default, from_file = None)` (section 3.7) |
| `records` | dict of alias to label of another `release_machine` | machines whose newest passing run this machine reads, as `@record.<alias>.<id>.<name>` |
| `run_number_start` | int, default 1 | the first run number. A machine that replaces a workflow starts above the workflow's last run number, so versions made from the run number keep rising |
| `never_together` | list of pairs of credential names | credentials that no one action may hold together (section 3.6) |
| `actions` | list of `action(...)` and `group(...)` | the graph |

The arguments of `action(id, target, ...)`:

| argument | type | what it holds |
|---|---|---|
| `id` | string, `[a-z][a-z0-9_]*`; not `run`, `input`, `matrix` or `record` | unique in the machine; in a group, unique in the group |
| `target` | label | the target of the action. Its rule kind gives the class (section 3.2) |
| `args` | list of strings | for a build or a test: `-c section.key=value` pairs only. For a run: the program's arguments, after the fixed arguments of its effect rule |
| `env` | dict of string to string | run actions only: plain values for names that the effect rule lists in its `env`, each of which must be on the fixed list of `rules/release/checks.bzl`: mode markers that a platform's own tool reads from its environment, such as the two `HOMEBREW_NO_*` markers repository B sets for `brew` today. Configuration goes in `args` (rule S2) |
| `secrets` | list of credential names | the credentials the job gets as files. For a run action it equals the list its effect rule declares, which may be empty (check C5) |
| `needs` | list of ids | the actions that must end first (GitHub's `jobs.<id>.needs`) |
| `when` | list of conditions | all must be true for the action to run (section 3.7). GitHub calls this `if`; `if` is a Starlark keyword |
| `platform` | a release platform, or a list (a matrix) | `linux-x86_64` (default), `linux-arm64` or `macos-arm64` |
| `matrix` | dict of name to list of strings | fans the action out; each value reaches `args` as `@matrix.<name>` |
| `retry` | `retry(max, delay_s = 0, until = None)` | run actions only; the effect rule must declare `idempotent = True` |
| `lock` | string | a lock name held while the action runs, for example `channel:apt` or `tag:@plan.tag` |
| `approval` | `"person"` or `None` | the runner submits the action only after a person approves it for this run. Run actions only |
| `bind` | dict of `keyed_input` label to a reference | feeds a tree made by another action into a build or a test (section 3.5) |

An action has no `outputs` argument: a run action's outputs are what its effect rule declares, and a build's output is its target's.

`group(id, actions, needs = [], when = [], retry = None)` puts actions in a group. Other actions name the group in `needs`, or name an
action in it as `<group>.<id>`. The `needs` and `when` of a group apply to each of its actions: the group's conditions are added to each member's own, and the
implied `on_success` of section 3.7 is then decided from the member's merged list, so a cleanup member with `on_failure` keeps working. Inside the group, an id (in `needs`, a condition or a reference) names
the group's own member when there is one, and the machine's action otherwise.
A retry of a group runs every action of the group again (the apt read, sign, write chain of section 2.1). A group is how a repository
writes a part once and uses it twice, with parameters, as a GitHub reusable workflow does: the part is a Starlark function that returns
a list of actions, and each call wraps its result in `group`.

### 1.2 What the build gives

`buck2 build //release:release` builds nothing of the release. It analyses the machine, runs the checks of section 3.3, and writes one
file, `plan.json`, with `ctx.actions.write_json` (Buck2 has it today; `rules/rust/rust_analyzer.bzl:106` uses it). The file is the plan.
Its digest, the sha256 of its bytes, is its name in the content store; the runner reads it by that digest.

The plan of the short machine above:

```json
{
  "actions": [
    {"approval": null, "args": ["-c", "buildrules.release_version=@plan.number"], "bind": {}, "class": "build", "env": {},
     "id": "dist", "idempotent": null, "image": null, "kind": null, "lock": null, "matrix": {}, "needs": ["plan"], "network": [],
     "outputs": {}, "platform": ["linux-x86_64"], "retry": null, "secrets": [], "target": "root//release:dist",
     "when": [{"on_success": []}, {"output_is": ["plan.released", "true"]}]},
    {"approval": null, "args": [], "bind": {}, "class": "run", "env": {},
     "id": "plan", "idempotent": true, "image": null, "kind": "live_check", "lock": null, "matrix": {}, "needs": [], "network": ["github"],
     "outputs": {"complete": "value", "number": "value", "previous": "value", "released": "value", "tag": "value"},
     "platform": ["linux-x86_64"], "retry": null, "secrets": [], "target": "root//release:plan",
     "when": [{"on_success": []}]},
    {"approval": null, "args": ["--tag", "@plan.tag", "--dist", "@dist"], "bind": {}, "class": "run", "env": {},
     "id": "publish", "idempotent": true, "image": null, "kind": "publish", "lock": "tag:buildrules", "matrix": {}, "needs": ["dist", "plan"],
     "network": ["github"], "outputs": {"effects": "tree"}, "platform": ["linux-x86_64"], "retry": null, "secrets": ["github-release"],
     "target": "root//release:github_release", "when": [{"on_success": []}]}
  ],
  "groups": {},
  "inputs": {},
  "machine": "root//release:release",
  "never_together": [],
  "owner": "release",
  "records": {},
  "run_number_start": 1,
  "schema": 1,
  "triggers": [{"land": []}]
}
```

The other fields, from the machines of section 2 (keys sorted, as in the file):

```json
{
  "groups": {"apt": {"actions": ["apt.index", "apt.read", "apt.write"], "needs": ["dist", "publish", "tag"],
                     "retry": {"delay_s": 0, "max": 3, "until": {"output_is": ["apt.write.conflict", "false"]}},
                     "when": [{"output_is": ["tag.superseded", "false"]}]}},
  "inputs": {"publish": {"default": "off", "from_file": "release/npm_publish.txt", "type": "choice", "values": ["off", "on"]},
             "reason": {"default": "", "max_bytes": 200, "required": true, "type": "string"},
             "verify": {"default": "false", "type": "bool"}},
  "never_together": [["apt-bucket-read", "apt-signing-key"], ["apt-bucket-write", "apt-signing-key"]],
  "records": {"push": "root//release:pypi"},
  "triggers": [{"after_record": ["root//release:pypi", "passed"]}, {"land": []}, {"manual": []}, {"schedule": ["17 5 * * *"]}]
}
```

and, in an action: `"matrix": {"lang": ["cxx", "mixed", "node", "rust", "zig"]}`, `"retry": {"delay_s": 30, "max": 5, "until": null}`,
`"bind": {"root//release:staged_set": "@stage.staged"}`, `"approval": "person"`.

The format, field by field:

- The file is UTF-8 JSON with no insignificant space (the examples are wrapped for the page). Buck2's `write_json` keeps the order in
  which a dict was built, so the rule builds every dict with its keys in sorted order. Every list whose order means nothing is sorted:
  the actions (by id), `needs`, `secrets`, `network`, `platform`, the values of `matrix` and of an input's `values`, `triggers`, `when`
  (by each condition's bytes), the members of a group, and `never_together` (each pair, then the list). `args` keeps its order. So two
  definitions that mean the same give the same bytes and the same digest.
- `schema` is 1. The format changes additively only (rule B8): a new optional field whose absence keeps the old meaning. A reader ignores
  a field it does not know, but refuses a plan with an output type it does not know (section 3.5). A new guard, something that must stop an action, is added only as a new condition in `when`, and a reader
  treats a condition it does not know as false: it skips the action and records why. So an older runner never runs an action that a
  newer definition meant to hold back. The runner's own policy (its credential table, its approval policy) stays the authority on what an
  action may do.
- `machine`, `target`, the values of `records`, `bind` keys and the label in `after_record` are unconfigured labels. `platform` is the
  list of release platforms the target is configured for (one, or the values of a platform matrix).
- An action of a group has the id `<group>.<id>` in `actions`, in `needs`, in conditions and in references. `groups` lists each group's
  members and its own `needs`, `when` and `retry`; the members' `needs` and `when` already hold the group's.
- `class` is `build`, `test` or `run`; `kind` is the effect rule kind of a run action and `null` otherwise. Both come from the target's
  providers (section 3.2), never from the definition.
- `network`, `image`, `outputs` and `idempotent` of a run action are copied from its effect rule (`EffectInfo`, section 3.4). The
  definition cannot set them, so an action cannot widen what its program may reach.
- A condition is an object with one key, its name, and its arguments as a list of strings. The plan writes out the implied
  `on_success` of section 3.7 wherever it applies. A group's own `when` is written without it.
- An input: `type` (`string`, `bool`, `choice`), `default` (text; a bool is `true` or `false`), and per type `max_bytes`, `required`,
  `values`, `from_file`.
- A text in `args`, `env`, `lock` or `bind` may hold references that the runner replaces when it submits the job:

  | reference | is |
  |---|---|
  | `@run.number` | the run number (section 3.7) |
  | `@run.commit` | the commit of the run's trunk entry |
  | `@run.source` | a read-only checkout of that commit with its history, mounted into the job |
  | `@input.<name>` | the input's value |
  | `@matrix.<name>` | this leg's value |
  | `@<id>` | the default output tree of a build or test action |
  | `@<id>.<name>` | a declared output of a run action, or the file `<name>` at the top of a build action's tree |
  | `@record.<alias>.<id>.<name>` | that output in the newest passing run of the machine `records` names |

  `<id>` may be a group member, `<group>.<id>`: ids hold no `.` of their own, so the last part is the output name exactly when the whole
  is not an action id. A reference runs to the end of the longest run of `[a-z0-9_.]` after the `@`, so `release_version=@plan.number` and `tag:@plan.tag`
  need nothing more; where such characters follow it, it is written in braces, `0.1.@{run.number}.dev`, and ends where the brace ends.
  `@@` is a literal `@`. A reference to an action that fans out (a matrix or several platforms) is a tree with one directory per leg,
  named by the leg's values joined with `-` (`cxx-linux-x86_64`); a value output of such an action cannot be referenced (check C2).

What the plan does not hold: the credential values, the hosts behind a network name, the people behind `owner`, and the run state. Those
are the runner's.

### 1.3 What goes away

In each repository, the release workflow files and the tests that pin their text. Section 6 lists them job by job. What a workflow does
that is not an action (the queue, the freeze, the alert of a red run, the artifact upload and download) becomes the runner's work
(section 6, the second table).

## 2. Four machines

Three release machines of today, written as `release_machine` targets, and one scheduled machine. A target marked "new" does not exist
yet; section 9 says which change makes it. In the two machines of other repositories, labels and config sections are shortened: `repo.`
stands for the repository's own config section. After section 2.1 the `load` lines are left out; every name comes from
`@buildrules//rules/release:defs.bzl`.

### 2.1 This repository's release

Today: `.github/workflows/release.yml`, with the stages that `RELEASING.md` ("The stages") lists. It is already a graph: `plan`,
`build-cli`, `beta`, `gamma`, `blackbox`, `archive`, `attest`, `verify`, `tag`, `publish`, `bump`, `site`, `tap` and nine apt jobs.

```python
load("@buildrules//rules/release:defs.bzl", "action", "group", "land", "output_is", "release_machine", "retry")

_RELEASED = [output_is("plan.released", "true"), output_is("plan.complete", "false")]
_NOT_SUPERSEDED = [output_is("tag.superseded", "false")]
_VERSION = ["-c", "buildrules.release_version=@plan.number"]
_WRITERS = ["apt-bucket-write", "github-release", "release-bot-buildrules", "release-bot-tap", "sigstore-identity"]

def _apt_chain():
    return [
        action("read", "//release:apt_read",                  # live_check (new), the bucket's read role
               secrets = ["apt-bucket-read"]),
        action("index", "//release:apt_sign",                 # sign (new), the signing key and no network
               args = ["--current", "@read.current", "--debs", "@dist"], secrets = ["apt-signing-key"], needs = ["read"]),
        action("write", "//release:apt_write",                # publish (new), the bucket's write role
               args = ["--next", "@index.next", "--debs", "@dist"], secrets = ["apt-bucket-write"],
               lock = "channel:apt", needs = ["index"]),
    ]

release_machine(
    name = "release",
    owner = "release",
    triggers = [land()],
    never_together = [
        ("apt-signing-key", "apt-bucket-read"),
        ("apt-signing-key", "apt-bucket-write"),
    ] + [("farm-client", w) for w in _WRITERS],
    actions = [
        action("gate", "//ci:all"),                                                      # build: a cache hit of the merge gate
        action("plan", "//release:plan", args = ["--root", "@run.source", "--sha", "@run.commit"],
               needs = ["gate"]),                                                        # live_check (new)
        action("dist", "//release:dist", args = _VERSION, needs = ["plan"], when = _RELEASED),       # build (new rule)
        action("beta", "//release:beta_check", args = ["--lang", "@matrix.lang", "--cli", "@dist"],  # live_check (new)
               matrix = {"lang": ["cxx", "mixed", "node", "rust", "zig"]},
               platform = ["linux-x86_64", "linux-arm64", "macos-arm64"],
               secrets = ["farm-client"], needs = ["plan", "dist"], when = _RELEASED),
        action("gamma", "//release:gamma_check", args = ["--cli", "@dist"],                          # live_check (new)
               secrets = ["farm-client"], needs = ["dist", "beta"], when = _RELEASED),
        action("blackbox", "//ci:blackbox_scheduled", args = _VERSION,                               # test (new group target)
               needs = ["plan"], when = _RELEASED),
        action("archive", "//release:archive", args = _VERSION,                                      # build (new rule)
               bind = {"//release:ran_binary": "@beta.ran"},
               needs = ["plan", "dist", "beta", "gamma", "blackbox"], when = _RELEASED),
        action("attest", "//release:attest", args = ["--dist", "@archive"],                         # sign (new)
               secrets = ["sigstore-identity"], needs = ["plan", "archive"], when = _RELEASED),
        action("verify", "//release:verify", args = ["--dist", "@archive", "--bundles", "@attest.bundles"],
               needs = ["plan", "archive", "attest"], when = _RELEASED),                             # live_check (new)
        action("tag", "//release:tag", args = ["--tag", "@plan.tag", "--sha", "@run.commit"],      # publish (new)
               secrets = ["release-bot-buildrules"], lock = "tag:buildrules",
               needs = ["plan", "verify"], when = _RELEASED),
        action("publish", "//release:github_release",                                                # publish (new)
               args = ["--tag", "@tag.tag", "--previous", "@plan.previous", "--dist", "@archive",
                       "--bundles", "@attest.bundles"],
               secrets = ["github-release"], lock = "tag:buildrules",
               needs = ["plan", "archive", "attest", "tag", "verify"], when = _NOT_SUPERSEDED),
        action("site", "//release:site", args = _VERSION, needs = ["plan", "tag"], when = _NOT_SUPERSEDED),  # build (new)
        action("bump", "//release:bump_internal", args = ["--tag", "@tag.tag", "--sha", "@run.commit"],
               needs = ["tag", "publish"], when = _NOT_SUPERSEDED),                                  # propose (new)
        action("tap", "//release:tap", args = ["--version", "@tag.number", "--sums", "@archive"],    # publish (new)
               secrets = ["release-bot-tap"], needs = ["tag", "archive", "publish"], when = _NOT_SUPERSEDED),
        group("apt", _apt_chain(), needs = ["dist", "tag", "publish"], when = _NOT_SUPERSEDED,
              retry = retry(max = 3, until = output_is("write.conflict", "false"))),
    ],
)
```

What each line replaces, and what changes:

- `gate` was a call of `ci.yml`. A run starts only for a commit that landed, and a commit lands only after the merge gate built and tested
  it, so the action is a cache hit. It stays so the graph says what the release stands on.
- `tool` goes away. It built five programs and handed them on as artifacts. Each effect target builds its own program, by key.
- `plan` keeps its program, `tools/release plan`. `--freeze` goes: a freeze is a person's pause of the machine, which the runner holds.
  `--output $GITHUB_OUTPUT` becomes the declared outputs `released`, `complete`, `tag`, `number` and `previous`.
- `dist` is `build-cli`'s three commands (`release package-all`, `release debs`, `release package-docs`) as one build rule. They read
  only the binaries and the version, so they are pure.
- `beta` is `beta.yml`. Its native legs (`stage native` on an arm64 and a macOS runner) become values of the platform matrix. `@beta.ran`
  is a tree with the binary that each leg ran, which `archive` holds the tarballs to, as `release record` does today.
- `blackbox` is the call of `blackbox.yml`: the tests labelled `blackbox-scheduled`, held in one target (new) instead of a query by label.
- `archive` is `git archive`, `release record`, `release tested` and `release sums`, as one build rule.
- `attest` is a `sign` action (section 3.4): today keyless cosign and GitHub's attestation action, with the job's GitHub identity. Without
  GitHub, the identity is an open question (Q2).
- `verify` keeps its second build. Today the `verify` job builds the three binaries again in local mode (`-c buildrules_re.mode=local`)
  on a runner of its own, and `release verify` compares the bytes. In a job of the runner, a build would be a cache hit and prove
  nothing, so the program builds with the remote cache off. That is a choice of this design, and the reproducibility check is the stated
  need for which rule B2 allows that flag.
- `tag` holds the job-level concurrency group `release` today, and the workflow-level group serialises whole runs. Two runs of one
  machine never overlap (section 6), and `lock = "tag:buildrules"` on `tag` and on `publish` holds them across machines too.
- `bump` was a pull request with auto-merge in the internal repository, which the runner is assumed to serve. It becomes a `propose`: the
  program writes the patch, and the runner opens the change; the change passes both gates and a person approves it, as every change
  the runner opens does. If the runner does not serve that repository, `bump` is a `publish` like `tap`.
- `tap` stays a write to the Homebrew tap, a repository the runner does not serve, so it is a `publish` and not a `propose` (section 3.4).
- The nine apt jobs become one group of three with `retry`: today attempts two and three are copies of attempt one (the `-2` and `-3`
  jobs), and `--last` on the third write is the runner's "no attempt left". The signing key and the bucket roles stay in separate
  actions, now held so by `never_together`. "Not configured" (the jobs that end green and write nothing until the owner makes the
  settings, `tools/deploy/apt_publish.zig`, `gate`) becomes a state of the runner's credential table: the action is skipped and the record
  says why.
- `farm-client` is the credential with which a job joins the build farm. `never_together` pairs it with every credential that writes a
  release, so no action holds both: today's rule that no job that writes runs buck2 (`RELEASING.md`, "The stages").

The docs site publish is not in the machine. It stays a held script that the owner runs (`rules/docs/defs.bzl:555`; the script is a dry
run unless given `--go`, `tools/docs/docsite/src/publish_script.zig:24`).

### 2.2 Repository A: a Mojo monorepo that publishes to a mopm registry

Today: a `release` workflow with a `release` job (the guard, the stamp and the build of the release set, as steps), a `mopm-stage` job,
then for each of two registries (`beta`, then `prod`) a two-phase publish of four jobs (stage with `--no-commit`, test with no identity,
commit, abort on failure), then a smoke test, an add test and two jobs that test what each registry serves.

The two-phase publish is a part, written once in `release/machines.bzl`:

```python
def publish_two_phase(registry):
    """Open a group of uploads, test what was uploaded with no identity, commit the group; end the group if anything failed."""
    push = ["mopm-" + registry + "-push"]
    channel = "channel:mopm-" + registry
    return [
        action("open", "//release/ci:mopm_publish_" + registry,           # publish (new wrapper of the pinned mopm)
               args = ["--staged", "@stage.staged", "--no-commit"], secrets = push, lock = channel),
        action("test", "//release:staged_tests",                            # test: the verify and README tests, no identity
               bind = {"//release:staged_set": "@open.staged"}, needs = ["open"]),
        action("commit", "//release/ci:mopm_publish_" + registry,
               args = ["--staged", "@open.staged", "--state", "@open.state"], secrets = push, lock = channel,
               needs = ["open", "test"]),
        action("abort", "//release/ci:mopm_publish_" + registry,
               args = ["--abort", "--state", "@open.state"], secrets = push, lock = channel,
               needs = ["open", "test", "commit"],
               when = [on_failure("open", "test", "commit"), output_present("open.state")]),
        action("served", "//release/ci:served_check",                       # live_check (new wrapper)
               args = ["--stage", registry, "--staged", "@open.staged"],
               needs = ["open", "commit"], retry = retry(max = 5, delay_s = 30)),
    ]
```

The machine:

```python
release_machine(
    name = "release",
    owner = "release",
    run_number_start = 4000,                    # above the workflow's last run number: the beta version 0.1.<n> keeps rising
    triggers = [land(), manual()],
    inputs = {"reason": input_string(max_bytes = 200, required = True)},
    actions = [
        action("has_release", "//release:has_release"),                  # build (new): the file `release` says true when
                                                                         # the tree holds release/artifacts.textproto
        action("stamp", "//release/ci:stamp", args = ["-c", "repo.release_revision=@run.commit"],      # build (new rule)
               needs = ["has_release"], when = [output_is("has_release.release", "true")]),
        action("release_set", "//release:release_set",
               args = ["-c", "repo.package_stamp=@stamp.build_number", "-c", "repo.release_revision=@run.commit"],
               needs = ["stamp"]),                                                                 # build
        action("trees", "//release:mopm_release_artifacts", args = ["-c", "repo_release.mac_tree=true"],
               needs = ["has_release"], when = [output_is("has_release.release", "true")]),      # build
        action("stage", "//release/ci:mopm_stage",                                                 # live_check (new wrapper)
               args = ["--source", "@run.source", "--artifacts", "@trees", "--version", "0.1.@{run.number}"],
               needs = ["trees"]),
        action("plan_check", "//release:staged_matches_plan",                                     # test (new)
               bind = {"//release:staged_set": "@stage.staged"}, needs = ["stage"]),
        action("readme_stage", "//release/readme_e2e/verify:all",                                 # build, as today
               args = ["-c", "repo_release.beta_version=0.1.@{run.number}"],
               bind = {"//release:staged_set": "@stage.staged"}, needs = ["stage"]),
        group("beta", publish_two_phase("beta"),
              needs = ["stage", "release_set", "plan_check", "readme_stage"], when = [trigger_is("land")]),
        group("prod", publish_two_phase("prod"), needs = ["stage", "beta.commit"], when = [trigger_is("land")]),
        action("prod_smoke", "//release/ci:smoke_check", args = ["--staged", "@prod.open.staged"],  # live_check (new)
               needs = ["prod.open", "prod.commit"], retry = retry(max = 5, delay_s = 30), when = [trigger_is("land")]),
        action("prod_add", "//release/ci:add_check", args = ["--staged", "@prod.open.staged"],      # live_check (new)
               needs = ["prod.open", "prod.commit", "prod_smoke"], when = [trigger_is("land")]),
    ],
)
```

The duties of today's workflow, and where each goes:

- The guard (`check_release_ref`) refuses a ref that is not `main`, turns a push of a commit with no `release/artifacts.textproto` into
  "nothing to release", and writes the actor and the reason of a manual run as the first line of the summary. Under a runner, a run reads
  only landed trunk, so the first duty goes; `has_release` holds the second; the runner's record of a manual start (who, which inputs)
  holds the third.
- A manual run is a break-glass run that builds and stages and publishes nothing. `when = [trigger_is("land")]` on every publish holds that.
- The stamp step and the `-c` stamp flags stay as build arguments.
- The beta-version rewrite (`release_beta_version --workspace-root src --version 0.1.<run>`) wrote into the checkout before `mopm stage`.
  No action sees another's disk, so the rewrite moves into the `mopm_stage` wrapper: it copies `@run.source` into its own scratch
  directory, sets each member's version there, then runs the pinned mopm's `stage`. The version comes from `@run.number` and
  `run_number_start`, not from GitHub's run counter. `--compiler` names the Mojo version that the repository pins (today the flag says
  `1.1.0`; the wrapper reads the pin, so the flag cannot drift from it).
- `release/staged_set` was a path in the checkout that the README tests and `release/staged_choice.bzl` read (`-c
  repo_release.staged=stage`). It becomes the `keyed_input` target `//release:staged_set` (section 3.5), which `bind` fills. This is a
  rule change in repository A: `staged_choice.bzl` and the README tests read the `keyed_input` instead of the path.
- `commit` and `abort` take `@open.state`, mopm's `state.json`. It is a secret-bearing output (section 3.5): it stays in the runner's store,
  and the runner mounts it only into an action that holds `mopm-<registry>-push`. `abort` runs when `open`, `test` or `commit` failed or
  was cancelled and `open` wrote a state; today's `hashFiles('…/state.json') != ''`. `open` has no `retry`; a person's "again" of `open`
  runs a new attempt, and the wrapper finds a group that an earlier attempt opened (it names the group with `--run`) and ends it before it
  opens a new one.
- `--dry-run` publish goes. The `open` action proves the same thing with the registry's own answer.
- The `--attempts 5 --delay 30` loops of smoke and served become `retry`.
- Upload and download of artifacts, the farm connection and the farm assertion go: outputs pass by key (section 3.5), and the build of an
  action runs where the runner places it.

The macOS release set (`release-macos`) is not folded into `trees`: it builds the whole darwin set and the Python harness tests, and nothing
waits for it. The owner decided that macOS stays after the merge (section 10): it is a second machine with the same trigger and no
publish, so a red run is an alert and blocks nothing, and the merge gate does not build macOS:

```python
release_machine(
    name = "release_macos",
    owner = "release",
    triggers = [land()],
    actions = [
        action("darwin_libs", "//release:mopm_darwin_libs", platform = "macos-arm64"),
        action("darwin_src_libs", "//release:darwin_src_libs", platform = "macos-arm64"),
        action("harness", "//release:darwin_python_harness", platform = "macos-arm64"),    # new group target
    ],
)
```

The npm and PyPI workflows of repository A are two more machines of the same shape (build, publish under a staging tag or index, test what
the channel serves, promote the same bytes). Their gates are inputs. The committed npm gate, `release/npm_publish.txt` (`publish: on` or
`publish: off`), held to those two lines by `//release:npm_publish_gate_cases`, becomes:

```python
inputs = {"publish": input_choice(["off", "on"], default = "off", from_file = "release/npm_publish.txt")},
# and on each of the publish, smoke, staged-test and promote actions:
when = [input_is("publish", "on")],
```

The daily PyPI promotion is its own machine, with `triggers = [schedule("17 5 * * *"), manual()]` and `records = {"push":
"//release:pypi"}`: its promote action takes `@record.push.testpypi.wheel`, the wheel of the newest passing run of the push machine, as
it now reads the newest cache entry that a passing TestPyPI run saved.

### 2.3 Repository B: a Rust server released to GitHub, a bucket, apt, rpm, Homebrew and a host group

Today: a `release` workflow of sixty jobs (the keys under `jobs:` of its `release.yml`), started by `workflow_run` of three other workflows
(`ci`, `artifacts`, `beta`) or by hand with the inputs `tag`, `commit` and `note`. The repository builds with `cargo xtask`, so the build
actions need the cargo rules of `docs/design/cargo-units.md` first; the labels below assume them.

```python
release_machine(
    name = "release",
    owner = "release",
    triggers = [land(), manual()],
    inputs = {
        "tag": input_string(max_bytes = 32),                 # empty on a land run: the plan picks the next version
        "commit": input_string(max_bytes = 40),
        "note": input_string(max_bytes = 1000),
        "older": input_string(max_bytes = 32),               # a manual run that names an older version rolls the deploy back
        "sets_desired": input_choice(["off", "on"], default = "off", from_file = "release/sets_desired.txt"),
    },
    never_together = [("apt-signing-key", "apt-bucket-write"), ("apt-signing-key", "apt-bucket-read")],
    actions = [
        action("packages", "//release:packages",                                          # build, a platform matrix
               platform = ["linux-x86_64", "linux-arm64", "macos-arm64"]),
        action("plan", "//release:plan",                                                  # live_check: reads tags
               args = ["--commit", "@run.commit", "--tag", "@input.tag", "--note", "@input.note"]),
        action("verify", "//release:verify", bind = {"//release:assets": "@packages"},  # test: sums, binary version, index
               needs = ["packages", "plan"]),
        action("verify_live", "//release:verify_attestations",                           # live_check: Sigstore, attestations
               args = ["--assets", "@packages"], needs = ["packages"]),
        action("beta", "//tests:slow", platform = ["linux-arm64", "macos-arm64"]),        # test: today the `beta` workflow
        action("publish", "//release:github_release",                                     # publish: draft, check, publish
               args = ["--tag", "@plan.tag", "--commit", "@run.commit", "--assets", "@packages"],
               secrets = ["github-release"], lock = "tag:@plan.tag",
               needs = ["packages", "plan", "verify", "verify_live", "beta"]),
        action("formula", "//release:formula", args = ["-c", "repo.version=@plan.tag"],   # build
               needs = ["plan", "packages"]),
        action("testing_upload", "//release:releases_upload", args = ["--tag", "@plan.tag", "--no-latest"],
               secrets = ["releases-bucket-write"], needs = ["plan", "publish"]),         # publish
        group("apt_testing", apt_chain("testing"), needs = ["plan", "packages", "publish"],
              retry = retry(max = 3, until = output_is("write.conflict", "false"))),
        action("check_apt", "//release:check_apt", args = ["--arch", "@matrix.arch", "--version", "@plan.tag"],
               matrix = {"arch": ["amd64", "arm64"]}, needs = ["plan", "apt_testing"]),  # live_check, image by digest
        action("check_brew", "//release:check_brew", args = ["--formula", "@formula"],    # live_check
               platform = "macos-arm64", needs = ["formula"]),
        action("deploy_check", "//release:desired_check",                                 # live_check: the suite lists the
               args = ["--version", "@plan.tag"], needs = ["plan", "apt_testing"],        # .debs with the right digests
               when = [input_is("sets_desired", "on")]),
        action("deploy", "//release:set_desired",                                         # deploy (new wrapper)
               args = ["--version", "@deploy_check.version", "--targets", "@deploy_check.targets"],
               secrets = ["host-manager-desired"], lock = "deploy:all-in-one",
               needs = ["deploy_check", "check_apt"], when = [output_is("deploy_check.set", "true")]),
        action("rollback", "//release:set_desired",                                       # the same deploy target, by hand
               args = ["--version", "@input.older", "--allow-older", "@input.older"],
               secrets = ["host-manager-desired"], lock = "deploy:all-in-one",
               when = [trigger_is("manual"), input_is("sets_desired", "on")]),
        action("promote_latest", "//release:releases_latest", args = ["--tag", "@plan.tag"],
               secrets = ["releases-bucket-write"],
               needs = ["plan", "testing_upload", "check_apt", "check_brew"]),           # publish
        action("tap", "//release:tap", args = ["--formula", "@formula"],                  # publish: a pull request to the tap
               secrets = ["release-bot-tap"], needs = ["formula", "check_brew"]),
        group("apt_stable", apt_promote_chain("stable"), needs = ["plan", "promote_latest"],
              retry = retry(max = 3, until = output_is("write.conflict", "false"))),
    ],
)
```

`apt_chain` and `apt_promote_chain` are parts like `_apt_chain` of section 2.1, in the repository's own `.bzl` file, each with the suite
as a parameter. The lab deploy, its soak timer and the four rpm chains follow the same shapes and are left out of the example. A manual
run that names `older` and only rolls back would also turn the publishes off with `trigger_is("land")`; that is left out too.

What disappears:

- The `workflow_run` start on three workflows and the `plan` walk that looks for a commit with a successful push run of each: a run starts
  on a landing, and `packages`, `verify` and `beta` are actions of the same run.
- `RELEASE_FREEZE`: a person pauses the machine.
- The `channels gate` steps of every job, which end a job green when a setting is missing: the runner's `not_configured` credential state.
- The hand-copied read, index, write sets of every channel (apt testing, rpm testing, apt stable, rpm stable: thirty-six jobs): one
  part per channel, written once, with `retry`.
- `promote-check` (`channels decide` over the results of fifteen jobs): `needs` and the implied `on_success` say the same.
- `red`, which opens an issue on a failed run: the runner's alert (section 6).
- The reusable-workflow call of the host manager's `set-desired.yml`, pinned by commit and given an OIDC audience: the `deploy` effect
  target, whose program is the host manager's own client (new work in that repository). The no-downgrade rule stays inside the program:
  it refuses a version older than the desired one unless given `--allow-older` with that same version, and check C12 lets that flag come
  only from an input of a manual run. The separate manual workflow that sets a desired version by hand becomes the `rollback` action.
- The repository variable that switches deploys on: the committed input file `release/sets_desired.txt`, so the switch is reviewed like
  any other change.

### 2.4 A scheduled machine: the weekly pin update of repository A

Today: `kpin-update.yml`, a cron on Mondays and a manual start with three boolean inputs. It runs `kpin update`, and when a lock changed
it pushes a branch with `GITHUB_TOKEN` and opens a pull request. A pull request opened with that token starts no other workflow, so its
check does not run until someone pushes to the branch (the workflow states this gap in the pull request text).

```python
release_machine(
    name = "pins_weekly",
    owner = "pins",
    triggers = [schedule("23 5 * * 1"), manual()],
    inputs = {
        "verify": input_bool(default = False),
        "cargo_update": input_bool(default = True),
        "real_hosts": input_bool(default = False),
    },
    actions = [
        action("update", "//tools/build/kpin:weekly_update",                      # propose (new): writes the patch
               args = ["--verify", "@input.verify", "--cargo-update", "@input.cargo_update"],
               when = [input_is("real_hosts", "false")]),
        action("real_hosts", "//tools/build/kpin:real_hosts_check",               # live_check (new)
               when = [input_is("real_hosts", "true")]),
    ],
)
```

The `propose` program writes the patch and changes nothing else. kpin's exit code 3 (an alarm) fails the action and nothing is proposed.
The runner opens the change under its own actor, so both gates run, and a newer proposal of the same action replaces the older open one,
as the workflow now closes older `kpin/weekly-*` pull requests.

This repository's own scheduled work is one more small machine, `//ci:daily` (new), with `schedule("23 6 * * *")` and `manual()`: the
test action `//ci:blackbox_scheduled` (new; today `blackbox.yml`'s cron), a test `//ci:lintian` (new; today `lintian.yml`) and a
`live_check` `//ci:advisories` (new; today `advisories.yml`, which edits an issue; the runner's alert replaces the issue). Lintian and the advisory scan move from 05:41 and 05:17 UTC to
06:23 UTC with it. A weekly machine with `schedule("23 6 * * 1")` holds a test of the apt key rotation (new; today `apt-rotation.yml`). The existing targets
`//ci:lintian_check`, `//ci:advisories_check` and `//ci:apt_rotation_check` check the text of those workflow files and go with them.

## 3. How it works

### 3.1 Who does what

| part | where | what it is |
|---|---|---|
| the definition | a `release_machine` target in the tree | data: actions, `needs`, triggers, inputs |
| the plan | `plan.json`, the output of that target | the definition, checked and resolved: each action's class, kind, network names, outputs |
| an action's work | the action's target | a build, a test, or the run of an effect program |
| the effect program | an ordinary program target (for example a `zig_exe`), wrapped by an effect rule | what talks to a registry, a bucket, a host manager or GitHub |
| the run | the runner | run state, triggers, approvals, locks, attempts, credentials, records, alerts |

The runner builds the plan itself, as a job with no credential, at the trunk entry of the run, and reads it by its digest. It checks the
plan again against its own credential table and policy; it does not trust the checks of section 3.3 to have run. A change never runs a
machine that it adds or edits before it lands, because the runner reads definitions only from landed trunk (the "trusted config" rule
of CI systems that build untrusted changes).

A change to a file that declares a `release_machine` or an effect target needs the review of a person who owns releases, beyond the usual
review: such a change can add a publish, a credential name or a `never_together` pair. Each repository marks those files with an
ownership rule on its release packages and on `rules/release/` in this repository; the runner's review rule names the same files.

### 3.2 The class of an action comes from its target

| class | the target | what the runner does | cached |
|---|---|---|---|
| `run` | has `EffectInfo` (an effect rule: `publish`, `deploy`, `propose`, `live_check`, `sign`) | builds the program by key in a job with no credential, then runs it once in another job, with the credentials and the network the rule names | never |
| `test` | has `ExternalRunnerTestInfo` and no `EffectInfo` (a welded test, a `blackbox_test`, a group of tests) | runs the test | by key, when the test is hermetic |
| `build` | anything else | builds the target | by key; a cache hit is a pass |

The rule reads the class from each target's providers (`EffectInfo in dep`, `ExternalRunnerTestInfo in dep`). The class is not a field of
the definition, so there is nothing to get wrong: a plain program (a pinned `mopm`, a `zig_exe` tool) is a build target, and an action
that gives it program arguments or credentials is refused (check C4) with the advice to wrap it in an effect rule.

A test that names hosts or credentials (the `network` and `secrets` attributes that `blackbox_test` is to get, section 9) is not
hermetic: it is never cached, its record is never a pass for another run, no gate needs it, and it runs only as an action of a machine.
Its network names and credential names come from the test target's own attributes and go into the plan's `network` and `secrets`;
the action repeats the credential names, as a run action does (checks C4 and C5). A service that such a test needs (a database, an
S3-compatible store) runs inside the test's job on loopback, from an image pinned by digest.

Each target is configured for the action's platform by one of three attributes of the private rule, one per release platform, each an
`attrs.transition_dep` with a transition to that platform; the macro puts each target in the attributes of its platforms. This is the
shape of `rules/matrix.bzl`, which has such a transition for macOS today; the two Linux ones are new. The engine has transitions
(`engine/config/transition.zig`).

### 3.3 The checks of the plan build

The plan build refuses a definition, before any runner sees it, for each of the reasons below. Each check is a pure function in
`rules/release/checks.bzl` that takes `refuse` (`fail` in the rule), as `rules/blackbox/checks.bzl` does, and each runs during analysis, so
`buck2 build` of the machine target fails with the reason and the action's id.

| | refusal | the check |
|---|---|---|
| C1 | a bad or repeated id | ids match `[a-z][a-z0-9_]*`, are not `run`, `input`, `matrix` or `record`, and are unique in their machine or group |
| C2 | a name that does not exist, or is read too early | each id in `needs` and in a condition, each `@id`, `@<group>.<id>`, `@input.name`, `@matrix.name` and `@record.alias` names something that exists; `@id.name` of a run action names an output its effect rule declares; each `bind` key is a `keyed_input` target; an action that references `@id` has `id` among its needs, directly or through them; a value output of an action that fans out is not referenced. A file name in a build's tree (`@stamp.build_number`) is checked by the runner when it reads it |
| C3 | a cycle | the edges of `needs` and of each id in a condition hold no cycle. Kahn's algorithm in `for` loops bounded by the number of actions, since Starlark has no recursion and no `while` |
| C4 | the wrong class | a build or test action has only `-c section.key=value` in `args` and no `env`, `retry`, `lock` or `approval`; a build has no `secrets`, and a test only those its target declares. A build target given program arguments or credentials is refused with "wrap the program in an effect rule" |
| C5 | an effect target used where only a build is allowed | a run action's `secrets` equal the credentials its effect rule declares (both may be empty), so a reviewer sees every credential in the machine's file. An effect target's `visibility` lists only the machines that name it, as exact target labels; the macro refuses a pattern (`//pkg:`, `//pkg/...`) and an empty list, so no other target can depend on it and run its program in a cached action |
| C6 | a credential an action may not hold | a name in `secrets` that the effect rule does not declare; a name not of the form `[a-z0-9][a-z0-9-]*`, at most 64 bytes; an `env` key that the effect rule does not list, or a listed name that is not on the fixed list of mode markers |
| C7 | two credentials that must never meet | an action whose `secrets` hold both names of a pair in `never_together` |
| C8 | a secret that leaks | an output that the effect rule marks `secret` is read (`@id.name`, `bind`) only by run actions that hold every credential of the action that wrote it |
| C9 | an image not pinned by digest | the `image` of an effect rule, by `check_image` (`rules/blackbox/checks.bzl:9`): `<repository>@sha256:<64 hex>`, no tag |
| C10 | a condition not in the set | each condition is one of section 3.7, with arguments of the right type; `input_is` names a declared input and a value of its type |
| C11 | an unsafe retry | `retry` on a run action whose effect rule does not declare `idempotent = True`, or on a group that holds such an action (the refusal names it); `until` that is not `output_is` of an action of the same group, or of the action itself |
| C12 | a rollback without a person | the rollback flag of a `deploy` rule appears in `args` only in an action with `trigger_is("manual")`, and only followed by a reference `@input.<name>` |
| C13 | a bad trigger or record | a cron of five fields in UTC; `after_record` and `records` name targets with `ReleaseMachineInfo` (the provider of a `release_machine`: its label and its plan) |
| C14 | a bad input | a type of section 1.1; a default of its type; `from_file` names a file inside the machine's package (a path from the cell root); `required` only on a machine with `manual()` |
| C15 | a platform outside the release platforms | `linux-x86_64`, `linux-arm64`, `macos-arm64` only (rule B11) |
| C16 | an action that must wait for a person, without one | an action whose effect rule declares `needs_approval = True` has `approval = "person"` |

What the plan build cannot check is the runner's: whether a credential name is in the table, whether it is configured, which machine may
hold it, and whether a person approved. It also cannot see a credential's value pasted into `args` or `env`; review and the repository's
scrub of secrets (rule S1) are what catch that.

Why these checks live in the rule: GitHub refuses a malformed workflow only when it starts it, and a test that pins a workflow's text checks
words, not the graph. Here a malformed machine fails `buck2 build` in the merge gate, before it lands.

### 3.4 The effect rule kinds

Five macros over one private rule, in `rules/release/effect.bzl`:

```python
publish(
    name = "github_release",
    program = "//tools/release:release",          # any target with RunInfo, built pure
    args = ["publish"],                           # fixed arguments; the action adds the rest
    credentials = ["github-release"],             # names only; the runner gives the files
    network = ["github"],                         # names only; the runner maps each to its hosts
    outputs = {"effects": "tree"},                # name -> "value" | "tree" | "secret" | "review"
    env = [],                                     # names the program reads from its environment, if a platform makes it
    idempotent = True,                            # only with the test of section 8 that shows it
    image = None,                                 # or "<repository>@sha256:<64 hex>"
    visibility = ["//release:release"],           # the machines that name it, exact labels only (check C5)
)
```

Each returns `DefaultInfo` (the program), `RunInfo` (the program with its fixed arguments, so `buck2 run` runs it, section 3.4.1) and a new
provider, `EffectInfo`, with the fields `kind`, `credentials`, `network`, `outputs`, `env`, `idempotent`, `image`, `needs_approval` (default
`False`; when `True`, check C16) and, for `deploy`, `rollback_flag` (default `--allow-older`; `None` for a phase that takes no older
version). The analysis of an effect rule registers no action that runs the program.

| kind | what the program does | credentials | network | its own refusals |
|---|---|---|---|---|
| `publish` | sends bytes to a store under a version: a registry, a bucket, a GitHub release, a tag, a pull request to a repository the runner does not serve | yes | yes | the same version with the same bytes sends nothing and passes; the same version with other bytes fails with `version_taken` |
| `deploy` | sets the desired version of a running service and waits until the service reports it; or one phase of a deploy in two phases (below) | yes | yes | a version older than the desired one is refused unless the rollback flag names that version (check C12 ties the flag to a manual run) |
| `propose` | writes a patch, as the output `patch` (a tree); the runner opens the change in a repository it serves | none | the reads it needs | writes nothing outside its outputs |
| `live_check` | reads a live service (a registry, a CDN, a host, GitHub, the build farm) and fails when it does not see what it must; may write outputs that later actions read. It may start a check in the service that stores only the check's own result (a drift check of infrastructure), as a `sign` may write a transparency log | those its reads need (the runner's table decides) | yes | writes nothing outside its outputs and that check's result |
| `sign` | signs files with a key, or makes a keyless signature bundle; writes the signatures as outputs | the key, or the identity of a keyless signer | none, except a keyless signer's identity service and its transparency log | writes nothing outside its outputs and that log |

`idempotent` is an argument of `publish`, `deploy` and `sign`. A `live_check` changes nothing, and a `propose` changes nothing itself (the
runner replaces an open proposal of the same action with the newer one), so their rules set it to `True`. A key-signing `sign` is
idempotent; a keyless one writes a new log entry each time, and `attest` in section 2.1 leaves it `False`.

A deploy in two phases is two `deploy` targets with their own credentials, as the `open` and `commit` of `publish_two_phase` (section
2.2) are two actions. The first, the plan, writes a saved plan in the service (a change set of a cloud stack) and changes nothing that
runs; it is a `deploy` and not a `live_check`, because a saved plan is a write. The second, the apply, applies only the saved plan it is
given, and declares `needs_approval = True`. Neither phase is idempotent, so neither takes `retry`. `docs/design/infra.md` (section 3.13)
gives the targets of infrastructure.

Why five and not one: the kind says what a reviewer must look at, what the runner may allow (a `propose` holds no credential at all), and
which refusals the program must have. Why `sign` is its own kind: a signing key must never meet a cloud role (check C7), so signing is its
own action today in every repository that signs an apt index, and it sends nothing to a store itself.

What exists to build on:

| what | where | what the effect rules copy from it |
|---|---|---|
| `RunInfo` and `buck2 run` | `rules/docs/defs.bzl:645`, `rules/mojo/sync.bzl` (`buck2 run //pkg:sync` writes the tree) | a target that a person runs; the program built like any other |
| `ExternalRunnerTestInfo` | `rules/blackbox/defs.bzl:70` | a provider whose command gets its meaning from a runner outside the build |
| `blackbox_test` | `rules/blackbox/defs.bzl`, `docs/contract.md` (the black-box section) | an image by digest, refused otherwise; a job that runs only on the farm |
| the docs publish bundle | `rules/docs/defs.bzl:555` ("Nothing here publishes: the owner runs the script the bundle holds") | a rule that builds the means to publish and never publishes |
| held scripts | `tools/held/publish_unpack.zig` (a dry run unless given `--apply`), the docs script (`--go`) | dry run by default; acts only when told to |
| `tools/deploy` | `apt_publish.zig` (`gate`: a missing setting is a notice and no write), `tap.zig` (the token never in argv, refused if it is) | the "not configured" state; credentials kept out of argv |
| `tools/release` | `bump.zig` (the token goes to git as an HTTP header, never in argv) | the same |
| `tools/stage` | `--farm-config FILE`: the farm's settings as a file, not a variable | the credential as a file |
| `tools/channels` | pure renderers (`deb`, `formula`, `apt-index`): no network, no environment, no clock | the build half of a publish |
| `rules/mopm` | pinned mopm by version, sha256 and size | the publish program of repository A is that pin, wrapped |

#### 3.4.1 Why a cached build never publishes or deploys

1. Building is pure. An effect rule builds its program and registers no action that runs it. `buck2 build`, the merge gate and a cache
   hit give bytes, and only bytes. Only the machines that an effect target's `visibility` names can depend on it (check C5), so no other rule
   can run the program inside a cached action.
2. Running is a separate step that only the runner does. The runner builds the program in a job that holds no credential, and runs it,
   by its digest, in another job. A run action is never looked up in a cache, and no record of a run action counts as a pass for another
   run. The class `run` comes from the rule kind (section 3.2), so a definition cannot make an effect a cached build.
3. The credential is a file. The runner writes each credential the action names into one file, named as the credential, in a directory
   on a memory file system, readable by the job's user alone, and passes the directory as `--credentials DIR`. No credential is in the
   tree, in a key, in the cache, in `args`, in `env` or in a log.
4. The program reads credentials from that directory and from nowhere else: not from its environment, not from `~/.netrc`, a git
   credential helper, a cloud tool's default chain or an agent socket.
5. The program refuses. Given `--credentials DIR` with a declared file missing, it exits 2 before it sends anything and says which name is
   missing. Given `--run` (a start by the runner) and no `--credentials`, a program whose rule declares credentials exits 2 the same way,
   so a runner that forgets the flag gets a failed attempt, not a green run that published nothing. Given neither, a `publish`, `deploy`
   or `sign` program runs as a dry run: it reads what it can without a credential, prints the effects it would make, and changes nothing.
   This is the held-script rule of this repository (rule S3): dry run by default, acts only when told.

So `buck2 run //release:github_release -- --tag v1.2.3` is a dry run. A person who holds the credential and gives `--credentials` acts on
purpose, as the owner does with a held script today.

This copies `bazel run` and `buck2 run` ("used to build *and run* a single target", https://bazel.build/docs/user-manual; `RunInfo`
"signals a rule is runnable", https://buck2.build/docs/api/build/RunInfo/), and the push targets of rules_oci, which build the image
pure and push it only when run: "By default, oci_push uses the standard authorization config file located on the host where oci_push is
running" (https://github.com/bazel-contrib/rules_oci/blob/main/docs/push.md). The difference is that the credential is not ambient: the
program reads only the directory it is given, so a person's own login does not make `buck2 run` act. rules_img splits the same way and
adds the idempotence that `publish` requires: its push "checks registry first, skips existing blobs"
(https://github.com/bazel-contrib/rules_img).

#### 3.4.2 The contract of an effect program

Every effect program takes these flags, parsed by one Zig module, `rules/release/effectkit.zig` (new), so that each program does it the
same way:

| flag | given by | meaning |
|---|---|---|
| `--credentials DIR` | the runner, for every action that names a credential; or a person on purpose | the directory of credential files (section 3.4.1) |
| `--outputs DIR` | the runner, or the person | the program writes each declared output there: a file for a `value` (at most 4 KiB, one line), a directory for a `tree`, a `secret` or a `review` (which holds `review.txt`). An undeclared name, or a declared one not written, fails the action |
| `--run ID` | the runner, only | the id of the attempt (machine, run, action, attempt). It marks a start by the runner (section 3.4.1, point 5). The program puts it in what it creates where the store allows (a release note, a session name), and uses it to find what an earlier attempt of the same action left |

Exit codes: 0 done (nothing to do counts as done), 1 failed, 2 refused before acting (a usage error, a missing credential, a refusal of
the rules above). Every `publish`, `deploy` and `sign` program declares and writes the output `effects`, a tree with one file, `effects.txt`: one line
per change, `sent <what>`, `present <what>` or `refused <reason> <what>`. The runner keeps it in the record of the attempt.

### 3.5 Outputs between actions: by key, never a shared disk

- A build or test action's output is its target's default output, a tree named by its key. A later action names it `@id`. A small value
  of a build (the `release` of `has_release`, the `build_number` of `stamp` in section 2.2) is a file at the top of that tree: `@id.name`
  reads the file `name`, at most 4 KiB, one line.
- A run action's outputs are what its effect rule declares, written to `--outputs DIR`. The runner stores each by its digest and keeps the
  digests in the record of the attempt. A later action names one `@id.name`; the runner mounts a tree read-only, or puts a value into
  the argument. A later action reads the outputs of the newest attempt of the action it names.
- A `review` output is a tree that holds `review.txt`, the text a person reads before an approval (the saved plan of a deploy in two
  phases, in words). Before the runner asks a person to approve an action, it shows the `review.txt` of each `review` output that the
  action references, directly or through the outputs it references. A reader of the plan that does not know an output type refuses the
  plan, so a runner never asks for an approval without showing the text. This is a refusal, unlike an unknown condition (section 1.2),
  because an approval with nothing shown is worse than no run.
- A `secret` output (mopm's `state.json`, which can hold upload ids) never goes into the content store or the action cache. The runner
  keeps it in its own store with access control, and mounts it only into an action that holds the same credentials (check C8). The runner
  also scans every declared output for the values of its credential table before it keeps it, and fails the attempt when it finds one.
- A build or a test reads a tree from another action only through a `keyed_input` target (new rule): `keyed_input(name = "staged_set")`.
  `bind = {"//release:staged_set": "@stage.staged"}` on the action fills it; the runner passes the tree's digest as `-c
  release_machine.bind=<package>:<name>=<digest>`, and the target's output is that tree, held to the digest by a check action. Under the
  engine, the content store gives the tree by its digest. Under Buck2, which cannot fetch a source by digest, the runner writes the tree at
  the target's path in the checkout before the build, and the check action holds it to the digest. With no binding, the target is an
  empty tree, so `buck2 build` outside a run works.

A build that reads a bound tree is still a build: its key holds the digest, so the same tree gives a cache hit.

### 3.6 Credentials: names in the tree, values in the runner

The tree holds names only: an effect rule declares the credentials its program reads, and the action repeats them (check C5). The runner
holds the table: for each name, its kind and which machines and actions may use it. The kinds the runner needs, from what the three
repositories do today:

- `file`: a file that holds the credential.
- `minted`: a key file and a program that makes a short-lived credential for one action and one scope, as this repository's release makes
  a GitHub App token per repository today (`release.yml`, the `tag`, `bump` and `tap` jobs). A second action gets a new token.
- `not_configured`: the name is known and has no value yet. The action is skipped, and the record says `not_configured`. The run still
  passes, as the apt jobs end green with a notice today.

`never_together` holds within one action. The definition's pairs and the runner's own list of pairs are both checked; either one refuses
the action.

### 3.7 Conditions, inputs, retries, locks, approvals, matrices

- Conditions are a fixed set, not an expression language: `on_success()` (every need passed, or was skipped by its own condition),
  `always()`, `on_failure(ids…)` (one of the ids failed or was cancelled), `cancelled()` (the run is being cancelled),
  `trigger_is(kind)`, `need_skipped(id)`, `output_present("id.name")`, `output_is("id.name", value)`, `input_is(name, value)`. More than
  one means all. `output_is` and `output_present` of an output that was not written (its action did not run, or ran and did not
  write it) are false. `on_success()` is implied in every `when` that holds none of `always()`, `on_failure(…)` and `cancelled()`, and the plan
  writes it out.
- So an action whose need failed, or was skipped because one of its own needs failed, is skipped. A need that its own condition turned off
  (an input, a false `output_is`) does not stop the action by itself: an action that only waits for `deploy_check` of section 2.3 still
  runs when deploys are off. An action that
  references an output (`@id`, `@id.name`, `bind`) of a need that did not run is skipped, with the reason `need_skipped`: in section
  2.2, a tree with no `release/artifacts.textproto` skips `stamp` and `trees` by their condition, and so `release_set`, `stage` and all
  after them, which read their outputs. This covers the
  `if:` expressions of today's workflows: a push to `main` (`trigger_is("land")`), `failure() || cancelled()` (`on_failure`),
  `needs.X.result != 'skipped'` (`need_skipped`), `hashFiles(…) != ''` (`output_present`), a job output (`output_is`), the npm gate
  (`input_is`). GitHub: needs "must complete successfully before this job will run"
  (https://docs.github.com/en/actions/using-workflows/workflow-syntax-for-github-actions).
- Inputs: a manual start gives them; `required` means that a manual start must give it. A `land` or `schedule` run takes each input's
  default, or its `from_file` value. `from_file` names a file by its path from the root of the machine's cell, inside the machine's package, whose one line is
  `<input name>: <value>`, the form of
  `release/npm_publish.txt`. The runner reads the file at the run's commit, and the file's digest is part of the machine's key (section
  3.8), so a change to it starts a run. A bool's values are `true` and `false`; every value is text in the plan.
- Run numbers: each machine counts its runs from `run_number_start`. A run gets its number when the runner writes it, manual runs
  included; a number is never given twice; a person's "again" and a `retry` keep the number of their run, so a publish of a version made
  from it sends the same version again, and finds it present.
- `retry(max, delay_s, until)`: each try is a new attempt with its own id. Only an action whose effect rule is `idempotent`, or a group
  whose run actions all are (check C11).
- `lock`: a name. The runner holds lock state across all machines of all repositories it serves, so two machines that write one channel
  never write it at once. A reference in a lock name (`tag:@plan.tag`) is resolved before the lock is taken.
- `approval = "person"`: the runner submits the action only after a person approves it for this run. Never on a build or a test. When
  a person approves, the runner records the digest of each output that the action's arguments reference, and submits the action only
  while each is unchanged. An "again" of an earlier action after the approval, which writes new outputs, needs a new approval. This is
  runner policy and needs no field in the plan; for an action whose referenced outputs do not change, it is what approval meant before.
- `matrix`: values listed in the definition. A platform matrix is `platform = [...]`; the other names reach `args` as `@matrix.<name>`.

### 3.8 When a run starts, and how a failure is fixed

The key of a machine is the digest of its plan, the key of each target its actions name, and the digest of each `from_file` file. On a
landing, the runner compares that key with the key of the newest run of the machine that was not cancelled, whatever that run's outcome.
When they are equal, no run starts: a landing that touches only documentation starts nothing, and a failed run with unchanged keys is not
run again by the next unrelated landing. A landing that changes only a publish program changes that target's key, and starts a run. So the
plan must be stable: the same definition gives the same bytes (section 1.2), and the plan holds nothing that changes from one build to
the next.

A failed action never marks a landed commit bad and never moves trunk back. The fix is a new change, or a person's "again" of the failed
action. An action under `on_failure` (repository A's `abort`) closes what the run left open; it is not a rollback of landed work. A
rollback is a manual run of the same deploy target with an older version (`rollback` in section 2.3).

### 3.9 Who is told, and what a person sees

`owner` is a group name that the runner maps to people in its own configuration, like the credential table, so the tree holds no names.
The same group sponsors the changes that a `propose` of the machine opens. The runner shows the plan graph, each action's state, the
reason of each skip (`not_configured`, an input that turned it off, a need that failed, a false condition), the `effects` output and the
log of each attempt with every credential value masked. A failed machine is one alert to its owner, machines that nothing waits for
included (today's alert workflow of repository A watches three workflows and not its macOS one).

## 4. Precedent

Sources read for this design, with what is copied from each:

| source | what it says | what this design copies |
|---|---|---|
| Bazel user manual, https://bazel.build/docs/user-manual | "`bazel run` … is used to build *and run* a single target"; arguments are kept out of the console "in case they contain sensitive information" | effects as runnable targets; the build and the run as two steps |
| Buck2 `RunInfo`, https://buck2.build/docs/api/build/RunInfo/ | "Provider that signals a rule is runnable and defines how to execute it" | effect rules return `RunInfo` |
| Buck2 `ExternalRunnerTestInfo`, https://buck2.build/docs/api/build/ExternalRunnerTestInfo/ | "The external test runner is what gives meaning to this command" | `EffectInfo`: a provider whose program a runner outside the build runs |
| Buck2 `attrs`, https://buck2.build/docs/api/build/attrs/ | `attrs.dep(providers = …)` "ensures that specific providers will be present on the dependency" | `after_record`, `records` and `bind` demand their providers this way |
| rules_oci `oci_push`, https://github.com/bazel-contrib/rules_oci/blob/main/docs/push.md | push is a run target; credentials are read on the host at run time | the effect is a run, never a build; credentials at run time only |
| rules_img, https://github.com/bazel-contrib/rules_img | the layer and its metadata are made in one build action; the push "checks registry first, skips existing blobs" | `publish` idempotent by content |
| Hydra manual, https://hydra.nixos.org/job/hydra/master/manual.x86_64-linux/latest/download-by-type/doc/manual | a project's `release.nix` describes "the build process of your project to Hydra" | a job set written in the build language and run by a separate service. That Hydra's jobs are builds only is this design's reading; the text fetched did not cover jobsets |
| GitHub workflow syntax, https://docs.github.com/en/actions/using-workflows/workflow-syntax-for-github-actions | `needs`, `if`, `outputs`, `environment`, scheduled workflows "run in UTC", `workflow_dispatch` input types | `needs`, `when`, declared outputs, triggers, typed inputs |
| GitHub concurrency, https://docs.github.com/en/actions/using-jobs/using-concurrency | "at most one running job or workflow in a concurrency group"; a pending run "is canceled and replaced" | one run in flight; a newer queued run replaces an older one (section 6) |
| GitHub environments, https://docs.github.com/en/actions/deployment/targeting-different-environments/using-environments-for-deployment | required reviewers; environment secrets "only available to workflow jobs that use the environment" | `approval`; credentials per action, not per workflow |
| GitHub reusable workflows, https://docs.github.com/en/actions/sharing-automations/reusing-workflows | inputs and secrets passed by the caller; outputs back to the caller | `group` of a Starlark function's actions |
| Pants `publish`, https://www.pantsbuild.org/stable/reference/goals/publish | "Publish deliverables (assets, distributions, images, etc)", a goal of its own | publish apart from build |

Parts with no precedent found (a short web search found none; flagged so that a reviewer weighs them):

- The release graph as a build target whose output is the plan. The nearest are Hydra (a job set in the build language, of builds) and
  generators that write a CI file from a script (a Buildkite blog post on build steps made by a program, found by search, not read).
- Outputs passed by key between actions that change the world (`@id.name` of a run action, and `keyed_input` feeding a build).
- A lock held by the runner across machines and repositories. A GitHub concurrency group is per repository.
- `sign` as a kind of its own.

The Buck2 documentation page of `ctx.actions.write_json` could not be fetched for this design; `rules/rust/rust_analyzer.bzl:106` of this
repository uses it under the pinned Buck2.

## 5. The engine

The rules of this design run under the pinned Buck2 today, as every rule of `rules/` does. The engine (`engine/`) has the providers,
`attrs.dep(providers = …)`, `attrs.transition_dep` and transitions this design uses, but not `ctx.actions.write_json` or
`ctx.actions.run` yet (`engine/actions/actions.zig` holds its name only). The engine's content store is what gives `keyed_input` its tree by
digest (section 3.5); until then the Buck2 path of that section applies.

## 6. What this replaces in each repository

| today (workflow, job) | becomes | event |
|---|---|---|
| **this repository** `release.yml` `gate` | build action `//ci:all` (a cache hit) | land |
| `tool`, upload and download of artifacts | nothing: each target builds its program by key; outputs by key | |
| `plan` (`release plan`) | `live_check` `//release:plan` | land |
| `RELEASE_FREEZE` | the runner's pause | |
| `build-cli` | build `//cli:release_binaries` and the new `//release:dist` | land |
| `beta` (`beta.yml`, its native legs) | `live_check` `//release:beta_check`, a platform and language matrix | land |
| `gamma` | `live_check` `//release:gamma_check` | land |
| `blackbox` (`blackbox.yml` called) | test `//ci:blackbox_scheduled` | land |
| `archive` | build `//release:archive` | land |
| `attest` | `sign` `//release:attest` | land |
| `verify` | `live_check` `//release:verify` | land |
| `tag`, `publish`, `tap` | `publish` targets | land |
| `bump` | `propose` `//release:bump_internal` | land |
| `site` | build `//release:site`; the site publish stays a held script | land |
| nine apt jobs | `group` of `live_check`, `sign`, `publish` with `retry` | land |
| `blackbox.yml` cron, `lintian.yml`, `advisories.yml` | machine `//ci:daily` | schedule |
| `apt-rotation.yml` cron | a test in a weekly machine | schedule |
| `ci.yml`, `mopm-pin.yml`, `farm-macos.yml`, `publish-unpack.yml` | unchanged by this design: the first two are pull request checks, the third stays as the macOS check after the merge, as the owner decided (section 10), the fourth is a held publish a person starts | |
| `ci/release_check.zig`, `ci/stages_check.zig` and the `*_check` targets of the workflows' text | the checks C1 to C16 and the rule tests of section 8 | |
| **repository A** `release` job: guard, stamp, release set | `has_release`, `stamp`, `release_set` builds; the runner's record of a manual start | land, manual |
| `mopm-stage` (beta-version rewrite, `mopm stage`, expect, README, dry run) | `live_check` `mopm_stage` (new wrapper), test `staged_matches_plan`, build of the README tests with `bind` | land |
| `beta-*` and `prod-*` (stage, test, commit, abort, served) | two `group`s of the part `publish_two_phase` | land |
| `prod-smoke`, `prod-add` | `live_check` targets with `retry` | land |
| `release-macos` | its own machine of builds, nothing needs it | land |
| `npm` (gate file, publish, smoke, staged tests, promote) | a machine with the input `publish` from `release/npm_publish.txt` | land |
| `pypi` push half; daily promotion | two machines; the second reads the first's newest passing record | land; schedule |
| `kpin-update` | machine `pins_weekly`, a `propose` | schedule, manual |
| `build-system-selftests` (nightly) | a test action in a scheduled machine | schedule |
| `main-red` | the runner's alert, for every machine | |
| `pr` (and its macOS part) | unchanged: a pull request check, not a release | |
| **repository B** `release` `plan` (walk to a commit with three green workflows) | `live_check` `plan`; the three workflows are actions of the run | land, manual |
| `verify`, `publish`, `formula` | test, `publish`, build | land |
| `testing-upload`, `promote-latest`, `promote-pkg` | `publish` targets | land |
| apt and rpm, testing and stable: thirty-six jobs | four `group`s with `retry` | land |
| `check-*` | `live_check` targets, images by digest | land |
| `deploy-check`, `deploy`, `deploy-mac`, `farm`, `soak` | `live_check` and `deploy` targets; the host manager's client wrapped | land |
| `promote-check` | `needs` | |
| `red` | the runner's alert | |
| the manual workflow that sets a desired version | the `rollback` action, on a manual start | manual |
| `beta.yml` (slow tests on arm64 and macOS) | test action with a platform matrix | land |

What stays the runner's, and is never a rule:

| duty | why it is not a rule |
|---|---|
| run state: queued, running, held, paused, passed, failed, cancelled, per run; and per action | a build cannot remember |
| triggers: the landing follower, the cron clock in UTC, the manual start with typed inputs, the start after another machine's record | a build cannot wait for time or events |
| concurrency: one run in flight per machine. A newer queued `land` or `schedule` run replaces an older queued run, which ends cancelled with the reason `replaced`. A manual run queues and is never replaced. A run held for a person is not in flight and is never replaced, nor is a run that left that state. A paused run that was running is still in flight | a build cannot hold a queue |
| approvals by a person, and who may give them | a build cannot wait for a person |
| locks across machines and repositories | a build cannot hold a lock |
| counting attempts, the delay between them, "again" | a build cannot try again |
| the credential table: names, kinds, values, who may hold each, never-together pairs, minting | values never enter the tree |
| records of each attempt, create-only; scrubbed logs; secret outputs in its own store | records outlive a build |
| alerts | |
| pause and resume (the freeze) | |

## 7. Moving a repository over

A machine and a workflow must never both publish the same release. The switch is one committed file per repository,
`release/runner.txt`, with one line, `runner: workflow` or `runner: machine`:

1. The machine lands with the input `runner = input_choice(["machine", "workflow"], default = "workflow", from_file =
   "release/runner.txt")`, and the file says `runner: workflow`. Its publish, deploy, propose and sign actions carry `when =
   [input_is("runner", "machine")]`, so its runs build, test and check, and skip every effect, with the reason in the record. The
   workflow's writing jobs carry the matching `if:` on a step that reads the same file. A run of the machine next to the workflow is the
   rehearsal.
2. One change sets `runner: machine`. From that commit on, only the machine writes. Every `publish` is idempotent by content, so a
   release that both happened to start for the commit of the switch sends its bytes once.
3. A later change deletes the workflow's jobs, then the input.

Order: this repository first (its release is already a graph and its programs are already Zig tools), then repository A, then
repository B (which needs the cargo rules first).

## 8. Tests

Each check and each refusal has a test that is red when the check is removed, written as this repository already tests refusals
(`rules/rust/refusal.bzl`: a target that exists, and is green, only when the refusal happened with the expected reason), each beside an
accepted form so that a check that refuses everything is red too.

| test (in `rules/release/tests`) | what it asserts |
|---|---|
| `id_bad_refused`, `id_repeated_refused`, `id_reserved_refused` | C1, with the id in the message |
| `need_unknown_refused`, `ref_unknown_output_refused`, `ref_not_a_need_refused`, `ref_fanned_value_refused`, `bind_not_keyed_input_refused` | C2 |
| `needs_cycle_refused`, `condition_cycle_refused`, `long_chain_accepted` | C3; the last is a chain of two hundred actions, accepted |
| `build_with_secret_refused`, `build_with_program_args_refused`, `plain_program_as_run_refused` | C4, with "wrap the program in an effect rule" |
| `secrets_differ_from_rule_refused`, `no_credentials_accepted`, `effect_visibility_pattern_refused` | C5 |
| `secret_not_declared_refused`, `secret_name_malformed_refused`, `env_not_listed_refused`, `env_not_mode_marker_refused` | C6 |
| `never_together_refused`, `never_together_in_group_refused` | C7 |
| `secret_output_to_test_refused`, `secret_output_to_other_credential_refused` | C8 |
| `effect_image_tag_refused` | C9 |
| `condition_unknown_refused`, `input_is_wrong_type_refused` | C10 |
| `retry_not_idempotent_refused`, `retry_group_not_idempotent_refused`, `retry_until_other_group_refused` | C11 |
| `rollback_flag_on_land_refused`, `rollback_flag_literal_refused` | C12 |
| `cron_six_fields_refused`, `after_record_not_machine_refused` | C13 |
| `from_file_missing_refused`, `required_without_manual_refused` | C14 |
| `platform_unknown_refused` | C15 |
| `needs_approval_without_person_refused`, `needs_approval_with_person_accepted` | C16 |
| `plan_golden` | the plan of a machine that uses every field equals a committed `plan.json`, byte for byte; a change to the format moves the golden in the same change (rule T19) |
| `plan_stable` | the same definition written in another order gives the same bytes |
| `implied_on_success` | a `when` of `output_is` alone gets `on_success` in the plan; one with `on_failure` does not, also when its group's `when` has conditions |
| `plan_newer_golden` | a golden plan with a field and a condition that schema 1 does not have, kept for the runner's cross-version test |
| `class_from_providers` | a build, a test and each effect kind get the class and kind of section 3.2 |
| `effect_registers_no_run` | the analysis of each effect rule registers no action whose command is the program |

For each effect program, Zig tests against a fake store (as `tools/deploy` tests its drivers against fakes today):

| test | what it asserts |
|---|---|
| `refuses_missing_credential` | with `--credentials DIR` and no file: exit 2, the message equal to the expected text, the fake store unchanged |
| `runner_start_without_credentials_refused` | with `--run` and no `--credentials`: exit 2, the fake store unchanged |
| `dry_run_changes_nothing` | with neither: exit 0, the effects printed, the fake store unchanged |
| `ambient_credentials_ignored` | with a token in the environment, a `~/.netrc` and a git credential helper, and no `--credentials`: a dry run, the fake store unchanged |
| `second_run_sends_nothing` | the same inputs twice: the second `effects` says only `present` (the test that allows `idempotent = True`) |
| `other_bytes_version_taken` | (`publish`) the same version with other bytes: exit 1, `refused version_taken` |
| `older_version_refused`, `older_version_with_flag_sets` | (`deploy`) no-downgrade, and the rollback |
| `credential_not_in_argv_or_log` | the credential's bytes are in no child argv and no output; the full log is compared by equality |
| `undeclared_output_fails` | a write of an undeclared output name fails |

The four machines of section 2 are built as fixtures of `rules/release/tests`, each with its plan as a golden, so the examples on this page
are held to what the rule accepts. The plan is a format that another program reads, so each schema's golden stays in the tree. The runner holds the cross-version tests of rule B8: its
current release reads the goldens of every earlier schema, and its previous release reads `plan_newer_golden`, ignores the unknown field
and skips the action with the unknown condition, recording why. The checks of the runner (its table, its states, the key of section 3.8)
are tested in the runner, not here.

## 9. Order of work

Each step is one change in this repository unless it says otherwise, and lands only with its tests.

1. `EffectInfo`, the five effect macros, `rules/release/effectkit.zig` (the flags of section 3.4.2), and the rule tests of section 8 for
   them. The contract goes into `docs/contract.md`.
2. `release_machine`, `ReleaseMachineInfo`, `action`, `group`, the triggers, inputs and conditions, the checks C1 to C16, `plan.json`
   with its golden tests, and the two Linux platform transitions.
3. `keyed_input`, with the Buck2 path of section 3.5.
4. This repository's programs as effect targets: `tools/release` (`plan`, `tag`, `publish`, `bump` as a `propose`, `verify`, the attest
   signer), `tools/deploy` (`tap`, the apt read, sign and write), `tools/stage` (`beta`, `gamma` as `live_check`s), each taking
   `--credentials DIR` and `--run ID` and refusing as section 3.4.1 says, with the program tests of section 8. The build rules
   `//release:dist`, `//release:archive`, `//release:site` and the group target `//ci:blackbox_scheduled`.
5. `//release:release` and `//ci:daily` declared, with `release/runner.txt` saying `runner: workflow`. No workflow changes yet.
6. `write_json` and `run` in the engine (engine work, outside this design's rules).
7. When a runner reads plans: the switch of section 7, then the workflow jobs deleted.
8. Repository A: the wrappers of mopm (`mopm_stage`, `mopm_publish_<registry>`) and of its verify tool (`served_check`, `smoke_check`,
   `add_check`), the `keyed_input` in `staged_choice.bzl` and the README tests, `has_release`, then its machines.
9. Repository B: the cargo rules (`docs/design/cargo-units.md`), its programs as effect targets, the host manager's client as a `deploy`,
   then its machine.

Separate from this design and needed by it for tests that need the network: the `network` and `secrets` attributes of `blackbox_test`
(section 3.2).

## 10. Decisions

Decided by the owner of the project:

- macOS stays after the merge. It is built and tested by a machine of its own that nothing waits for (`release_macos` in section 2.2,
  and `farm-macos.yml` in this repository until its machine replaces it). The merge gate does not build macOS. A pull request of
  repository A already builds the macOS part of the targets it changes; that stays as it is.
- Cloud infrastructure is defined as buildrules targets, in an engine-neutral rule family whose first engine is the AWS CDK, to be
  replaced later by an engine of the project's own. Its design is a separate page, `docs/design/infra.md`. Infrastructure is
  deployed by two `deploy` targets in two phases: a plan, which writes a saved plan in the service and changes nothing that runs; then,
  after a person's approval bound to the digests of the plan's outputs (section 3.7), an apply, which applies exactly that saved plan.
  `docs/design/infra.md` has the details.

Taken in this design:

- The class of an action comes from its target's providers (`EffectInfo`, `ExternalRunnerTestInfo`, else build), so the definition has
  no field for it.
- A run action repeats its effect rule's credentials (check C5), so one file shows a reviewer every credential; an effect target is
  visible only to the machines that name it, so no build can depend on it.
- Network access and credentials are names that the runner maps, so no host, address or value is committed.
- A fifth kind, `sign`, because a signing key must not share an action with a cloud role and signing sends nothing to a store itself.
- An effect program started by a person with no `--credentials` is a dry run, so `buck2 run` of an effect target is safe; started by the
  runner (`--run`) without the credentials it declares, it refuses.
- `on_failure(ids…)` is true when one of the ids failed or was cancelled, which is what every cleanup action of today needs
  (`failure() || cancelled()`); conditions stay "all of", with no "or". `on_success` is implied unless the list says otherwise, and a need
  turned off by its own condition does not stop the actions after it, but an action that references an output its need did not make is
  skipped.
- `owner` is a group name the runner maps to people, and the same group sponsors proposals; the tree names no person.
- The plan is written with `ctx.actions.write_json` at analysis, with no tool. A `from_file` input is read by the runner at the run's
  commit, and its digest is part of the machine's key.
- A new guard is added to the plan only as a condition, and a reader treats an unknown condition as false, so the format can grow
  additively without an older runner running what it should hold back.
- A `group` is a Starlark function's actions, wrapped; its members have the ids `<group>.<id>`, and it stays a node of the plan so that a
  retry can cover it.
- `keyed_input` is how a build reads another action's tree; a run action reads trees through `@id` mounts.
- Each target is configured per platform by three transition attributes, one per release platform, as `rules/matrix.bzl` does.
- A pull request to a repository that the runner does not serve (the Homebrew tap) is a `publish`; `propose` is for changes the runner
  opens in repositories it serves.
- `env` exists only for run actions and only for names the effect rule lists, so configuration stays in flags.

## 11. Open questions for the owner

- Q2. Identity without GitHub. Today registries, PyPI and npm trust a GitHub workflow's identity (trusted publishing, bound to the
  workflow file and environment), and the keyless signatures of `attest` use the same identity. A runner that is not GitHub needs either
  stores that trust an identity it issues plus API tokens where they do not, or a GitHub workflow kept as the last step of each publish.
- Q3. Which channels need a person to start them. Until it is answered, each channel keeps today's behaviour: the npm gate is an input,
  the docs site stays a held script, and the mopm `prod` publish, the daily PyPI promotion and the host manager's desired version start
  with no person. A publish or deploy action that has no counterpart in today's workflows gets `approval = "person"` until the owner names
  it. `approval` is one argument on an action.
