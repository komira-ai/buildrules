# Quickstart

Install the tool, then build your first page.

## Install

Download the release for your platform and put `docsite` on your `PATH`:

```sh
tar -xzf docsite.tar.gz
./docsite --help
```

## Build a page

Run *one* command for **each** page; see [the manual](https://example.com/manual "Manual") for the rest.

```text
docsite render --docs docs.toml --page docs/index.md --out index.html
```

That's it.
