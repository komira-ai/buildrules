# sh: run errors

`-e`: the block stops at the first command that fails, with its status.

```sh
echo before
false
echo after
```

```output
before
```

`-u`: a name that is not set is an error, not an empty word.

```sh
echo "${not_set}"
echo after
```
