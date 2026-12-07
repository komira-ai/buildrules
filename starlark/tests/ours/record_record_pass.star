# Catches: a record type whose instances lose a field, compare equal across different values, or list their attributes out of declaration order
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_pass.
load("asserts.star", "asserts")

rec_type = record(host=str, port=int)
rec1 = rec_type(host = "test", port=80)
rec2 = rec_type(host = "test", port=90)
asserts.eq(rec1, rec1)
asserts.eq(rec1 == rec2, False)
asserts.eq(rec1.host, "test")
asserts.eq(rec1.port, 80)
asserts.eq(dir(rec1), ["host", "port"])
