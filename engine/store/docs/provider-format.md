# The provider format, versions 1 and 2

What one analysis gives a store to keep: the providers its rule's implementation returned, the transitive set nodes they hold, and the
records of its actions, as one string of bytes. `provider_format.zig` writes and reads the bytes; `provider_values.zig` makes them from
what the analysis returned, and refuses a value a store cannot keep. The golden files `testdata/prv*.hex` are documents of this
format written by hand, each byte annotated. Version 2 is version 1 with two more tags, an artifact tag and a value a tag tagged,
and two more kinds of tag 27: the project root and a cell root ("Versions").

The bytes are canonical: equal documents are equal bytes, and the reader refuses bytes that are not the bytes the writer gives for
the document they hold (every NaN is written as one, so two NaNs are one value). Two analyses that
return equal providers, made from equal sets in the same order, and register equal actions give equal bytes, whatever the addresses
of their values and whatever order their sets were found in.

## Encoding

- A **varint** is unsigned LEB128, 7 bits a byte, low bits first, in its shortest form (no last byte of zero after the first), at most
  64 bits. A number that has a narrower field (an ordinal, an index, a reference, a hidden count) must fit it.
- An **int** is the zigzag varint of an `i64` (0, -1, 1, -2, ... are 0, 1, 2, 3, ...).
- A **string** is a varint length and that many bytes.
- An **optional** is a byte, 0 for none or 1 for one, then the value when there is one. A **bool** is a byte, 0 or 1.
- A **count** is a varint, then that many items. The reader refuses a count larger than the bytes left, so a cut file is refused
  before anything is made for it.

## Layout

```
"PRV" version(1 or 2)
count node*         the transitive set nodes, each after the nodes it refers to
count provider*     the collection: each provider instance in the order the implementation returned them
count string*       the action records, each the bytes of engine/actions/record.zig's format, in the order they were registered
```

**node**: its definition's module (string) and name (string), its owner (string: the configured target whose analysis made it,
`cell//pkg:name (cfg)`), its ordinal (varint: the number of sets that analysis made before it), its children (count, then a reference
each), its value (optional value), its projected values (count, values: one for each projection of its definition, in the
definition's order) and its reduced values (count, values: likewise). A node with no value has no projected values.

**reference**: a varint, the index of a node. A node refers only to nodes before it; the providers refer to any node.

**provider**: the module of its provider type (string, empty for a builtin provider), its name (string), and its fields (count, then
each field's name, a string, and its value). Two providers of one collection have different (module, name).

**value**: a tag byte, then what the tag says.

| tag | value | then |
|---|---|---|
| 1 | `None` | nothing |
| 2 | bool | a bool |
| 3 | int that fits 64 bits | an int |
| 4 | int that does not | a bool (negative), its magnitude as a string of bytes, low byte first, no zero byte last |
| 5 | float | 8 bytes, its IEEE 754 bits, low byte first; every NaN is written `0x7ff8000000000000` |
| 6 | string | a string |
| 7 | list | count, values |
| 8 | tuple | count, values |
| 9 | dict | count, then a key value and a value each, in the dict's order; no key twice |
| 10 | set | count, values, in the set's order; no element twice |
| 11 | struct | fields as a provider's, in the struct's order; no name twice |
| 12 | record | its type's name (optional string), fields |
| 13 | enum value | its type's name (optional string), its index (varint), its value (string) |
| 14 | range | start, stop and step, each an int; the step is not 0 |
| 15 | provider instance | a provider |
| 16 | provider collection (a sub-target's) | count, providers |
| 17 | label | its form (byte: 1 `providers`, 2 `configured_target`, 3 `target`, 4 `unconfigured`), its configured label (string) |
| 18 | dependency | its configured label (string); its providers are its own target's document |
| 19 | cell path | its text (string) |
| 20 | artifact | an artifact |
| 21 | output artifact (`as_output()`) | an artifact |
| 22 | `cmd_args` | a command line |
| 23 | transitive set | a reference |
| 24 | projection of a set | its kind (byte: 1 arguments, 2 JSON), a reference, the projection's index (varint), its order (byte: 1 `preorder`, 2 `postorder`, 3 `topological`, 4 `bfs`, 5 `dfs`) |
| 25 | function | its kind (byte: 1 a `def`, 2 a rule, 3 a transitive set definition), its module (string), its name (string) |
| 26 | dynamic value | its owner (string), the number of its step (varint) |
| 27 | one of Buck2's other values | its kind (byte: 1 `ValidationSpec`, 2 `CommandExecutorConfig`, 3 `RequiredTestLocalResource`, 4 a command line's inputs, 5 `WriteJsonCliArgs`, 6 `ResolvedStringWithMacros`; version 2: 7 the project root, 8 a cell root), fields |
| 28 | artifact tag (`ctx.actions.artifact_tag()`), version 2 | a tag |
| 29 | a value a tag tagged (`tag_artifacts`, `tag_inputs`), version 2 | a tag, its kind (byte: 1 `TaggedValue`, 2 `TaggedCommandLine`), whether only its inputs are tagged (bool, `tag_inputs`), the value it tags |

The fields of tag 27: `ValidationSpec` has `name`, `validation_result` and `optional`; `CommandExecutorConfig` its own fields;
`RequiredTestLocalResource` has `name`, `listing` and `execution`; a command line's inputs (`cmd_args(...).inputs`) have `artifacts`
and `groups`; `WriteJsonCliArgs` has `artifact` and `content`; `ResolvedStringWithMacros` (a value of `attrs.arg()`) has `parts`, a list
of its parts in order: a literal is a string, and a macro a struct of `write_to_file` (a bool: a `$(@...)` macro) and what the macro
resolved to, one field of four: `location` (the `DefaultInfo` of the target it names, a provider instance), `source` (the artifact),
`arg` (the value: a `RunInfo` or a placeholder's value) or `query` (a struct of `expansion`, the macro's word such as
`"query_outputs"`, `separator`, a string, `targets`, a list of the results' labels, and `outputs`, a list of each result's outputs).
Version 2: the project root (`ctx.label.project_root`) has no field; a cell root (`ctx.label.cell_root`) has `cell`, the cell's name.

**tag**: its owner (string: the configured target whose analysis made it, followed by `/__dynamic_<n>__` when its dynamic step
number `n` made it, engine/actions' registry.zig) and its number (varint: the number of tags that analysis made before it). Two tags
are one tag when both are equal, as engine/analysis/tag.zig keys them (`<owner>#<number>`): the same tag held twice is written alike
twice, and a dict keyed by it, or a set holding it, holds it once.

**artifact**: its base, a byte and then:

- 1, a source: its cell, its package and its path below the package (strings);
- 2, an output: its owner (string), the dynamic step that declared it (optional varint; none for the analysis of the target), its path
  (string), the parts of its path its short path leaves out (varint), its type (byte: 0 a file or a directory, 1 a file, 2 a directory,
  as the action record's), whether its path is content based (bool), what makes it (byte 1 and the index of an action of its
  owner's analysis, which is this document's actions only when the owner is this document's target; or byte 2 and the number of a
  dynamic step), and its tree's digest (optional, 32 bytes);

then the path projected below it (string, empty for none), the parts of that path its short path leaves out (varint), and its
associated artifacts (count, artifacts). A promise artifact (an anon target's, engine/anon) is written as the artifact it
resolved to.

**command line**: its items (count, values), its hidden values (count, values), and its options (optional): `relative_to` (optional
value), the parent of `relative_to` (varint), `absolute_prefix` and `absolute_suffix` (optional strings), `parent` (varint),
`ignore_artifacts` and `experimental_salt_hidden` (bools), `delimiter`, `format` and `prepend` (optional strings), `quote` (bool,
`"shell"`), and the replacements of `replace_regex` (count, then a pattern and a replacement string each).

## The order of the nodes

The nodes are in the order a walk finishes them: starting from each node the providers refer to, in the order their bytes refer to
them, and going first into each node's children, then into each node its value, projected values and reduced values refer to (a
value a tag tagged refers to the nodes its value refers to), each in
the order the node's bytes hold them; a node is finished once every node it refers to is. A node two sets share, as in a diamond, is
written once. The walk keeps a stack of its own, so a chain of sets as long as a build's targets is written and read without
recursion.

## What the reader refuses

The reader takes nothing it does not know and nothing that is not canonical. Each refusal names the byte it is at
(`Diagnostic.offset`); `explain` writes it as one sentence.

| refusal | when |
|---|---|
| `BadMagic` | the bytes do not begin with `PRV` |
| `UnknownVersion` | the version byte is not 1 or 2: `provider format: version 3 is not one this reader reads (it reads versions 1 and 2)` |
| `Truncated` | the bytes end inside a field, or a count is larger than the bytes left; the offset is where the bytes end |
| `TrailingBytes` | bytes after the last action record |
| `NonMinimalVarint`, `VarintOverflow` | a varint not in its shortest form; past 64 bits, or past its field |
| `UnknownTag`, `UnknownValue`, `BadFlag` | a tag, a byte of a choice, or a bool that has none of its values; a tag of version 2 (28, 29) in bytes of version 1, or a kind of tag 27 of version 2 (7, 8) |
| `UnknownValue` (an object's kind) | the kind byte of tag 27 names no kind the bytes' version has: `provider format: object kind 7 at byte 13 is not one of version 1 (it has kinds 1 to 6)`, and in bytes of version 2 `... is not one of version 2 (it has kinds 1 to 8)` (`Diagnostic.object_kind`, `Diagnostic.version`) |
| `Duplicate` | a dict's key, a set's element, a field's name or a collection's provider twice; a node written twice |
| `BadReference` | a node referring to itself or a node after it; the providers referring past the last node |
| `Unreferenced`, `OutOfOrder` | a node nothing refers to; nodes not in the order above |
| `TooDeep` | a value nested 1000 deep, an artifact's associated artifacts likewise |
| `NonCanonical` | a NaN other than the one, an int written as tag 4 that fits 64 bits or with a zero byte last, a range with a step of 0, projected values on a node with no value; version 2 for a document that holds nothing of version 2 (at the version byte) |
| `BadAction` | an action record engine/actions's reader refuses; its refusal is named too |

## What a store keeps

The providers a store keeps are those engine/analysis's `storable.zig` marks storable. `provider_values.zig` refuses every other
value, naming its path inside the collection and the rule to change:

```
the rule `r` of `root//pkg/defs.bzl` returned providers a store cannot keep: `providers[MyInfo].field.callback` holds a lambda of
`root//pkg/defs.bzl`. Change `r` so that its providers hold data, or a function defined at the top level of a module, in its place
```

An artifact tag is kept by its owner and number, and a value a tag tagged with its tag, when a store keeps the value it tags; a
refusal inside it is named below the tagged value as `.value`: `providers[OutInfo].out[1].value.f`.

The project root and a cell root are kept by what names them.

A function is kept by its module and name: a function made by a `def` at the top level of its module, when the module's global of
that name holds it; a rule (a package names every rule it makes); a transitive set definition a global named. A lambda, a function defined inside another
(a closure), a function no global holds any more, a builtin function, a bound method, a `partial`, a type, a namespace, a transitive
set definition no global named, a promise artifact no anon target resolved, a value nested 1000 deep (an artifact's associated artifacts too) and a dependency whose own providers a store cannot keep are refused, each by
what it is. A value inside a set is named by its path through the sets above it: `providers[OutInfo].out.children[1].value[0]`.

## Golden files

`testdata/prv1_default_only.hex`, `prv1_plain_data.hex`, `prv1_artifacts.hex`, `prv1_tset_diamond.hex`, `prv1_references.hex`,
`prv1_actions.hex` and `prv1_untagged.hex` hold documents of version 1, and `prv2_artifact_tags.hex` one of version 2 (two tags and
values they tagged, alone, in a list and as a dict's keys and values), written by hand: each line a few bytes in hex and, after a `#`,
what they are. `prv1_untagged.hex` is the document of `prv2_artifact_tags.hex` with each tagged value in place of the value it tags
and no tag. `provider_golden_test.zig` checks each both ways, the writer giving exactly those bytes for its document and the reader
reading them back as it. They are test data, never made by a script: a change that changes the bytes of version 1 or of version 2
turns them red.

## Versions

Version 1 was the first. Version 2 adds the tags 28 and 29 and the kinds 7 and 8 of tag 27, and nothing else; every other byte
means what it means in version 1.

The writer writes version 1 for a document that holds none of these, and version 2 for one that holds any, anywhere: a document
version 1 holds has the bytes it had before version 2, so a record a store kept before reads back as it was, and is written to the
same bytes again. The reader reads both: in bytes of version 1 the tags 28 and 29 are unknown (`UnknownTag`) and the kinds 7 and 8 of tag 27
(`UnknownValue`), as they are to a reader of version 1 alone, and bytes of version 2 that hold none of them are refused
(`NonCanonical`), so one document has one encoding. A reader
of version 1 alone refuses a document of version 2 by its version (`UnknownVersion`) before it reads a value, so it never reads a value
of version 2 as something else. A later version is a new version byte, read by a reader that reads it and those before it; their bytes keep their
meaning.

Kind 6 of tag 27, `ResolvedStringWithMacros`, joined version 1 after its first five kinds, with the version byte kept at 1: a reader
built before it refuses a version 1 document that holds it, `UnknownValue` at the kind's byte ("What the reader refuses"), and never
reads it as another value. The kinds after it came with a new version, version 2, so version 1's kinds are 1 to 6.
