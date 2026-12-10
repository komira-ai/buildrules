# Catches: a dict literal with a repeated key, computed or constant, that keeps one entry instead of failing
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_dict_with_duplicates.
load("asserts.star", "asserts")

{40 + 2: 2, 6 * 7: 3} ### "duplicate key: 42"
---
{42: 2, 42: 3} ### "duplicate key: 42"
