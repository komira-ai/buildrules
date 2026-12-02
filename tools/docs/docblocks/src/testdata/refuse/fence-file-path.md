# fence-file-path

```sh file
no value
```

```sh file=
empty
```

```sh file=/etc/app.toml
absolute
```

```sh file=../app.toml
leaves the directory
```

```sh file=conf/../../app.toml
leaves it on the way
```
