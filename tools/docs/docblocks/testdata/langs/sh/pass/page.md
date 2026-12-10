# sh: blocks that pass

A block prints a line.

```sh
echo hello
```

```output
hello
```

Two blocks of a group share their directory: the first writes a file the second reads.

```sh group=g
echo "from the first block" > note.txt
```

```sh group=g
read -r line < note.txt
echo "$line"
```

```output
from the first block
```
