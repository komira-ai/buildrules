# Catches: update with the dict itself as keyword arguments that changes its entries or fails
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_dict_update_with_self_as_kwargs.
load("asserts.star", "asserts")

d = {'a': 1, 'b': 2}
d.update(**d)
asserts.eq(d, {'a': 1, 'b': 2})
