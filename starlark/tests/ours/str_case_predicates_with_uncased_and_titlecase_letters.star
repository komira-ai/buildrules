# Catches: istitle, isupper or islower that counts uncased letters (CJK) or a titlecase letter as upper or lower case
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_case_predicates_with_uncased_and_titlecase_letters.
load("asserts.star", "asserts")

asserts.eq("中".istitle(), False)
asserts.eq("中A".istitle(), True)
asserts.eq("ǅa".istitle(), True)
asserts.eq("Hello World".istitle(), True)
asserts.eq("HELLO".istitle(), False)
asserts.eq("Aǅ".isupper(), False)
asserts.eq("A中".isupper(), True)
asserts.eq("中".isupper(), False)
asserts.eq("aǅ".islower(), False)
asserts.eq("a中".islower(), True)
