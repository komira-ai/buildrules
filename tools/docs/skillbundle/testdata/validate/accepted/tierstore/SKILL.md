---
name: tierstore
description: Configure, run and check tierstore, an S3 server in front of a hot and a cold tier. Use when the user mentions tierstore, a hot and cold S3 cache, or needs a tierstore.toml.
license: Apache-2.0
compatibility: Needs a tierstore binary on PATH. Linux or macOS.
metadata:
  source: https://example.org/owner/tierstore
---
# tierstore

## When to use it

Use tierstore to serve one S3 bucket from a fast directory and a big one.

## Key ideas

- A put is acknowledged when the hot tier has the object. The copy to the cold tier follows.
- One TOML file configures it. Its tables tell the four shapes apart.
- The file holds paths of key files, never a secret.

## A valid file for a storage node

Use [tierstore.toml](examples/tierstore.toml).

## Choose a shape

Read [Configuring tierstore](references/configure.md) to pick one of the four shapes.

## Reference

- [cli.md](references/cli.md): The commands of tierstore and their flags.
- [configuration.md](references/configuration.md): Every key of tierstore.toml.
- [configure.md](references/configure.md): Configuring tierstore.
