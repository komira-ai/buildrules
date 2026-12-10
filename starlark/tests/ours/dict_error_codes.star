# Catches: pop of a missing key, or popitem of an empty dict, that succeeds or gives no error
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_error_codes.
load("asserts.star", "asserts")

x = {"one": 1}
asserts.fails(lambda: x.pop("four"), "missing key")
y = {}
asserts.fails(lambda: y.popitem(), "empty")
