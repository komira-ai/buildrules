# Catches: an omitted field not filled from its default, or a default made at run time (a formatted string) that is lost or changed
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_fail_5.
load("asserts.star", "asserts")

rec_type = record(host=str, port=field(int, 80), mask=int)
asserts.eq(rec_type(host="localhost", mask=255), rec_type(host="localhost", port=80, mask=255))
---
load("asserts.star", "asserts")

heap_string = "test{}".format(42)
rec_type = record(test_gc=field(str, heap_string))
asserts.eq(rec_type().test_gc, "test42")
