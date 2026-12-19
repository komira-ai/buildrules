# The target key

The target key of a configured target X is the SHA-256 of one canonical encoding of everything X's result is made from: X's own source
files, its node as its `RULES` file declares it, the `.bzl` files of its rules, the toolchains it takes, the declared config keys, its
configuration and execution platform, the engine's version, and what each of its dependencies contributes. A build stores X's result under
its key, and a later build that computes the same key reads that result instead of running X's actions again.

The code is `engine/key` (`target_key.zig` encodes, `gather.zig` gathers the inputs, `validity.zig` checks them against a tree). This page
is the encoding's definition: a change to it is a change to this page, and to the format name (below), in one change.

## What a dependency contributes

Two statements hold at once: X's key is made from "the target keys of its dependencies", and "an unchanged output digest leaves dependents'
keys unchanged" (early cutoff). The engine reads them so:

- Once a dependency D has a result (it was built, or its result was found under its key), D contributes the **digest of its stored result
  record**. When D is built again because one of its inputs changed, and its result comes out the same bytes, X's key does not change, and
  X is not built again.
- Before D has a result, D contributes **its own key**. A key made so is a **predicted** key: it says which targets an edit reaches and in
  which order to build them. It is never the name of a stored result.

A key is **final** when it was made from X's analysis and every dependency contributed its result. Only a final key names a stored result.
A dependency's analysis needs the providers of its own dependencies, which come from their results, so the order of a build is: the
predicted keys of the graph; then, from the leaves up, each target analysed once its dependencies have results, its final key made, and
its result read under that key or built and stored.

The choice is made in one function, `contribution` in `target_key.zig`. To make every dependency contribute its key instead (so that a
dependency built again changes its dependents' keys even when its result is the same), that function returns `d.key` and nothing else
changes.

## Inputs

In the order of the encoding. "Read" means read through the repository's tree, at a path relative to the repository's root (an external
cell below `.external/<cell>`); no absolute path is part of a key.

| # | part | made from |
|---|---|---|
| 1 | label | X's label without its configuration, `cell//package:name` |
| 1 | rule | X's rule: the `.bzl` file that made it and the name it was assigned to, `cell//path.bzl:name` |
| 1 | attributes | each attribute of the rule, sorted by name: its name, and X's configured value in the canonical text of engine/attrs (`writeCanonical`): one text for each value, a different text for each two values that differ, every dependency named by its configured label |
| 2 | sources | each source file X reads, sorted by path, each once: each file the node's values name (a file, the files of a source directory, the source of an `attrs.arg` macro, at any depth of a list, tuple, dict, `one_of`, `select` or concatenation) and, once X is analysed, each source an action or a dynamic step of X reads, wherever its dependency got it from; a directory read whole, each entry below it in its own right |
| 3 | modules | each `.bzl` file the session of X's package loaded (RULES.toml's `globals` file too), sorted by path |
| 4 | toolchains | each `toolchain_dep` of X, sorted by configured label: its configured label and the digest of the record its providers were read from (X's analysis); none in a predicted key, where the toolchain's own key stands for it among the dependencies |
| 5 | config keys | engine/rules_toml's `configKeysDigest()`: the declared config keys of RULES.toml, their types and their values (docs/rules-toml.md, "The digest of the configuration keys") |
| 6 | configuration | X's configuration: the platform's name and the configuration's hash |
| 7 | engine | the engine's version, as a text |
| 8 | execution | X's execution platform: its name and its configuration; or none |
| 9 | dependencies | each dependency of X, sorted by configured label: the label and its contribution (above) |

What a read of a path saw:

| kind | what |
|---|---|
| file (`f`) | the SHA-256 of its bytes |
| directory (`d`) | the digest of its listing (engine/tree's `listingDigest`: each entry's name, kind and size) |
| other (`o`) | a symlink, or a FIFO, socket or device: the digest of its stat (engine/tree's `statDigest`: kind and size) |
| failed (`x`) | the read failed: the class of the failure (engine/tree's `Class`), such as `not_found` |

What is not in a key, so that changing it never makes a target build again:

- The bytes of the `RULES` file. X's node, which the file declares, is in the key by its attributes: the order of a target's arguments, an
  edit to another target of the same file, a comment, leave X's key as it was. The order of a list's items is part of its value, as Buck2
  has it; the order of a sorted dict's entries (`attrs.dict(..., sorted = True)`) is not.
- Where the repository is on the machine, and the project root an action renders an absolute path with. The same repository at two
  directories gives each target the same key.
- The sources of the other targets of X's package, and the `doc` of a config key.
- X's own action records and providers: they are what the key's inputs make, not inputs.

Two known widenings, each of which only ever builds more:

- The modules are those of X's package, not those of X's rule alone: an edit to a `.bzl` file changes the key of every target of every
  package that loaded it, including targets of another rule of that package. The evaluator records which file each module loaded per
  session, not per rule; a per-rule set needs that record.
- Every declared config key is in every key, read by X or not.

Two known gaps, each of which can leave a key the same where a result would differ, because the tree X is read through does not answer
them:

- A file's mode bits (its executable bit) are not read: a source whose bytes are the same and whose mode changed keeps its key.
- A symlink is read by its stat alone (its kind and the length of its target): a link pointed at another target of the same length keeps
  its key. The tree follows no symlink and does not give a link's target.

## Encoding

Every number is 8 bytes, little-endian. A **text** is its length in bytes (a number), then its bytes. A **digest** is 32 bytes. A **list**
is its number of items, then each item. A **read** is its path (a text), then one byte of its kind, `f`, `d`, `o` or `x`, then for `f`,
`d` and `o` the digest, and for `x` the class's name (a text). A **configuration** is its name (a text) then its hash (a text, empty for a
configuration that has none).

1. The format, the text `buildrules-target-key-1`.
2. The label (a text), the rule (a text), then the attributes: a list, each its name (a text) then its canonical text (a text).
3. The sources: a list of reads.
4. The modules: a list of reads.
5. The toolchains: a list, each its configured label (a text) then the digest.
6. The config keys' digest (a digest).
7. The configuration.
8. The engine's version (a text).
9. The execution platform: one byte 0 for none; or one byte 1, its name (a text) and its configuration.
10. The dependencies: a list, each its configured label (a text), one byte `r` (a result) or `k` (a key), then the digest.

The key is the SHA-256 of these bytes. Each text carries its length, so no two inputs give the same bytes by joining differently (the name
`ab` with the value `c` is not the name `a` with the value `bc`).

The format name is part of every key. A change to what the key reads or to the layout above gives a new name (`-2`), and so a new key for
every target: no result stored under an older layout is read under the new one. A key is never read back into its parts: a store keeps a
result under it and compares it, byte for byte, with the key a later build computes.

### Example

The inputs of `encoding_test.zig` ("the example's key"): the label `root//p:t`, the rule `root//defs.bzl:r`; the attributes `name` =
`"t"` and `srcs` = `[source("root", "p", "a.c")]`; the sources `p/a.c` (a file of digest `01` × 32), `p/d` (a directory, `02` × 32),
`p/gone` (failed, `not_found`) and `p/l` (other, `03` × 32); the module `defs.bzl` (a file, `04` × 32); one toolchain
`root//:tc (root//cfg:linux#0123456789abcdef) (root//cfg:exec#fedcba9876543210)` with digest `05` × 32; config keys `06` × 32; the
configuration `root//cfg:linux` with hash `0123456789abcdef`; the engine `engine 1`; the execution platform `exec` of configuration
`root//cfg:exec`, hash `fedcba9876543210`; and two dependencies, `root//p:a (root//cfg:linux#0123456789abcdef)` with key `07` × 32 and
result `08` × 32, and `root//p:b (root//cfg:linux#0123456789abcdef)` with key `09` × 32 and no result. Their encoding is 840 bytes and
starts `17 00 00 00 00 00 00 00` then `buildrules-target-key-1`; the key is

```text
783bfd71ad6d416fc5c256e462becacdd0fcabfe0adf745f8adccf24ab68a490
```

The digest was computed from the layout above, apart from the code; the test holds the code to it. The key is predicted (`root//p:b` has
no result).

## The key of an anon target

An anon target (engine/anon) has no label and no package: a job asks for it by its rule and attributes. The key its result is stored under
(`anon_key.zig`) is the SHA-256 of one canonical encoding of what that result is made from, so that a job that asks for an anon target of the
same key finds the result another job stored, and does not analyse it (engine/job's `anon_results.zig`). It is the key of section 3.7 of
docs/design/cargo-units.md for an anonymous `cargo_unit`, and the per-crate cache of docs/why.md, section 5.3.

**No name.** The anon target's name (`anon//:<name>`) is not in it: the name is for people (docs/design/cargo-units.md, question 6). So
neither is the digest of the anon target's key in its job (engine/anon's `cache.zig`), which holds the name. Two requests whose attributes
are equal under different names are two analyses in one job and one stored result. An anon rule whose implementation reads `ctx.label`
is given, by a job that finds its result, what an analysis under the first name made.

### Inputs

| # | part | made from |
|---|---|---|
| 1 | rule | its rule: the `.bzl` file that made it and the name it was assigned to, `cell//path.bzl:name` |
| 2 | attributes | the bytes engine/anon's `attr.zig` writes of its coerced attributes (their names and values), each reference written by its content (below) |
| 3 | sources | each read of a source artifact among its attributes, sorted by path, each once; a directory read whole, each entry below it in its own right |
| 4 | modules | each `.bzl` file the session that made its rule loaded (its package's), sorted by path: the widening of a target key's modules |
| 5 | config keys | engine/rules_toml's `configKeysDigest()` |
| 6 | engine | the engine's version |
| 7 | execution | the execution configuration of the analysis that asked for it |

**References.** engine/anon writes four kinds of value by what names them in the job (`Coerced.references`): a dependency on a configured
target by its configured label, a request of another anon target by the digest of its key in the job, a source or bound output artifact by
its identity, a promise artifact by its promise's id. The key writes each in place of those bytes, as a string of attr.zig's form,
`<length>:<bytes>`, whose bytes are one letter and what it says:

| reference | written | when it cannot be |
|---|---|---|
| a request | `r` and the digest of the requested anon target's stored result record, in lowercase hexadecimal | `k` and the digest of its key in the job |
| a dependency | `r` and the digest of the stored record its providers were read from | `k` and its configured label |
| a source artifact | `s` and its path below the repository's root; what each read saw is among the sources | - |
| a bound output artifact | - | `k` and its identity |
| a promise artifact | `r`, the digest of the stored result record of the anon target that promised it, `#` and the index of its mapping | `k` and the promise's id |

A key with a reference of the last column is **predicted**: no result is stored under it, and none is looked up. A request has a stored
result once it was found, or once the job that analysed it stored it; the job stores its anon targets in the order their analyses ended, a
request before the anon target that names it, so that one's key is final by then. As for a target, a request built again to the same record
leaves the key of the anon target that names it the same.

### Encoding

As above: numbers of 8 bytes, little-endian; texts, digests, lists and reads as for a target key.

1. The format, the text `buildrules-anon-key-1`.
2. The rule (a text).
3. The attributes (a text).
4. The sources: a list of reads.
5. The modules: a list of reads.
6. The config keys' digest (a digest).
7. The engine's version (a text).
8. The execution configuration: its name (a text) then its hash (a text, empty for none).

Its format name is its own: a change to what it reads or to its layout gives a new name (`-2`).

**Example** (`anon_key_test.zig`, "the example's key"): the rule `root//defs.bzl:u`, the attributes `1:vS0;1:x`, the source `p/a.c` (a file
of digest `01` × 32), the module `defs.bzl` (a file, `04` × 32), config keys `06` × 32, the engine `engine 1` and the execution configuration
`root//cfg:exec` with hash `fedcba9876543210`. Their encoding is 275 bytes and starts `15 00 00 00 00 00 00 00` then
`buildrules-anon-key-1`; the key is

```text
b109aaff71fff865c549ce55044989f06184e83f5cd0b03c1127d011c9e2abba
```

The digest was computed from the layout above, apart from the code; the test holds the code to it.

**Validity.** An anon target's key has no calls of a package: its attributes come from the analysis that asked for it, whose own key holds
that analysis's reads. Its reads are those of its sources and its modules.

**Failure.** As for a target, a path of a cell RULES.toml does not declare (``<anon target>: `` then engine/labels's message).

## Validity

With each key comes its validity set (`validity.zig`): the calls the evaluation of X's package made of the tree (engine/rule's
`Package.validity`: the build file, the package files, each `.bzl` read, each listing of `glob()`, each source stat-ed), and each read the
key made itself (the sources and the modules, with what each saw).

`validAt(tree)` makes each call and each read again at another tree and says whether each sees what it saw. When it does, X's node and
every file X's key read are the same there, and X's key there is the same as long as what the tree does not hold is also the same: the
dependencies' contributions, RULES.toml's config keys and the engine's version, which a caller compares as values. A tree that knows a
file's digest (a captured tree) and one that reads the bytes (a directory) give the same answer for the same bytes.

## Failures

The key of X fails (`error.KeyFailed`, with a message that names X) when a dependency has no key (``<target>: the key of its dependency
`<dependency>` is missing``), and when a path is in a cell RULES.toml does not declare (``<target>: `` then engine/labels's message). A read
that fails is not a failure of the key: it is part of it, by its class.
