# Catches: elems or codepoints that return a list, not an opaque iterable
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_opaque_iterator.
load("asserts.star", "asserts")

asserts.true(type('foo'.elems()) != type([]))
asserts.true(type('foo'.codepoints()) != type([]))
