# Dep files

A dep file is a file a tool writes as one of a run's outputs, naming the inputs the tool actually read. A run that declares dep files
tags some of its inputs; a tagged input that the dep file does not name was not read, and the action's key leaves it out, so a change
to it does not run the action again (engine/key/docs/action-cache.md, "Dep files"). This is Buck2's `dep_files` of `ctx.actions.run`,
at the Buck2 commit engine/analysis/analysis.zig names.

## Declaring them

```python
tag = ctx.actions.artifact_tag()
ctx.actions.run(
    cmd_args("cc", "-c", src, tag.tag_inputs(headers), "-MF", tag.tag_artifacts(deps.as_output()), "-o", obj.as_output()),
    category = "cxx_compile",
    dep_files = {"headers": tag},
)
```

- `ctx.actions.artifact_tag()` makes a tag (engine/analysis/tag.zig), equal to itself alone.
- `tag.tag_artifacts(x)` tags every artifact `x` holds, inputs and outputs; `tag.tag_inputs(x)` its inputs only. A command-line argument
  tagged is a command-line argument, rendered as `x`.
- `dep_files` maps a key to a tag. The tag must tag exactly one output, the dep file; the inputs it tags are the ones the dep file may
  leave out. Inputs no dep file tags are always counted.

`run` refuses, in Buck2's words: a tag that tags no output or several; one tag under two keys; an input met with the tags of two dep
files at once (engine/actions/run.zig).

## The record

A run's record (engine/actions/record.zig, TACT version 1, or 2 with an execution group) keeps each dep file after `expect_eligible_for_dedupe`:

    [dep_files count uvarint (1 at least) dep_file*]
    dep_file: key str  output uvarint  inputs count uvarint*

in the order of the `dep_files` dict: its key, the index of the output it is among the record's outputs, and the indexes of the inputs
its tag tags among the record's inputs (which are sorted by path), increasing. An input may be tagged by more than one dep file.

The trailer is present only when the run has a dep file. A run without one ends at `expect_eligible_for_dedupe`, byte for byte as before
dep files existed, so every record written before reads the same and keeps its key. A record with dep files is new data: before this
format, `run` refused any dep file, so no such record was ever written, and an engine that predates it refuses one with
`TrailingBytes` instead of reading it wrongly.

## The content

The dep file the tool writes is read as Buck2 reads it (engine/actions/dep_file.zig):

- the content is split at each `\n`, each line trimmed of whitespace at both ends, and an empty line skipped;
- every other line is a path relative to the root the action runs in, in the form of a forward relative path: not absolute, no `.` or
  `..` part, no empty part, no trailing `/`, no backslash;
- a line that is not such a path is refused: ``Invalid line <n> in dep file `<key>`: <why>: `<line>` ``, `<n>` counted from 1 (the
  engine's words: Buck2's refusal names the dep file, not the line).

When one of the run's dep files was not written, every input is kept: nothing narrows, as in Buck2. Otherwise an input is kept, its
digest counted by the key, when:

- no dep file tags it; or
- a dep file that tags it names its path, a directory above it, or a path below it (a file inside a directory input).

Every other tagged input is left out of the key: its entry in `Resolution.inputs` is null (engine/key/action_key.zig). A line naming a
path that is no input is read and changes nothing. The job that runs an action by its key is to make that resolution once the action
ran. No job does yet: `narrow` (engine/actions/dep_file.zig) gives the inputs a key keeps, and the key test `action key: a tagged input
is excluded from the key when the dep file says it was unread` reads a key from them.
