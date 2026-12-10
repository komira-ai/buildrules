# Catches: find that returns a byte offset instead of a code point index for non-ASCII text
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_find.
load("asserts.star", "asserts")

asserts.eq('Троянская война окончена'.find('война'), 10)
