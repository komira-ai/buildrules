# Catches: an augmented assignment that extends a frozen list of a loaded module, or one that does not give a fresh mutable list per call
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_mutating_imports.
load("asserts.star", "asserts")

load("x", "list_result")
x = list_result()
x += [8]
asserts.true(x == [1, 2, 4, 8])
---
# module x
frozen_list = [1, 2]
frozen_list += [4]

def frozen_list_result():
    return frozen_list

def list_result():
    return [1, 2, 4]
---
load("x", "frozen_list")
frozen_list += [1] ### "frozen"
---
load("x", "frozen_list_result")
x = frozen_list_result()
x += [1] ### "frozen"
