# Catches: a record of a type of the same fields accepted for a parameter annotated with another record type
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/ty_record_type.rs, test_fail_runtime_time.
load("asserts.star", "asserts")

def noop(x):
    return x

MyRec = record(x = int)
WrongRec = record(x = int)

def foo(x: MyRec): pass

noop(foo)(WrongRec(x = 1)) ### `Value .record\[WrongRec\].x=1.. of type .record. does not match the type annotation .MyRec. for argument .x.`
