# Catches: repr or str of a list that contains itself that recurses without end instead of printing [...]
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_repr_cycle.
load("asserts.star", "asserts")

def cyclic():
    l = []
    l.append(l)
    return l

asserts.eq(repr(cyclic()), '[[...]]')
asserts.eq(str(cyclic()), '[[...]]')
