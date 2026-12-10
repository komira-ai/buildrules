# Catches: the identity of a record type held to its module, so that the types one call makes in two modules, under two names, are not one type
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/record_type.rs, test_record_types_made_at_one_call_site_for_two_modules.
load("asserts.star", "asserts")
load("two_make.star", "make")
load("two_other.star", Other = "T")

T = make(str)

# The two are one type.
asserts.true(isinstance(T(a = "x"), Other))
---
# module two_make.star
def make(t):
    return record(a = t)
---
# module two_other.star
load("two_make.star", "make")
T = make(int)
