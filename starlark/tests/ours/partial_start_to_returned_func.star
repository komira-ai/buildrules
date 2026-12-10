# Catches: a partial that does not pass on the positional and keyword arguments splatted at its call, or that puts them before the bound ones
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/partial.rs, test_start_to_returned_func.
load("asserts.star", "asserts")

def sum(a, b, *args, **kwargs):
    args = (a, b) + args
    return [args, kwargs]

asserts.eq((partial(sum, other=True))(*[1, 2, 3], **{"third": None}), [(1, 2, 3), {"other": True, "third": None}])
