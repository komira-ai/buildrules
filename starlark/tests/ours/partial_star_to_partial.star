# Catches: a partial that drops a splatted positional or keyword argument given at its creation, or puts the call arguments before them
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/partial.rs, test_star_to_partial.
load("asserts.star", "asserts")

def sum(a, b, *args, **kwargs):
    args = (a, b) + args
    return [args, kwargs]

asserts.eq((partial(sum, *[1], **{"other": True}))(2, 3, third=None), [(1, 2, 3), {"other": True, "third": None}])
