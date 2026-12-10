# Catches: endswith with a start and an end, or a tuple of suffixes, that ignores the range or counts it from the wrong end
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_endswith_with_start_end.
load("asserts.star", "asserts")

asserts.true("hello".endswith("ell", 0, 4) == True)
asserts.true("hello".endswith("lo", 3) == True)
asserts.true("hello".endswith("llo", 0, -1) == False)
asserts.true("hello".endswith(("lo", "la"), 3) == True)
