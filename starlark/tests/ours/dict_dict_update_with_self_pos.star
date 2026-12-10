# Catches: update with the dict itself that changes its entries or their order
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_dict_update_with_self_pos.
load("asserts.star", "asserts")

d = {3: 4, 1: 2}
d.update(d)
asserts.eq(d, {3: 4, 1: 2})
asserts.eq(d.keys(), [3, 1])
