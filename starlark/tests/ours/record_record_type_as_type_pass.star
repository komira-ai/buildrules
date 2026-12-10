# Catches: a record type that does not accept its own record as the annotation of a parameter, so that the field is unreachable in the function
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/record_type.rs, test_record_type_as_type_pass.
load("asserts.star", "asserts")

RecPass = record(a = field(int), b = field(int))

def f_pass(x: RecPass):
    return x.a

asserts.eq(f_pass(RecPass(a = 1, b = 2)), 1)
