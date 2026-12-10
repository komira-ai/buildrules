# Catches: records that compare unequal for equal fields of one type, equal for different fields, or equal across different record type objects
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_equality.
load("asserts.star", "asserts")

rec_type = record(host=str, port=field(int, 80))
asserts.eq(rec_type(host="s"), rec_type(host="s"))
asserts.eq(rec_type(host="s"), rec_type(host="s", port=80))
asserts.ne(rec_type(host="s"), rec_type(host="t"))
---
load("asserts.star", "asserts")
load("equality_one.star", "rec_type", "rec_val")

asserts.eq(rec_val, rec_type(host="s"))
asserts.ne(rec_val, rec_type(host="t"))
---
# module equality_one.star
rec_type = record(host=str, port=field(int, 80))
rec_val = rec_type(host="s")
---
load("asserts.star", "asserts")
load("equality_two.star", r1="rt")

rt = record(host=str)
diff = record(host=str)
asserts.ne(r1(host="test"), rt(host="test"))
asserts.ne(r1(host="test"), diff(host="test"))
---
# module equality_two.star
rt = record(host=str)
