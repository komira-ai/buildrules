# The fence corpus

Twenty pages (`NN_name.md`) and, beside each, the code blocks a CommonMark reader finds in it (`NN_name.blocks`). The test
`fences_equal_cmark_gfm_code_blocks` (`src/fence_test.zig`) reads each page with `fence.find` and holds the result, byte for byte, to its
`.blocks` file.

The format of a `.blocks` file, one fenced code block after another in page order:

    fence <line> <info>
    |<text line>
    |<text line>

`<line>` is the page line of the opening fence, counted from 1; `fence <line>` stands alone when the info string is empty. Each line of the
block's text follows, after `|`, with the container prefixes (quote markers, list indentation) and the fence's own indentation taken off as
CommonMark takes them off. Indented code blocks are not listed: they are not fences.

## Where the expectations come from

Every `.blocks` file is written by hand, from the CommonMark 0.29 rules as cmark-gfm applies them; no tool writes or updates them. cmark-gfm
is not part of this repository yet, so the test is a differential against a hand-written list, not against cmark-gfm itself: the change that
vendors cmark-gfm (the docs renderer) is to add the real differential, cmark-gfm's code blocks against `fence.find`, over these pages and more.

Until then the pages were also read with markdown-it, which follows CommonMark 0.31. It finds the same blocks on every page but one: on
`20_tabs.md` it keeps the tab after a `>` as a tab, where cmark-gfm expands it to spaces (`  quoted tab`); the file follows cmark-gfm.

## What the pages cover

Fences in list items, in quotes, in a list in a quote and in nested lists; a fence closed by the end of its container or of the page;
closing fences that are longer, indented or followed by spaces, and lines that are not closing fences; fences indented one to three spaces,
whose text loses that much indentation; backtick and tilde fences; info strings with attributes, a space before the language, and a backtick
(which only a tilde fence may hold); lines that look like fences and are not (four columns of indentation, a backtick in a backtick info
string, inside an HTML block); HTML comments and `<details>` around fences; lazy continuation lines; blank lines inside and between blocks;
thematic breaks, ATX and setext headings and tables next to fences; output fences; tabs before fences and after `>`.
