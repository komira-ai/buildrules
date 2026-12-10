# sh: a block goes red when a tool does not do what it says

`keycheck KEY` prints `ok KEY`, and refuses the key `bad`.

```sh
keycheck good
```

```output
ok good
```

A block that says the refusal passes, and goes red if the tool ever accepts `bad`.

```sh exit=1
keycheck bad
```

```output stderr
keycheck: the key bad is refused
```

A block that says `bad` is accepted goes red.

```sh
keycheck bad
```

```output
ok bad
```
