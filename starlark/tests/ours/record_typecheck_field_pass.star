# Catches: a field of a record, read in a function whose parameter is annotated with the record type, that is not the value it was made with
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/ty_record_type.rs, test_typecheck_field_pass.
load("asserts.star", "asserts")

MyRec = record(x = int, y = int)

def f(rec: MyRec) -> int:
    return rec.x + rec.y

asserts.eq(f(MyRec(x = 1, y = 2)), 3)
