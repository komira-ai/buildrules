# Catches: a dict item assignment that does not replace the value of a key, reorders the keys, or loses a tuple key
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_mutate_dict.
load("asserts.star", "asserts")

x = {1: 2, 2: 4}
b1 = str(x) == "{1: 2, 2: 4}"
x[2] = 3
b2 = str(x) == "{1: 2, 2: 3}"
x[(3, 4)] = 5
b3 = str(x) == "{1: 2, 2: 3, (3, 4): 5}"
asserts.true(b1 and b2 and b3)
