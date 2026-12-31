# Execution groups

How a rule's named execution groups are configured, how an action runs in one, and how the engine follows Buck2 there. The sources are
Buck2's at the commit `tools/buck2` pins (facebook/buck2 5b3b13d3eacefe325bf971369197e33c5f4b3968): its page
`docs/rule_authors/execution_groups.md`, `app/buck2_configured/src/nodes.rs` and `execution.rs` (resolution),
`app/buck2_core/src/execution_types/execution.rs` (a target's resolution and its refusals), `app/buck2_build_api/src/actions/registry.rs`
and `actions/query.rs` (an action's group, and what aquery lists), and `app/buck2_action_impl/src/context/execution_group.rs`. The
engine's code is `engine/config/configured.zig` and `engine/config/groups.zig` (resolution), `engine/actions/registry.zig` (an action's
group) and `engine/aquery/listing.zig` (the listing).

## What Buck2 does

### Declaring groups

`exec_group()` takes no argument. The global it is assigned to names the group, and a group is the pair of that name and the file that
defines it (`NamedExecutionGroup`, a `BzlGlobalId`). A rule lists the groups it uses in `rule(exec_groups = [...])`; `DefaultExecGroup`,
the group every rule has, is listed too when the rule's actions or dependencies use it. The checks of a declaration (distinct names, no
group on a toolchain or configuration rule, every exec dep and toolchain dep of a rule with named groups marked with its group, ...) are
made when the `.bzl` file loads; engine/rule's spec.zig makes them, with Buck2's texts.

A group has no constraint and no toolchain of its own: Buck2 has no `exec_group(exec_compatible_with = ..., toolchains = ...)`, and no
`ctx.exec_groups`. A rule names a group by its value wherever it needs one:

| what | in the group `G` |
|---|---|
| an exec dep | `attrs.exec_dep(exec_group = G)` |
| a toolchain | `attrs.toolchain_dep(exec_group = G)` |
| a tool of an arg (`$(exe ...)`, `$(location_exec ...)`, `$(location_toolchain ...)`) | `attrs.arg(exec_group = G)` |
| constraints a target sets on the group alone | `attrs.exec_compatible_with(exec_group = G)`, at most one such attribute for each group |
| an action | `ctx.actions.run(..., exec_group = G)`, and `write`, `write_json` |
| an anon target | `ctx.actions.anon_target(..., exec_group = G)`, `anon_targets` |
| a test | `ExternalRunnerTestInfo(..., exec_group = G)`, `InternalRunnerTestInfo` |

`exec_group = None` is no mark: the default group. A dependency, a tool or an action of the default group in a rule that declares named
groups but not `DefaultExecGroup` is refused (at load for an attribute, at the call for an action).

### The platform of each group

Each group the rule declares gets an execution platform of its own, by the algorithm a target's execution platform is chosen by, with
other inputs (`ExecutionPlatformConstraints::new` and `for_execution_group`):

| group | constraints | dependencies |
|---|---|---|
| default | the target's `exec_compatible_with`, then its `attrs.exec_compatible_with(exec_group = DefaultExecGroup)` attribute's | the exec deps, toolchain deps and arg tools in no named group, and the plugins of the kinds the rule uses |
| a named group `G` | the target's `exec_compatible_with`, then its `attrs.exec_compatible_with(exec_group = G)` attribute's | the exec deps, toolchain deps and arg tools of `G` alone |

When the rule has a constraint attribute for the group, the keys of both are sorted (by cell, package and name) and each kept once, so
that equal sets resolve alike. The platform is the first registered execution platform that satisfies every key, on which each exec dep
of the group is compatible, and with which each toolchain of the group is compatible.

- **No sharing.** A group does not prefer the default group's platform: a named group with no constraint attribute and no dependency
  takes the first platform the target's `exec_compatible_with` allows, whatever the default group took. The deps of one group never
  constrain another, the default group included. Two groups share a platform only when their own inputs choose the same one.
- **Every group is resolved**, one with no dependency too.
- **Dependencies.** Each exec dep of `G` is configured for `G`'s platform, each toolchain of `G` with `G`'s platform as its execution
  platform. One target in two groups whose platforms are the same is configured once and is one dependency of the target.
- **No platform.** When no platform fits a group, the group follows the `fallback` of the registration: an error naming the group
  (``Error resolving the execution platform of execution group `G` ``), a fixed platform, or no platform (`<NONE>`), in which case the
  target still configures and an action in the group fails at the call.

`buck2 cquery` gives the platform of each named group in `buck.exec_group_platforms` (a dict of the group's name to the platform's
label, `<NONE>` for none), present only for a target whose rule declares named groups. `buck.execution_platform` stays the default
group's.

### Actions

`run`, `write` and `write_json` take `exec_group`; every other action (`copy_file`, `symlinked_dir`, ...) is registered in the default
group, even in a rule that does not declare it. An action in a group is refused, in this order:

| case | Buck2's text |
|---|---|
| the default group, which the rule does not declare | ``The action runs in the default execution group, which the rule does not declare. Pass `exec_group`, or add `DefaultExecGroup` to `exec_groups` `` |
| a named group the rule does not declare | ``Execution group `G` is not declared by this rule. Declared groups: [`A`, `B`]``, then ``. The declared `G` is a different group with the same name: each `exec_group()` call creates its own group`` when one of them is named `G` |
| a group with no platform | ``Action with category `<category>` and identifier `<identifier>` runs in execution group `G`, which has no compatible execution platform. Run `buck2 audit execution-platform-resolution` on the target to see why each platform was skipped`` (no `and identifier ...` for an action with none) |

The default-group check is made before the action's outputs are declared (`write`, `write_json`) or as the action is registered
(`run`); the other two as it is registered. A write that names its macro files (`allow_args = True`) registers its
`write_macros_to_file` action in the write's group.

An action runs on its group's platform. `buck2 aquery` lists its group as the attribute `buck.exec_group`, `DefaultExecGroup` or the
group's name, for every action of a target whose rule declares named groups, and for no other.

## What the engine does

**Configuration** (`engine/config`). A target's named groups are resolved in the order its rule declares them, after its default
group, each as the table above says: the target's `exec_compatible_with` and the group's constraint attribute (sorted and each kept once
when there is one), then the group's toolchains (each one's own `exec_compatible_with`, and the toolchain configured with the
platform), then its exec deps, the order the default group's platform is checked in (`configured.zig`). `Node.groups` holds each named
group with its platform, null for none; each dependency of a group is configured for its group's platform and is one of the target's
dependencies, once. engine/cquery prints the groups as `buck.exec_group_platforms`. The default group takes
`attrs.exec_compatible_with(exec_group = DefaultExecGroup)` too.

RULES.toml has no `fallback`: a group follows what the engine does for a target's default group.

- A group with a dependency on which no platform holds refuses the target, with each platform it skipped and why:
  ``No compatible execution platform for `<configured label>` in execution group `G`:``, then the `Skipped` lines of the default
  group's refusal (configured.zig), or ``... in execution group `G`: RULES.toml lists no execution_platforms``.
- A group with no dependency on which no platform holds has no platform (`<NONE>`), and the target configures.

**Actions** (`engine/actions`). The caller of an analysis gives `ctx.actions` the target's groups (`Options.groups`, filled by
engine/analyze from the configured node), and `run`, `write` and `write_json` take `exec_group` with Buck2's three refusals and texts,
in Buck2's order. A dynamic step's actions have their target's groups. Each action of a target whose rule declares named groups records
its group's name (`Record.exec_group`, `DefaultExecGroup` for the default group); a record with a group is written as `TACT` version 2,
which holds the group after the identifier, and every other record as version 1, byte for byte as before (record.zig).

**The listing** (`engine/aquery`). `buck.exec_group` is one of the attributes compared: each action of a rule with named groups has it,
from its record, and an action of any other rule has it on neither side.

**Not done by the engine.**

- An anon target in a named group: `ctx.actions.anon_target(..., exec_group = G)` and `anon_targets` are refused,
  ``ctx.actions.anon_target: named execution groups are not supported by the engine yet`` (and `anon_targets`). Buck2 then checks that
  the tools passed to the anon target were built for the group's platform; the engine makes no such check yet.
- A test info's `exec_group` is kept as given (engine/analysis's test_info.zig); no executor is made from the group's platform.
- Where an action runs. A target's job runs every action of the target on the executor the job is given, as it does for the default
  group: a group's platform decides how the group's dependencies are configured and is listed, and the platform's properties are not
  matched to the executor. The target key holds the default group's platform; a named group's platform reaches it through the group's
  dependencies, each of which is a dependency of the target.
