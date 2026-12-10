# Catches: a remove of an item the list lacks that succeeds, or does not name the list in its error
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_error_codes.
load("asserts.star", "asserts")

x = [1, 2, 3, 2]
x.remove(2)
x.remove(2)
asserts.fails(lambda: x.remove(2), "not found in list")
