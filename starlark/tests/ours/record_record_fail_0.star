# Catches: a record call that accepts a field value of the wrong type, or reports the error without the value, its type, the annotation or the field name
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_fail_0.
load("asserts.star", "asserts")

rec_type = record(host=str, port=int)
rec_type(host=1, port=80) ### "Value .1. of type .int. does not match the type annotation .str. for argument .host."
