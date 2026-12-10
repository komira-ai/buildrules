# Catches: an assignment through one name of a list that is not seen through its alias
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_value_alias.
load("asserts.star", "asserts")

v1 = [1, 2, 3]
v2 = v1
v2[2] = 4
asserts.true(v1 == [1, 2, 4] and v2 == [1, 2, 4])
