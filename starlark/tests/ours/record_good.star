# Catches: a record of a type refused by a function that annotates a parameter with that type, and called with it
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/ty_record_type.rs, test_good.
load("asserts.star", "asserts")

MyRec = record(x = int)

def foo(x: MyRec): pass

foo(MyRec(x = 1))
