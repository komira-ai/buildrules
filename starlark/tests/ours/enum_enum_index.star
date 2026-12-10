# Catches: indexing an enum type that gives something other than the variant, which a return annotation of that enum then refuses
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_index.
load("asserts.star", "asserts")
Mood = enum("HAPPY", "SAD")

def test() -> Mood:
    return Mood[0]

asserts.eq(Mood("HAPPY"), test())
