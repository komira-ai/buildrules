# check-dist fixtures

The sites `check_dist_test.zig` holds `docsite check-dist` to: `pass`, a complete small dist of the site `fixture.example` that breaks no
rule, and one directory for each code of `check_out.zig`, named by the code, that breaks that rule alone. Every file here is hand-written,
none is generated, and no test updates one.

A code's directory holds only what differs from `pass`: each file in it takes the place of the file of `pass` at the same path, or is
added, and its `expect.json` says which files of `pass` are left out (`remove`) and the refusals the site must give (`refusals`: the code,
the file and the line of each, 0 for a whole file), written by hand. The test refuses a code with no directory, a directory of no code, and
a refusal of any code but its directory's.

No tarball is checked in: for each skill tree `skills/<name>/` of a fixture site, the test writes its tarball `skills/<name>.tar.gz` from
that tree as `skillbundle assemble` writes one (`src/skill_tgz_test.zig`), or from the tree of `pass` when `expect.json` says
`"stale_tarball": true`.

`pass` holds three pages (`index.html`, `docs/a/index.html`, `docs/b/index.html`) as `docsite render` lays them out, each with its raw
twin (`index.md`, `docs/a.md`, `docs/b.md`), two style sheets and two scripts under `assets/0123456789abcdef/` (`menu.js` imports
`open.js`), two example files, `llms.txt` and `llms-full.txt`, and what render writes besides: `404.html` (no page links to it and it
has no raw twin), `robots.txt` and `sitemap.xml`; and the skill `demo`, its tree `skills/demo/` (SKILL.md, two references, two API
pages and two example files) listed under `## Skills` of `llms.txt`, with its tarball. It holds what only looks like a refusal: a
comment with an event attribute in it, an inline SVG, a link to another site, an anchor on another page, `@media print` colours, and a
`url()` on the site; in the skill, a link with an anchor, one with a query and a percent-escape, a link in a code block, a file reached
only through another page of the skill (`references/api/store.md`, from the API index), and a link that climbs out of the tree.

| directory | what differs from `pass` |
| --- | --- |
| `html-scan` | `1 < 2` in the text of `docs/a/index.html`: a `<` that starts no tag |
| `script-inline` | `<script>alert(1)</script>` in the head of `index.html` |
| `style-inline` | an inline `style="color: red"` on a paragraph of `docs/b/index.html` |
| `handler-attr` | `onclick="go()"` on a link of `docs/b/index.html` |
| `url-scheme` | a link of `docs/b/index.html` to `javascript:alert(1)` |
| `origin` | the image of `docs/a/index.html` loaded from `https://cdn.example.org/` |
| `csp` | an `<iframe>` of a page of the site in `docs/a/index.html`, which the policy has no source for |
| `css-import` | an `@import` in `site.css` |
| `script-api` | `open.js` writes `innerHTML` |
| `link-dead` | a link of `docs/a/index.html` to `/docs/gone/` |
| `anchor-dead` | the link of `index.html` to `/docs/b/#nowhere` |
| `orphan` | a page `docs/c/index.html` with its raw twin, in both llms files, that no page links to |
| `twin` | `docs/b.md` is left out, as are its line in `llms.txt` and its page in `llms-full.txt`: an absent raw twin |
| `title` | the `<title>` of `docs/b/index.html` holds only a space |
| `contrast` | a rule `.faint { color: #bbbbbb; }` in `site.css`: 1.92:1 on the light background |
| `file-kind` | a `notes.txt` |
| `required` | `llms-full.txt` is left out |
| `budget` | `menu.js` is a script of 70 KiB (71680 bytes), over the budget of one script (64 KiB) |
| `skill-tree` | `skills/demo/examples/unlinked.toml`, a file of the skill no link reaches (the tarball written from that tree, so it holds it) |
| `skill-tarball` | `skills/demo/references/guide.md` changed after the tarball was written (`stale_tarball`): the tarball does not unpack to the tree |
| `llms-h1` | a second H1 `# Again` in the top part of `llms.txt` |
| `llms-summary` | the `> ` summary of `llms.txt` is gone |
| `llms-base-url` | a second `Base URL:` line in `llms.txt` |
| `llms-item` | an item of `llms.txt` with a relative URL |
| `llms-dead-url` | an item of `llms.txt` to `https://fixture.example/docs/gone.md`, which dist does not hold: a dead `llms.txt` URL |
| `llms-unlisted` | `docs/b.md` stays in dist, but neither llms file holds it |
| `llms-full-order` | `llms-full.txt` holds `docs/a.md` before `index.md` |
| `llms-template` | the note of an item of `llms.txt` says `from a.source.md` |
