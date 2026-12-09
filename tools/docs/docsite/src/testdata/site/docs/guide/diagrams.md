# Diagrams

## A diagram

```diagram
alt: docsite reads the pages and writes the site.
node pages 0 0 "pages" "Markdown"
node site 2 0 "site" "HTML" main
edge pages site "render"
```
