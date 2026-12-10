# Catches: a struct that holds a list that holds the struct, printed by repr or str, that never ends or prints the cycle in full
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/structs/value.rs, test_repr_cycle.
load("asserts.star", "asserts")

l = []
s = struct(f=l)
l.append(s)
asserts.eq(repr(s), 'struct(f=[struct(...)])')
asserts.eq(str(s), 'struct(f=[struct(...)])')
