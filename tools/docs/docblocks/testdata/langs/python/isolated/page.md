# python: isolated mode

A `json.py` in the block's directory is not the `json` a block imports.

```python group=g file=json.py
raise SystemExit("the json.py of the block directory was imported")
```

```python group=g
import json
import os
print(sorted(os.listdir(".")))
print(json.dumps([1]))
```

```output
['json.py']
[1]
```

The interpreter runs with `-I`: no PYTHON* variable is read, the user's site directory is not added, and neither the working
directory nor the script's directory is on `sys.path`. The text of a block is a file outside its directory, so without `-I` the
`json.py` above would still not be imported; the last line printed here is the one `-I` decides, as Python puts the script's
directory first on `sys.path` without it.

```python
import os
import sys
print(sys.flags.isolated, sys.flags.ignore_environment, sys.flags.no_user_site, sys.flags.safe_path)
print(os.getcwd() in sys.path, "" in sys.path)
print(os.path.dirname(os.path.abspath(sys.argv[0])) in sys.path)
```

```output
1 1 1 True
False False
False
```
