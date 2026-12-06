# The diagram fixtures

Four descriptions (`<name>.diagram`, the text of a ```` ```diagram ```` block) and, beside each, the HTML `src/diagram.zig` must write for
it: `<name>.html` is the page form (the figure with its caption), `<name>.icon.html` the card's icon. `svg_equals_ts_output_for_3_diagrams`
and the arrow test (`src/diagram_test.zig`) draw each description in both forms and hold the result, byte for byte, to these files.

| description | what it is |
|---|---|
| `cache-hot-cold` | the diagram of the tierstore example of the same name: a two-way arrow to a box, down a column twice, a dashed arrow |
| `cache-in-front-of-s3` | the tierstore example's: boxes on half rows, arrows across rows, an arrow up a column |
| `directory-as-bucket` | the tierstore example's: a two-way arrow, arrows across rows, a dashed arrow down a column |
| `compass` | every way an arrow goes (left, up, down, across two columns), a ghost box at each end of an arrow, every kind of box, and `&`, `<`, `>` and `"` in the caption, a name, a second line and a label |

## How each expectation was written and checked

The descriptions of the three examples are copied from the pages of the tierstore repository (`crates/tierstore/docs/examples/`). Every
`.html` file is the output of the TypeScript the tierstore site draws its diagrams with (`crates/tierstore/site/tools/diagram.ts`), page
form and icon, copied here by hand; for the three examples the page form was also checked equal, byte for byte, to the figure of the
published page. No tool of this repository writes or updates these files, and docsite has no flag that would. The TypeScript is the oracle
only while it exists; from here on these files are the expectation.
