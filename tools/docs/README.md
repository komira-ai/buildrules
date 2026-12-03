# tools/docs: the documentation tools

Five Zig programs, built by the pinned Zig of `rules/pins` like the rest of this repository's tools. So far there are docblocks's skeleton
and protodoc's reading half (a library, no program yet); the rest of this table is the plan. The documentation they work on is hand-written (`README.md`, `docs/*.md` and a `docs.toml`
manifest); what they are to generate goes to `buck-out` and to the site or release outputs, not into the source tree.

| tool | what it does | where it lives |
|---|---|---|
| docblocks | Now: writes the JSON refusal report of file, line and code, and exits 1 when it holds a refusal; reads `docs.toml` into a tree with the line of every key and value, or its refusals; reads the code blocks of a page, their info strings and output fences, or its refusals (no verb calls the two readers yet). Planned: `manifest` (holds `docs.toml` to the pages on disk), `links` (checks every relative link and anchor) and `run` (runs the code blocks of a page and compares their output with the page); today each exits 2 as not implemented. | `tools/docs/docblocks/` |
| docsite | Planned: renders the pages into the site: HTML, navigation, highlighting, diagrams, `llms.txt` and the skills each site carries. | `tools/docs/docsite/` (not added yet) |
| protodoc | Now: the library that reads a FileDescriptorSet: decodes it, indexes every full name, resolves every type name and gives the comments of each element; and writes the JSON Schema of each message by the canonical proto3 JSON mapping. Planned: the program that writes the reference pages of a protobuf API: a page per RPC, an index per service, a conventions page per package. | `tools/docs/protodoc/` |
| protomcp | Planned: serves the same API to an agent as MCP tools over stdio, from a catalog built beside it. | `tools/docs/protomcp/` (not added yet) |
| skillbundle | Planned: assembles a skill directory and its tarball from `docs.toml` and the pages, and validates it against the Agent Skills rules. | `tools/docs/skillbundle/` (not added yet) |

## docblocks

    buck2 build //tools/docs/docblocks:docblocks

Only its skeleton exists so far: the flag parser, the refusal report (`src/report.zig`) and the verbs. `manifest`, `links` and `run` print
that they are not implemented and exit 2. `selftest-refuse --report FILE` writes a report of one fixed refusal and exits 1; it exists for the
tool's own tests.

The fence reader `run` is to use is in place, though no verb calls it yet. `src/fence.zig` finds the fenced code blocks of a page as a
CommonMark reader does, in list items and quotes too, each with the page line of its opening fence. `src/info.zig` reads an info string:

    info = lang *( SP attr )
    attr = word | word=value | ignore SP (reason)

The words are `no_run`, `module`, `ignore (reason)`, `exit=N`, `group=NAME` and `file=PATH`. `src/page.zig` joins them: it gives each block
the ```` ```output ```` (stdout) and ```` ```output stderr ```` fences after it (blank lines may come between), and refuses each malformed
fence with its file and line:

| code | the fence |
|---|---|
| `fence-attr-bad` | names an attribute twice, gives a value to a word that takes none, holds a word the grammar does not know, has a `group=` name that is not letters, digits, `_`, `.` and `-`, is not UTF-8, or is an output fence with a word other than `stderr` |
| `fence-exit-bad` | has an `exit=` that is not a decimal number from 0 to 255 without a leading zero |
| `fence-file-path` | has a `file=` path that is absolute or holds `..` |
| `fence-group-single` | names a group no other block of the page is in (checked once every info string of the page parses) |
| `fence-ignore-reason` | has an `ignore` without a reason in parentheses of 8 to 160 characters |
| `fence-no-lang` | has no info string, or an attribute where its language should be |
| `fence-no-run-unsupported` | says `no_run` where the language cannot be checked without running |
| `fence-output-orphan` | is an output fence with no code block just before it (blank lines may come between), after a block that does not run, or a second one for the same stream of a block |
| `fence-unclosed` | is never closed |
| `fence-unknown-lang` | names a language the runner table does not have |

A near miss (`mojo-module`, `noRun`, `Sh`) is refused with what it was probably meant to be.

The report is one line of JSON and a newline:

    {"refusals":[{"file":"docs/a.md","line":3,"code":"stale","message":"..."}]}

The refusals are sorted by file, line, code and then message; a file is named relative to the repository (a refusal that names one by an
absolute path, or holds text that is not UTF-8, is not written, and the verb exits 2). Nothing in it depends on the machine or the run: no time, no path prefix, no map order.
Exit status: 0 with no refusal, 1 with one, 2 on bad usage or a report that cannot be written. Every setting is a flag; no environment variable
is read.

### Reading docs.toml

`src/toml.zig` reads a `docs.toml` through the one TOML parser of this repository, `engine/toml`, whose tree holds the line of every key,
table and array element (`Table.lines`, `Table.line`, `Array.lines`). It is not a second parser: it adds the limits a `docs.toml` is held to (4 MiB, tables and arrays
nested 16 deep), the codes below, and the one rule TOML does not have. What it returns is the tree and its lines, or refusals, each with the
file, its line and a code:

| code | refused |
|---|---|
| `toml-syntax` | anything the parser refuses that no code below names: a malformed key, value or header, an unclosed string, a control character, a file over the size limit or nested past the depth limit |
| `toml-dup` | a key defined twice, a table defined twice, a key that holds a value and is then used as a table |
| `toml-escape` | an escape sequence TOML does not define |
| `toml-utf8` | bytes that are not UTF-8 |
| `toml-date` | a date or time value: TOML has them, a `docs.toml` holds none (one that is not a valid date is refused with this code too) |

A parse failure is one refusal, its message the parser's column and text (``column 6: expected `=` after a key``); a tree that parses is
refused once for each date or time value in it, at the line the value starts on. Each code has a fixture in
`docblocks/testdata/toml/refused/<code>/`: a `docs.toml` with one defect and the report it gives, `expect.json`, written by hand; a test
fails when a code has no directory or a directory is no code.

## protodoc

    buck2 build //tools/docs/protodoc:protodoc

So far the library that reads a descriptor set, the Zig module `protodoc` (its root is `src/pool.zig`); no program uses it yet. The set is
the `FileDescriptorSet` a Rust proto crate's descriptor dump writes; protodoc has no `.proto` parser.

- `src/wire.zig` reads the protobuf wire format with every bound checked: a varint of more than 10 bytes, a length or fixed value past the
  end of its message, a field number of 0 or above 2^29 - 1, a group wire type, and a message nested more than 32 deep are refused, each
  by its own error. Each field comes with the raw bytes it was read from.
- `src/descriptor.zig` decodes the part of `descriptor.proto` the pages need: files, messages, fields, enums, services, methods and the
  source code info. Every field it does not read is kept as its raw bytes, and every options message is kept whole, so a custom option
  (an extension of `MethodOptions`, say number 50300) is found by its number. A field it reads with the wrong wire type is refused.
- `src/pool.zig` indexes every full name (protobuf's scoping: an enum value is a sibling of its enum) and resolves the type of every field,
  the extendee of every extension and the input and output of every method. A name defined twice, a name without its leading dot, a name
  that resolves to nothing and a name of the wrong kind are refused with a message that names the element and the field, for example
  `acme.v1.Greeter.Hi: input_type ".acme.v1.Missing" resolves to nothing`.
- `src/schema.zig` writes the JSON Schema of a message, for a request or a reply, by protobuf's canonical proto3 JSON mapping (below).
- `src/comments.zig` gives an element's documentation: its leading comment, else its trailing one, never a detached one; one space after
  `//` and the `\r` of a CRLF line taken off, the lines not rewrapped. The package conventions text is the block right above `syntax`, else
  right above `package`, else the detached block nearest `package`, then `syntax` (so a lone licence header is taken only when nothing
  else is there). In a table cell a `|` is written `\|`.

The tests write their descriptor sets in code with a small encoder (`src/encode_test.zig`, `src/set_test.zig`); no binary fixture and no
compiler output is checked in. The counts of the set in `src/set_test.zig` (2 files, 2 services, 5 methods, 12 fields, 3 enums) are written
by hand and compared with the decoded pool. Nothing in the output depends on the machine or the run: no time, no path, and the index is a
hash map used only for lookups, never walked.

### JSON Schema of a message

`schema.messageSchema(alloc, pool, message, direction, options)` gives one JSON Schema document (a `std.json.Value`) for a message: what
a request (`.input`) must hold, or what a reply (`.output`) may hold, written as protobuf's canonical proto3 JSON. The dialect is
`https://json-schema.org/draft/2020-12/schema`. `schema.methodSchemas` gives the two documents of a method, or why it has none;
`schema.toJson` writes a document with two spaces to a level.

A document is `$schema`, the keys of the message's own schema, then `$defs`: every other message a `$ref` reaches, sorted by full name, each
written once. A message is `{"$ref": "#/$defs/<full name>"}`, or `{"$ref": "#"}` for the message the document is about, so a recursive
message ends the walk instead of repeating it. A message's own schema is `"type": "object"`, its `properties` (each field under its
`json_name`, or the lowerCamelCase protobuf computes from the field name when the descriptor has none, in declaration order), the `not` of
its oneofs, and, for a request only, `"additionalProperties": false`. A reply's schema never closes an object, so a field a newer server
adds still matches.

| proto | JSON Schema |
|---|---|
| `double`, `float` | `{"anyOf": [{"type": "number"}, {"enum": ["NaN", "Infinity", "-Infinity"]}]}` |
| `int32`, `sint32`, `sfixed32` | `{"type": "integer", "minimum": -2147483648, "maximum": 2147483647}` |
| `uint32`, `fixed32` | `{"type": "integer", "minimum": 0, "maximum": 4294967295}` |
| `int64`, `sint64`, `sfixed64` | `{"type": "string", "pattern": "^-?[0-9]{1,19}$"}`: a 64-bit integer is a string of digits |
| `uint64`, `fixed64` | `{"type": "string", "pattern": "^[0-9]{1,20}$"}` |
| `bool` | `{"type": "boolean"}` |
| `string` | `{"type": "string"}` |
| `bytes` | `{"type": "string", "contentEncoding": "base64", "pattern": "^[A-Za-z0-9+/_-]*={0,2}$"}` (standard or URL-safe, padded or not) |
| an enum | `{"type": "string", "enum": [...]}`: its value names in order, without a name ending in `_UNSPECIFIED` |
| `google.protobuf.NullValue` | `{"type": "null"}` |
| a message | `{"$ref": "#/$defs/<full name>"}`, or `{"$ref": "#"}` for the document's own message |
| `repeated T` | `{"type": "array", "items": <T>}` |
| `map<K, V>` | `{"type": "object", "propertyNames": <K>, "additionalProperties": <V>}`; a string key has no `propertyNames` |
| map key `bool` | `{"enum": ["true", "false"]}` |
| map key `int32`, `sint32`, `sfixed32` | `{"pattern": "^-?[0-9]{1,10}$"}` |
| map key `uint32`, `fixed32` | `{"pattern": "^[0-9]{1,10}$"}` |
| map key `int64`, `sint64`, `sfixed64` | `{"pattern": "^-?[0-9]{1,19}$"}` |
| map key `uint64`, `fixed64` | `{"pattern": "^[0-9]{1,20}$"}` |
| `oneof` | each member an optional property, and one `"not": {"anyOf": [{"required": [a, b]}, ...]}` over every pair of members of each oneof; a proto3 `optional` field adds no pair |
| `google.protobuf.Timestamp` | `{"type": "string", "format": "date-time", "pattern": ...}`: RFC 3339 with `Z` or an offset and 0 to 9 fraction digits |
| `google.protobuf.Duration` | `{"type": "string", "pattern": "^-?[0-9]{1,12}(\\.[0-9]{1,9})?s$"}` |
| the wrappers (`DoubleValue`, `FloatValue`, `Int64Value`, `UInt64Value`, `Int32Value`, `UInt32Value`, `BoolValue`, `StringValue`, `BytesValue`) | the row of the scalar each wraps |
| `google.protobuf.FieldMask` | `{"type": "string"}` |
| `google.protobuf.Struct` | `{"type": "object"}` |
| `google.protobuf.Value` | `{}` |
| `google.protobuf.ListValue` | `{"type": "array"}` |
| `google.protobuf.Any` | `{"type": "object", "properties": {"@type": {"type": "string"}}, "required": ["@type"]}` |
| `google.protobuf.Empty` | an ordinary message: an object with no properties |
| a field with the secret option | left out: no property, no pair, its type not reached |

Timestamp, Duration, the wrappers, FieldMask, Struct, Value, ListValue and Any are written in place, never in `$defs`; Empty is an
ordinary message and is. A map's entry message is never in `$defs`. A map, `Struct` and `Any` are never
closed: their property names are data.

The secret option is a bool extension of `FieldOptions` whose number the caller gives (`options.secret_option`; hostkeeper's
`(hostkeeper.secret)` is 50000). A field set to true is left out of every schema, and `methodSchemas` excludes a method whose input or
output reaches one with the reason `secret_field` and the field's full name: a tool must neither take a secret as an argument nor hand one to
a model. A method whose input or output is a well-known type whose JSON is not an object (`Timestamp`, a wrapper, `Value`) is excluded with
`not_an_object`. Refused with an error, never guessed at: a field type number protobuf does not define, a map entry without its key or value
field or with a key type a map cannot have, two fields of a message with one JSON name, and a json_name, oneof_index, map_entry or secret
option of the wrong wire type.

The tests build one fixture set in code (`src/fixture_test.zig`, whose header holds the `.proto` it stands for): a message `Rows` with one
field for each row above, recursive messages, two oneofs and a proto3 `optional`, and a service of methods with and without secrets. The
schemas of `Rows`, `Tree` and `Choice` are compared with golden files written by hand (`src/testdata/schema`), and every schema of the
fixture is validated against the pinned meta-schema of `https://json-schema.org/draft/2020-12/schema` (`src/testdata/metaschema`, the eight
documents as that address serves them, each held to its sha256 by a test; `LICENSE-json-schema-spec` beside them is their licence) by the
validator of `src/validator_test.zig`. That validator is part of the tests, not of the library: it implements the keywords the meta-schema
and these schemas use, and refuses any other keyword, so a schema it cannot judge never passes.
