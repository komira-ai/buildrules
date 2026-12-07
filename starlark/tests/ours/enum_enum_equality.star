# Catches: variants that are not equal to themselves, are equal across types or across call sites, or lose identity when imported from a module
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/globals.rs, test_enum_equality.
load("asserts.star", "asserts")
enum_type = enum("option1", "option2", "option3")
asserts.eq(enum_type("option1"), enum_type("option1"))
asserts.eq(enum_type("option3"), enum_type("option3"))
asserts.ne(enum_type("option1"), enum_type("option3"))
---
load("asserts.star", "asserts")
load("m", "enum_type", "enum_val")
asserts.eq(enum_val, enum_type("option1"))
asserts.ne(enum_val, enum_type("option3"))
---
# module m
enum_type = enum("option1", "option2", "option3")
enum_val = enum_type("option1")
---
load("asserts.star", "asserts")
load("m1", r1 = "rt")
load("m2", r2 = "rt")
rt = enum("one")
diff = enum("one")
asserts.ne(r1("one"), rt("one"))
asserts.ne(rt("one"), r2("one"))
asserts.ne(rt("one"), diff("one"))
---
# module m1
rt = enum("one")
---
# module m2
rt = enum("one", "two")
