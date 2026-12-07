# Catches: title that continues a word across an uncased letter or an apostrophe, or does not start one after a non-letter
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_title_with_uncased_letters.
load("asserts.star", "asserts")

asserts.eq("中a".title(), "中A")
asserts.eq("a中b".title(), "A中B")
asserts.eq("hello 世界world".title(), "Hello 世界World")
asserts.eq("they're 3rd_party".title(), "They'Re 3Rd_Party")
asserts.true("hello 世界world".title().istitle())
