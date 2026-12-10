# Catches: join that mis-sizes its result for parts of different lengths, or accepts a part that is not a string
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_join_parts_of_different_lengths.
load("asserts.star", "asserts")

asserts.eq("-".join(["abcdef", "g", "", "hi"]), "abcdef-g--hi")
asserts.eq("-".join(["", "g", "abcdef"]), "-g-abcdef")
asserts.true("".join(["x" * 100000] + [""] * 1000) == "x" * 100000)
asserts.true(",".join(["x" * 1000] + ["y"] * 1000) == "x" * 1000 + ",y" * 1000)
asserts.true(",".join(["a", "b", "z" * 100000]) == "a,b," + "z" * 100000)
asserts.fails(lambda: "-".join(["a", "b", 1]), "to_join")
