# The layout fixture

`page.html` is the document `src/layout.zig` must write for the page that `layout_equals_hand_written_page` (`src/layout_test.zig`)
gives it, written by hand from the layout the file comment of `src/layout.zig` describes: the title, the site's name and a section name
escaped, a page URL with a space and a `?` percent-encoded, the link to the page itself marked `aria-current="page"`, and the body put in
`<main>` as given. No tool writes or updates it.
