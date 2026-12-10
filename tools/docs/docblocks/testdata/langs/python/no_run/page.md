# python: no_run compiles a block and runs none of it

```python no_run
print(1 / 0)
```

```python no_run
def f(:
    pass
```

A block written to a file is compiled too, and not run.

```python file=helper.py
raise SystemExit(3)
```
