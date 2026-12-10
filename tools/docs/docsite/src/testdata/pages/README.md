# The render fixtures

Twelve pages (`NN_name.md`) and, beside each, the HTML of its body `src/render.zig` must write for it (`NN_name.html`), every link as
written. The test
`html_equals_cmark_gfm_for_12_pages` (`src/render_test.zig`) renders each page and holds the result, byte for byte, to its `.html` file;
`fences_equal_cmark_gfm_code_blocks` (`src/fences_cmark_test.zig`) reads the same pages with docblocks' fence reader and with cmark-gfm.

## How each expectation was written and checked

Every `.html` file is written by hand; no tool writes or updates it, and the tool has no flag that would. Each construct on a page was
written out in the form cmark-gfm 0.29.0.gfm.14 gives it, checked against the expected output of the same construct in cmark-gfm's own test
suites (`test/spec.txt` for CommonMark, `test/extensions.txt` for the GFM extensions and footnotes) and, where a suite has no example, against
the renderer's source (`src/html.c` and the extension's `html_render` function). Then each heading's `id` was added by the rule of
`src/slug.zig`, worked out by hand from the heading's text.

| page | what it holds | checked against |
|---|---|---|
| `01_quickstart` | headings, paragraphs, code spans, emphasis, a link with a title, fences with a language | spec.txt (ATX headings, fenced code, links) |
| `02_tables` | alignment, inline content and an escaped pipe in cells, a short row padded and a long row cut | extensions.txt "Tables", "Table alignment", "Table cell count mismatches", "Embedded pipes" |
| `03_task_lists` | checked and open boxes, a nested task list, items that are not tasks, an ordered task | extensions.txt "Task lists" |
| `04_strikethrough` | one and two tildes, three that do not strike, a mismatched pair, a struck code span | extensions.txt "Strikethroughs", "Interop" |
| `05_autolinks` | URLs, `www.`, angle autolinks, trailing punctuation, parentheses and quotes, a host with `_` | extensions.txt "Autolinks", spec.txt "Autolinks" |
| `06_nested_lists` | a loose ordered list with fences in its items, a tight sublist with a fence, a list starting at 3, three levels | spec.txt "List items", "Lists" |
| `07_footnotes` | two notes, a note referred to twice, a note with a quote and two paragraphs, an unused note, a label with no note | extensions.txt "Footnotes", "When a footnote is used multiple times" |
| `08_alerts_and_quotes` | GitHub alerts (`[!NOTE]`, `[!WARNING]`) rendered as the quotes cmark-gfm makes of them, a fence in a quote, a lazy line, a nested quote | spec.txt "Block quotes" |
| `09_raw_html` | an HTML comment, `<details>` around Markdown, inline `<kbd>`, `<br>` and a comment, a `<script>` the tagfilter writes as text | extensions.txt "HTML tag filter", spec.txt "HTML blocks" |
| `10_headings` | the ids: repeats in and out of a quote, punctuation, code, emphasis, a link and an image in a heading, setext headings, letters outside ASCII, a heading with no letter, runs of spaces | spec.txt "ATX headings", "Setext headings"; src/slug.zig |
| `11_inline` | entities, backslash escapes, hard and soft breaks, code spans with backticks, reference links and images, a destination with a space | spec.txt "Entity and numeric character references", "Backslash escapes", "Hard line breaks", "Code spans", "Links", "Images" |
| `12_blocks` | thematic breaks, indented code, tilde and longer fences, fence lines inside an HTML block, a fence open to the end of the page | spec.txt "Thematic breaks", "Indented code blocks", "Fenced code blocks", "HTML blocks" |

An email address is autolinked too; its case is in `render_test.zig`, built from two strings so that no address sits in the tree.

The pages hold no fence inside a footnote definition: docblocks' fence reader does not model footnote definitions (its file comment says
so), and the differential's own test shows such a page failing.
