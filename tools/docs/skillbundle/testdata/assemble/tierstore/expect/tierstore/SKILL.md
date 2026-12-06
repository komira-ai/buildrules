---
name: tierstore
description: Configure, run and check tierstore, an S3 server in front of a hot and a cold tier. Use when the user mentions tierstore, a hot and cold S3 cache, or needs a tierstore.toml.
license: Apache-2.0
compatibility: Needs a tierstore binary on PATH. Linux or macOS.
metadata:
  source: https://github.com/example/tierstore
---

# tierstore

## What it does

It serves one S3 bucket from a fast directory and a big one.

## Key ideas

- A put is acknowledged when the hot tier has the object. The copy to the cold tier follows.
- One TOML file holds paths of key files, never a secret.

## A valid file for a storage node

Use [tierstore.toml](examples/tierstore.toml). `tierstore --config tierstore.toml --check-config` prints [expected.txt](examples/expected.txt).

## Choose a shape

Read [Configuring tierstore](references/configure.md) to pick one of the four shapes. [Configuration](references/configuration.md) lists every key.

## Reference

- [tierstore command reference](references/cli.md): Each command of `tierstore` and the help it prints with `--help`.
- [Configuration](references/configuration.md): Every key of tierstore.toml, its type and its default.
- [Configuring tierstore](references/configure.md): Pick one of four shapes for a node.
