# Catches: index with a start past the end that panics or finds an item instead of failing
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_index.
load("asserts.star", "asserts")

asserts.fails(lambda: [True].index(True, 1, 0), "not found")
