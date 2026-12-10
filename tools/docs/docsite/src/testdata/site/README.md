# The fixture site

The tree `docsite render` is run on by its tests (`src/fixture_test.zig` writes it into a scratch directory): `docs.toml`, twelve pages
under `docs/` and two example files under `examples/`. Every page is hand-written; nothing here is generated.

| page | what it holds |
|---|---|
| `docs/index.md` | the home page (`/`): links to pages, one with an anchor |
| `docs/quickstart.md` | a link to an example file, and a block with `ignore (reason)` |
| `docs/install.md` | a bare external link and a link back to the home page |
| `docs/guide/index.md` | a directory's page (`/docs/guide/`): links with `./` and an anchor |
| `docs/guide/links.md` | links to a page and its anchor, to an anchor of the page, an empty link, a query, external links, a percent escape |
| `docs/guide/examples.md` | a link to an example file with a line anchor, and an image under the example root |
| `docs/guide/blocks.md` | blocks the build runs and one it does not, whose reason needs escaping |
| `docs/guide/diagrams.md` | a diagram block |
| `docs/reference/flags.md` | a table |
| `docs/reference/codes.md` | a heading the pages link to |
| `docs/reference/output.md` | a page no other page links to |
| `docs/faq.md` | a page listed after the pages of a directory, in the last section |
