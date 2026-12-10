# Catches: struct ordering that is made to follow the keys before the length, which changes what upstream compares (a struct with fewer fields is smaller)
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/structs/value.rs, test_comparison_bug.
load("asserts.star", "asserts")

asserts.true(struct(b=1) < struct(a=1, x=1))
