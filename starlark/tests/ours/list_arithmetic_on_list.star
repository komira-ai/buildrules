# Catches: list addition or repetition that gives the wrong items or the wrong count
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_arithmetic_on_list.
load("asserts.star", "asserts")

asserts.true([1, 2, 3] + [2, 3] == [1, 2, 3, 2, 3])
asserts.true([1, 2, 3] * 3 == [1, 2, 3, 1, 2, 3, 1, 2, 3])
