# Output paths

Where the engine puts each output an analysis declares, and the paths a rule's implementation reads from an artifact. The code is
`engine/analysis/out_path.zig`; the artifacts are `engine/analysis/artifact.zig`, the outputs one analysis declares
`engine/analysis/outputs.zig`.

## The path of an output

An output declared by the target `cell//package:name`, configured with the configuration `cfg`, as `ctx.actions.declare_output(name)` or
`ctx.actions.declare_output(prefix, name)`, is at this path, relative to the project's root:

| part | what |
|---|---|
| `out` | the directory of every output |
| `<cell>` | the target's cell |
| `<package>` | the target's package, its parts as they are; none for the root package of a cell |
| `<target name>__<config hash>` | the target's name, then `__`, then the 16 hexadecimal digits of its configuration |
| `<declared name>` | the prefix, when one is given, then the name: `prefix/name` |

An output a dynamic step declares (engine/dynamic) is below one more directory, `__dynamic_<n>__`, between the target's directory and
the declared name, `<n>` the step's number in its target: `declare_output("o.txt")` in step 0 of `root//pkg/sub:t` is at
`out/root/pkg/sub/t__0123456789abcdef/__dynamic_0__/o.txt`. An output the target gave the step keeps its path: the step binds the same
path.

An output an anon target declares (engine/anon) is at the path of its name's target, with the 16 hexadecimal digits of the anon target's
key in place of the configuration hash: `declare_output("o.txt")` in the anon target named `anon//:a` (the default name of the anon rule
`a`) whose key's digits are `0123456789abcdef` is at `out/anon/a__0123456789abcdef/o.txt`. The digits are the first 8 bytes of the
SHA-256 of the key, which names the rule, the name, the execution configuration and every attribute's value: two anon targets have one
directory only when they are one anon target.

For example, `root//pkg/sub:t` configured for a platform whose configuration hash is `0123456789abcdef` declares `p/o.txt`
(`declare_output("p", "o.txt")`) at `out/root/pkg/sub/t__0123456789abcdef/p/o.txt`. A projection `a.project("x/y")` of an output is the
path below it: `out/root/pkg/sub/t__0123456789abcdef/p/o.txt/x/y`.

The path is made from the configured target and the declared name only (and, for an output a dynamic step declares, the step's
number): never from where the repository is checked out, the machine, the user, or the time. Two checkouts of one commit at different absolute paths give every output the same path (the test
`outputs: an output's path is the same in two checkouts of the repository at different paths`). A source artifact has no output path:
it is its package's path and its own below the cell (`cell//pkg/a.c`).

Within the parts:

- **The configuration hash** is the hash of the target's configuration (the `#` part of `cfg//:linux#0123456789abcdef`). A target
  analysed as a toolchain dependency has an execution configuration too; its hash follows, after `-`, as Buck2 writes it:
  `t__0123456789abcdef-fedcba9876543210`. One of Buck2's built-in configurations (`<unspecified>`, `<unbound>`, ...) has no hash; its
  16 digits are the first 8 bytes of the SHA-256 of its name, in hexadecimal.
- **The target name** is written as it is, but for three bytes a target name may hold: `=` is written `_eqsb_` (Buck2 does the same, as
  `=` is hard to quote for some shells), `/` is written `_sl_` and `\` is written `_bs_`, so that a name never makes directories: the
  target `a/b` of `pkg` and the target `b` of `pkg/a` have two output directories.
- **The declared name** is checked as Buck2 checks a forward relative path; `out_path.zig` lists the refusals. Within one analysis each
  path is declared once, and no declared path is a directory above another (`outputs.zig` lists those refusals): the outputs of one
  target never overlap.

The sub-target of a label is not part of the path: the outputs of `t[sub]` are the outputs of `t`.

## The paths an implementation reads

An artifact has three paths:

| path | of a source artifact | of a declared output |
|---|---|---|
| `short_path` | its path below its package | the declared name without the prefix |
| written (`repr`) | its path below its cell: `<source artifact pkg/a.c>` | during its analysis the short path, `<build artifact o.txt declared at ...>`; once its analysis is done the declared name with the prefix, `<build artifact p/o.txt bound to ...>` |
| below the project's root | `<cell>//<path below the cell>`, a file of the checkout | the output path above |

A projection appends its path to each of them. `project(path, hide_prefix = True)` also hides, from `short_path` only, the parts the
artifact's short path had: `d.project("a/b.txt", hide_prefix = True).short_path` is `a/b.txt` where `d.project("a/b.txt").short_path`
is `d/a/b.txt` (Buck2's `ArtifactPath::with_short_path`).

## Directory outputs

`declare_output(name, dir = True)` declares a directory. Its output path is the directory's path. The output holds the digest of the
directory's tree (`Output.tree`): empty until the action that produces it ran, then set by the executor. A projection of the directory is
below the same output, so it sees the same digest.

## What is not checked here

The path is one directory per configured target below `out/<cell>/<package>`. A package whose directory is itself named like an output
directory (`t__0123456789abcdef`, a target name, `__` and 16 hexadecimal digits) holds the outputs of its parent package's target `t`
alongside its own; no check refuses such a directory name.

A target may itself declare a name below `__dynamic_<n>__/`, the directory of its step `<n>`'s outputs; no check refuses it.
