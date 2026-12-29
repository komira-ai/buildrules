# The action key and the action cache record

The action key names what an action does and what it reads once its inputs are laid out. The action cache record is what one run
of the action gave: its outputs' digests, its exit code, its stdout and stderr, how long it ran. The record of a key is the object
`ac/<key>` of a namespace of the store, the key in lowercase hexadecimal (`ns/shared/ac/<key>`, or `ns/private/<principal>/ac/<key>`:
engine/store/docs/store-layout.md). A job that is about to run an action makes its key and looks up `ac/<key>`: a record there, whose
blobs the store holds, is the action's result, and nothing runs.

`action_key.zig` (module `key`) makes the key; `ac_record.zig` (module `store`) writes and reads the record.

## The action key

The key is the SHA-256 of the key's bytes (`AKEY`, version 1). They are made from two things:

- the action's record (engine/actions/record.zig), after rendering: a run's command and environment are strings by then, and a
  write's bytes are known;
- what the job knows when it lays the inputs out (`Resolution`): where the sandbox puts each input of the record, and what is there;
  the digests of the tools the action runs with; the properties of the execution platform.

What is in the key:

| part | what | order |
|---|---|---|
| kind | the action's kind (`run`, `write`, `copy`, ...) | |
| argv | a run's `exe` arguments, then its `arguments`: one command, wherever `exe` ends | as given |
| env | a run's environment, each variable's name and value | sorted by name, each name once |
| inputs | each input: its path below the sandbox's root, its kind (file, directory, symlink), its mode, its digest | sorted by path, each path once |
| tools | each tool's digest | sorted, a digest given twice counted once |
| outputs | each output's path below the project's root, and its type (a file, a directory, or either) | the record's |
| platform | each property of the execution platform, its name and value | sorted by name, each name once |
| payload | of a run, `no_outputs_cleanup`; of every other kind, what it writes: a write's bytes and whether the file is executable, a copy's mode and executable bit, a symlinked directory's entries (each its path and its input's sandbox path), a download's pins and size, a blob's pin and size, an npm unpack's name and version, an npm tree's packages (each its path, its input's sandbox path and its bins) | the record's |

An input's digest is the SHA-256 of a file's bytes, the digest of a directory's folder record (`trees/<digest>`,
engine/store/tstr.zig), or the SHA-256 of a symlink's target. One changed byte of an input is another digest, so another key.

Four orders are irrelevant: the order the environment, the inputs, the tools and the platform's properties were handed in. The
order of the outputs is part of the key, for every kind: it is the order the analysis declared them in, which one analysis of one
target always gives, and a write's macro files are matched to their bytes by it.

### What is not in the key, and why

- **The category and the identifier.** They are the action's display names: what the job's log calls it, unique within one
  analysis. Two actions that run the same command over the same inputs give the same outputs whatever they are called, so renaming
  a category, or one rule registering what another did, runs nothing again.
- **The names of an input's target and of its action.** An input is where it is put and what it holds. An output of another
  target is counted by its digest, so a change in that target that gives the same bytes runs nothing again.
- **The checkout's directory.** An input's path is below the sandbox's root; a path that is absolute, empty, or has a name that is
  empty, `.` or `..` is refused (`BadInputPath`). Two checkouts of one commit, at any directories, give one key.
- **Whether an output's path is made from its content.** Its path is in the key, and is the same either way.
- **A download's URL.** A download is pinned by its hashes and size; a mirror that serves the same bytes is the same action.
- **A run's arguments that steer where, when or how loudly it runs** (engine/actions/docs/run-arguments.md): `local_only`,
  `prefer_local`, `prefer_remote`, `low_pass_filter`, `always_print_stderr`, `weight`, `weight_percentage`, `allow_cache_upload`
  and the other cache rules, `timeout_seconds`, `error_handler` and `outputs_for_error_handler` (what happens when the command
  fails), `unique_input_inodes`, `metadata_env_var` and `metadata_path` (recorded only), and the arguments only Buck2's remote
  executor reads. None changes what a command that succeeds writes. `no_outputs_cleanup` is in the key (the payload of a run): with
  it, a command can read what its outputs held before it ran, so it can write other bytes.

### Dep files

A dep file narrows the inputs a run's key counts. A run that declares dep files tags some of its inputs; once it has run, the dep
file it wrote names the tagged inputs the command read. A tagged input the dep file does not name is left out: its entry in
`Resolution.inputs` is null, and neither its path nor its digest is in the key, so a change to it does not run the action again.
Inputs with no tag, the tools and everything else are counted as before. Only a run's inputs can be left out; a null input of any
other action is refused (`InputLeftOut`).

A run's record holds its dep files: for each, the output it is and the inputs its tag tags (engine/actions/docs/dep-files.md).
engine/actions' dep_file.zig reads the dep files the run wrote and says which inputs are kept, every one when a dep file is missing;
the job that runs an action by its key is to set each other one null. No job calls it yet.

### The bytes

```
"AKEY" version(1) kind
argv (count, strings)  env (count, name and value strings)
inputs (count, then each: path string, kind byte (1 file, 2 directory, 3 symlink), mode u16 big endian, digest 32 bytes)
tools (count, then each a digest of 32 bytes)
outputs (count, then each: path string, type byte (0 file or directory, 1 file, 2 directory))
platform (count, name and value strings)
payload
```

A count and a string's length are unsigned LEB128 varints in their shortest form. The kind byte is the record's (1 `write`,
2 `write_json`, 3 `write_macros_to_file`, 4 `copy`, 5 `symlinked_dir`, 6 `download_file`, 7 `cas_artifact`, 8 `run`, 9 `npm_unpack`, 10 `npm_tree`, 11 `npm_scripts`). The payload
by kind:

| kind | payload |
|---|---|
| `run` | `no_outputs_cleanup` (bool) |
| `write` | the bytes (string), executable (bool) |
| `write_json` | the bytes (string) |
| `write_macros_to_file` | count, the bytes of each output (strings) |
| `copy` | mode (byte: 1 copy, 2 symlink), executable (optional bool) |
| `symlinked_dir` | mode, executable (optional bool), count, then each entry's path in the directory and its input's sandbox path (strings) |
| `download_file` | count, each pin (kind byte: 1 sha1, 2 sha256, 3 sha512, 4 sha384; digest string), size (optional varint), executable (bool) |
| `cas_artifact` | pin, size (varint), executable (bool) |
| `npm_unpack` | the name and the version its package.json must give (strings) |
| `npm_tree` | count, then each package: its path (string), its input's sandbox path (optional string: none for a bundled package), its bins (a map: count, then each name and file); then, only when the tree has a link to a workspace member, count, then each link: its path and the member's directory (strings), so a tree with no link has the key it had before links |
| `npm_scripts` | the package's path in the tree, its name and its version (strings); the tree and node are its two inputs |

A bool is a byte 0 or 1; an optional is a byte 0, or 1 and the value.

### Refusals

| refusal | when |
|---|---|
| `InputsMismatch` | the resolution does not have one input for each of the record's, or a symlinked directory's entry names an input past them |
| `BadInputPath` | an input's path is empty, absolute, or has a name that is empty, `.` or `..` (`Refusal.name` is the path) |
| `InputPathTwice` | two inputs at one path |
| `EnvNameTwice`, `PlatformNameTwice` | a variable of the environment, or a property of the platform, named twice |
| `InputLeftOut` | an input left out of an action that is not a run (`Refusal.name` is its kind) |

## The action cache record

`ac_record.zig` writes and reads the record (`ACR`, version 1):

```
"ACR" version(1)
key (32 bytes: the action key it answers)
outputs (count, then each: path string, kind byte and what it says)
    1 file:       mode u16 big endian, blob
    2 directory:  the digest of its root's folder record (32 bytes)
    3 symlink:    its target (string)
exit code (the zigzag varint of a 32-bit number: 0, -1, 1, -2, ... are 0, 1, 2, 3, ...)
stdout (blob)  stderr (blob)
duration (varint, microseconds)
blob: size (varint), sha256 (32 bytes)
```

A blob's bytes are the object `cas/l/<sha256>`. A blob of size 0 has no object, and its digest is the SHA-256 of nothing. A
directory's files and directories are its folder records' (`trees/<digest>`, engine/store/tstr.zig). The exit code is a signed
32-bit number, as the job that ran the command records it.

The bytes are canonical: one record has one encoding. The outputs are sorted by path, bytewise, each path once; a path is below
the project's root (not empty, not absolute, no name of it empty, `.` or `..`); a mode has no bit above 07777; every varint is in
its shortest form. `decode` refuses what is not that form, each by name (`BadMagic`, `UnsupportedVersion`, `Truncated`,
`TrailingBytes`, `NonMinimalVarint`, `VarintOverflow`, `UnknownValue`, `ModeTooLarge`, `Unsorted`, `BadPath`, `NotEmptyDigest`);
`encode` refuses a record that breaks those rules (`NotCanonical`), so every record it writes reads back.

### Reading a record

`load` reads `ac/<key>`, and `loadAt` the same record from another object (records.zig reads a namespace's with it): no object
is no record (the action has not run); bytes that are not a record are refused as `decode` refuses them; and a record whose own key is not the key it was read under is refused (`KeyMismatch`). That record answers another
action: one stored under a wrong key would give an action another's outputs.

`blobs_missing` names each object a record needs and the store does not hold, so a job does not take a result whose bytes are gone:
each file output's blob, each folder record of a directory output and each file blob below it, the blobs of stdout and stderr. A blob
is held when its object is at least as long as its size: its last byte is read, not the whole. Each folder record is read once, and
must have its digest (`TreeWrongDigest`, or tstr.zig's refusal of bytes that are not a record); nothing below a missing folder
record is named. Each missing object is named with what it was for (`file`, `tree`, `stdout`, `stderr`), its path, and its key.

## Golden files

`testdata/akey1_run.hex` and `testdata/akey1_download.hex` (in this directory's module) hold the key bytes of a run and of a download,
and `action_key_golden_test.zig` holds their SHA-256. `engine/store/testdata/acr1_file.hex`, `acr1_directory.hex`, `acr1_failed.hex`
and `acr1_mixed.hex` hold four records: a file output, a directory output, a run with a negative exit code and no output, and a symlink, a
directory and an empty executable file. Each line is a few bytes in hex and, after a `#`, what they are. They are written by hand,
never made by a script, and checked both ways where there is a reader: a change that changes the bytes of version 1 turns them red.

## Versions

Both formats are version 1, the first. The record's reader refuses every other version by name (`UnsupportedVersion`). A later
version is a new version byte; version 1's bytes keep their meaning. The key's version byte is among the bytes it hashes, so a key of
a later version is another key for every action, and never finds a record written for version 1.
