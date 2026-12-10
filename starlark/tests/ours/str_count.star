# Catches: count with a start past a negative end that finds a match or fails instead of giving zero
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_count.
load("asserts.star", "asserts")

asserts.eq('abc'.count('a', 10, -10), 0)
