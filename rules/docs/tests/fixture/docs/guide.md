# Running blocks

## A shell block

```sh
echo hello
```

```output
hello
```

## A bound tool

The build binds `example-check`, the test program of the examples, and no other program is on the PATH.

```sh
echo 'name = "docs"' > greet.conf
echo 'hello, docs' > greet.conf.expected
example-check greet.conf
```
