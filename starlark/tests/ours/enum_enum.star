# Catches: an enum type that loses the order, value, index, name, error text or annotation behaviour of its variants
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/globals.rs, test_enum.
load("asserts.star", "asserts")
enum_type = enum("option1", "option2", "option3")
x = enum_type("option1")
asserts.eq(x.value, "option1")
asserts.eq(enum_type("option3").value, "option3")
asserts.eq(enum_type.type, "enum_type")
---
enum_type = enum("option1", "option2", "option3")
enum_type(False)  ### "Unknown enum element .False., given to .enum.*option1"
---
enum_type = enum("option1", "option2", "option3")
enum_type("option4")  ### "Unknown enum element .option4., given"
---
enum_type = enum("option1", "option1")  ### "enum values must all be distinct, but repeated .option1."
enum_type("option3")
---
enum_type = enum("option1","option2")
def foo(x: enum_type) -> enum_type:
    return x
foo(enum_type("option1"))
---
v = [enum("option1","option2")]
v_0 = v[0]
def foo(y: v_0) -> v_0:
    return y
foo(v[0]("option1"))
---
load("asserts.star", "asserts")
enum_type = enum("option1","option2")
asserts.eq(enum_type.values(), ["option1","option2"])
asserts.eq([enum_type[i].value for i in range(len(enum_type))], ["option1","option2"])
asserts.eq(enum_type("option2").index, 1)
asserts.eq([x.value for x in enum_type], ["option1","option2"])
---
load("asserts.star", "asserts")
enum_type = enum("option1","option2")
x = enum_type("option1")
asserts.eq(str(enum_type), "enum(\"option1\", \"option2\")")
asserts.eq(str(x), "enum_type(\"option1\")")
---
enum_type = enum("option1","option2")
repr(enum_type) # Check it is finite
