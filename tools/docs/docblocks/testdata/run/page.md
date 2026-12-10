# A page of every kind of block

The fixture runner prints a line.

```fixture
out hello
```

```output
hello
```

A block that ends with the status it expects, and says why on stderr.

```fixture exit=2
err bad input
exit 2
```

```output stderr
bad input
```

A file that the next block of its group reads.

```fixture group=setup file=steps.txt
out from a file
```

```fixture group=setup
cat steps.txt
```

```output
out from a file
```

A block that is only checked.

```fixture no_run
hang
```

A block that is not run, and why.

```fixture ignore (needs a machine this test does not have)
out never
```

```text
shown, not run
```
