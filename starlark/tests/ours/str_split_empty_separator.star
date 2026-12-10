# Catches: split or rsplit that accepts the empty separator, with or without a maxsplit, or that breaks an ordinary split
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_split_empty_separator.
load("asserts.star", "asserts")

asserts.fails(lambda: "abc".split(""), "Empty separator")
asserts.fails(lambda: "abc".rsplit(""), "Empty separator")
asserts.fails(lambda: "abc".split("", 1), "Empty separator")
asserts.fails(lambda: "abc".rsplit("", 1), "Empty separator")
asserts.fails(lambda: "".split(""), "Empty separator")
asserts.eq("a,b".split(","), ["a", "b"])
