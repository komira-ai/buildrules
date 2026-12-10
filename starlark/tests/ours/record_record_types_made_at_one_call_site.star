# Catches: two record types made by one call are told apart by an annotation or isinstance, as two types when upstream holds them to be one
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/record_type.rs, test_record_types_made_at_one_call_site.
load("asserts.star", "asserts")

def noop(x):
    return x

def make(t):
    return record(a = t)

A = make(int)
B = make(str)

def takes_a(x: A):
    return x.a

# The two are one type: a `B` is an `A`, and is taken where an `A` is annotated.
asserts.true(isinstance(B(a = "x"), A))
asserts.eq("x", noop(takes_a)(B(a = "x")))
