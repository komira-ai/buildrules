# Catches: a record, or a record type, that cannot be a dict key because a field default is a list, or two equal records that stay two keys
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_with_list_default_is_hashable.
load("asserts.star", "asserts")

R = record(a = int, b = field(typing.Any, []))
asserts.eq(len({R(a = 1, b = 2): 1}), 1)
---
load("asserts.star", "asserts")

R = record(a = int, b = field(typing.Any, []))
asserts.eq(len({R: 1}), 1)
---
load("asserts.star", "asserts")

R = record(a = int, b = field(typing.Any, []))
d = {}
d[R(a = 1, b = 2)] = 1
d[R(a = 1, b = 2)] = 2
asserts.eq(len(d), 1)
---
load("asserts.star", "asserts")

R = record(a = int, b = field(typing.Any, None))
asserts.eq(len({R(a = 1, b = 2): 1}), 1)
