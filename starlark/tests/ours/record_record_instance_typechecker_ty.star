# Catches: a record that is refused as the return value of a function annotated with its own record type
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/ty_record_type.rs, test_record_instance_typechecker_ty.
load("asserts.star", "asserts")

MyRec = record(x = int)
X = MyRec(x = 1)

def foo() -> MyRec:
    return X

asserts.eq(foo(), X)
