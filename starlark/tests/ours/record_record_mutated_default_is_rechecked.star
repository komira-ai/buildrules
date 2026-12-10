# Catches: a default that is mutated into a value of the wrong type after the record type is made, and is still used without a check
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_mutated_default_is_rechecked.
load("asserts.star", "asserts")

d = []
R = record(xs = field(list[int], d))
d.append('s')
R() ### "does not match the type annotation"
---
load("asserts.star", "asserts")

R = record(xs = field(list[int], []))
R(xs = ['s']) ### "does not match the type annotation"
---
load("asserts.star", "asserts")

R = record(xs = field(list[int], []))
asserts.eq(R().xs, [])
