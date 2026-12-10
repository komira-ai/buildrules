# Catches: a variant that has no index attribute, or one whose index is not its place in the declaration, seen from a loop in a function
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_value_index.
load("asserts.star", "asserts")
Color = enum("RED", "GREEN", "BLUE")

def test():
    seen = []
    for c in Color:
        if c.index == 1:
            seen.append(c.value)
    return seen

asserts.eq(["GREEN"], test())
