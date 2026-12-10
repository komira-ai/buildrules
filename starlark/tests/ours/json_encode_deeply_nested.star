# Catches: json.encode that runs out of stack on deeply nested lists or dicts, loops on a cycle, or refuses nesting that is not deep
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/json.rs, test_json_encode_deeply_nested.
def f():
    x = []
    for _ in range(10000):
        x = [x]
    return json.encode(x)

f()  ### "nested too deeply"
---
def f():
    x = {}
    for _ in range(10000):
        x = {'a': x}
    return json.encode(x)

f()  ### "nested too deeply"
---
load("asserts.star", "asserts")
def f():
    x = 0
    for _ in range(50):
        x = [x]
    return json.encode(x)

asserts.eq(f(), '%s0%s' % ('[' * 50, ']' * 50))
---
def f():
    x = []
    x.append(x)
    return json.encode(x)

f()  ### "Cycle detected"
