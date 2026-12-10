# Catches: an enum type attribute that is not the variant the call of the same name gives, or a variant whose value is not its name
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_attribute_access.
load("asserts.star", "asserts")
Color = enum("RED", "GREEN", "BLUE")

def test():
    red = Color.RED
    green = Color.GREEN
    blue = Color.BLUE

    asserts.eq(red, Color("RED"))
    asserts.eq(green, Color("GREEN"))
    asserts.eq(blue, Color("BLUE"))

    asserts.eq(red.value, "RED")
    asserts.eq(green.value, "GREEN")
    asserts.eq(blue.value, "BLUE")

test()
