# Catches: a partial with nothing bound that does not call its function with the call's own, splatted and named, arguments unchanged
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/partial.rs, test_no_args_to_partial.
load("asserts.star", "asserts")

def sum(a, b, *args, **kwargs):
    args = (a, b) + args
    return [args, kwargs]

asserts.eq((partial(sum))(1, 2, 3, third=None, **{"other": True}), [(1, 2, 3), {"other": True, "third": None}])
