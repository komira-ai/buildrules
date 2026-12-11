"""The label every target `docs_site` (defs.bzl) makes carries, so a query finds a repository's documentation checks by it:
`attrfilter(labels, docs_site, ...)`. The affected-target selector (rules/affected/graph.bzl) reads it to put the checks of a changed page in
the answer of a pull request. This file loads nothing, so the selector that loads it depends on no execution-platform configuration."""

DOCS_SITE_LABEL = "docs_site"
