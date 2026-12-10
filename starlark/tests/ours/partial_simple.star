# Catches: a partial that loses its bound arguments, or puts the call's arguments before them
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/partial.rs, test_simple.
load("asserts.star", "asserts")

def sum(a, b, *args, **kwargs):
    args = (a, b) + args
    return [args, kwargs]

asserts.eq((partial(sum, 1, other=True))(2, 3, third=None), [(1, 2, 3), {"other": True, "third": None}])
