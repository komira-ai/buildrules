# Catches: an attribute that the enum type does not declare that is answered with a value, or an error that does not name the type and the attribute
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_attribute_access_invalid.
Color = enum("RED", "GREEN", "BLUE")

def test():
    purple = Color.PURPLE  ### "Object of type .function. has no attribute .PURPLE."

test()
