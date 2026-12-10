# Catches: list ordering that compares lengths first, or does not compare item by item
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_compare.
load("asserts.star", "asserts")

asserts.true([1, 2] < [10])
