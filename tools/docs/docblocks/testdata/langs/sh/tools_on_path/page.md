# sh: only the tools bound are on PATH

The test binds `keycheck` and no other tool.

```sh
command -v keycheck >/dev/null && echo "keycheck is bound"
command -v fixture_runner >/dev/null || echo "fixture_runner is not"
command -v cat >/dev/null || echo "cat is not"
```

```output
keycheck is bound
fixture_runner is not
cat is not
```

A name that is not bound is not found: the shell's status 127.

```sh exit=127
fixture_runner
```
