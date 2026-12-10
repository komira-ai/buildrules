# Catches: startswith with a start and an end, or a tuple of prefixes, that ignores the range or counts it from the wrong end
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_startswith_with_start_end.
load("asserts.star", "asserts")

asserts.true("//foo".startswith("//", 0, 2) == True)
asserts.true("//foo".startswith("foo", 2) == True)
asserts.true("hello".startswith("ell", 1, 4) == True)
asserts.true("hello".startswith("ell", 2, 4) == False)
asserts.true("hello".startswith("hel", -5) == True)
asserts.true("hello".startswith(("he", "wo"), 0, 3) == True)
