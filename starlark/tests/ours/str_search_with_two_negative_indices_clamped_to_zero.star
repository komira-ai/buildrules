# Catches: two negative bounds with start past end that are not both clamped to zero, so the empty needle is lost, or that are clamped when they should not be
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_search_with_two_negative_indices_clamped_to_zero.
load("asserts.star", "asserts")

asserts.eq("abc".find("", -4, -5), 0)
asserts.eq("abc".rfind("", -4, -5), 0)
asserts.eq("abc".count("", -4, -5), 1)
asserts.eq("abc".startswith("", -4, -5), True)
asserts.eq("abc".endswith("", -4, -5), True)
asserts.eq("abc".index("", -3, -4), 0)
asserts.eq("abc"[-4:-5], "")
asserts.eq("abc".find("", -1, -2), -1)
asserts.eq("abc".find("c", -1, -2), -1)
