# Catches: codepoints that yields strings instead of integers, or an int return annotation that rejects them
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_codepoints_yields_ints.
load("asserts.star", "asserts")

def f() -> int:
    return list("abc".codepoints())[0]

asserts.true(f() == 97)
