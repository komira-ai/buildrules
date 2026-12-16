# Cloud infrastructure as build rules: `infra_app` and `infra_stack`, with AWS CDK as the engine today and ucdk later

Status: design. Nothing on this page is built, and nothing on it has run against a cloud account. Section 7 gives the order of work,
section 8 the decisions this design takes, and section 9 the questions that the owner of the project must answer.

The cloud infrastructure of this project that this design knows of is AWS CDK apps in TypeScript: this repository's website
(`infra/site`), mopm's service and access stacks, and two stacks in a private repository (a package repository and a website). Only one
CDK rule exists, `cdk_synth` (`rules/node/modules.bzl`), and it changes nothing in an account. Deploys are held steps that a person runs
with their own credentials (`infra/site/held/`), or, for mopm, a GitHub workflow.

This design makes cloud infrastructure a family of buildrules rules. A synth is a pure build. The checks are a pure test. The deploy is
done by targets of the effect rule kinds of the release machine design (`docs/design/release-machine.md`: `publish`, `deploy`,
`live_check`), run only by the runner, each with one short-lived credential given as a file. A person approves a saved plan, and the
apply executes exactly that plan or refuses. The rules, their attributes, their flags and their files do not say "CDK": `engine = "cdk"`
is one attribute.

ucdk is a cloud infrastructure engine that is planned in its own public repository. It is not part of this repository, and it cannot
deploy anything yet. When it can do the work of section 4, a stack changes its `engine` attribute and its app source, and nothing else
changes for the person who writes the stack or for the release machine that runs it.

The release machine and the runner are not designed here. This design uses the release machine design's `release_machine` rule, its
effect rule kinds and its program contract. It adds no second effect mechanism, but it does not fit that design's kinds exactly: section
3.13 lists what it asks of that design, each addition additive.

## 1. The end state

### 1.1 What a person writes

One directory per CDK app, in the repository that owns it. The layout of `infra/site` today stays as it is (`held/`, `README.md`,
`pins.toml`, `pins.lock.bzl`, `jest.config.js`, `tsconfig.json` and the rest), and two files are added:

```text
infra/site/
  BUCK
  package.json, package-lock.json   pins aws-cdk, aws-cdk-lib, constructs, typescript, ts-node, jest (by npm's own integrity)
  cdk.json                          the app command and the feature flags (they change synth output, so they are inputs)
  bin/site.ts                       new App(); reads account, region and every lookup value from context, never from the account
  lib/*.ts                          the stacks
  test/*.test.ts                    Template.fromStack assertions (exist today)
  coverage_floor.txt                exists today
  infra_kinds.toml                  new: the resource kinds the app may make, with what the checks need to know of each (section 3.3)
  infra_exceptions.toml             new, optional: each finding of a check that a person accepted, with the reason
```

The new targets of the BUCK file of this (public) repository. The targets it has today (`typecheck`, `test` with coverage,
`jest_coverage_floor()`, the `package-lock.json` export and `scrub_files`) stay. The new targets synthesize the app with a placeholder
environment and check it. None of them can act on an account:

```python
load("@buildrules//rules/infra:defs.bzl", "infra_app", "infra_env", "infra_stack")

# Values that make the synth complete. A placeholder environment has a made-up account and made-up lookup values;
# the private repository declares the real one (below).
infra_env(
    name = "placeholder",
    placeholder = True,
    region = "us-east-1",
    context = {
        "domain": "example.test",
        "hostedZoneId": "ZPLACEHOLDER",
        "githubRepo": "owner/name",
        "githubRepoId": "1",
        "githubOwnerId": "1",
    },
)

infra_app(
    name = "app",
    engine = "cdk",                 # the one line that changes for ucdk (with the app source)
    modules = ":modules",           # today's npm_modules target
    srcs = glob(["bin/**", "lib/**"]) + ["cdk.json", "package.json", "tsconfig.json"],
    env = ":placeholder",
)

infra_stack(name = "zone", app = ":app", stack = "buildrules-dns-zone", tests = ":test")
infra_stack(name = "site", app = ":app", stack = "buildrules-prod-site", tests = ":test")
```

The BUCK file of the private repository that deploys the same app. It pins this repository as a cell, gives the real environment, and
turns the effect targets on:

```python
load("@buildrules//rules/infra:defs.bzl", "infra_app", "infra_delegation", "infra_env", "infra_stack")

infra_env(
    name = "prod",
    account = "<12 digits>",        # real values live here only
    region = "us-east-1",
    context = {"domain": "<the site's domain>", "hostedZoneId": "<zone id>", "githubRepo": "...", "githubRepoId": "...",
               "githubOwnerId": "..."},
    looked_up = ["hostedZoneId"],   # a value a lookup would give; `_context` compares it with the account (section 3.9)
)

infra_app(name = "app", source = "@buildrules//infra/site:app", env = ":prod")

_MACHINES = ["//infra/buildrules_site:buildrules_site"]

infra_stack(name = "zone", app = ":app", stack = "buildrules-dns-zone", tests = "@buildrules//infra/site:test",
            effects = True, credential_prefix = "buildrules-zone", machines = _MACHINES,
            public_outputs = {"name_servers": "NameServers"})
infra_stack(name = "site", app = ":app", stack = "buildrules-prod-site", tests = "@buildrules//infra/site:test",
            effects = True, credential_prefix = "buildrules-site", machines = _MACHINES)

infra_delegation(name = "delegation", env = ":prod", machines = _MACHINES)
```

`source` takes the sources, modules and engine of another `infra_app` and synthesizes them again with this environment. So the bundle that
the machine deploys is made from the same reviewed sources as the public check, and the real account id is never in the public tree.

The app source changes in two places. No lookup: today `bin/site.ts` passes no zone id, so `lib/site-stack.ts:89` calls
`HostedZone.fromLookup`; the new `bin/site.ts` passes `hostedZoneId` from context, and the stack takes the branch it already has
(`fromHostedZoneAttributes`, `lib/site-stack.ts:88`). And one line per stack adds the stable tag of section 3.12. The person never writes
a shell script, an `npx` call, a credential or an environment variable.

### 1.2 The targets, and what each gives

| target | kind (release machine terms) | idempotent | what it gives | credential |
|---|---|---|---|---|
| `:app` | build | | `bundle/`: the synthesized assembly and `bundle.json` (section 3.2) | none |
| `:<stack>_check` | test | | `check.json`; red on any finding of section 3.3 that no exception covers, and when the `tests` target fails | none |
| `:<stack>_plan` | `deploy`, prepare phase (section 3.13) | no | outputs `plan` (tree), `review` (type `review`), `plan_hash`, `changes`, `effects` | `<prefix>-plan` |
| `:<stack>_apply` | `deploy`, execute phase (section 3.13) | no | outputs `apply` (tree), `effects` | `<prefix>-execute` |
| `:<stack>_verify` | `live_check` | yes | outputs `verify` (tree), `stack_outputs` (`secret`), one value per key of `public_outputs`, `effects` | `<prefix>-read` |
| `:<stack>_drift` | `live_check`, with the addition of section 3.13 | yes | outputs `drift` (tree), `effects` | `<prefix>-drift` |
| `:<stack>_context` | `live_check` | yes | outputs `context` (tree), `effects`; red when a looked-up value in the account differs from the environment's | `<prefix>-read` |
| `:<stack>_assets` | `publish` | yes | output `effects`. Declared only with `assets = True`; `infra/site` has no assets | `<prefix>-assets` |
| `:<name>` of `infra_delegation` | `live_check` | yes | output `effects`; red until public DNS gives the zone's name servers for the domain | none |
| `:<env>_bootstrap` | held program, never an action | | nothing in the build; `buck2 run` by a person (section 3.10) | the person's own, as a file |
| `:<stack>_recover`, `:<stack>_import` | held programs, never actions | | nothing in the build; `buck2 run` by a person (section 3.11) | the person's own, as a file |

The effect targets exist only with `effects = True`, and an effect target over a placeholder environment fails analysis. Target names use
`_` as the other macros of this repository do (`:docs_publish`, `:<name>_check`).

### 1.3 The release machine of this repository's website

It is declared in the private repository, beside the real environment, because it names effect targets that exist only there. A change to
`infra/site` in this repository reaches the account when the private repository moves its pin of this repository: that pin change is the
reviewed step that starts a run.

```python
load("@buildrules//rules/release:defs.bzl", "action", "land", "manual", "output_is", "release_machine", "retry")

_RUN = ["--run-number", "@run.number", "--commit", "@run.commit"]

release_machine(
    name = "buildrules_site",
    owner = "site",
    triggers = [land(), manual()],
    never_together = [
        ["buildrules-site-execute", "buildrules-site-plan"],
        ["buildrules-zone-execute", "buildrules-zone-plan"],
    ],
    actions = [
        # The zone. Its checks run again on the real bundle: the public check saw the placeholder one.
        action("zone_check", "//infra/buildrules_site:zone_check"),
        action("zone_plan", "//infra/buildrules_site:zone_plan", args = _RUN,
               secrets = ["buildrules-zone-plan"], needs = ["zone_check"]),
        action("zone_apply", "//infra/buildrules_site:zone_apply",
               args = ["--plan", "@zone_plan.plan", "--approved-plan-hash", "@zone_plan.plan_hash"],
               secrets = ["buildrules-zone-execute"], approval = "person",
               needs = ["zone_plan"], when = [output_is("zone_plan.changes", "true")]),
        action("zone_verify", "//infra/buildrules_site:zone_verify",
               secrets = ["buildrules-zone-read"], needs = ["zone_apply"]),

        # The registrar step is a person's work outside any account. The machine does not wait for a person here: it checks the fact.
        action("delegation", "//infra/buildrules_site:delegation",
               args = ["--expect", "@zone_verify.name_servers"],
               retry = retry(max = 12, delay_s = 600), needs = ["zone_verify"]),

        # The site.
        action("site_check", "//infra/buildrules_site:site_check"),
        action("site_plan", "//infra/buildrules_site:site_plan", args = _RUN,
               secrets = ["buildrules-site-plan"], needs = ["site_check", "delegation"]),
        action("site_apply", "//infra/buildrules_site:site_apply",
               args = ["--plan", "@site_plan.plan", "--approved-plan-hash", "@site_plan.plan_hash"],
               secrets = ["buildrules-site-execute"], approval = "person",
               needs = ["site_plan"], when = [output_is("site_plan.changes", "true")]),
        action("site_verify", "//infra/buildrules_site:site_verify",
               secrets = ["buildrules-site-read"], needs = ["site_apply"]),
    ],
)
```

What runs where:

1. `zone_check`, `site_check`: test actions. The runner builds the bundle and runs the checks as a job with no credential and no network.
   A cache hit is a pass, and it publishes nothing.
2. `zone_plan`, `site_plan`: the runner runs the plan program once, uncached, with the plan credential. It creates a CloudFormation
   change set and describes it. Nothing in the stack changes (section 3.5).
3. `zone_apply`, `site_apply`: `approval = "person"`. The run waits, and the runner shows the plan's `review` output (section 3.13). A
   person approves this run's plan. Then the runner runs the apply program with the execute credential. The program checks the change
   set again and executes it by its ARN, or refuses (section 3.6). When the plan found no change, `changes` is `false`, the apply is
   skipped by its condition, and the verify still runs: in the release machine design a need that its own condition turned off does not
   stop the actions after it.
4. `zone_verify`, `site_verify`: read-only checks of the live stack (section 3.7). `zone_verify` gives the zone's name servers, which
   are public, as the value output `name_servers`: one line, the names sorted and joined by commas.
5. `delegation`: a `live_check` with no credential (section 3.9). On the first create it fails until a person has set the name servers at
   the registrar; the retry covers the wait, and a person's "again" covers a longer one. On every later run it passes at once. The
   certificate of the site stack cannot validate before the delegation is live (`infra/site/README.md`, "Order", step 2), so `site_plan`
   needs it.

What stays outside the machine: the held `github` and `vars` steps of `infra/site` (they change GitHub settings, not the account); the
held content publish `//:docs_publish`; and the publish role's trust, which names a workflow file that no longer exists
(`infra/site/README.md`, "Publishing"). The machine leaves that role as the stack declares it. A machine of `_drift` actions on a
`schedule` trigger checks for drift between deploys (section 3.8).

### 1.4 What goes away

The `dns` and `site` steps of `infra/site/held/`, after the machine has made one verified deploy of each stack. Their dry run (`cdk diff`)
becomes `_plan`, and their `--apply` (jest, then `cdk deploy --require-approval broadening`, `held/steps.ts:149` and `:181`) becomes
`_check`, `_plan`, the approval and `_apply`. The `cdk_synth` rule stays until its users, if any remain, move to `infra_app`.

## 2. Who does what

| part | where | what it is |
|---|---|---|
| the app | the owner's repository | CDK sources, `cdk.json`, the lock file, the jest tests |
| the environment | `infra_env`; real values only in a private repository | account, region, and every value a lookup would give |
| synth and checks | `infra_app`, `infra_stack`'s `_check`; any build machine | pure; no network, no credential, cached by key |
| plan, apply, verify, drift, context, assets, delegation | effect targets; run only by the runner | the program is built pure; each run is uncached and holds at most one credential |
| bootstrap, recovery, import | held programs | run only by a person, with a credential file made from their own session |
| the run, its records | the runner | run state, approvals, credentials, records |

The one line from the release machine design applies: a step that waits, retries, holds a lock or needs a person is the runner's. A
step that turns inputs into an output or an effect is a buildrules target. State that an outside system owns (the CloudFormation stack)
stays with that system, and the program calls its own client.

Records. The runner keeps, per run, the approval (who, when, the digests of the outputs approved), the `plan`, `review` and `apply`
trees, and the `effects` of each action. They are how "which run made this resource" is answered (section 3.12). How long they are kept
and who reads them is the runner's policy; this design asks for at least the life of the stack (Q8).

## 3. How it works

### 3.1 The rules and their attributes

`infra_env(name, region, account = None, placeholder = False, context = {}, looked_up = [], qualifier = None)` gives `InfraEnvInfo`. With
`placeholder = True`, `account` must be absent and the rule uses `000000000000`. `context` holds strings only: the values reach the app as
`cdk -c key=value`, which this design takes to give the app strings (from memory, not checked; the fixture test `context_values_are_strings`
settles it on the build farm). `looked_up` names the keys of `context` that stand for a lookup (section 3.9). `qualifier` is for stacks
that use CDK's default synthesizer.

`infra_app(name, engine, env, modules = None, srcs = [], source = None, context = {})` gives `InfraAppInfo` (the bundle, its environment,
the engine). Either `modules` and `srcs`, or `source`.

`infra_stack(name, app, stack, tests, effects = False, credential_prefix = None, machines = [], public_outputs = {}, assets = False,
approval = "person", reason = None, kinds = "infra_kinds.toml", exceptions = None, policy = [])` declares the targets of section 1.2 for
one CloudFormation stack (a change set is per stack, and a machine orders stacks by `needs`). With `effects = True`:

- `credential_prefix` is required; the credential names are `<prefix>-plan`, `-execute`, `-read`, `-drift` and `-assets`, and each must
  match the release machine design's form for a credential name (`[a-z0-9][a-z0-9-]*`, at most 64 bytes, its check C6).
- `machines` is required and becomes the `visibility` of every effect target, exact labels only (its check C5).
- `public_outputs` maps an output name of the form `[a-z][a-z0-9_]*` to a stack output name. A name that collides with a declared output
  (`verify`, `stack_outputs`, `effects`) is refused. The reference syntax of the release machine design ends a reference at the first
  character outside `[a-z0-9_.]`, so stack output names, which are CamelCase, cannot be output names themselves.
- `approval = None` turns off the approval guard of section 3.13 and needs `reason`, a sentence that stays in the reviewed BUCK file.
- The network names of the effect targets: `aws` for the programs that call AWS, `dns` for `infra_delegation`. The runner maps each name
  to its hosts.

`infra_app` runs the engine's synth as one build action, then the bundle tool (Zig, `rules/infra/bundle.zig`, new) over its output. For
`engine = "cdk"` the action is today's `cdk_synth` command with these changes:

| what | why |
|---|---|
| `--no-lookups` | "If `false`, no context lookups are permitted. Synthesis will fail if any context lookups need to be performed" (https://docs.aws.amazon.com/cdk/v2/guide/cli.html; the global option, https://docs.aws.amazon.com/cdk/v2/guide/ref-cli-cmd.html). Without it the CLI "queries the current AWS account for the information" (https://docs.aws.amazon.com/cdk/v2/guide/context.html) |
| the bundle tool records each `missing` entry of `manifest.json`, and K1 refuses it | the cloud assembly schema has `missing?: MissingContext[]` (https://github.com/aws/aws-cdk-cli, `packages/@aws-cdk/cloud-assembly-schema/lib/cloud-assembly/schema.ts`). A second guard behind `--no-lookups`; the farm test `manifest_missing_refused` uses a hand-written assembly |
| `-c` for each value of the environment and of `context`, sorted | the only source of context values. A `cdk.context.json` among `srcs` is refused: the CLI writes it from the account, and here every value is a declared input |
| `--no-version-reporting`, `--no-notices`, `CDK_DISABLE_VERSION_CHECK=1`, `CDK_DISABLE_CLI_TELEMETRY=true` | the first three are today's rule; the last: "If set to `true`, disable CLI telemetry collection" (https://github.com/aws/aws-cdk-cli, `packages/aws-cdk/README.md`) |
| an empty environment, `HOME` a scratch directory, `AWS_CONFIG_FILE` and `AWS_SHARED_CREDENTIALS_FILE` empty files in it, `AWS_EC2_METADATA_DISABLED=true` | the synth can find no credential (section 3.4) |
| `--output` a directory of the action | today's rule |

These variables are set for the `cdk` child only, to hide the host from it; the rule reads none of them itself (rule S2).

The bundle tool reads `manifest.json` and writes `bundle.json`. It refuses only a manifest it cannot read. What it finds wrong it records,
and the checks refuse it, so each refusal has one place and one test: the `missing` entries (K1), the schema major version (K2: "They
should reject cloud assemblies with a `major` version that is higher than what they expect", `cloud-assembly-schema/README.md` in the
same repository), and a stack named by an `infra_stack` that the assembly does not hold (K1). The plan needs the check (section 1.3), so
no plan starts from a bundle that a check refuses.

The placeholder synth and the real synth are different bundles. Names can hold the account (`lib/config.ts:16`, the bucket
`buildrules-prod-site-<account>`), so the template differs. The checks run on both: the public `_check` on the placeholder bundle (it
catches a mistake before it lands), and the private `_check` on the real bundle, as the first action of the machine. The cache helps the
checks; a plan is never cached.

### 3.2 `bundle.json`: the contract between an engine and the rules

`bundle.json` is the one file the checks and the programs read. A new engine writes the same file (section 4). Format, schema 1:

```json
{
  "schema": 1,
  "engine": {"name": "cdk", "library": "2.273.0", "cli": "2.1145.0", "assembly_major": 0, "cli_reads_major": 0},
  "missing_context": [],
  "stacks_named": ["buildrules-dns-zone", "buildrules-prod-site"],
  "env": {"label": "root//infra/site:placeholder", "placeholder": true, "account": "000000000000", "region": "us-east-1"},
  "stacks": [
    {
      "name": "buildrules-prod-site",
      "template": "assembly/buildrules-prod-site.template.json",
      "template_sha256": "<64 hex>",
      "template_bytes": 23456,
      "synthesizer": "legacy",
      "depends_on": ["buildrules-dns-zone"],
      "assets": [],
      "parameters": [],
      "outputs": ["BucketName", "DistributionId", "PublishRoleArn"],
      "execution_role": null,
      "resources": [
        {"id": "SiteBucket397A1860", "kind": "AWS::S3::Bucket", "deletion": "retain", "replace": "retain",
         "stateful": true, "taggable": true, "billable": true, "tags": {"infra:stack": "buildrules-prod-site"}}
      ]
    }
  ]
}
```

(`assembly_major` and `cli_reads_major` above stand for the numbers of the pinned versions; the golden test of section 6 holds the real
values. `stacks_named` lists the stacks that the package's `infra_stack` targets name.)

- `kind` is the engine's own kind string. For the cdk engine it is the CloudFormation type. The checks treat it as an opaque name.
- `deletion` and `replace` are the engine's retention, in neutral words: `retain`, `retain_except_on_create`, `snapshot`, `delete`, or
  `absent` when the template does not say. For CloudFormation they come from `DeletionPolicy` and `UpdateReplacePolicy`. `absent` is
  kept as is, so no check depends on a default that the service applies.
- `stateful`, `taggable` and `billable` come from the repository's `infra_kinds.toml` (section 3.3), not from the engine, so every engine
  is checked against the same reviewed list.
- The bundle holds no commit and no run: the runner gives those at run time, so the bundle stays cacheable.
- Keys are sorted and lists whose order means nothing are sorted, so the same synth gives the same bytes. The format changes additively
  only (rule B8): a new optional field whose absence keeps the old meaning; a reader ignores a field it does not know.

Reproducibility. The bundle's digest covers `bundle.json`, every template, `manifest.json`, the asset manifests and the assets. CDK says
logical ids are deterministic ("The deterministic behavior of this hash generation ensures that the generated logical ID value for each
construct remains the same every time that you perform synthesis", https://docs.aws.amazon.com/cdk/v2/guide/configure-synth.html) and
that the default asset hash is of the source contents (https://docs.aws.amazon.com/cdk/api/v2/docs/aws-cdk-lib.AssetOptions.html). It
does not say whether `tree.json` or asset metadata hold a path of the machine. The test `bundle_repro` (section 6) synthesizes twice at
two paths; each file it finds that differs is dropped from the digest or normalized, and the rule's README names each such file and why.

### 3.3 `_check`: the checks on a bundle

A test target. It runs the `tests` target (the app's jest tests, today's `jest_test` with its coverage floor) and the check tool (Zig,
`rules/infra/check.zig`, new) over the bundle. The tool reads two reviewed files of the package:

```toml
# infra_kinds.toml: every kind the app may make. A kind that is not here is refused.
[kinds."AWS::S3::Bucket"]
stateful = true          # holds data: needs retention (K4), and the plan refuses its replacement or removal (section 3.5)
taggable = true          # can carry the stable tag (K5)
billable = true
snapshot = false         # `snapshot` counts as retention only for kinds that support it

[kinds."AWS::CloudFront::Function"]
stateful = false
taggable = false
billable = true
```

```toml
# infra_exceptions.toml: each accepted finding, with its reason. An exception that matches no finding is itself a finding.
[[exception]]
stack = "buildrules-prod-site"
resource = "SiteRouter1A2B3C4D"
check = "K5"
reason = "CloudFront functions take no tags"
```

| | the check | red when |
|---|---|---|
| K1 | the assembly is complete | `missing_context` is not empty, or a name of `stacks_named` is not a stack of the bundle |
| K2 | the assembly schema major is at most the pinned CLI's | `assembly_major` is higher than `cli_reads_major`: a library newer than the CLI wrote the assembly |
| K3 | every kind is in `infra_kinds.toml` | a kind that is not listed, `Custom::*` and `AWS::CloudFormation::CustomResource` included: a custom resource runs code at deploy that no plan shows, so a person lists it on purpose |
| K4 | retention of stateful kinds | `deletion` is not `retain` or `retain_except_on_create` (or `snapshot` where the kinds file allows it), or `replace` is not `retain` (or `snapshot` where allowed). `absent` is a finding for both. Both attributes are needed: "If a resource is updated such that a new physical resource is created to replace the old resource, then the old resource is completely deleted, including from CloudFormation's scope" (https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/aws-attribute-deletionpolicy.html), and `UpdateReplacePolicy` is the attribute for replacement; its page lists the options Delete, Retain and Snapshot (https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/aws-attribute-updatereplacepolicy.html) |
| K5 | billable kinds carry the stable tag | a billable resource whose kind is not taggable, or a taggable resource without `infra:stack = <stack name>` (section 3.12) |
| K6 | no wildcard grant | an IAM statement with `Effect: Allow` and an action `*` (or `<service>:*`) or a resource `*` |
| K7 | the size limits | over 500 resources, a template over 1 MB, or, for a stack whose template the plan sends in the request (the legacy synthesizer), a template over 51,200 bytes. The limits page gives 500 resources, 1 MB for a template in S3 and 51,200 bytes for a template body in a CreateStack, UpdateStack or ValidateTemplate request (https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/cloudformation-limits.html); that the same 51,200 bytes holds for CreateChangeSet's template body is from memory, not checked (E13) |
| K8 | one environment | a stack whose account or region is not the bundle's, or an asset destination outside it |
| K9 | no assets where there is nowhere to put them | a stack with the legacy synthesizer and assets, or any stack with assets when `assets = False` |
| K10 | no nested stacks, no transforms | `AWS::CloudFormation::Stack`, or a template `Transform`. Change sets of nested stacks are a separate mode (`IncludeNestedStacks`, https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_CreateChangeSet.html) that the plan hash does not cover yet; a transform changes the template after the plan reads it |
| K11 | the exceptions file is current | an exception that matches no finding |
| K12 | no exports between stacks | an `Export` in `Outputs` or an `Fn::ImportValue`. Removing an export that another stack imports fails at deploy, after the approval. Stacks pass values through `infra_env` context, as the site stack takes the zone id |
| K13 | no secret in a template | a parameter with `NoEcho`, or a dynamic reference to a secret store (`{{resolve:secretsmanager:` or `{{resolve:ssm-secure:`). A secret never enters a template in this design, so the plan's property values (section 3.5) hold none |

K4 reads the template, not the source. `infra/site` sets retention with CDK's `RemovalPolicy.RETAIN`; that it writes both attributes is
from memory, not checked (E4): if it writes one only, `site_checks_pass` is red and the source sets the other.

Optional: `policy = ["AwsSolutions"]` adds cdk-nag packs to the synth. As of cdk-nag's main branch it registers its packs as validation
plugins and "writes violations to CDK's `policy-validation-report.json` in the cloud assembly" (https://github.com/cdklabs/cdk-nag); the
check reads that file. Whether the pinned version does the same is checked when it is pinned (the test `cdk_nag_report_present`). It is
engine-specific and stays optional.

### 3.4 The program contract

Every program of this design is a Zig program built pure (`rules/infra/programs/`, new) and wrapped by an effect rule of the release
machine design. It takes that design's flags (`--credentials DIR`, `--outputs DIR`, `--run ID`; its section 3.4.2) and its exit codes: 0
done, 1 failed, 2 refused before acting. It writes every declared output on exit 0, as that design requires. Its own flags:

| program | its own flags (every other flag is refused with exit 2) | output names |
|---|---|---|
| `_plan` | `--run-number N`, `--commit SHA`, `--allow-older N` | `plan` (tree), `review` (type `review`), `plan_hash`, `changes`, `effects` |
| `_apply` | `--plan DIR`, `--approved-plan-hash HEX` | `apply` (tree), `effects` |
| `_verify` | none | `verify` (tree), `stack_outputs` (`secret`), the public outputs, `effects` |
| `_drift` | none | `drift` (tree), `effects` |
| `_context` | none | `context` (tree), `effects` |
| `_assets` | none | `effects` |
| `infra_delegation` | `--expect NAMES` | `effects` |

The bundle, the stack name, the region and the account are not flags. They are fixed inputs of the effect target, part of its program's
runtime files, so a run cannot point a program at another bundle or stack. `--run` is the release machine design's attempt id; the
programs do not parse it, they use it only as an opaque string (in names and tokens, section 3.5). The run number and the commit come
from the action's `args` as `@run.number` and `@run.commit` (section 1.3).

How a program talks to AWS. It runs a pinned AWS CLI version 2 (a new pin by version, sha256 and size, as every native pin of this
repository) with argument arrays and reads its JSON output. `tools/deploy` works this way today (`apt_publish.zig` takes `--aws <path>`),
and its tests drive it with a stand-in `aws` (`tools/deploy/drivers/fake_aws.zig`). Two calls run the pinned `cdk` CLI with no
credential: the offline diff of the plan (section 3.5) and `bootstrap --show-template`. `_context` runs `cdk synth` with the read
credential (section 3.9), and `_assets` runs the pinned `cdk-assets`. No program runs `cdk deploy`. So there is no `cdk deploy` command
line to restrict: every option of that command (`--no-rollback`, `--hotswap`, `--hotswap-fallback`, `--method`, `--force`, `--parameters`,
`--import-existing-resources`, `--revert-drift`, `--express`, `--rollback-trigger-alarm-arns`, `--change-set-name`, `--require-approval`
and the rest of https://docs.aws.amazon.com/cdk/v2/guide/ref-cli-cmd-deploy.html) is an unknown flag to the apply program and is refused,
one test each.

`_plan`, `_apply` and `_assets` keep the release machine design's start rule for `deploy` and `publish` (its section 3.4.1, point 5):
without `--credentials`, a start by a person is a dry run, and with `--run` and no `--credentials` it refuses. That rule does not cover a
`live_check`. The `live_check` programs of this design that call AWS (`_verify`, `_drift`, `_context`) cannot read anything without a
credential, so without `--credentials` they refuse with exit 2.

The credential file. Each credential is one file in `--credentials DIR`, named as the credential, holding the JSON that an AWS
`credential_process` prints: `Version` 1, `AccessKeyId`, `SecretAccessKey`, `SessionToken`, `Expiration`
(https://docs.aws.amazon.com/sdkref/latest/guide/feature-process-credentials.html). A person makes one from their own session with `aws
configure export-credentials --format process` ("Display credentials as JSON output, in the schema expected by the `credential_process`
config value", https://docs.aws.amazon.com/cli/latest/reference/configure/export-credentials.html). The program refuses, with exit 2,
before any call: a file with no `SessionToken` or no `Expiration` (a long-lived key), and one whose remaining life is shorter than the
program's longest wait (its poll bound, sections 3.5 and 3.6) plus five minutes.

The children's environment. The program starts each child with exactly the variables below and no other. It keeps its scratch directory,
with the credential file in it, only while it runs, and removes it on every exit path.

| variable | `aws`, `cdk-assets`, the `cdk synth` of `_context` | the offline `cdk` calls (diff, `bootstrap --show-template`) | why |
|---|---|---|---|
| `PATH` | the pinned tools' directories | the same | |
| `HOME`, `TMPDIR` | a scratch directory | another scratch directory | no `~/.aws`, and no SSO token cache, which is "cached to disk under the `~/.aws/sso/cache` directory" (https://docs.aws.amazon.com/sdkref/latest/guide/feature-sso-credentials.html) |
| `AWS_SHARED_CREDENTIALS_FILE` | a file in the scratch directory, mode 0600, written from the credential's JSON | an empty file | the one credential the child can find, or none (https://docs.aws.amazon.com/sdkref/latest/guide/file-location.html) |
| `AWS_CONFIG_FILE` | a file in the scratch directory with the region only | an empty file | no profile from the host |
| `AWS_EC2_METADATA_DISABLED` | `true` | `true` | "This behavior can be disabled by setting the `AWS_EC2_METADATA_DISABLED` environment variable to `true`" (https://docs.aws.amazon.com/sdkref/latest/guide/feature-imds-credentials.html) |
| `CDK_DISABLE_VERSION_CHECK`, `CDK_DISABLE_CLI_TELEMETRY` | `1`, `true` (for `cdk`) | `1`, `true` | |

Not set, so not used: `AWS_PROFILE`, `AWS_ACCESS_KEY_ID` and the other key variables, `AWS_WEB_IDENTITY_TOKEN_FILE`, and the container
credential variables `AWS_CONTAINER_CREDENTIALS_RELATIVE_URI` and `AWS_CONTAINER_CREDENTIALS_FULL_URI`
(https://docs.aws.amazon.com/sdkref/latest/guide/feature-container-credentials.html). The JavaScript SDK that `cdk` and `cdk-assets` use
checks, in order, the environment, SSO, the shared files, a process, a web identity token file, the container and the instance metadata
(https://docs.aws.amazon.com/sdk-for-javascript/v3/developer-guide/setting-credentials-node.html); with this environment only the shared
file can have a value. The credential is never in `argv`, an output or a log. The program reads no configuration from its own
environment (rule S2): these variables are what it sets for its children, to hide the host from them.

### 3.5 `_plan`: a saved change set and the text a person approves

The plan is the prepare phase of a deploy. It copies what CDK itself offers for an approval process: "`prepare-change-set` – Create change
set but don't perform deployment. This is useful if you have external tools that will inspect the change set or if you have an approval
process for change sets" (https://docs.aws.amazon.com/cdk/v2/guide/ref-cli-cmd-deploy.html), and the prepare-then-deploy actions of CDK
Pipelines ("to first create a change set and then execute it", https://github.com/aws/aws-cdk, `packages/aws-cdk-lib/pipelines/README.md`).
It calls CloudFormation itself so that it controls the name, reads by ARN, and never executes.

1. Read the credential file (section 3.4). Call `sts get-caller-identity`; refuse unless the account equals the bundle's (the held steps
   do the same today, `checkCaller` in `held/steps.ts`).
2. `describe-stacks`. The stack's status decides the change set type, or a refusal:

   | status | the plan |
   |---|---|
   | no stack | `CREATE`. "If you create a change set for a new stack, CloudFormation creates a stack with a unique stack ID, but no template or resources. The stack will be in the `REVIEW_IN_PROGRESS` state until you execute the change set" (https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_CreateChangeSet.html) |
   | `REVIEW_IN_PROGRESS`, no template | `CREATE` again on the same stack: a plan that was never applied left it. That CloudFormation takes a second `CREATE` change set on such a stack is from memory, not checked (E6) |
   | `CREATE_COMPLETE`, `UPDATE_COMPLETE`, `UPDATE_ROLLBACK_COMPLETE`, `IMPORT_COMPLETE` | `UPDATE`. That the last two take an `UPDATE` change set is from memory, not checked (E12, E15) |
   | `ROLLBACK_COMPLETE` (a create that failed) | refused, exit 2: "delete the stack with `_recover`" |
   | `UPDATE_ROLLBACK_FAILED` | refused, exit 2: "run `_recover`"; such a stack "can't be updated, but it can be rolled back to a working state (`UPDATE_ROLLBACK_COMPLETE`)" (https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/using-cfn-updating-stacks-continueupdaterollback.html) |
   | any other status (every `*_IN_PROGRESS`, every `*_FAILED` not above, `DELETE_*`, `IMPORT_ROLLBACK_*`) | refused, exit 2, with the status |

3. No older run, if E7 allows it. The release machine design ties a rollback flag to a manual run (its check C12); this is that flag for
   infrastructure. The stack's `ChangeSetId` ("The unique ID of the change set", https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_Stack.html)
   is taken to name the change set that last changed the stack, and that change set to stay describable after it ran; both are from
   memory, not checked (E7). If E7 shows both, the plan reads that change set's description (step 4 writes it): when its `run_number` is
   higher than `--run-number`, the plan refuses with exit 2 unless `--allow-older <that number>` is given; when the description has no
   `run_number` (a change made outside any machine), the plan goes on and says so in `effects`. If E7 does not show both, this step is not
   built, and the order of runs is the runner's alone: it runs one run of a machine at a time, and a newer queued run replaces an older
   queued one (the release machine design, section 6).
4. `create-change-set` with:
   - name `infra-<run number>-<first 12 hex of sha256 of the run id>`. A change set name "can contain only alphanumeric, case sensitive
     characters, and hyphens. It must start with an alphabetical character and can't exceed 128 characters" (CreateChangeSet page). The
     run id holds the attempt, so each attempt gets its own name. The mapping is one tested function (`changeset_name`, section 6).
   - `ClientToken` equal to the name, so a repeat of this one call makes no second change set, and a new attempt makes a new one. That
     the token works so is from memory, not checked (E6).
   - description `run_number=<n> commit=<sha> run=<run id> bundle=<digest>`. The API allows 1 to 1,024 characters; a longer one is
     refused, never cut.
   - the template body from the bundle, or for a stack of the default synthesizer the template URL that its asset manifest names (from
     memory, not checked, E8).
   - capabilities: `CAPABILITY_IAM` and `CAPABILITY_NAMED_IAM` when the bundle holds an IAM kind; never `CAPABILITY_AUTO_EXPAND` (K10).
   - `RoleARN`: the stack's CloudFormation execution role (section 3.10). It is "an IAM role that CloudFormation assumes when executing
     the change set" (CreateChangeSet page); the same page says CloudFormation keeps using it for later operations on the stack.
   - `OnStackFailure`: `DELETE` for `CREATE`, `ROLLBACK` for `UPDATE`. So a failed first create leaves no stack behind: resources with
     `Retain` stay, and resources with `RetainExceptOnCreate` are deleted with it, since "If the stack operation that created the resource
     is rolled back, CloudFormation deletes the resource" (the DeletionPolicy page). And the apply passes no `DisableRollback`: "If this
     parameter is specified, the `DisableRollback` parameter to the ExecuteChangeSet API operation must not be specified" (CreateChangeSet
     page).
   - no `Tags`: change set tags are stack tags, and "CloudFormation also propagates these tags to resources in the stack" (CreateChangeSet
     page), so a per-run tag would change every taggable resource on every run (section 3.12).
5. Wait for the change set by polling `describe-change-set`: at most 120 polls, the delay between them an injected value (5 seconds in
   use, zero in tests). CDK notes that "If no changes are detected, an empty change set is still created" (the cdk deploy page); what
   CloudFormation reports for it is not stated in the pages read (E9). Until E9 records the exact `Status` and `StatusReason` of an empty
   change set, the plan treats `CREATE_COMPLETE` with no changes as `changes = false`, and every `FAILED` as a failure: exit 1 with the
   reason. After E9, a `FAILED` change set whose reason equals the recorded text is also `changes = false`; any other `FAILED` stays a
   failure.
6. Read back by ARN: `describe-change-set --change-set-name <arn> --include-property-values`, every page, and `get-template
   --change-set-name <arn> --template-stage Original`. Both accept an ARN (https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_DescribeChangeSet.html,
   https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_GetTemplate.html). The template must be the bundle's template,
   compared as canonical JSON; if it is not, someone changed what the change set holds.
7. The diff a person reads. `get-template` of the live stack (`Original`), written to a file at a fixed path in a scratch directory; then
   the pinned `cdk diff --template <that file> --app <the assembly> --no-color <stack>`, with no credential and no network. The diff page
   says `--template` takes the path of a template and implies the `template` method (https://docs.aws.amazon.com/cdk/v2/guide/ref-cli-cmd-diff.html).
   The held steps show this diff today before `--require-approval broadening`. That it prints the IAM statement and security group tables
   with no credential, and the same bytes at two paths, is from memory, not checked; farm tests settle both with no account
   (`plan_txt_shows_iam_widening`, `diff_text_stable`, section 6). CDK Pipelines asks the same question before a deploy:
   `ConfirmPermissionsBroadening` checks "if the upcoming deployment would add any new IAM permissions or security group rules" (the
   pipelines README above).
8. Refusals in the plan. The plan writes them into `plan.json` and `review.txt`, and the apply refuses any plan that holds one:
   - a stateful resource (by `infra_kinds.toml`) with `Replacement` `True` or `Conditional` (the field's values are "`True | False |
     Conditional`", https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_ResourceChange.html);
   - a stateful resource with `Action` `Remove` whose live `DeletionPolicy` is not a retention: the live template is what decides;
   - an `Action` of `Import` (only the held `_import` does that), `Dynamic` or `SyncWithActual` (a person cannot read what it will do).

   A person who means to replace a stateful resource does it with a held step, not with the machine.
9. `plan_hash`: sha256 of the canonical JSON of `{schema, stack, stack_id, change_set_arn, change_set_type, template_sha256 (of the
   template read back in step 6), changes (step 6, sorted by logical id, property values included), parameters, capabilities, role_arn,
   on_stack_failure, diff_sha256 (of the text of step 7), refusals}`. No time, no status, no request id.
10. Outputs. `plan/plan.json` holds all of step 9's fields. `review/review.txt` is the same in words, in this order: refusals, removals,
    replacements, the IAM and security group tables, then additions and changes, then the hash. `changes` is `true` or `false`.
    `effects`: `sent change-set <name>`. When there are refusals, the plan exits 1 after it writes its outputs.

On every exit after step 4 other than 0 with `changes = true` (a refusal, a mismatch in step 6, a failure, the poll bound, no changes),
the plan deletes its own change set before it exits (`delete-change-set` by ARN), so no change set that no person can approve is left
for an execute credential to find. The plan credential holds `DeleteChangeSet` for that (section 3.10). A plan whose change set waits for
an approval that never comes leaves it; CloudFormation deletes it at the stack's next execute (section 3.6).

The plan credential cannot execute (section 3.10), and the program has no call that executes: the test `plan_never_executes` reads the
stand-in's log.

### 3.6 `_apply`: execute exactly the approved change set, or refuse

The execute phase. It runs only after a person approved this run's plan (`approval = "person"`), and it checks again what it executes.

1. Read the credential file; caller account check, as the plan.
2. Read `--plan DIR`. Refuse unless `--approved-plan-hash` equals `plan_hash` in `plan.json`.
3. Refuse when `plan.json` holds a refusal. When `changes` is `false`, write the outputs and exit 0 with `present no-change`.
4. Recompute the hash from the account: `describe-change-set` and `get-template --template-stage Original` by the ARN in `plan.json`,
   `get-template` of the live stack, the same offline diff, and the same function as plan step 9. Refuse unless it equals
   `--approved-plan-hash`. This guards the account side: what the ARN names now is what was planned. It does not show that a person saw
   it; that is the runner's part (section 3.13, item 2).
5. Refuse unless `ExecutionStatus` is `AVAILABLE`: "a change set might be in an `UNAVAILABLE` state because CloudFormation is still
   creating it or in an `OBSOLETE` state because the stack was already updated" (DescribeChangeSet page). `OBSOLETE` means the stack
   changed after the plan, by another apply or by any other update. The fix is a new plan: a person's "again" of the plan action, which
   then needs a new approval.
6. `execute-change-set --change-set-name <arn>` with `ClientRequestToken` equal to the change set name. The call accepts the ARN ("The
   name or Amazon Resource Name (ARN) of the change set that you want use to update the specified stack",
   https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_ExecuteChangeSet.html), so no lookup by name can be raced.
7. Wait until the stack is in a final state: at most 270 polls of `describe-stacks` by the stack id in `plan.json` (a stack deleted by
   `OnStackFailure` `DELETE` is still visible by its id; from memory, not checked, E12), the delay an injected value (10 seconds in use,
   zero in tests). Then read the stack's events for this request token (that each event of the operation carries the
   `ClientRequestToken` of the execute is from memory, not checked, E10):

   | final state | exit | what it means, and the fix |
   |---|---|---|
   | `CREATE_COMPLETE`, `UPDATE_COMPLETE` | 0 | done |
   | `UPDATE_ROLLBACK_COMPLETE`, `DELETE_COMPLETE` (a failed create with `OnStackFailure` `DELETE`) | 1 | failed and rolled back; a new change, or an "again" of the plan |
   | `UPDATE_ROLLBACK_FAILED`, `ROLLBACK_FAILED`, `DELETE_FAILED`, `ROLLBACK_COMPLETE` | 1 | failed and not clean; `_recover` (section 3.11) |
   | any other state when the bound is reached | 1 | unknown; `_verify` reads the state later |

8. Outputs: `apply/apply.json` (the final status, the events, the output names; the output values go only to `_verify`'s secret
   output), `effects`: `sent execute <change set name>`.

Two plans of one stack. In the release machine design a run that waits for a person is not in flight, so a second run of the machine can
start and make a second plan while the first waits. "When you execute a change set, CloudFormation deletes all other change sets
associated with the stack because they aren't valid for the updated stack" (ExecuteChangeSet page). So when two plans wait, the first one
applied makes the other's change set disappear, and the other apply refuses at step 4. A person can still be shown a plan that is already
dead; approving it gives a refusal, not a wrong deploy. No lock is needed for correctness, and this design adds none (rule B20).

### 3.7 `_verify`: what runs is what was built

A `live_check` with the read credential. It passes when:

- the stack's status is `CREATE_COMPLETE`, `UPDATE_COMPLETE`, `UPDATE_ROLLBACK_COMPLETE` or `IMPORT_COMPLETE`: the last two are
  states a stack keeps after a rollback or an import when no later change came, and the next check is what proves the stack is right;
- `get-template` (`Original`) of the live stack equals the bundle's template as canonical JSON, so what runs is what was built;
- the stack's output names equal the bundle's.

It writes the stack outputs as the `secret` output `stack_outputs` (an output can hold an account id or an ARN), and each key of
`public_outputs` as a value output: one line, at most 4 KiB (the release machine design's limit), a list sorted and joined by commas.
The release machine design keeps a `secret` output in the runner's own store and gives it only to actions with the same credentials (its
section 3.5 and check C8).

### 3.8 `_drift`: changes made outside the stack

A `live_check` with its own credential, `<prefix>-drift`, usually in a machine of its own on a `schedule` trigger. It starts drift
detection, waits for it, and fails when a resource has drifted. CloudFormation "only determines drift for property values that are
explicitly set", allows detection on stacks in `CREATE_COMPLETE`, `UPDATE_COMPLETE`, `UPDATE_ROLLBACK_COMPLETE` and
`UPDATE_ROLLBACK_FAILED`, and reports a kind without support as `NOT_CHECKED`
(https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/using-cfn-stack-drift.html). `drift/drift.json` lists each
`NOT_CHECKED` resource, so the limit is visible.

Drift detection is a call that starts an operation and stores its result in CloudFormation. It changes no resource, but it is not a pure
read, so `_drift` is apart from `_verify`, with a credential that holds only `DetectStackDrift`, the calls that read its result, and the
reads of each kind that detection needs (which reads those are is not checked, E17). Section 3.13 asks the release machine design to
allow this in a `live_check`.

### 3.9 `_context`, `_assets` and `infra_delegation`

`_context`, a `live_check` with the read credential. It synthesizes the app twice: once as `infra_app` does, and once with the keys in
the environment's `looked_up` removed from context and lookups on, so the app takes its lookup branch and the CLI asks the account. It
fails when the two templates differ, and writes the second synth's lookup results and the template difference as the `context` tree. It
never writes a file in the tree: a person copies a changed value into the private `infra_env`. It is the one check of the declared
values against the account (rule B20: fix the value at its source, check it once at deploy): a person runs it when they change the
environment, or a machine runs it before a plan. A schedule is optional. It is the only program whose `cdk` child holds a credential.

`_assets`, a `publish`, declared only with `assets = True`. It runs the pinned `cdk-assets` over the bundle's assembly, in the form its
README gives (`cdk-assets /path/to/cdk.out [ASSET:DEST]`) with the children's environment of section 3.4. "If the indicated asset already
exists in the given destination location, it will not be packaged and uploaded" (https://github.com/aws/aws-cdk-cli,
`packages/cdk-assets/README.md`), which is what makes it idempotent. Which roles it assumes from the asset manifest is from memory, not
checked (E8). `infra/site` has no assets (K9), so `_assets` and its tests come with the first stack that has assets.

`infra_delegation(name, env, machines)`, a `live_check` with no credential and the network name `dns`. It asks public DNS for the name
server records of the environment's `domain` and passes when they equal `--expect` (a comma-separated list), compared without case,
trailing dots and order.

### 3.10 Credentials, and the held bootstrap

The boundary is not the program. A program cannot tell a credential that the runner gave from one a person made. The boundary is the
trust policy of each role: it trusts only the runner's identity. The runner can put the run id in a session tag (session tags can come
from a web identity token's `https://aws.amazon.com/tags` claim, and a role whose provider passes them needs `sts:TagSession` in its trust
policy, https://docs.aws.amazon.com/IAM/latest/UserGuide/id_session-tags.html); that the account's audit log then records the tag with
each call is from memory, not checked (E16). Until the runner can issue credentials (Q3), a person makes the file from their own session.

| credential | action | may | may not |
|---|---|---|---|
| `<prefix>-plan` | `_plan` | `CreateChangeSet`, `DescribeChangeSet`, `DeleteChangeSet`, `DescribeStacks`, `GetTemplate` on this stack; `iam:PassRole` of this stack's execution role | `ExecuteChangeSet`, `UpdateStack`, `DeleteStack`, any resource API |
| `<prefix>-execute` | `_apply` | `ExecuteChangeSet`, `DescribeChangeSet`, `DescribeStacks`, `DescribeStackEvents`, `GetTemplate` on this stack | `CreateChangeSet`, `DeleteChangeSet`, `UpdateStack`, `DeleteStack`, `iam:PassRole`, any resource API |
| `<prefix>-read` | `_verify`, `_context` | describe and get calls on this stack, and the reads that the environment's lookups need | any write |
| `<prefix>-drift` | `_drift` | `DetectStackDrift` and the calls that read its result on this stack, the reads drift detection needs | any other write |
| `<prefix>-assets` | `_assets` | write the bootstrap bucket and repository (CDK's file and image publishing roles, https://docs.aws.amazon.com/cdk/v2/guide/bootstrapping-env.html) | any CloudFormation call |
| the execution role | CloudFormation only | the resource writes the stack needs, by name prefix | (it trusts only the CloudFormation service) |

This splits plan from execute without CDK's bootstrap. CDK's own deploy role is one role for both, and the template history on the
bootstrapping page says "this role is effectively an administrator"; stacks of the default synthesizer accept that limit first (Q5).
`ExecuteChangeSet` with no `iam:PassRole` is expected to work because the role was given when the change set was made; that is from
memory, not checked (E10). Whether IAM can limit `ExecuteChangeSet` and `DeleteChangeSet` to change sets named `infra-*` is not checked
(E18).

What a person who steals one credential gets. With `-plan`: change sets that nothing executes without an approved hash, plus the
deletion of change sets on that stack, which can stop a deploy but not change one. With `-execute`: the execution of a change set that
already exists on that stack. The plan deletes every change set it made that no person can approve (section 3.5), so what remains is a
change set that waits for an approval; executing it early deploys a plan that a person was about to read. The trust policy, which lets
only the runner take the role, is what stops that.

The held bootstrap. `infra_env(...)` with `placeholder = False` declares `:<env>_bootstrap`, a program that only a person runs, with `buck2
run`. It makes what the effect programs need in an account and nothing else:

- the CloudFormation execution role of each stack, and the credential roles of the table above, each trusting the runner's identity, with
  `sts:TagSession` (until Q3 is answered, each trusts the person's own role instead);
- for stacks of CDK's default synthesizer, CDK's own bootstrap, from the template that the pinned CLI prints (`cdk bootstrap
  --show-template`, https://docs.aws.amazon.com/cdk/v2/guide/bootstrapping-env.html), with termination protection. "If a bootstrap
  stack is deleted, the AWS resources that were originally provisioned in the environment to support CDK deployments will also be
  deleted" (same page). The programs of this design need no CDK bootstrap for stacks of the legacy synthesizer: the plan sends their
  template in the request, and K9 keeps assets out of them.

It keeps the held-step rules of this repository: a dry run unless `--apply`; no `--force`; it refuses unless the caller's account equals
the environment's; it refuses `--run` (a start by the runner); it reads only a credential file given with `--credentials`. The dry run
prints the sha256 of each template, the environment, and the diff against what the account has, from read calls only.

### 3.11 Stack states a run cannot fix

| state | what happens | the held step |
|---|---|---|
| `REVIEW_IN_PROGRESS` with no template | a `CREATE` plan was never applied | none: the next plan makes a `CREATE` change set on it (E6); if that fails, `_recover --delete` (that such a stack can be deleted is from memory, not checked, E14) |
| `ROLLBACK_COMPLETE` | a first create failed without `OnStackFailure` `DELETE` (a stack made before this design) | `_recover --delete`: deletes the stack; retained resources stay. That such a stack must be deleted before it is made again is from memory, not checked (E14) |
| `UPDATE_ROLLBACK_FAILED` | a rollback failed | `_recover --continue-rollback [--skip <logical id>]...`: `ContinueUpdateRollback`. "Specify only resources that went into the `UPDATE_FAILED` state during the `UpdateRollback` and not during the forward update"; a skipped resource is then out of step with the template (the ContinueUpdateRollback page above). The dry run lists the candidates |
| a retained resource with no stack | the stack was deleted; the retained bucket blocks a new create (`infra/site/README.md`, "Undo") | `_import --resource <logical id>=<physical id>`: an `IMPORT` change set. "Each resource to import must have a `DeletionPolicy` attribute for the import operation to succeed" (https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/import-resources-manually.html); K4 already demands one. Whether S3 buckets and hosted zones support import, and whether an `IMPORT` change set can make a stack that does not exist, are not checked (E15); the dry run refuses a kind whose type description says it has no import |
| drift | someone changed a resource outside the stack | none automatic: `_drift` reports it; the person changes the source to match, or undoes the change by hand |

Each held step is a dry run by default, prints the plan of what it would do, and takes `--apply`. None is ever an action of a machine:
held programs are plain program targets, not effect targets, so a machine that names one can only build it (the release machine design's
class rule, its section 3.2).

### 3.12 The run id, and what marks a resource as the stack's

A per-run tag on every resource is refused (plan step 4): change set tags propagate to resources, so every run would change every
taggable resource, and a run with no change would never be empty. Instead:

- a stable tag in the template, `infra:stack = <stack name>`, on every taggable resource. The app adds it with one line per stack
  (`Tags.of(stack).add('infra:stack', stack.stackName)`), and K5 refuses a taggable resource without it. It is written at create and
  never changes after;
- CloudFormation's own system tags on resources whose kind supports them (the resource schema's `tagging.cloudFormationSystemTags`,
  https://docs.aws.amazon.com/cloudformation-cli/latest/userguide/resource-type-schema.html);
- the run in the change set's name and description, in the stack's events (each event names the request token, E10), in the runner's records
  (section 2), and, if E16 shows it, in the account's audit log.

So "which run made this resource" is answered from the stack's events and the run records, not from a tag. The proof stack checks that
a run with no change gives an empty plan (E11).

### 3.13 What this needs from the release machine design

Five additions, each additive to that design's formats. Items 2 and 3 are what make the hash binding a gate. A runner without item 2
has no gate: an "again" of the plan after an approval gives the apply a hash that no person saw. So the real machine does not run before
the runner has items 2 and 3 (section 7, step 9).

1. A `deploy` in two phases. That design's `deploy` "sets the desired version of a running service", and its question Q1 leaves room for
   infrastructure as a `live_check` that makes a saved plan, an approval, and a `deploy` that applies it. Here the plan cannot be a
   `live_check`: it creates a change set, which is a write to CloudFormation, and a `live_check` "writes nothing outside its outputs". So
   both `_plan` and `_apply` are `deploy` targets, two targets with two credentials, as the open and commit of that design's two-phase
   publish are two actions: `_plan` writes a saved plan in the service and changes nothing that runs; `_apply` applies only a saved plan it
   is given. `_plan` declares `rollback_flag = "--allow-older"`, so that design's check C12 allows the flag only in manual runs; its value
   is a run number, where C12 has a version in mind. `_apply` declares `rollback_flag = None`: it applies what the plan made. Neither is
   idempotent, so neither takes `retry`.
2. An approval binds to what the person saw. When a person approves an action, the runner records the digest of each output that the
   action's arguments reference (here `@site_plan.plan` and `@site_plan.plan_hash`), and submits the action only while they are the same.
   Without this, an "again" of the plan after the approval would give the apply a plan no one approved. It is runner policy and needs no
   field in the plan; for an action whose referenced outputs do not change, it is what approval means today.
3. A `review` output type, beside value, tree and `secret`: a tree that holds `review.txt`. Before an approval, the runner shows the person the file
   `review.txt` of each `review` output that the action to approve references, through its own outputs. Here the apply references
   `@site_plan.plan`, so the runner shows `site_plan`'s `review`. A runner that does not know the type refuses the plan (an unknown output
   type), so it never asks for an approval without showing the text.
4. A `live_check` may start a check in the service that stores only the check's own result, as `sign` may write a transparency log:
   drift detection (section 3.8).
5. An effect rule may declare `needs_approval = True` in `EffectInfo`, and a new check (C16) refuses an action of such a target without
   `approval = "person"`. `infra_stack` declares it on `_apply` unless `approval = None` with a `reason`.

## 4. The swap to ucdk

The rule interface does not name an engine, so the swap is per stack: `engine = "ucdk"`, and the app source rewritten to ucdk's own SDK.
There is no plan to mirror CDK's construct API (Q7). Copying CDK's API would make ucdk carry AWS's words, and a CloudFormation interpreter
inside ucdk would have to run every kind, intrinsic and rollback rule we use; neither is proposed.

What stays the same for the person and the machine: the target names; the release machine and its arguments; the program flags and exit
codes; the credential names and the file format; `bundle.json`; the approval bound to `plan_hash`, with the hash recomputed at apply; the
`review.txt` layout; the checks K1 to K13; the run records.

What is new work in ucdk (none of it exists today):

1. A build action: the SDK program writes `bundle.json` and its own plan inputs, as a pure build with no credential and no network.
   Build and effect are separate steps.
2. A plan program: a saved plan with `plan_hash` and the `review.txt` text.
3. An apply program that plans again and compares: it plans from the world as it is, and refuses unless the hash equals the approved
   one. That is the semantics the apply contract already has (section 3.6, step 4: recompute from the account, refuse on mismatch); for
   CloudFormation the recompute reads the change set, for ucdk it plans again. Then ucdk's own rules: write-ahead apply, closed-world
   delete, retained kinds kept by default, and the run id in its stamp on a resource, which is a claim on the resource and never an
   authority to delete it.
4. A verify program with the same output names: the live state equals what the bundle declares, drift reported, read-only.
5. A home for its state and its backup. CloudFormation keeps that state for the cdk engine.
6. Credentials without CloudFormation: there is no execution role to split plan from execute, so ucdk needs its own per-phase grants.
7. Adopting a live stack, for example the retained zone and bucket of this repository's website. The first ucdk stack is a new stack;
   moving a live one needs its own plan and the owner's approval (Q7).

What ucdk must pass before any stack moves: the conformance suite of section 6, the same suite that runs against the cdk engine.

## 5. The earlier resource model: what CDK keeps and loses

This project's earlier cloud tooling had a resource model with rules of its own; those rules are the measure for an engine. The table
says which of them the cdk engine keeps, which it loses, and what stands in until ucdk.

| rule of the earlier model | with the cdk engine | what stands in |
|---|---|---|
| each primitive is one kind of the provider | kept: CloudFormation types are the kinds | K3 against `infra_kinds.toml`; the check sees kinds, not constructs |
| composites as data, to any depth, with refusals of a cycle and of too many primitives | lost: CDK composites are code | CDK's own errors at synth, and the 500-resource limit (K7) |
| delete only what both the state record and the object's stamp name; a sweep for leaked objects | lost: CloudFormation has the stack record only | stack-scoped ownership, the stable tag and the system tags (section 3.12), `_verify`; no leak sweep until ucdk |
| retention at every depth | partly kept: per resource, both policies | K4, and the plan's refusal of a replacement or removal of a stateful resource (section 3.5, step 8); no inheritance by depth |
| closed-world delete | kept for what the template owns | the change set lists every removal, the person sees it, the hash binds it; `_drift` (section 3.8) for the rest |
| clouds are values, never names in a rule | lost inside the cdk engine | the rule layer names no cloud; no rule branches on a cloud's name |
| bootstrap is a verb a person runs with their own credentials | kept | `:<env>_bootstrap` (section 3.10) |
| fake clouds as the executable specification | lost: there is no CloudFormation fake to trust | in layers: the jest template assertions and K1 to K13 (what we declare); a stand-in `aws` that tests only our programs' logic, and is not a cloud; the change set, which is AWS's own check of the template; `_verify`; one proof stack (Q2) |
| the validation run id on every billable resource, refused rather than rewritten when malformed | lost by choice (section 3.12) | the stable tag, the change set name and description, the run records; a description too long is refused, never cut |
| apply only the plan that was approved, by its hash | kept, and it is ours | sections 3.5, 3.6 and 3.13 |
| write-ahead apply | lost: CloudFormation keeps its own events and rolls back | returns with ucdk (section 4) |

## 6. Tests

Each test is in the component's own language (rule T11): Zig for the rule tools and programs, Starlark refusal targets for the rules (as
`rules/rust/refusal.bzl` does), jest only for the app sources. The fixtures are small CDK apps in `rules/infra/tests/apps/`. A fixture
that must fail is declared as `rules/rust/refusal.bzl` declares its cases: a target that is green only when the refusal happened with the
expected reason, beside an accepted case, so that a check that refuses everything is red too. Fixtures that fail on their own sit outside
the pull request's query, and a target the query cannot analyze fails by name (rule B6).

None of these tests reaches a cloud. The farm tests run in the farm's sandbox, which has no network. The program tests drive a stand-in
`aws`: the shape of `tools/deploy/drivers/fake_aws.zig`, with `cloudformation` and `sts` verbs, its state in a scratch directory, every
call logged with the key id it saw and its environment.

The synth and the bundle (farm):

| test | what it proves | red when |
|---|---|---|
| `synth_lookup_refused` | a fixture app with `HostedZone.fromLookup` and no zone id in context fails the build with the key in the message | `--no-lookups` is dropped from the synth |
| `manifest_missing_refused` | a hand-written assembly whose `manifest.json` lists `missing` is recorded by the bundle tool and refused by K1 | the bundle tool stops reading `missing`, or K1 is removed |
| `k1_stack_not_in_bundle_refused` | an `infra_stack` that names a stack the assembly does not hold is refused by K1 | the stack-name check is removed |
| `synth_env_is_empty` | a fixture app that writes the names of its environment variables and the listing of `~/.aws` into a template property, synthesized with canary `AWS_*` variables and a canary `~/.aws` in the action's environment: the property holds exactly the variables of section 3.1 and an empty home | the rule passes the host environment or home through |
| `synth_no_network` | the synth passes in the sandbox with no network, and its log holds no line of a failed connection | the synth needs the network (a version check, a notice, a lookup) |
| `context_values_are_strings` | a fixture app that writes `typeof` of a context value into a property gets `string` | context reaches the app as another type |
| `cdk_context_file_refused` | an app with `cdk.context.json` among its sources fails analysis | the refusal is removed |
| `bundle_repro` | two synths of one app at two paths give the same digest | a file of the assembly holds a path or a time |
| `bundle_clock_refused` | a fixture whose app puts the time into a property fails the repro comparison | the repro test compares less than the digest |
| `bundle_golden` | `bundle.json` of the fixture equals a committed golden byte for byte; a format change moves the golden in the same change (rule T19) | the format changes without its golden |
| `schema_major_refused` | an assembly with a major version above the pinned CLI's is refused by K2 | the bundle tool stops recording the version, or K2 is removed |
| `effects_on_placeholder_refused` | an effect target over a placeholder environment fails analysis | the guard is removed |
| `public_output_name_refused` | a `public_outputs` key with a capital, and one that collides with `verify`, fail analysis | the name check is removed |
| `cdk_nag_report_present` | with `policy = ["AwsSolutions"]`, the pinned cdk-nag writes the report file the check reads | the pinned version writes no such file |

The checks (farm), each beside an accepted case:

| test | red when |
|---|---|
| `k4_destroy_refused`, `k4_replace_policy_refused` (a bucket with `DeletionPolicy` `Retain` and `UpdateReplacePolicy` `Delete`), `k4_absent_refused`, `k4_excepted_accepted` | K4 reads one attribute only, takes `absent` as a default, or ignores the exceptions |
| `k11_stale_exception_refused` | an exception that matches nothing passes |
| `k3_kind_not_listed_refused`, `k3_custom_resource_refused` | K3 is removed or skips custom resources |
| `k5_untaggable_billable_refused`, `k5_stable_tag_missing_refused` | K5 is removed |
| `k6_wildcard_action_refused`, `k6_wildcard_resource_refused` | K6 is removed |
| `k7_legacy_template_too_large_refused`, `k7_too_many_resources_refused` | K7 is removed |
| `k8_other_account_refused`, `k9_assets_on_legacy_refused`, `k10_nested_stack_refused`, `k10_transform_refused`, `k12_export_refused`, `k12_import_value_refused`, `k13_noecho_refused`, `k13_secret_reference_refused` | the check is removed |
| `site_checks_pass` | `infra/site`'s own bundle has a finding that no exception covers |

The programs (Zig, stand-in `aws`):

| test | what it proves | red when |
|---|---|---|
| `missing_credential_refused`, `long_lived_key_refused`, `short_life_credential_refused` | exit 2, the message equal to the expected text, no call to the stand-in | the program reads the file late, accepts a key with no session token, or ignores the expiry |
| `runner_start_without_credentials_refused`, `dry_run_changes_nothing` | the release machine design's start rules | a runner start without the file acts, or a dry run writes |
| `children_env_exact` | with canary key variables, `AWS_PROFILE`, a web identity token file, the container variables and a canary `~/.aws` in the program's own environment, the stand-in logs exactly the variables of section 3.4 for each child and only the credential's key id | the program passes any host variable or home to a child |
| `offline_cdk_has_no_credential` | the `cdk diff` child's credential files are empty | the program gives the credential to an offline `cdk` call |
| `scratch_removed` | after exit 0, 1 and 2 the scratch directory and its credential file are gone | a path does not clean up |
| `credential_not_in_argv_or_log` | the secret's bytes are in no child's `argv` and in no output; the full log is compared by equality | the program logs or passes the secret |
| `account_mismatch_refused` | the caller's account differs from the bundle's: exit 2, no further call | the caller check is removed |
| `unknown_flag_refused` | a flag outside the program's table: exit 2 | the parser accepts unknown flags |
| `undeclared_output_fails`, `outputs_written_on_success` | each program writes exactly its declared outputs on exit 0 | an output is missing or extra |
| `changeset_name` | the name of a run id with `_`, `.`, capitals and a leading digit, and of a run number that makes the name exactly 128 characters, matches the API's pattern; two attempts of one run give two names | the mapping breaks the pattern or reuses a name |
| `description_bounds` | a description of 1,024 characters passes; 1,025 is refused, not cut | the program cuts or skips the bound |
| `plan_create`, `plan_update`, `plan_review_in_progress`, `plan_rollback_complete_refused`, `plan_update_rollback_failed_refused`, `plan_other_status_refused` | the table of section 3.5, step 2 | a status takes the wrong row |
| `plan_no_changes` | a change set with no changes gives `changes = false`, exit 0, and is deleted | an empty plan reads as a change |
| `plan_failed_is_failure` | a `FAILED` change set with any reason but the recorded one: exit 1 with the reason, the change set deleted | a failed change set reads as no change |
| `plan_poll_bound` | a change set that stays in progress: exit 1 after the bound, the change set deleted; the bound is a count of polls, the delay zero | the plan waits without a bound or leaves the change set |
| `plan_never_executes` | no `execute-change-set` in the stand-in's log after any plan case | the plan executes |
| `plan_template_raced` | the change set's template differs from the bundle's: exit 1, the change set deleted | the read-back is removed |
| `plan_stateful_replacement_refused`, `plan_conditional_replacement_refused` | a bucket whose name changes (`Replacement` `True`, and `Conditional`): the plan holds the refusal, exits 1, and deletes the change set | the refusal is removed |
| `plan_stateful_remove_refused`, `plan_import_refused`, `plan_dynamic_refused` | step 8 | the refusal is removed |
| `plan_older_run_refused`, `plan_older_run_allowed_with_flag`, `plan_unknown_last_run` | step 3, if built | the guard is removed or refuses a change made outside any machine |
| `plan_hash_golden`, `plan_hash_order` | the hash of a fixed change set equals a committed value; the same changes in another order give the same hash | the hash covers less, or depends on order |
| `apply_no_change` | a plan with `changes = false` and the right hash: exit 0, `present no-change`, no `execute-change-set` | the no-change path executes or fails |
| `apply_missing_hash_refused`, `apply_wrong_hash_refused`, `apply_no_change_wrong_hash_refused` | exit 2, no `execute-change-set`, whatever `changes` says | the hash comparison is removed or comes after the no-change exit |
| `apply_recompute_mismatch_refused` | under the planned ARN the stand-in returns other changes than those planned; the apply refuses and executes nothing | the recompute of step 4 is removed |
| `apply_obsolete_refused`, `apply_changeset_gone_refused` | step 5, and a change set that another apply removed | the status check is removed |
| `apply_plan_with_refusal_refused` | step 3 | the apply ignores the plan's refusals |
| `apply_executes_by_arn`, `apply_never_creates` | the log shows the ARN and the request token, and no `create-change-set` | the apply executes by name or creates |
| `apply_rolled_back`, `apply_not_clean`, `apply_deleted_on_create_failure`, `apply_poll_bound` | the table of step 7, polling by stack id; the bound is a count of polls | a final state takes the wrong exit, or the program polls by name |
| `apply_refuses_<flag>`, one per option of the cdk deploy page | each is an unknown flag: exit 2 | a deploy option is accepted |
| `verify_never_writes` | the log holds only describe and get calls | `_verify` writes |
| `verify_template_differs`, `verify_status_after_import` | a different live template fails; `IMPORT_COMPLETE` with the bundle's template passes | the template check is removed, or the status list is too short |
| `verify_secret_output` | the stack outputs are only in the `secret` output; the value outputs are exactly `public_outputs`, a list joined by commas | an output value leaks into a value output |
| `drift_detected_fails`, `drift_not_checked_listed` | a drifted resource fails `_drift`; a `NOT_CHECKED` resource is listed | drift is ignored or the limit is hidden |
| `context_second_synth_drops_looked_up` | the stand-in sees the lookup calls of exactly the keys of `looked_up`, and the first synth makes none | the second synth keeps the declared values, or the first looks up |
| `context_differs_fails`, `context_never_writes_tree` | a looked-up value that differs from the environment's fails `_context`; no file outside `--outputs` is written | the comparison is removed, or the program writes a context file |
| `delegation_match`, `delegation_mismatch`, `delegation_case_and_dot` | equal sets pass in any order, case and trailing dot; a different set fails | the comparison is too loose or too strict |
| `bootstrap_dry_run_default`, `bootstrap_force_refused`, `bootstrap_runner_start_refused`, `bootstrap_account_mismatch_refused`, `bootstrap_template_digest` | the held-step rules of section 3.10, as `infra/site/test/held.test.ts` tests today's steps | a held-step rule is removed |
| `recover_dry_run_default`, `import_dry_run_default`, `import_kind_without_import_refused` | the held steps of section 3.11 change nothing without `--apply` | a held step writes on a dry run |
| `assets_second_run_sends_nothing`, `assets_no_cloudformation_call` | with the first stack that has assets: a second run uploads nothing; no CloudFormation call | `_assets` is not idempotent, or calls CloudFormation |

The offline diff (farm, pinned `cdk`, no network, a fixture with a concrete account and region and the legacy synthesizer):

| test | what it proves | red when |
|---|---|---|
| `plan_txt_shows_iam_widening` | the second version of the fixture adds an IAM statement: `review.txt` shows it in the IAM table. This also settles that `cdk diff --template` runs with no credential | the diff is dropped from the review, or needs a credential |
| `plan_txt_shows_removal` | a removed resource is listed under removals, first | the order of the review is lost |
| `diff_text_stable` | the diff of the same two templates at two scratch paths gives the same bytes | the diff text holds a path, a width or a colour, which would make every apply refuse |

The rules and the machine (farm, Starlark refusal targets):

| test | what it proves | red when |
|---|---|---|
| `apply_without_approval_refused`, `approval_none_without_reason_refused` | the guard of section 3.13, item 5 | the guard is removed |
| `effect_visibility_from_machines` | each effect target's `visibility` is exactly `machines` | the macro widens it |
| `held_target_as_action_only_builds` | a machine that names `_bootstrap` gets a `build` action, never a run | held programs become effect targets |
| `effect_build_inert` | building each effect target twice gives the same bytes in the sandbox with no network | a build runs the program |

The contract:

| test | what it proves | red when |
|---|---|---|
| `conformance_cdk` | the check suite and the program tests pass for `engine = "cdk"`, reading only `bundle.json` and the plan files | a check or program reads a CDK file outside the contract |
| `conformance_field_dropped` | a bundle with `resources` removed is refused | a reader accepts a bundle without its inventory |

A second engine joins the suite when there is one: ucdk, at section 7, step 11. A hand-written fake engine is not built before then
(rule B20).

Public text (farm): the name check of this repository is extended to `rules/infra/` and `infra/`, and refuses a 12-digit number other than
the placeholder, an ARN with an account in it, and a hosted zone id. A fixture that holds each is refused; it sits outside the pull
request's query (rule B6).

The real account. None of the tests above shows what CloudFormation does. Each claim marked "from memory, not checked" is settled by an
experiment: E1 to E5 on the build farm with no account, E8 with the first stack of CDK's default synthesizer, the rest on a throwaway stack in a sandbox account, each only with the owner's
approval (Q2).

| | the claim | the experiment |
|---|---|---|
| E1 | `--no-lookups` fails synth on a needed lookup | `synth_lookup_refused` |
| E2 | `cdk diff --template` shows the IAM and security group tables with no credential, the same at two paths | `plan_txt_shows_iam_widening`, `diff_text_stable` |
| E3 | `tree.json` and the asset metadata are free of machine paths | `bundle_repro` |
| E4 | `RemovalPolicy.RETAIN` sets both `DeletionPolicy` and `UpdateReplacePolicy` | `site_checks_pass` (K4 reads both attributes of the site bucket) |
| E5 | context values reach the app as strings | `context_values_are_strings` |
| E6 | a second `CREATE` change set is accepted on a stack in `REVIEW_IN_PROGRESS`; a repeat of one `CreateChangeSet` call with the same `ClientToken` makes no second change set | plan, do not apply, plan again; send one create call twice |
| E7 | a stack's `ChangeSetId` names the change set that last changed it, and that change set can still be described | apply twice; describe the stack's `ChangeSetId` after each |
| E8 | a default-synthesizer stack's template URL and publishing roles come from its asset manifest | with the first default-synthesizer stack, read its asset manifest |
| E9 | the `Status` and `StatusReason` of a change set with no changes | plan twice with no change in between; record both |
| E10 | `ExecuteChangeSet` needs no `iam:PassRole` when the role was given at create; each stack event of the operation carries its `ClientRequestToken` | apply with the execute credential of section 3.10; read the events |
| E11 | a run with no change gives an empty plan | after E10, plan again with the same bundle |
| E12 | a failed create with `OnStackFailure` `DELETE` ends `DELETE_COMPLETE`, visible by stack id; a failing update rolls back, and the stack then takes an `UPDATE` change set | a first version and a second version with an invalid property value; then plan again |
| E13 | CreateChangeSet takes a template body of up to 51,200 bytes, and refuses a longer one | plan with a template of 51,201 bytes |
| E14 | a stack in `REVIEW_IN_PROGRESS` can be deleted; a stack in `ROLLBACK_COMPLETE` must be deleted before a new create | a never-applied plan, then delete; a create that fails without `OnStackFailure` `DELETE`, then plan again |
| E15 | S3 buckets and hosted zones support import, an `IMPORT` change set can make a missing stack, and a stack in `IMPORT_COMPLETE` takes an `UPDATE` change set | read the type descriptions; import a retained bucket of the proof stack; then plan again |
| E16 | the audit log records the session tag of the run with each call | read the log entries of E10 |
| E17 | the reads that drift detection needs for each kind | run `_drift` with only `DetectStackDrift` and add reads until no kind is `NOT_CHECKED` for want of a permission |
| E18 | IAM can limit `ExecuteChangeSet` and `DeleteChangeSet` to change sets named `infra-*` | a policy with that condition; a change set with another name is refused |

## 7. Order of work

Each step is one change and lands only with its tests. Steps 2 to 6 run on the build farm only and need no account.

1. Done: the owner decided to build the infrastructure rules now, on CDK (section 8). The kept and lost rules of section 5 are the
   evidence for that choice.
2. `infra_env`, `infra_app` and the bundle tool, with the tests of the synth and the bundle; `synth_lookup_refused` first. One CDK version
   set across the repositories (today `infra/site` has `aws-cdk` 2.1145.0 and `aws-cdk-lib` 2.273.0, and another repository has the next
   pair).
3. `_check` with K1 to K13 and the two files; `infra/site`'s `bin/site.ts` passes `hostedZoneId` and adds the `infra:stack` tag; the new
   targets of section 1.1. Then the same checks on the two stacks of the private repository, to find false findings.
4. The name check extended to `rules/infra/` and `infra/`.
5. After the release machine design has `EffectInfo` and the effect program flags: the plan, apply, verify, drift, context and
   delegation programs, the pinned AWS CLI, the stand-in `aws`, the held bootstrap, recovery and import programs, and their tests; the
   conformance tests. The additions of section 3.13 go to that design in the same period.
6. In the private repository: the real environment, the effect targets and the machine of section 1.3, as a definition only.
7. The interim, before the runner exists: a person runs `_plan` with a credential file from their own session. A plan creates a change
   set, which is a write to CloudFormation, so it needs the owner's approval for the account (Q2). Without the runner there is no approval
   bound to the hash: the person reads `review.txt` and passes the hash to `_apply` by hand. That is a convention, not a gate, and the
   held steps' dry-run default stays until the runner exists.
8. The proof stack in a sandbox account: plan, approve, apply, verify, drift, delete, and experiments E6, E7 and E9 to E18, each action on the
   owner's go.
9. When the runner has items 2 and 3 of section 3.13: the real machine of this repository's website, up to the approval; an apply only
   when the plan shows a change. After one verified deploy of each stack, the held `dns` and `site` steps go (section 1.4).
10. The two stacks of the private repository, then mopm. mopm deploys from CI today and keeps its tests as the gate (Q6). Its synth reads
    the version and commit as context and the account from the environment today, and its function archives come from a directory: each
    becomes a declared input (context of its `infra_env` or `infra_app`, and a source target), and its bundle then changes with each
    commit, so the cache helps its checks only.
11. ucdk, after one machine has run in production on the cdk engine: the work of section 4, ucdk added to the conformance suite, then a
    new stack.

## 8. Decisions taken in this design

- The owner decided: the infrastructure rules are built now, on CDK. No cloud action of any kind is taken without the owner's go
  for that action (Q2).
- The infra programs are targets of the release machine design's effect kinds: `_plan` and `_apply` are two `deploy` targets in two
  phases (section 3.13, item 1), `_verify`, `_drift`, `_context` and `infra_delegation` are `live_check`s, `_assets` is a `publish`.
  Bootstrap, recovery and import are held programs, never actions.
- The plan is not a `live_check`, as that design's question Q1 sketches, because it writes a change set.
- The programs call CloudFormation through a pinned AWS CLI, as `tools/deploy` does today, and never run `cdk deploy`. So the change set
  is named, read and executed by ARN, and there is no `cdk deploy` command line to restrict.
- One `infra_stack` per CloudFormation stack: a change set is per stack, and a machine orders stacks by `needs`.
- The bundle, stack, account and region are built into each effect target, not flags. The run number and commit come from `args`.
- The private repository declares the real environment, the effect targets and the machine; the public repository checks a placeholder
  bundle. A deploy of a public stack starts from the private repository's pin of it.
- No `cdk.context.json`: every context value is an input of `infra_env`, and synth runs with `--no-lookups`. `_context` compares the
  declared values with the account.
- No per-run resource tags; a stable `infra:stack` tag at create, and the run in the change set and the records.
- Retention attributes absent from the template are findings, so no check depends on a service default.
- A failed first create deletes its stack (`OnStackFailure` `DELETE`), so it leaves no `ROLLBACK_COMPLETE` stack behind.
- The plan refuses, rather than marks, the replacement or removal of a stateful resource; a person does that with a held step.
- The plan deletes every change set it made that no person can approve; it holds `DeleteChangeSet` for that.
- An empty change set counts as "no change" only in the form E9 records; until then a `FAILED` change set is a failure.
- No lock between plan and apply: CloudFormation deletes the other change sets at execute, and the apply re-checks by ARN.
- Plan and execute are two roles, with a CloudFormation execution role per stack, for stacks of the legacy synthesizer from the start.
- Drift detection is its own target and credential, because it is not a pure read.
- The credential file is the `credential_process` JSON, because a person can make it from their own session with one documented command,
  and it carries an expiry that the program checks against its longest wait.
- Nested stacks, transforms, exports between stacks and secrets in templates are refused until a stack needs them.
- Target names use `_` (`:site_plan`), as the other macros of this repository do. Output names are snake case, because the release
  machine design's references end at a capital.

## 9. Open questions for the owner

Each has a recommended default; the default applies until the question is answered.

Q1 (build the rules now, on CDK) is answered, and is a decision in section 8. The other questions keep their numbers.

- Q2. The first real cloud run: which account, and the go for each action (plan, apply, delete) of a throwaway proof stack. Default: a
  sandbox account, one stack with a single free resource, the legacy synthesizer so no CDK bootstrap, each action only on the owner's
  go, and the stack deleted at the end by a held step.
- Q3. How the runner gets short-lived credentials. There is no issuer today. Default: the runner acts as an OIDC identity provider, and
  each credential is an `AssumeRoleWithWebIdentity` session of at most one hour (the API's `DurationSeconds` range starts at 900 seconds,
  https://docs.aws.amazon.com/STS/latest/APIReference/API_AssumeRoleWithWebIdentity.html), as the publish role of `infra/site` already
  trusts a GitHub token. Until it exists, a person runs the programs with their own session. Creating the identity provider in an
  account is a cloud action that needs the owner's go.
- Q4. Where account ids and zone ids live. Default: `infra_env` targets in a private repository; public repositories check a placeholder
  bundle.
- Q5. Plan and execute permissions for stacks of CDK's default synthesizer. Default: accept the standard bootstrap's single deploy role for
  the first such stacks, record the limit, and split it later with a custom bootstrap template. Stacks of the legacy synthesizer use the
  split of section 3.10 from the start.
- Q6. mopm's unattended deploy from CI. Default: it stays as decided before this design; its machine uses its end-to-end tests as the gate
  and `approval = None` with a reason (section 3.13, item 5).
- Q7. ucdk: should it ever mirror CDK's construct API, and may it adopt live CloudFormation stacks? Default: no mirror; new stacks only;
  adopting a live stack needs its own plan and the owner's go.
- Q8. How long the runner keeps approval records, plans and applies, and who may read them. Default: for the life of the stack, readable
  by the owner and the machine's `owner` group.
