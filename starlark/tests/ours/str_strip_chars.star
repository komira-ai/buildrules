# Catches: strip, lstrip or rstrip that treats the characters argument as bytes, or as a list, instead of a set of code points
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_strip_chars.
load("asserts.star", "asserts")

asserts.true("\x00\x7fab\x7f\x00".strip("\x7f\x00") == "ab")
asserts.true("éaĩbéĩ".strip("ĩéĩé") == "aĩb")
asserts.true("éaĩbéĩ".lstrip("ĩéĩé") == "aĩbéĩ")
asserts.true("éaĩbéĩ".rstrip("ĩéĩé") == "éaĩb")
asserts.true("x!éx".strip("é!x") == "")
asserts.true("abc".strip("") == "abc")
asserts.true("".strip("abc") == "")
asserts.true(("é" * 1000).strip("ĩ" * 1000 + "é") == "")
