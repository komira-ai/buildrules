# tierstore

## What it does

It serves one S3 bucket from a fast directory and a big one.

## Key ideas

- A put is acknowledged when the hot tier has the object. The copy to the cold tier follows.
- One TOML file holds paths of key files, never a secret.

## A valid file for a storage node

Use [tierstore.toml](../../examples/storage-node/tierstore.toml). `tierstore --config tierstore.toml --check-config` prints [expected.txt](../../examples/storage-node/expected.txt).

## Choose a shape

Read [Configuring tierstore](../../docs/configure.md) to pick one of the four shapes. [Configuration](../../docs/configuration.md) lists every key.
