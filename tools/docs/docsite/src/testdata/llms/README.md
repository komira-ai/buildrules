# The tierstore sample of llms.txt

`tierstore/` is the tierstore site of the docs design, a tree written by hand: its `docs.toml` is the design's ("A complete file for
tierstore"), in the schema docblocks reads (the file's own comment says what that changes), and each page is short, its H1 and first
paragraph written so that its line of llms.txt shows one rule of the note: a first sentence that ends in `.`, `!` or `?`, a code span and
a link read as their text, a line break read as a space, a quote and a list before the first paragraph skipped, a `.` inside a word
that ends no sentence, and a sentence longer than 160 characters cut there.

`tierstore.llms.txt` is the llms.txt `docsite render` is to write for that tree, written by hand from the design's rules
(tools/docs/README.md, "Raw twins, llms.txt and llms-full.txt"), not from the program's output: `writer_matches_hand_written_sample`
(src/llms_dist_test.zig) renders the tree and requires the same bytes. The tree's `[skill]` is its line of `## Skills`, the URL of the
skill's SKILL.md and its `use_when`; the test renders the tree with a bundle of that skill (written in the test itself, as `skillbundle
assemble` writes one), which dist copies under `skills/tierstore/`.
