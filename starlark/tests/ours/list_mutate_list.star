# Catches: an item assignment on a list that changes the wrong slot or does not store a list value
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_mutate_list.
load("asserts.star", "asserts")

v = [1, 2, 3]
v[1] = 1
v[2] = [2, 3]
asserts.true(v == [1, 1, [2, 3]])
