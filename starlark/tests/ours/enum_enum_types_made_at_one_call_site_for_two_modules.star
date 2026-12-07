# Catches: enum types made by one enum call in a function that two modules call that are told apart by isinstance
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_types_made_at_one_call_site_for_two_modules.
load("asserts.star", "asserts")
load("make", "make")
load("other", Other = "T")

T = make("x", "z")

# The two are one type.
asserts.true(isinstance(T("z"), Other))
---
# module make
def make(*values):
    return enum(*values)
---
# module other
load("make", "make")
T = make("x", "y")
