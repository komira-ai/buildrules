# Catches: remove or index that swallows the recursion error of comparing two self-containing lists
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/list/value.rs, test_remove_equality_error.
load("asserts.star", "asserts")

a = []
a.append(a)
b = []
b.append(b)
l = [a, b]
asserts.fails(lambda: l.remove(b), "recursion")
asserts.fails(lambda: l.index(b), "recursion")
asserts.fails(lambda: [a].remove(b), "recursion")
