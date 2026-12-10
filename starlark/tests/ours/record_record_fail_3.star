# Catches: a record type refused as the annotation of a parameter and of the return value, so that a function cannot take or give its own records
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_fail_3.
load("asserts.star", "asserts")

rec_type = record(host=str, port=int)

def foo(x: rec_type) -> rec_type:
    return x

foo(rec_type(host="localhost", port=80))
