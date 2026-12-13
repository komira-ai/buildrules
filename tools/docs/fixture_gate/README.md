# tools/docs/fixture_gate: the fixture gate of docblocks

    buck2 build //tools/docs/fixture_gate:docblocks_fixtures_gated
    fixture_gate --fixtures DIR --docblocks PROGRAM --runner PROGRAM --work DIR --readme FILE [--tool NAME=PROGRAM]...

A code that docblocks can write in a report and has no fixture fails the build, and no docs tool has an update or bless flag: every
expected file is written by hand. The gate holds both. `:docblocks_fixtures_gated`, a test of the pull request check, runs the built gate on
the fixtures of docblocks (`//tools/docs/docblocks:gate_fixtures`) with the built docblocks and its fixture runner, and on every program
of tools/docs/README.md; it passes when the gate exits 0 and prints nothing.

## What it checks

The codes are docblocks' own enums, compiled into the gate (`//tools/docs/docblocks:docblocks_codes`, `src/codes.zig` there), so a code
added to docblocks is a code the gate asks a fixture of with nothing else to change. Each family has a directory of the fixture tree
(`tools/docs/docblocks/testdata/<root>/`), a fixture being a directory under it:

| family | the enum | root | run as | named in expect.json by |
|---|---|---|---|---|
| manifest | `schema.Code` | `manifest/refused` | `docblocks manifest` | `code` of a refusal |
| toml | `toml.Code` | `toml/refused` | `docblocks manifest` | `code` of a refusal |
| links | `linkcheck.Code` and `link-external-listed` | `links` | `docblocks links` | `code` of a refusal or a listed row |
| fence | `info.Code` (the fence reader's) | `fence` | `docblocks run` | `code` of a refusal |
| run class | `results.Class` | `classes` | `docblocks run` | `class` of a row |

For each family (`src/gate.zig`):

- each fixture has an `expect.json`, a report of docblocks written by hand (`src/expect.zig`), which names only codes of its family;
- docblocks, run in the fixture's directory (`src/plan.zig` has the command line of each verb: every `.md` file, each line of
  `bind.txt` and the line of `cli.txt` as `--cli-reference` for `manifest`; the pages under `docs/`, `README.md` and the root `examples` for `links`; `page.md` with the fixture runner as
  the language `fixture`, a runner that is not there as `absent`, and the fixture runner as the Mojo compiler, which never runs, for
  `run`), exits 0 or 1 and writes that report byte for byte; a fault names the first line that differs, as expect.json has it and as the
  report has it;
- each code of the family is named by the expect.json of a fixture.

Each language of the runner table (`langs.zig`) has `langs/<language>/pass/`, `syntax_error/` and `run_error/`, each a `page.md` and its
`expect.txt`, and each directory under `langs/` is a language of the table. These fixtures need the pinned toolchains, so the gate checks
that they are there; `//tools/docs/docblocks:langs_integration` runs them.

Each program the first table of tools/docs/README.md names (a row not marked "(not added yet)" or "(no program yet)") is given as a
`--tool`, and the gate runs each tool given as `TOOL --help`, in an empty environment: the flags its stdout and stderr name (`src/help.zig`,
each word that starts with `--`) hold none of `update`, `bless`, `accept` and `regenerate`, in any case. The tools of tools/docs take no
`--help` and print their usage after saying so, which names every flag; a help that names no flag is a fault, as it could not be checked.

## Output

Each fault is a line, sorted, naming a path of the fixture tree and never an absolute path; exit 1 with a fault, 0 and nothing printed with
none, 2 on bad usage (the usage printed). Every setting is a flag; no environment variable is read, and each program runs with an empty
environment. The runs write their reports and work directories under `--work`, never in the fixture tree.

## Tests

`:plan_unit`, `:expect_unit`, `:help_unit`, `:proc_unit`, `:cli_unit` and `:gate_unit`, whose named tests are
code_without_fixture_fails (a copy of an enum with one code more), one_byte_in_expected_turns_red (one byte of a copied expect.json of each
verb changed), tool_with_bless_flag_fails (testdata/fake_tool.zig, whose help names `--bless-expected`) and
every_language_row_has_pass_syntax_run_fixtures; `:coverage_floor` holds their coverage.
