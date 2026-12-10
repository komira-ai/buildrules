# llms_lint fixtures

Each directory is a complete small dist of the site `fixture.example`, read by `llms_lint_test.zig` through `@embedFile`. Every file in
it is hand-written, none is generated, and no test updates one. A case differs from `pass` only in what breaks its one rule, and the
test holds the refusals it must give by hand (file and line), which are exactly its own code and no other.

Every case holds: `llms.txt`, `llms-full.txt`, `index.md`, `docs/a.md`, `docs/b.md` (the raw pages), `docs/a/index.html` (an HTML
page, not a raw page), `examples/examples/site.toml` (an example file `docs/a.md` links to, which `llms-full.txt` holds in a fence
after `docs/a.md`, under the marker `<!-- file: examples/examples/site.toml -->`, which carries the file's path in dist, the path the link of `docs/a.md` resolves to) and `examples/examples/readme.md` (a `.md` copy of an example, which is not a raw page).

| Case | What it breaks |
| --- | --- |
| `pass` | nothing: the sections Guide, Reference and Optional, a title with escaped brackets, a URL on another host with a fragment, a fence that holds a template line as text |
| `llms-h1` | a second `# ` line in the top part of `llms.txt` (line 6) |
| `llms-summary` | the `> ` summary line of `llms.txt` is gone |
| `llms-base-url` | a second `Base URL:` line in the top part (line 6) |
| `llms-item` | one extra item under Guide with a relative URL (line 11); the real items stay |
| `llms-dead-url` | one extra item to `https://fixture.example/docs/gone.md`, which dist does not hold (line 15) |
| `llms-unlisted` | the item of `docs/b.md` is gone from `llms.txt` and its page from `llms-full.txt`, while dist keeps `docs/b.md` |
| `llms-full-order` | `llms-full.txt` holds the page of `docs/a.md` (with its example file) before the page of `index.md` |
| `llms-template` | the note of the `docs/a.md` item says `from a.source.md` (line 10) |

## Choices the rules leave open

- Blank means empty. In the sections a line of white space, a lone `\r` among them, is not blank and is refused as `llms-item`; the first
  line with text after the H1 may not be one either. A file in CR LF lines is refused for it (`llms-summary`, `llms-base-url`,
  `llms-item`). Text that must be "non-blank" (a title, a summary, an H2 name) is trimmed before it is judged.
- The first `## ` line is checked as an item-part line too: a first H2 with no name is refused as `llms-item`.
- A page marker is a `<!-- https://... -->` line: a `---` right after any other comment is page text, not front matter.
- `lint` reads a symbolic link as the file it names, so a link to nothing or to a directory makes it `failed`, by the link's name.
