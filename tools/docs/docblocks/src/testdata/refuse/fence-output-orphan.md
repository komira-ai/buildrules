# fence-output-orphan

```output
first on the page
```

```sh
echo a
```

Prose between.

```output
a
```

```text
only shown
```

```output
only shown
```

```mojo no_run
checked only
```

```output
checked only
```

```sh ignore (needs a network)
curl example.com
```

```output
ignored
```

```sh file=app.toml
key = 1
```

```output
written
```

```sh
echo twice
```

```output
twice
```

```output
twice again
```

```output
after an orphan
```
