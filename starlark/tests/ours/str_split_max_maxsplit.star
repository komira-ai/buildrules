# Catches: a maxsplit of the largest 32-bit integer that overflows when counting pieces, in split or rsplit
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_split_max_maxsplit.
load("asserts.star", "asserts")

asserts.eq("a b c".split(None, 2147483647), ["a", "b", "c"])
asserts.eq("a b c".rsplit(None, 2147483647), ["a", "b", "c"])
asserts.eq("a,b,c".split(",", 2147483647), ["a", "b", "c"])
asserts.eq("a,b,c".rsplit(",", 2147483647), ["a", "b", "c"])
