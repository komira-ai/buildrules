# The docs_site fixture

This page is the home of the fixture. [The guide](guide.md) runs its blocks, [one of them](guide.md#a-bound-tool) calls a tool the
build binds, and [the example](../examples/greet.conf) is tested by a target of its own.

```text
A block that is only shown.
```

## Install the skill

The site serves the fixture's skill as a tarball; an agent unpacks it into its skills directory.

```sh ignore (downloads from the live site)
mkdir -p .agents/skills
curl -fsSL https://docs.example.org/skills/docs-site-fixture.tar.gz | tar -xz -C .agents/skills
```
