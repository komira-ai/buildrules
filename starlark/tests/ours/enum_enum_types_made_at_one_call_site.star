# Catches: enum types made by one enum call, run twice, that are told apart by isinstance or by an annotation, or whose variants are taken for one another
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_types_made_at_one_call_site.
load("asserts.star", "asserts")

def make(*values):
    return enum(*values)

A = make("x", "y")
B = make("x", "z")

def takes_a(x: A):
    return x.value

# The two are one type: a `B` is an `A`, and is taken where an `A` is annotated.
asserts.true(isinstance(B("z"), A))
asserts.eq("z", takes_a(B("z")))

def test():
    takes_a(B("z"))

test()
