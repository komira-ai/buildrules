# Catches: a list that contains itself that loses its length or recurses when it is built or measured
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, recursive_list.
load("asserts.star", "asserts")

cyclic = [1, 2, 3]
cyclic[1] = cyclic
asserts.true(len(cyclic) == 3 and len(cyclic[1]) == 3)
