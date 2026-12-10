# Catches: a list rendering that drops the brackets, the separators, or the nesting
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_to_str.
load("asserts.star", "asserts")

asserts.true(str([1, 2, 3]) == "[1, 2, 3]")
asserts.true(str([1, [2, 3]]) == "[1, [2, 3]]")
asserts.true(str([]) == "[]")
