# Catches: a struct printed by repr or str with its fields out of order, or without the quotes of a string or the brackets of a list
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/structs/value.rs, test_repr.
load("asserts.star", "asserts")

asserts.eq(repr(struct(a=1, b=[])), 'struct(a=1, b=[])')
asserts.eq(str(struct(a=1, b=[])), 'struct(a=1, b=[])')
