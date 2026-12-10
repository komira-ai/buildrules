# Two directories as one S3 bucket

A hot directory on a fast disk and a cold directory on a big disk, served as one S3 bucket.

## The file

Save [tierstore.toml](../../examples/directory-as-bucket/tierstore.toml) as `/srv/tierstore/tierstore.toml`.
The build loads this file with the real loader. The hot tier is this part of it:

```toml ignore (an excerpt of the linked file; the whole file is tested)
[hot_store]
kind   = "dir"
path   = "/srv/fast/tierstore"
budget = "200GiB"
```

## Check it

The test of the repository starts tierstore with the file, writes one object and reads it back.
