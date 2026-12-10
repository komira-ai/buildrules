# Catches: an index or remove error that recurses without end when printing a list that contains itself
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_index_error_prints_a_list_that_contains_itself.
load("asserts.star", "asserts")

a = []
a.append(a)
asserts.fails(lambda: a.index(1), "not found in '..\\.\\.\\...'")
asserts.fails(lambda: a.remove(1), "not found in list '..\\.\\.\\...'")
