# Catches: repr or str of a dict that contains itself that recurses without end instead of printing {...}
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_repr_cycle.
load("asserts.star", "asserts")

def cyclic():
    d = {}
    d[17] = d
    return d

asserts.eq(repr(cyclic()), '{17: {...}}')
asserts.eq(str(cyclic()), '{17: {...}}')
