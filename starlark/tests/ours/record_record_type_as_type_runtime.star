# Catches: a record of one type accepted where another record type is annotated, only because the two have the same fields
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/record_type.rs, test_record_type_as_type_runtime.
load("asserts.star", "asserts")

def noop(x):
    return x

RecFailRt1 = record(a = field(int), b = field(int))
RecFailRt2 = record(a = field(int), b = field(int))

def f_fail_rt(x: RecFailRt1):
    return x.a

noop(f_fail_rt)(RecFailRt2(a = 1, b = 2)) ### `Value .record\[RecFailRt2\].a=1, b=2.. of type .record. does not match the type annotation .RecFailRt1. for argument .x.`
