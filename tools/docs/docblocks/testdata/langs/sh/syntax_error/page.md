# sh: a syntax error

The loop has no `do`, so the shell cannot read it and runs none of it.

```sh
for x in a b
echo "$x"
done
```
