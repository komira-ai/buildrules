# Catches: the plus operator that merges two dicts instead of failing
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_dict_add.
load("asserts.star", "asserts")

asserts.fails(lambda: {1: 2} + {3: 4}, "unknown binary op")
