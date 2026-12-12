# Running blocks

## A shell block

```sh
echo hello
```

```output
hello
```

## A bound tool

The build binds `example-check`, the test program of the examples, and `greeter`, the program of the fixture's API; no other program
is on the PATH.

```sh
echo 'name = "docs"' > greet.conf
echo 'hello, docs' > greet.conf.expected
example-check greet.conf
```

## A bound runner

The sql blocks of this page run through the runner the build binds to `fixture-sql`, given the block's text and its directory.

```sql
out 1
```

```output
1
```
