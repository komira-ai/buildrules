# sh: no_run reads a block and runs none of it

A block that would fail if it ran passes when it is only read.

```sh no_run
false
echo "${not_set}"
```

A block the shell cannot read fails when it is only read.

```sh no_run
for x in a b
echo "$x"
done
```

A block written to a file is read too, and not run.

```sh file=setup.sh
exit 3
```
