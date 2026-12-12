# A buildrules block with a wrong flag

The block of README.md that runs `buildrules check --help`, with `--help` misspelt `--hlep`; its output fence is README.md's.

```sh
buildrules check --hlep
```

```output
usage: buildrules check [--dir DIR]

  --dir DIR   the repository root (default .)

Exit codes: 0 in sync, 1 stale or refused (each problem is printed with the fix), 2 usage.

```
