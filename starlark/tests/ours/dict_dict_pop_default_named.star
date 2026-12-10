# Catches: pop that does not take its default as the keyword default, or drops the entry or its value
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_dict_pop_default_named.
load("asserts.star", "asserts")

asserts.true({"a": 1}.pop("b", default = None) == None)
asserts.true({"a": 1}.pop("a", default = 99) == 1)
asserts.true({"a": 1}.pop("b", default = 42) == 42)
